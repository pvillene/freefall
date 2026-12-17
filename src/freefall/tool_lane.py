"""Tool lane: the planner's `call SERVER.TOOL {json}` lines, sent to MCP servers.

Off unless the user config lists servers (`[mcp_servers.NAME]`, config.py).
Each server names the tools the planner may use (`enabled_tools`); nothing
else on the server is offered or callable. Freefall is the MCP client here;
`freefall mcp` (mcp/__init__.py), where it is the server, is unrelated.

What the lane does, and what it leaves to the brain and the safety gate:
- `ready()` connects to each server once, lists its tools and keeps the
  allowed ones with their annotations. A server that fails offers nothing.
- Every call asks first (safety/gate.py), whatever the tool. In this build
  no tool is exempt: neither `read_only_tools` in the config nor a server's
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
import json
import os
import re
import secrets
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from typing import Any, Callable

from .redact import error_text, redact, remember_env

CONNECT_TIMEOUT_S = 10.0
CALL_TIMEOUT_S = 30.0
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
    asks_because: str  # shown in the confirmation: every call asks

    # No call skips the confirmation in this build (safety/gate.py). Kept as
    # a field, always False, so a later "don't ask" design has one place.
    read_only: bool = False
    # The server's JSON schema for the arguments, for Live's function
    # declarations (None when too large or not an object schema).
    input_schema: dict | None = field(default=None, compare=False)

    @property
    def line(self) -> str:
        """One prompt line: how to call it, that it asks, what it is for."""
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


def _tool(server: str, t: Any) -> Tool:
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
    """A tool result (or error) as a fenced, capped, untrusted block. The
    fence id is random per result and `<<<` / `>>>` are taken out of the text,
    so the text can neither close its block nor open another."""
    limit = MAX_ERROR_CHARS if error else MAX_RESULT_CHARS
    more = len(text) - limit
    body = text[:limit].replace("<<<", "< < <").replace(">>>", "> > >")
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
        self._lock = asyncio.Lock()
        # False once Settings > Tools changed after this lane was built (ToolSource).
        self.current: Callable[[], bool] = lambda: True
        for spec in servers.values():
            for env in spec.get("env_vars", []):
                if env:
                    remember_env(env)  # its value is scrubbed from errors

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
        found, cursor = [], None
        async with asyncio.timeout(CONNECT_TIMEOUT_S):
            async with self._session(server) as session:
                for _ in range(10):  # pages
                    page = await session.list_tools(cursor)
                    found += [_tool(server, t) for t in page.tools if t.name in allowed]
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

    async def call(self, tool: Tool, arguments: dict[str, Any]) -> tuple[str, bool]:
        """Run one call. Returns (text, failed); a failure is text for the
        planner (the server's error, a timeout, a server that is gone)."""
        try:
            async with asyncio.timeout(CALL_TIMEOUT_S):
                async with self._session(tool.server) as session:
                    result = await session.call_tool(tool.name, arguments)
            # A server can echo the token it was sent ("invalid key sk-..."): never on to the model or the log.
            return redact(result_text(result)), bool(result.isError)
        except Exception as exc:
            return f"the call did not complete: {_failure(exc)}", True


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

    servers = dict(getattr(cfg, "mcp_servers", None) or {})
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
