"""The MCP tool servers Settings > Tools manages: <data_dir>/tools.json.

Freefall.app never writes this file itself. Like per-app notes
(app_notes.py), it runs `freefall tools --json ...` (cli.py) and shows what
the brain answers, so the brain owns the format and its checks.

    {"version": 1, "servers": {"NAME": {"command": "...", "args": [...],
     "enabled_tools": [...], "trusted_tools": [...]}}}

- A server is added with no tool enabled: it offers nothing until the user
  turns tools on one by one.
- Every call of every enabled tool asks first (safety/gate.py), whatever
  the server says about the tool, unless the user turned "Ask before each
  call" off for that one tool in Settings > Tools (`trusted_tools`). Only
  this file, which the user changes through Settings or `freefall tools
  trust`, can say so: never the server, the model or the config file. A
  trusted tool must be enabled; turning it off, or replacing the server's
  command, forgets the trust. Deny rules still apply to its arguments.
- Stdio servers only in this build. A `url` (streamable HTTP) server, a
  token or environment variables cannot be stored here; `[mcp_servers]` in
  the user config file stays the place for anything else.
- The file lives in data_dir, which a cloned repo's config cannot move
  (config.CWD_CONFIG_UNTRUSTED), so a folder you run Freefall in cannot
  start programs or turn tools on.
- Any problem with the file (unreadable, bad JSON, a bad entry) means no tool
  from it at all: it fails closed, and `errors()` says why.
"""

from __future__ import annotations

import functools
import json
import os
import re
import tempfile
from pathlib import Path
from typing import Any

from .tool_lane import MAX_CALL_TIMEOUT_S  # one cap for config, store and lane

try:
    import fcntl
except ImportError:  # Windows: no lock (a known limit); each write is still atomic
    fcntl = None


def _locked(method):
    """Read, change and write tools.json under one lock, so the brain ("Allow &
    remember") and Settings never lose each other's change (security review).
    Not re-entrant: a locked method must never call another one (flock is per
    open file, so nesting would wait on itself)."""

    @functools.wraps(method)
    def wrapper(self, *args, **kwargs):
        if fcntl is None:
            return method(self, *args, **kwargs)
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with open(self.path.parent / ".tools.lock", "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                return method(self, *args, **kwargs)
            finally:
                fcntl.flock(lock, fcntl.LOCK_UN)

    return wrapper

FILE_NAME = "tools.json"
VERSION = 1
MAX_SERVERS = 20
MAX_ARGS = 40
MAX_ARG_CHARS = 1000
NAME = re.compile(r"[A-Za-z0-9_-]{1,32}")
TOOL_NAME = re.compile(r"[A-Za-z0-9_./-]{1,128}")
SERVER_KEYS = {"command", "args", "enabled_tools", "trusted_tools", "trusted_digests", "call_timeout_s"}
DIGEST = re.compile(r"[0-9a-f]{64}")


class ToolStoreError(ValueError):
    """The file or a change to it is not valid; the message is for the user."""


def _strings(value: Any, where: str, *, limit: int = MAX_ARG_CHARS) -> list[str]:
    if not isinstance(value, list) or not all(isinstance(v, str) and v and len(v) <= limit for v in value):
        raise ToolStoreError(f"{where} must be a list of non-empty strings")
    if any("\x00" in v or "\n" in v or "\r" in v for v in value):
        raise ToolStoreError(f"{where} must not contain line breaks or NUL characters")
    return list(value)


def check_server(name: str, spec: Any) -> dict[str, Any]:
    """One stored server, checked; returns a clean copy."""
    where = f"tool server {name!r}"
    if not isinstance(name, str) or not NAME.fullmatch(name):
        raise ToolStoreError("a tool server name uses letters, digits, - or _ (at most 32)")
    if not isinstance(spec, dict):
        raise ToolStoreError(f"{where} must be an object")
    if "url" in spec:
        raise ToolStoreError(f"{where}: HTTP servers are not supported yet; add a local (stdio) command")
    if unknown := sorted(set(spec) - SERVER_KEYS):
        raise ToolStoreError(f"{where} has unknown keys: {', '.join(unknown)}")
    command = spec.get("command")
    if not isinstance(command, str) or not command.strip() or len(command) > MAX_ARG_CHARS:
        raise ToolStoreError(f"{where} needs a command")
    if "\x00" in command or "\n" in command or "\r" in command:
        raise ToolStoreError(f"{where}: the command must be one line")
    args = _strings(spec.get("args", []), f"{where} args")
    if len(args) > MAX_ARGS:
        raise ToolStoreError(f"{where} has more than {MAX_ARGS} arguments")
    enabled = _strings(spec.get("enabled_tools", []), f"{where} enabled_tools", limit=128)
    if not all(TOOL_NAME.fullmatch(t) for t in enabled):
        raise ToolStoreError(f"{where}: a tool name uses letters, digits, _ . / or - (no wildcards)")
    trusted = _strings(spec.get("trusted_tools", []), f"{where} trusted_tools", limit=128)
    if extra := sorted(set(trusted) - set(enabled)):
        raise ToolStoreError(f"{where}: trusted_tools has tools that are not on: {', '.join(extra)}")
    digests = spec.get("trusted_digests", {})
    if (
        not isinstance(digests, dict)
        or set(digests) != set(trusted)
        or not all(isinstance(d, str) and DIGEST.fullmatch(d) for d in digests.values())
    ):
        raise ToolStoreError(f"{where}: every trusted tool needs the digest of the definition you trusted")
    out = {"command": command, "args": args, "enabled_tools": list(dict.fromkeys(enabled))}
    if trusted:
        out["trusted_tools"] = list(dict.fromkeys(trusted))
        out["trusted_digests"] = {t: digests[t] for t in out["trusted_tools"]}
    if "call_timeout_s" in spec:
        t = spec["call_timeout_s"]
        if not isinstance(t, int) or isinstance(t, bool) or not 1 <= t <= MAX_CALL_TIMEOUT_S:
            raise ToolStoreError(f"{where}: call_timeout_s is a whole number of seconds from 1 to {MAX_CALL_TIMEOUT_S}")
        out["call_timeout_s"] = t
    return out


class ToolStore:
    def __init__(self, path: str | Path):
        self.path = Path(path).expanduser()

    @classmethod
    def in_data_dir(cls, data_dir: str | Path) -> ToolStore:
        return cls(Path(data_dir).expanduser() / FILE_NAME)

    # ------------------------------------------------------------------ read
    def servers(self) -> dict[str, dict[str, Any]]:
        """Every stored server (enabled tools or not); raises ToolStoreError."""
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return {}
        except (OSError, UnicodeDecodeError, ValueError, RecursionError) as exc:
            raise ToolStoreError(f"{self.path} cannot be read: {type(exc).__name__}") from None
        if not isinstance(raw, dict) or raw.get("version") != VERSION or not isinstance(raw.get("servers"), dict):
            raise ToolStoreError(f"{self.path} is not a Freefall tools file (version {VERSION})")
        if len(raw["servers"]) > MAX_SERVERS:
            raise ToolStoreError(f"{self.path} lists more than {MAX_SERVERS} servers")
        return {name: check_server(name, spec) for name, spec in raw["servers"].items()}

    def offered(self) -> tuple[dict[str, dict[str, Any]], list[str]]:
        """(servers with at least one enabled tool, problems). Fails closed:
        any problem with the file offers no server from it."""
        try:
            servers = self.servers()
        except ToolStoreError as exc:
            return {}, [str(exc)]
        return {n: s for n, s in servers.items() if s["enabled_tools"]}, []

    def signature(self) -> tuple[int, int] | None:
        """Changes when the file does (mtime, size); None when there is none."""
        try:
            st = self.path.stat()
        except OSError:
            return None
        return (st.st_mtime_ns, st.st_size)

    # ----------------------------------------------------------------- write
    def _write(self, servers: dict[str, dict[str, Any]]) -> None:
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        data = json.dumps({"version": VERSION, "servers": servers}, indent=2, ensure_ascii=False) + "\n"
        fd, tmp = tempfile.mkstemp(prefix=".tools-", suffix=".json", dir=self.path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(data)
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)
        except BaseException:
            Path(tmp).unlink(missing_ok=True)
            raise

    @_locked
    def add(self, name: str, command: str, args: list[str]) -> dict[str, Any]:
        """Add a server with no tool enabled, or replace its command (its
        tools are then turned off again: a new program is not the old one)."""
        servers = self.servers()
        if name not in servers and len(servers) >= MAX_SERVERS:
            raise ToolStoreError(f"at most {MAX_SERVERS} tool servers")
        servers[name] = check_server(name, {"command": command, "args": list(args)})
        self._write(servers)
        return servers[name]

    @_locked
    def remove(self, name: str) -> bool:
        servers = self.servers()
        if servers.pop(name, None) is None:
            return False
        self._write(servers)
        return True

    @_locked
    def set_timeout(self, name: str, seconds: int | None) -> None:
        """How long one call to this server may take (None: the default, 30 s)."""
        servers = self.servers()
        if name not in servers:
            raise ToolStoreError(f"no tool server named {name!r}")
        spec = {k: v for k, v in servers[name].items() if k != "call_timeout_s"}
        if seconds is not None:
            spec["call_timeout_s"] = seconds
        servers[name] = check_server(name, spec)
        self._write(servers)

    @_locked
    def set_tool(self, name: str, tool: str, *, enabled: bool) -> None:
        """Turn one tool on or off."""
        servers = self.servers()
        if name not in servers:
            raise ToolStoreError(f"no tool server named {name!r}")
        if not TOOL_NAME.fullmatch(tool or ""):
            raise ToolStoreError("a tool name uses letters, digits, _ . / or - (no wildcards)")
        spec = servers[name]
        on = [t for t in spec["enabled_tools"] if t != tool] + ([tool] if enabled else [])
        # A tool turned off loses its "don't ask": turning it on again asks again.
        trusted = [t for t in spec.get("trusted_tools", []) if t in on]
        digests = {t: d for t, d in spec.get("trusted_digests", {}).items() if t in trusted}
        servers[name] = check_server(
            name, {**spec, "enabled_tools": on, "trusted_tools": trusted, "trusted_digests": digests}
        )
        self._write(servers)

    @_locked
    def set_trust(
        self, name: str, tool: str, *, trusted: bool, digest: str | None = None, expect: tuple | None = None
    ) -> tuple[object, object]:
        """"Ask before each call" off (trusted) or back on for one enabled tool.
        Trusting needs `digest`: the definition the server offers now
        (tool_lane.definition_digest), so a changed tool asks again. Returns
        the file's signature just before and just after this write, both read
        under the lock, so ToolSource.adopt_trust can tell whether anything
        else changed the file (security review)."""
        before = self.signature()
        servers = self.servers()
        if name not in servers:
            raise ToolStoreError(f"no tool server named {name!r}")
        spec = servers[name]
        if trusted and expect is not None and (spec["command"], list(spec["args"])) != (expect[0], list(expect[1])):
            raise ToolStoreError(f"tool server {name!r} runs another program now: nothing was trusted")
        if trusted and tool not in spec["enabled_tools"]:
            raise ToolStoreError(f"turn {tool!r} on before choosing not to be asked for it")
        if trusted and not (isinstance(digest, str) and DIGEST.fullmatch(digest)):
            raise ToolStoreError("list the server's tools first: trust is tied to the definition it offers")
        kept = [t for t in spec.get("trusted_tools", []) if t != tool] + ([tool] if trusted else [])
        digests = {t: d for t, d in spec.get("trusted_digests", {}).items() if t != tool and t in kept}
        if trusted:
            digests[tool] = digest
        servers[name] = check_server(name, {**spec, "trusted_tools": kept, "trusted_digests": digests})
        self._write(servers)
        return before, self.signature()

    @_locked
    def untrust_all(self) -> int:
        """Every tool asks again; returns how many stopped being trusted."""
        servers = self.servers()
        n = sum(len(s.get("trusted_tools", [])) for s in servers.values())
        if n:
            drop = ("trusted_tools", "trusted_digests")
            self._write({k: {kk: vv for kk, vv in s.items() if kk not in drop} for k, s in servers.items()})
        return n
