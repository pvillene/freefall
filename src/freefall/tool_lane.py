"""Tool lane: the planner's `call SERVER.TOOL {json}` lines, sent to MCP servers.

Off unless the user config lists servers (`[mcp_servers.NAME]`, config.py).
Each server names the tools the planner may use (`enabled_tools`); nothing
else on the server is offered or callable. Freefall is the MCP client here;
`freefall mcp` (mcp/__init__.py), where it is the server, is unrelated.

What the lane does, and what it leaves to the brain and the safety gate:
- `ready()` connects to each server once, lists its tools and keeps the
  allowed ones with their annotations. A server that fails offers nothing.
- Every call asks first (safety/gate.py), whatever the tool, unless the
  user turned "Ask before each call" off for that tool in Settings > Tools
  (tool_store.py `trusted_tools`, Tool.trusted). Nothing else exempts a
  call: neither `read_only_tools` in the config nor a server's
  `readOnlyHint` lets a call run without the user's yes. The hint is only
  shown, as the server's own (unverified) claim.
- `call()` opens a connection for one call and closes it. A stdio server is
  a fresh process with only HOME, PATH and the variables named in
  `env_vars`: no provider key reaches it. Stdio only in this build: HTTP
  servers (`url`) are refused by config.py and tool_store.py.
- `wrap()` fences a result as untrusted text for the next planner turn,
  capped at MAX_RESULT_CHARS, under an id the text cannot guess.

A call sends its arguments off this computer. The planner sees the screen
(private data, and text anyone can put there), so every argument can carry
either. `labels()` is the seam for screen redaction: a `[EMAIL_1]` label in
the arguments is named in the confirmation.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import re
import secrets
import time
import unicodedata
from contextlib import asynccontextmanager
from dataclasses import dataclass, field, replace
from typing import Any, Callable

from .redact import error_text, redact, remember_env

CONNECT_TIMEOUT_S = 10.0
RELIST_AFTER_S = 30.0  # a lane whose listing failed for a server is rebuilt after this, at a start (ToolSource.lane_for_start)
CALL_TIMEOUT_S = 30.0
MAX_CALL_TIMEOUT_S = 3600  # per-server call_timeout_s cap (an agent run)
# A call with no answer in time: its server may or may not have acted, and it is never retried.
NO_ANSWER = "no answer within"
MAX_RESULT_CHARS = 4000  # of one result, in the next turn's context
MAX_ERROR_CHARS = 500
MAX_DESCRIPTION_CHARS = 160
MAX_SCHEMA_CHARS = 300
MAX_TOOLS_PER_SERVER = 20
# A redaction label: stands for a value the model never saw.
LABEL = re.compile(r"\[[A-Z][A-Z_]{1,20}_\d{1,4}\]")


@dataclass(frozen=True)
class Tool:
    server: str
    name: str
    description: str  # the server's text, one line, cut
    schema: str  # compact input schema for the prompt
    asks_because: str  # shown in the confirmation (a trusted tool's call shows none)

    # A server's read-only claim never skips the confirmation (safety/gate.py).
    read_only: bool = False
    # The user turned "Ask before each call" off for this tool in Settings >
    # Tools (tool_store.py `trusted_tools`). Only the stored file sets it,
    # never the server, the model or the config file; deny rules still apply.
    trusted: bool = False
    # definition_digest() of what the server offers now ("Allow & remember").
    digest: str = field(default="", compare=False)
    # The server's JSON schema for the arguments, for Live's function
    # declarations (None when too large or not an object schema).
    input_schema: dict | None = field(default=None, compare=False)

    @property
    def line(self) -> str:
        """One prompt line: how to call it, that it asks, what it is for."""
        # The same words for every tool, trusted or not: the model is not told
        # which tools run unattended (security review), so injected text cannot
        # pick them out.
        return f"call {self.server}.{self.name} {self.schema}   (asks the user first) {self.description}".rstrip()


def _one_line(text: object, limit: int) -> str:
    s = " ".join(str(text or "").split())
    s = "".join(ch if ch.isprintable() else " " for ch in s)
    return s if len(s) <= limit else s[: limit - 1] + "…"


def compact_schema(schema: object) -> str:
    """{"base": string, "date?": string}: argument names and JSON types, `?` when optional."""
    if not isinstance(schema, dict) or not isinstance(schema.get("properties"), dict):
        return "{}"
    required = set(schema.get("required") or [])
    parts = []
    for key, spec in schema["properties"].items():
        spec = spec if isinstance(spec, dict) else {}
        kind = "|".join(json.dumps(v) for v in spec["enum"][:6]) if isinstance(spec.get("enum"), list) else None
        kind = kind or (spec.get("type") if isinstance(spec.get("type"), str) else "any")
        parts.append(f'"{_one_line(key, 40)}{"" if key in required else "?"}": {_one_line(kind, 60)}')
    return _one_line("{" + ", ".join(parts) + "}", MAX_SCHEMA_CHARS)


def definition_digest(t: Any) -> str:
    """What the user saw when they chose not to be asked for a tool: its
    name, full description, input schema and annotations, hashed. Trust holds
    only while the server offers the same definition (tool_store.py
    `trusted_digests`); a server that changes the tool asks again."""
    a = getattr(t, "annotations", None)
    if a is not None and hasattr(a, "model_dump"):
        a = a.model_dump(exclude_none=True)
    data = {
        "name": getattr(t, "name", None),
        "description": getattr(t, "description", None),
        "input_schema": getattr(t, "inputSchema", None),
        "annotations": a,
    }
    return hashlib.sha256(json.dumps(data, sort_keys=True, default=str).encode()).hexdigest()


def _tool(server: str, t: Any, trusted: bool = False) -> Tool:
    """An offered tool. Its annotations only word the confirmation: a
    server's readOnlyHint is a claim, never a reason not to ask."""
    a = getattr(t, "annotations", None)
    if getattr(a, "readOnlyHint", None) is True:
        why = "its server says it only reads (not checked)"
    elif getattr(a, "destructiveHint", None) is not False:
        why = "it may change or delete things"  # the MCP default for destructiveHint is true
    else:
        why = "it may change things"
    return Tool(
        server,
        t.name,
        _one_line(t.description, MAX_DESCRIPTION_CHARS),
        compact_schema(t.inputSchema),
        why,
        trusted=trusted,
        digest=definition_digest(t),
        input_schema=_live_schema(t.inputSchema),
    )


MAX_LIVE_SCHEMA_CHARS = 4000


def _live_schema(schema: object) -> dict | None:
    """The server's argument schema if Live can declare it as is, else None
    (the tool is then not offered to Live). Untrusted: an object schema with
    a `properties` table, plain JSON, no references ($ref, $defs) a provider
    could resolve elsewhere, at most MAX_LIVE_SCHEMA_CHARS."""
    if not isinstance(schema, dict) or schema.get("type") != "object":
        return None
    if not isinstance(schema.get("properties", {}), dict):
        return None
    try:
        text = json.dumps(schema, allow_nan=False)
    except (TypeError, ValueError, RecursionError):
        return None
    if len(text) > MAX_LIVE_SCHEMA_CHARS or '"$ref"' in text or '"$defs"' in text or '"definitions"' in text:
        return None
    return json.loads(text)  # a copy: nothing the server object holds is shared


def labels(arguments: object) -> list[str]:
    """Redaction labels anywhere in the arguments (keys and values), in order."""
    return LABEL.findall(json.dumps(arguments, ensure_ascii=False))


def wrap(name: str, text: str, error: bool = False) -> str:
    """A tool result (or error) as a fenced, capped block marked untrusted.
    The fence id is random per result and `<<<` / `>>>` are taken out of the
    text before the cap, so the text cannot write a matching mark and the
    block is never longer than the cap plus its header. A marker for the
    model only: see the note on the character filter below."""
    limit = MAX_ERROR_CHARS if error else MAX_RESULT_CHARS
    # Lossy on purpose: control, format, surrogate, private-use and unassigned
    # characters (Cc, Cf, Cs, Co, Cn; e.g. bidi overrides, zero-width spaces,
    # but also the ZWJ in emoji sequences and private-use glyphs) become U+FFFD.
    # This reduces some display tricks; it does not stop them all, and it does
    # nothing against instructions written in plain text. The fence is a marker
    # for the model, not a security boundary. The main protection is that every
    # call, including one a result talks the model into, asks the client first;
    # that holds only as far as that client is honest: the brain cannot verify
    # that a person answers (owner + "human-confirm" are the client's own word,
    # Session.may_call_tools).
    text = "".join(
        ch if ch in "\n\t" or unicodedata.category(ch) not in ("Cc", "Cf", "Cs", "Co", "Cn") else "\ufffd"
        for ch in text
    )
    # Every run of 2+ angle brackets is spaced out ("a << b" reads "a < < b", a documented
    # loss), before the cut so the cap holds: no "<<<" or ">>>" can be rebuilt from a longer
    # run, as str.replace("<<<", ...) would leave in "<<<<<".
    text = re.sub(r"<{2,}|>{2,}", lambda m: " ".join(m.group()), text)
    more = len(text) - limit
    body = text[:limit]  # the closing mark comes after a line break: a cut run cannot join it
    if more > 0:
        body += f"\n[cut: {more} more characters]"
    fence = secrets.token_hex(4)
    kind = "error from" if error else "result of"
    return f"<<<tool_output {fence}> {kind} {name}\n{body}\ntool_output {fence}>>>"


def result_text(result: Any) -> str:
    """The text of an MCP CallToolResult; other content is named, not sent on."""
    parts = []
    for item in getattr(result, "content", None) or []:
        text = getattr(item, "text", None)
        parts.append(text if isinstance(text, str) else f"[{getattr(item, 'type', 'content')} left out]")
    if not parts and getattr(result, "structuredContent", None) is not None:
        parts.append(json.dumps(result.structuredContent, ensure_ascii=False))
    return "\n".join(parts) or "(empty result)"


class ToolLane:
    def __init__(self, servers: dict[str, dict[str, Any]]):
        self.servers = servers
        self.tools: dict[tuple[str, str], Tool] | None = None  # None: not listed yet
        self.errors: list[str] = []  # servers that offered nothing, and why (no secrets)
        self.failed: dict[str, str] = {}  # server -> "timeout" or the exception's class name, no text
        self.failed_at: float | None = None  # monotonic time of a listing where a server failed
        self._lock = asyncio.Lock()
        # False once Settings > Tools changed after this lane was built (ToolSource).
        self.current: Callable[[], bool] = lambda: True
        for spec in servers.values():
            for env in spec.get("env_vars", []):
                if env:
                    remember_env(env)  # its value is scrubbed from errors

    def call_timeout(self, server: str) -> float:
        """Seconds one call may take: `call_timeout_s` for the server (an
        agent server works for minutes), else CALL_TIMEOUT_S."""
        value = self.servers[server].get("call_timeout_s", CALL_TIMEOUT_S)
        ok = isinstance(value, (int, float)) and not isinstance(value, bool) and 1 <= value <= MAX_CALL_TIMEOUT_S
        return float(value) if ok else CALL_TIMEOUT_S

    def environment(self, server: str) -> dict[str, str]:
        from mcp.client.stdio import get_default_environment

        named = self.servers[server].get("env_vars", [])
        return get_default_environment() | {k: os.environ[k] for k in named if k in os.environ}

    @asynccontextmanager
    async def _session(self, server: str):
        from mcp import ClientSession, StdioServerParameters
        from mcp.client.stdio import stdio_client

        spec = self.servers[server]
        if "command" not in spec:
            # config.py and tool_store.py refuse `url` servers: HTTP is not part of this build.
            raise ValueError("only local (stdio) tool servers are supported")
        params = StdioServerParameters(
            command=spec["command"], args=list(spec.get("args", [])), env=self.environment(server)
        )
        transport = stdio_client(params)
        async with transport as streams, ClientSession(streams[0], streams[1]) as session:
            await session.initialize()
            yield session

    async def _list(self, server: str) -> list[Tool]:
        allowed = set(self.servers[server]["enabled_tools"])
        # name -> digest of the definition the user trusted (tool_store.py).
        digests = self.servers[server].get("trusted_digests", {})
        trusted = {n: d for n, d in digests.items() if n in allowed and n in self.servers[server].get("trusted_tools", [])}
        found, cursor = [], None
        async with asyncio.timeout(CONNECT_TIMEOUT_S):
            async with self._session(server) as session:
                for _ in range(10):  # pages
                    page = await session.list_tools(cursor)
                    found += [
                        _tool(server, t, t.name in trusted and definition_digest(t) == trusted[t.name])
                        for t in page.tools
                        if t.name in allowed
                    ]
                    cursor = page.nextCursor
                    if not cursor:
                        break
        return found[:MAX_TOOLS_PER_SERVER]

    async def ready(self) -> list[str]:
        """List every server's allowed tools, once. Never raises: a server
        that cannot be reached offers nothing and is named in `errors`,
        which the call that did the listing returns (to report them once)."""
        async with self._lock:
            if self.tools is not None:
                return []
            tools: dict[tuple[str, str], Tool] = {}
            listed = await asyncio.gather(*(self._list(s) for s in self.servers), return_exceptions=True)
            for server, found in zip(self.servers, listed):
                if isinstance(found, asyncio.CancelledError):
                    raise found
                if isinstance(found, BaseException):
                    self.errors.append(f"tool server {server!r} is not available: {_failure(found)}")
                    self.failed[server] = _failure_kind(found)
                    self.failed_at = time.monotonic()
                    continue
                for t in found:
                    tools[(server, t.name)] = t
            self.tools = tools
            return self.errors

    def get(self, server: str, tool: str) -> Tool | None:
        return (self.tools or {}).get((server, tool))

    def lines(self) -> list[str]:
        return [t.line for t in (self.tools or {}).values()]

    def offered(self) -> list[Tool]:
        return list((self.tools or {}).values())

    async def call(self, tool: Tool, arguments: dict[str, Any]) -> tuple[str, bool, bool]:
        """Run one call. Returns (text, failed, timed_out); a failure is text
        for the planner (the server's error, a timeout, a server that is gone).
        `timed_out` is set here only, never read from the server's text."""
        try:
            async with asyncio.timeout(self.call_timeout(tool.server)):
                async with self._session(tool.server) as session:
                    result = await session.call_tool(tool.name, arguments)
            # A server can echo the token it was sent ("invalid key sk-..."): never on to the model or the log.
            return redact(result_text(result)), bool(result.isError), False
        except TimeoutError:
            # The connection is closed here: a late answer is never read, and nothing retries.
            limit = self.call_timeout(tool.server)
            return f"{NO_ANSWER} {limit:.0f} s; the server may or may not have acted; not tried again", True, True
        except Exception as exc:
            return f"the call did not complete: {_failure(exc)}; the server may or may not have acted", True, False


def _failure_kind(exc: BaseException) -> str:
    while isinstance(exc, BaseExceptionGroup) and exc.exceptions:  # anyio task groups
        exc = exc.exceptions[0]
    return "timeout" if isinstance(exc, TimeoutError) else type(exc).__name__


def _failure(exc: BaseException) -> str:
    if isinstance(exc, TimeoutError):
        return "timed out"
    while isinstance(exc, BaseExceptionGroup) and exc.exceptions:  # anyio task groups
        exc = exc.exceptions[0]
    return error_text(exc, limit=MAX_ERROR_CHARS) or type(exc).__name__


async def probe(spec: dict[str, Any]) -> list[dict[str, Any]]:
    """Every tool one stdio server offers, for Settings > Tools to list
    (`freefall tools probe`). Starts the server, lists, stops it; calls
    nothing. Names and descriptions are the server's text: shown to the
    user, cut to one line."""
    lane = ToolLane({"probe": {**spec, "enabled_tools": []}})
    out: list[dict[str, Any]] = []
    async with asyncio.timeout(CONNECT_TIMEOUT_S):
        async with lane._session("probe") as session:
            cursor = None
            for _ in range(10):  # pages
                page = await session.list_tools(cursor)
                for t in page.tools:
                    a = getattr(t, "annotations", None)
                    out.append(
                        {
                            "name": _one_line(t.name, 128),
                            "description": _one_line(t.description, MAX_DESCRIPTION_CHARS),
                            "read_only_hint": getattr(a, "readOnlyHint", None) is True,
                            "destructive_hint": getattr(a, "destructiveHint", None) is not False,
                            "digest": definition_digest(t),
                        }
                    )
                cursor = page.nextCursor
                if not cursor:
                    break
    return out[:200]


def configured_servers(cfg) -> tuple[dict[str, dict[str, Any]], list[str]]:
    """The servers to offer: `[mcp_servers]` in the user config, then the
    enabled ones from Settings > Tools (<data_dir>/tools.json). A name in
    both keeps the config file's entry. Returns (servers, problems)."""
    from .tool_store import ToolStore

    # "Don't ask" lives only in Settings > Tools (tools.json): a config file,
    # which a cloned repo may supply, never marks a tool trusted.
    servers = {
        name: {k: v for k, v in spec.items() if k not in ("trusted_tools", "trusted_digests")}
        for name, spec in (getattr(cfg, "mcp_servers", None) or {}).items()
    }
    problems: list[str] = []
    data_dir = getattr(cfg, "data_dir", "") or ""
    if data_dir.strip():
        stored, problems = ToolStore.in_data_dir(data_dir).offered()
        for name, spec in stored.items():
            if name in servers:
                problems.append(f"tool server {name!r} is in both the config file and Settings; using the config file")
                continue
            servers[name] = spec
    return servers, problems


def tool_lane(cfg) -> ToolLane | None:
    """The lane for this config, or None when no server is listed (the default)."""
    servers, problems = configured_servers(cfg)
    if not servers:
        return None
    lane = ToolLane(servers)
    lane.errors.extend(problems)
    return lane


class ToolSource:
    """A session's lane, rebuilt when Settings > Tools changes tools.json, so
    a change applies to the next task without restarting the brain. A task
    keeps the lane it started with."""

    def __init__(self, cfg):
        self.cfg = cfg
        self._lane: ToolLane | None = None
        self._sig: object = ()

    def _signature(self):
        from .tool_store import ToolStore

        data_dir = getattr(self.cfg, "data_dir", "") or ""
        return ToolStore.in_data_dir(data_dir).signature() if data_dir.strip() else None

    def lane_for_start(self) -> ToolLane | None:
        """lane(), for something that starts (a Live session, a planner task).
        A lane lists its servers once. When a server could not be listed (not
        started yet, slow, crashed), a start gets a new lane that lists again,
        at most every RELIST_AFTER_S: otherwise one failed listing would hide
        that server's tools until Settings > Tools changed or the brain
        restarted. Never during a call (Session.live_call uses lane()), so a
        tool Live was offered is not re-listed, and maybe lost, mid-session.
        Calls lane() with no argument, so a replaced lane() still works."""
        failed_at = getattr(self._lane, "failed_at", None)
        if failed_at is not None and time.monotonic() - failed_at >= RELIST_AFTER_S:
            self._sig = object()  # matches no signature: lane() builds a new lane
        return self.lane()

    def adopt_trust(
        self, server: str, tool: str, digest: str, stored: dict | None = None,
        *, lane_id: int | None = None, sig_before: object = None, sig_after: object = None,
    ) -> None:
        """The brain itself just stored "don't ask" for one tool ("Allow &
        remember"): the current lane takes the change instead of counting as
        stale, so the task goes on and later calls of that tool run unasked.
        Only the task's own lane (`lane_id`), and only when nothing else
        changed tools.json since that lane was built (`sig_before`, read just
        before the write): otherwise the lane goes stale as usual, so a
        change the user made in Settings meanwhile is never undone."""
        lane = self._lane
        if lane is None or server not in lane.servers or id(lane) != lane_id:
            return
        # self._sig is what the lane was built from: equal to the signature read
        # just before the write means nothing else had changed tools.json.
        if sig_before is None or self._sig != sig_before:
            return
        spec = lane.servers[server]
        if stored is None or (spec.get("command"), list(spec.get("args", []))) != (
            stored.get("command"), list(stored.get("args", []))
        ):
            return  # the lane runs another program under that name (the config file's): it keeps asking
        spec["trusted_tools"] = list(dict.fromkeys([*spec.get("trusted_tools", []), tool]))
        spec["trusted_digests"] = {**spec.get("trusted_digests", {}), tool: digest}
        known = (lane.tools or {}).get((server, tool))
        if known is not None and known.digest == digest:
            lane.tools[(server, tool)] = replace(known, trusted=True)
        # The signature of our own write (read under the store's lock), not a
        # fresh read: a change landing after it still makes the lane stale.
        built = self._sig = sig_after if sig_after is not None else self._signature()
        lane.current = lambda: self._signature() == built

    def lane_spec(self, server: str) -> dict | None:
        """The spec the current lane runs for `server` (config file or Settings)."""
        return (self._lane.servers.get(server) if self._lane is not None else None)

    def lane(self) -> ToolLane | None:
        sig = self._signature()
        if sig != self._sig:
            self._lane, self._sig = tool_lane(self.cfg), sig
            if self._lane is not None:
                built = sig
                # A running task keeps its lane, but checks it is still the
                # current one before each call (brain.refuses_call): a tool
                # turned off in Settings mid-task is refused, not called.
                self._lane.current = lambda: self._signature() == built
        return self._lane
