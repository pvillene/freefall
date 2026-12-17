"""Optional, content-free trace of the Live -> MCP tool path (diagnostics).

Off unless FREEFALL_MCP_TRACE names an absolute file path. Then each line is
one JSON event appended to that file:

  {"t": 0.412, "ts": 1765966000.123, "event": "offered", "names": [...], "why": null, "ms": 31}
  {"t": 3.020, "ts": ..., "event": "call_start", "server": "orca", "tool": "orca_status"}
  {"t": 3.861, "ts": ..., "event": "call", "server": "orca", "tool": "orca_status",
   "state": "answered", "reason": "answered", "ms": 841}

Only names and fixed categories are written: never arguments, results,
error or refusal texts, screen content, keys or the environment. Names come
from configuration only: in "call", a server or tool name Live was offered;
in "confirm" and "lane_call", a tool the lane found among the enabled ones;
in "offered", the configured servers whose listing failed. Anything else,
and any state outside a fixed list, is "<other>".

Events: "offered" (Live start), "call_start" and "call" (Session.live_call),
"confirm" (the pill's answer to a `call` line: yes, no, no_answer) and
"lane_call" (Brain._call, for Live and planner calls: gate verdict, state).

Tracing never changes a call: a write that fails (missing folder, a file that
is not a regular private file owned by the user, a symbolic link) drops the
event and prints one warning on stderr per trace file, without the path.
Exceptions and cancellations are recorded, then raised unchanged.
"""

from __future__ import annotations

import asyncio
import functools
import json
import os
import stat
import sys
import time

ENV = "FREEFALL_MCP_TRACE"
OTHER = "<other>"
STATES = frozenset({"not_sent", "sending", "answered", "waiting", "failed", "timed_out", "cut", "stopped"})

# Fixed refusal texts of Session.live_call and SessionBrain.tool_call -> category. Matched at the start
# (or, for not_enabled, the end) of the text only: the rest may hold model-chosen names or arguments.
REASONS = (
    ("busy: another action is running", "busy"),
    ("Guide mode never calls tools", "guide"),
    ("tools need the Freefall app", "not_owner_or_no_pill"),
    ("no tools are set up", "no_tools"),
    ("invalid tool call", "invalid_call"),
    ("held: the app is not sending the screen", "frames_held"),
    ("held: waiting for a fresh frame", "frames_stale"),
    ("no screen frame yet", "no_frame"),
)
NOT_ENABLED = " is not one of your enabled tools"
# Why the app holds frames (SecureFieldMask.Hold raw values in the app) -> short names.
HOLDS = (
    ("Accessibility is off", "noAccess"),
    ("may be a password field and could not be checked", "focusedUnknown"),
    ("password field has no bounds", "noBounds"),
    ("focused field in a web page could not be checked", "webFieldUnknown"),
    ("web page is too large", "webPageTooLarge"),
    ("web page shows no content", "webPageHidden"),
)
# The brain's status suffix of a call that was not sent, appended after the call line (which holds
# model-chosen arguments): "<line> (denied: <gate reason>)". The last marker found is the suffix.
NOT_SENT_MARKERS = (
    (" (denied: ", "denied"),
    (" (refused: ", "refused"),
    (" (skipped: ", "skipped"),
    (" (not run)", "not run"),
    (" (error: ", "error"),
    (" (planned, not run", "planned"),
)
NOT_CONFIRMED = " (not confirmed))"  # SafetyGate.finalize: a no, no answer in time, or no one to ask


def reason_of(out) -> str:
    """A fixed category for a Live tool reply; never any of its text."""
    if not isinstance(out, dict):
        return "no_reply"
    state = out.get("state")
    if state not in STATES:
        return OTHER
    if state != "not_sent":
        return state
    err = out.get("error")
    err = err if isinstance(err, str) else ""
    if err.endswith(NOT_ENABLED):
        return "not_enabled"
    for needle, name in REASONS:
        if err.startswith(needle):
            if name == "frames_held":
                return "frames_held:" + next((v for k, v in HOLDS if k in err), "other")
            return name
    if err.startswith("not sent: ") and err.endswith(")"):
        at, kind = max((err.rfind(m), k) for m, k in NOT_SENT_MARKERS)
        if at >= 0:
            if kind == "denied":
                kind = "not_confirmed" if err.endswith(NOT_CONFIRMED) else "denied_by_rule"
            return "not_sent:" + kind
    if err.startswith("not sent: ") and err.endswith(" on this side"):
        return "not_sent:exception"
    return "not_sent:other"


class Trace:
    def __init__(self, path: str):
        self.path, self.t0, self.dropped, self.offered = path, time.monotonic(), 0, set()

    def emit(self, **event) -> None:
        try:
            self._write(event)
        except Exception:  # never let tracing change a call, its exception or its cancellation
            self._drop()

    def _write(self, event: dict) -> None:
        rec = {"t": round(time.monotonic() - self.t0, 3), "ts": round(time.time(), 3), **event}
        line = (json.dumps(rec, ensure_ascii=True) + "\n").encode("ascii")
        # O_NONBLOCK: a FIFO with no reader fails (ENXIO) instead of blocking the event loop.
        flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK | os.O_NOCTTY
        try:
            fd = os.open(self.path, flags, 0o600)
        except OSError:
            return self._drop()
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
                return self._drop()
            os.write(fd, line)  # one write per event, O_APPEND: lines stay whole
        except OSError:
            self._drop()
        finally:
            os.close(fd)

    def _drop(self) -> None:
        self.dropped += 1
        if self.dropped == 1:
            print(f"freefall: {ENV} is set but the trace cannot be written (it must be a private file "
                  "in an existing folder); events are dropped", file=sys.stderr)

    def name(self, server, tool) -> tuple[str, str]:
        try:
            return (server, tool) if (server, tool) in self.offered else (OTHER, OTHER)
        except TypeError:  # not hashable: never one of the offered names
            return OTHER, OTHER


_traces: dict[str, Trace] = {}


def current() -> Trace | None:
    path = os.environ.get(ENV)
    if not path or not os.path.isabs(path):
        return None
    tr = _traces.get(path)
    if tr is None:
        tr = _traces[path] = Trace(path)
    return tr


# LiveAgent.mcp_why, set by _mcp_specs on each early return -> category (no second check here:
# calling the session or the tool source again could rebuild the lane).
WHY_NONE = {
    "no_source": "no_tool_source",
    "guide": "guide",
    "not_owner": "not_owner_or_no_pill",
    "no_lane": "no_tools",
    "listing": "listing_failed_or_slow",
    "none": "none_declarable",
}


def _ms(start: float) -> int:
    return int((time.monotonic() - start) * 1000)




def offered(fn):
    """Wraps LiveAgent._mcp_specs: one "offered" event with the declared names."""

    @functools.wraps(fn)
    async def wrapper(self, *a, **kw):
        tr = current()
        if tr is None:
            return await fn(self, *a, **kw)
        start = time.monotonic()
        specs = await fn(self, *a, **kw)
        try:
            names = getattr(self, "mcp_names", None) or {}
            tr.offered |= {pair for pair in names.values() if isinstance(pair, tuple)}
            failed = getattr(self, "mcp_failed", None) or {}
            tr.emit(event="offered", names=sorted(str(s.name) for s in specs),
                    failed={str(k)[:64]: str(v)[:48] for k, v in failed.items()},
                    why=None if specs else WHY_NONE.get(getattr(self, "mcp_why", None), OTHER), ms=_ms(start))
        except Exception:
            tr.dropped += 1
        return specs

    return wrapper


def call(fn):
    """Wraps Session.live_call: "call_start", then one "call" event per outcome."""

    @functools.wraps(fn)
    async def wrapper(self, server, tool, arguments, sending=None):
        tr = current()
        if tr is None:
            return await fn(self, server, tool, arguments, sending=sending)
        srv, tl = tr.name(server, tool)
        tr.emit(event="call_start", server=srv, tool=tl)
        start = time.monotonic()
        try:
            out = await fn(self, server, tool, arguments, sending=sending)
        except asyncio.CancelledError:
            tr.emit(event="call", server=srv, tool=tl, state=None, reason="cancelled", ms=_ms(start))
            raise
        except Exception as exc:
            tr.emit(event="call", server=srv, tool=tl, state=None, reason="exception:" + type(exc).__name__[:48],
                    ms=_ms(start))
            raise
        try:
            state = out.get("state") if isinstance(out, dict) else None
            tr.emit(event="call", server=srv, tool=tl, state=state if state in STATES else OTHER,
                    reason=reason_of(out), ms=_ms(start))
        except Exception:
            tr.dropped += 1
        return out  # never changed by tracing

    return wrapper


ANSWERS = {True: "yes", False: "no", None: "no_answer"}  # None: the 60 s countdown ran out, or no client


def confirm(server, tool, answer, start: float) -> None:
    """SessionBrain.ask for a `call` line: how the person answered the pill.
    The server and tool passed refuses_call (enabled tools only)."""
    tr = current()
    if tr is None:
        return
    try:
        kind = ANSWERS.get(answer, OTHER) if answer is None or isinstance(answer, bool) else OTHER
        tr.emit(event="confirm", server=str(server)[:64], tool=str(tool)[:128], answer=kind, ms=_ms(start))
    except Exception:
        tr._drop()


def lane_call(fn):
    """Wraps Brain._call (planner `call` lines, and Live calls through SessionBrain.tool_call):
    one "lane_call" event with the gate's verdict and the outcome state."""

    @functools.wraps(fn)
    async def wrapper(self, cmd, timing, frame):
        tr = current()
        if tr is None:
            return await fn(self, cmd, timing, frame)
        start, end = time.monotonic(), None
        try:
            return await fn(self, cmd, timing, frame)
        except asyncio.CancelledError:
            end = "cancelled"
            raise
        except Exception as exc:
            end = "exception:" + type(exc).__name__[:48]
            raise
        finally:
            try:
                a = getattr(cmd, "args", None) or {}
                tools = getattr(self, "tools", None)
                known = tools is not None and tools.get(a.get("server"), a.get("tool")) is not None
                verdict = (getattr(timing, "extra", None) or {}).get("verdict")
                state = (getattr(self, "last_call", None) or {}).get("state")
                tr.emit(event="lane_call", via="live" if getattr(self, "live_tool_call", False) is True else "planner",
                        server=str(a.get("server"))[:64] if known else OTHER,
                        tool=str(a.get("tool"))[:128] if known else OTHER,
                        verdict=verdict if verdict in ("allow", "deny", "confirm") else OTHER,
                        state=end or (state if state in STATES else OTHER), ms=_ms(start))
            except Exception:
                tr._drop()

    return wrapper
