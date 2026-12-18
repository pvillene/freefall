"""FREEFALL_MCP_TRACE: the optional, content-free trace of the Live -> MCP path.

Offline: the real Session.live_call and LiveAgent._mcp_specs, with the fake
stdio server of test_mcp_slice or stub sessions. Arguments, results, error
texts and held-frame texts carry MARK strings; no trace may contain one.
"""

from __future__ import annotations

import asyncio
import contextlib
import io
import json
import os
import stat
import sys
import threading
import unittest
from contextlib import contextmanager
from pathlib import Path
from unittest import mock

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from brain_host import as_brain_host  # noqa: E402

from freefall import mcp_trace  # noqa: E402
from freefall.live.agent import LiveAgent  # noqa: E402
from freefall.server.session import Session  # noqa: E402
from freefall.tool_lane import Tool  # noqa: E402
from test_mcp_slice import FX, LiveSessionBase, PlannerBase, TempDir, fake_servers, server_log  # noqa: E402

MARK = "MARK-7f3a"
ARGS = {"base": f"{MARK}-arg", "quote": "EUR"}


def events(path: Path) -> list[dict]:
    return [json.loads(x) for x in path.read_text().splitlines()] if path.exists() else []


def traced(path: Path):
    return mock.patch.dict(os.environ, {mcp_trace.ENV: str(path)})


class TraceFileMixin:
    def trace_path(self, name="trace.jsonl") -> Path:
        return self.tmp / name

    def assert_clean(self, path: Path):
        raw = path.read_text() if path.exists() else ""
        self.assertNotIn(MARK, raw)
        for text in ("GBP", "password", "error from", "not sending the screen"):
            self.assertNotIn(text, raw)


# ----------------------------------------------------------------- categories
class ReasonTests(unittest.TestCase):
    def test_every_fixed_refusal_has_its_category(self):
        cases = {
            "busy: another action is running (task stop to cancel it)": "busy",
            "Guide mode never calls tools": "guide",
            "tools need the Freefall app that started this brain, with its confirmation pill": "not_owner_or_no_pill",
            "no tools are set up (Settings > Tools)": "no_tools",
            f"fx.{MARK} is not one of your enabled tools": "not_enabled",
            f"invalid tool call: {MARK}": "invalid_call",
            "no screen frame yet": "no_frame",
            "held: waiting for a fresh frame after the app resumed sending the screen": "frames_stale",
            f"not sent: call fx.a {{\"q\": \"{MARK} (x\"}} (denied: {MARK})": "not_sent:denied_by_rule",
            f"not sent: call fx.a {{\"q\": \"{MARK}\"}} (denied: {MARK} (not confirmed))": "not_sent:not_confirmed",
            f"not sent: call fx.a {{\"q\": \"{MARK}\"}} (error: {MARK} (nested))": "not_sent:error",
            f"not sent: call fx.a {{\"q\": \"{MARK}\"}} (planned, not run: dry-run, would ask user)":
                "not_sent:planned",
            f"not sent: call fx.a {{\"q\": \"{MARK}\"}} (not run)": "not_sent:not run",
            f"not sent: call fx.a {{\"q\": \"{MARK} (refused: x)\"}}": "not_sent:other",  # args only, no suffix
            "not sent: RuntimeError on this side": "not_sent:exception",
            f"something new {MARK}": "not_sent:other",
        }
        holds = {
            "Accessibility is off, so password fields cannot be hidden": "noAccess",
            "the focused element may be a password field and could not be checked": "focusedUnknown",
            "the web page shows no content to Accessibility": "webPageHidden",
            MARK: "other",
        }
        for why, short in holds.items():
            cases[f"held: the app is not sending the screen ({why}); wait until it does"] = "frames_held:" + short
        for error, want in cases.items():
            got = mcp_trace.reason_of({"ok": False, "state": "not_sent", "error": error})
            self.assertEqual(got, want, error)
            self.assertNotIn(MARK, got)

    def test_needles_in_model_text_do_not_pick_the_category(self):
        busy = "busy: another action is running"
        self.assertEqual(mcp_trace.reason_of({"state": "not_sent",
                                              "error": f'not sent: call a.b {{"q": "{busy}"}} (denied: no)'}),
                         "not_sent:denied_by_rule")
        self.assertEqual(mcp_trace.reason_of({"state": "not_sent",
                                              "error": f"x.{busy} is not one of your enabled tools"}), "not_enabled")

    def test_states_and_replies(self):
        self.assertEqual(mcp_trace.reason_of({"state": "answered", "untrusted_result": MARK}), "answered")
        for state in ("waiting", "cut", "failed", "timed_out", "sending"):
            self.assertEqual(mcp_trace.reason_of({"state": state, "error": MARK}), state)
        self.assertEqual(mcp_trace.reason_of({"state": MARK}), mcp_trace.OTHER)
        self.assertEqual(mcp_trace.reason_of(None), "no_reply")


# ----------------------------------------------------------------- stubs
class _Lane:
    def __init__(self, ready_exc=None, ready_delay=0.0):
        self.ready_exc, self.ready_delay = ready_exc, ready_delay
        self.tool = Tool("orca", "orca_status", "d", "{}", "why", input_schema={"type": "object", "properties": {}})

    async def ready(self):
        await asyncio.sleep(self.ready_delay)
        if self.ready_exc:
            raise self.ready_exc
        return []

    def offered(self):
        return [self.tool]

    def get(self, server, tool):
        return self.tool if (server, tool) == ("orca", "orca_status") else None


class _Source:
    def __init__(self, lane):
        self._lane = lane

    def lane(self):
        return self._lane


class _Brain:
    def __init__(self, reply, delay):
        self.reply, self.delay = reply, delay

    async def tool_call(self, cmd, sending=None):
        await asyncio.sleep(self.delay)
        return self.reply


class _Sess:
    """Only what Session.live_call and LiveAgent._mcp_specs read."""

    held_message = Session.held_message

    def __init__(self, lane=None, *, held=None, reply=None, delay=0.0, owner=True, mode="background"):
        self.tool_source, self.mode, self.frames_held = _Source(lane or _Lane()), mode, held
        self.reply = reply or {"ok": True, "state": "answered", "untrusted_result": f"{MARK} result"}
        self.delay, self.owner_ok = delay, owner

    @contextmanager
    def live_turn(self):
        yield True

    def validate_mode(self, mode):
        pass

    def may_call_tools(self):
        return self.owner_ok

    def brain(self, tools=None):
        return _Brain(self.reply, self.delay)

    async def label(self, text):
        pass


def _agent(session):
    a = LiveAgent.__new__(LiveAgent)
    a.s, a.mcp_names = session, {}
    return a


async def _offer(**kw):
    return await _agent(_Sess(**kw))._mcp_specs()


# ----------------------------------------------------------------- stub-session tests
class StubTraceTests(TraceFileMixin, TempDir, unittest.IsolatedAsyncioTestCase):
    async def test_off_by_default_and_for_a_relative_path(self):
        for env in ({}, {mcp_trace.ENV: ""}, {mcp_trace.ENV: "trace.jsonl"}):
            with mock.patch.dict(os.environ, env, clear=False):
                if not env:
                    os.environ.pop(mcp_trace.ENV, None)
                self.assertIsNone(mcp_trace.current())
                out = await Session.live_call(_Sess(), "orca", "orca_status", ARGS)
                self.assertEqual(out["state"], "answered")
        self.assertEqual(list(self.tmp.glob("*.jsonl")), [])
        self.assertFalse(Path("trace.jsonl").exists())

    async def test_offered_and_why_nothing_was_offered(self):
        p = self.trace_path()
        with traced(p):
            self.assertEqual([s.name for s in await _offer()], ["mcp__orca__orca_status"])
            await _offer(mode="guide")
            await _offer(owner=False)
            a = _agent(_Sess())
            a.s.tool_source = _Source(None)  # no tools set up
            await a._mcp_specs()
            await _offer(lane=_Lane(ready_exc=RuntimeError(MARK)))
            a = _agent(_Sess())
            a.s.tool_source = None
            await a._mcp_specs()
        ev = events(p)
        self.assertEqual(ev[0]["names"], ["mcp__orca__orca_status"])
        self.assertIsNone(ev[0]["why"])
        self.assertEqual([e["why"] for e in ev[1:]],
                         ["guide", "not_owner_or_no_pill", "no_tools", "listing_failed_or_slow", "no_tool_source"])
        self.assert_clean(p)

    async def test_names_not_offered_and_odd_states_are_not_written(self):
        p = self.trace_path()
        with traced(p):
            await _offer()
            await Session.live_call(_Sess(), "orca", f"x\n{MARK}", ARGS)
            await Session.live_call(_Sess(), ["un", "hashable"], {}, ARGS)
            await Session.live_call(_Sess(reply={"state": MARK, "error": MARK}), "orca", "orca_status", ARGS)
        calls = [e for e in events(p) if e["event"] == "call"]
        self.assertEqual([(e["server"], e["tool"]) for e in calls[:2]], [("<other>", "<other>")] * 2)
        self.assertEqual((calls[2]["state"], calls[2]["reason"]), ("<other>", "<other>"))
        self.assert_clean(p)

    async def test_held_frames_exception_and_cancel_are_recorded_and_raised_unchanged(self):
        p = self.trace_path()
        with traced(p):
            await _offer()
            held = await Session.live_call(
                _Sess(held=("Accessibility is off, so password fields cannot be hidden", 0.0)),
                "orca", "orca_status", ARGS)
            with self.assertRaises(RuntimeError) as err:
                await Session.live_call(_Sess(_Lane(ready_exc=RuntimeError(f"{MARK} listing"))),
                                        "orca", "orca_status", ARGS)
            job = asyncio.create_task(Session.live_call(_Sess(_Lane(ready_delay=5)), "orca", "orca_status", ARGS))
            await asyncio.sleep(0.05)
            job.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await job
        self.assertEqual(held["state"], "not_sent")
        self.assertEqual(str(err.exception), f"{MARK} listing")
        reasons = [e["reason"] for e in events(p) if e["event"] == "call"]
        self.assertEqual(reasons, ["frames_held:noAccess", "exception:RuntimeError", "cancelled"])
        self.assert_clean(p)

    async def test_a_hanging_call_is_visible_and_durations_are_measured(self):
        p = self.trace_path()
        with traced(p):
            await _offer()
            await Session.live_call(_Sess(delay=0.2), "orca", "orca_status", ARGS)
            job = asyncio.create_task(Session.live_call(_Sess(delay=5), "orca", "orca_status", ARGS))
            await asyncio.sleep(0.05)
            seen = [e["event"] for e in events(p)]
            job.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await job
        self.assertEqual(seen, ["offered", "call_start", "call", "call_start"])
        answered = [e for e in events(p) if e.get("reason") == "answered"]
        self.assertGreaterEqual(answered[0]["ms"], 200)

    async def test_concurrent_calls_keep_whole_lines(self):
        p = self.trace_path()
        with traced(p):
            await _offer()
            kinds = [{}, {"owner": False}, {"held": (MARK, 0.0)}]
            replies = await asyncio.gather(*(Session.live_call(_Sess(**kinds[i % 3], delay=0.001 * (i % 5)),
                                                               "orca", "orca_status", ARGS) for i in range(60)))

            def worker():
                async def go():
                    for _ in range(15):
                        await Session.live_call(_Sess(), "orca", "orca_status", ARGS)

                asyncio.run(go())

            threads = [threading.Thread(target=worker) for _ in range(6)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
        self.assertEqual(sum(r["state"] == "answered" for r in replies), 20)
        ev = events(p)  # json.loads fails on a torn line
        self.assertEqual(sum(e["event"] == "call" for e in ev), 60 + 90)
        self.assertEqual(sum(e["event"] == "call_start" for e in ev), 60 + 90)
        self.assert_clean(p)

    async def test_a_trace_that_cannot_be_written_never_changes_a_call(self):
        target = self.tmp / "elsewhere.txt"
        target.write_text("")
        (self.tmp / "link.jsonl").symlink_to(target)
        (self.tmp / "shared.jsonl").touch()
        os.chmod(self.tmp / "shared.jsonl", 0o644)
        (self.tmp / "readonly.jsonl").touch()
        os.chmod(self.tmp / "readonly.jsonl", 0o400)
        for name in ("missing/trace.jsonl", "link.jsonl", "shared.jsonl", "readonly.jsonl"):
            err = io.StringIO()
            with traced(self.tmp / name), contextlib.redirect_stderr(err):
                specs = await _offer()
                out = await Session.live_call(_Sess(), "orca", "orca_status", ARGS)
                await Session.live_call(_Sess(), "orca", "orca_status", ARGS)
            self.assertEqual(len(specs), 1, name)
            self.assertEqual(out["state"], "answered", name)
            self.assertEqual(err.getvalue().count(mcp_trace.ENV), 1, name)  # warned once
            self.assertNotIn(str(self.tmp), err.getvalue())  # without the path
        self.assertEqual(target.read_text(), "")
        self.assertEqual((self.tmp / "shared.jsonl").read_text(), "")
        self.assertFalse((self.tmp / "missing").exists())

    def test_a_fifo_with_no_reader_never_blocks_a_call(self):
        fifo = self.tmp / "trace.fifo"
        os.mkfifo(fifo, 0o600)
        done = {}

        def run():
            with traced(fifo), contextlib.redirect_stderr(io.StringIO()):
                done["state"] = asyncio.run(Session.live_call(_Sess(), "orca", "orca_status", ARGS))["state"]

        th = threading.Thread(target=run, daemon=True)
        th.start()
        th.join(5)
        if th.is_alive():  # unblock the hung open before failing
            fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
            th.join(5)
            os.close(fd)
            self.fail("the call blocked on the FIFO")
        self.assertEqual(done["state"], "answered")

    async def test_any_trace_error_leaves_exceptions_and_cancellation_unchanged(self):
        with traced(self.trace_path()), contextlib.redirect_stderr(io.StringIO()):
            with mock.patch.object(mcp_trace.os, "fstat", side_effect=ValueError(MARK)):
                out = await Session.live_call(_Sess(), "orca", "orca_status", ARGS)
                job = asyncio.create_task(Session.live_call(_Sess(_Lane(ready_delay=5)), "orca", "orca_status", ARGS))
                await asyncio.sleep(0.05)
                job.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await job
                with self.assertRaises(RuntimeError):
                    await Session.live_call(_Sess(_Lane(ready_exc=RuntimeError("x"))), "orca", "orca_status", ARGS)
        self.assertEqual(out["state"], "answered")

    async def test_tracing_does_not_ask_the_tool_source_again(self):
        class Counting(_Source):
            calls = 0

            def lane(self):
                Counting.calls += 1
                return None

        async def offer():
            a = _agent(_Sess())
            a.s.tool_source = Counting(None)
            await a._mcp_specs()

        await offer()
        off, Counting.calls = Counting.calls, 0
        with traced(self.trace_path()):
            await offer()
        self.assertEqual(Counting.calls, off)


# ----------------------------------------------------------------- real session, fake stdio server
class RealSessionTraceTests(TraceFileMixin, LiveSessionBase):
    async def test_end_to_end_categories_without_content(self):
        p = self.trace_path()
        with traced(p):
            agent = _agent(self.s)
            names = [s.name for s in await agent._mcp_specs()]
            self.answers = [True, False]  # a yes, a no, then no answer (the gate's timeout)
            yes = await self.s.live_call("fx", "fx_rate", {"base": "GBP", "quote": MARK})
            no = await self.s.live_call("fx", "charge", {"amount": 1, "to": MARK})
            silent = await self.s.live_call("fx", "charge", {"amount": 2, "to": MARK})
            unknown = await self.s.live_call("fx", "secret_dump", {"q": MARK})
            self.s.owner = False
            not_owner = await self.s.live_call("fx", "fx_rate", {"q": MARK})
        self.assertIn("mcp__fx__fx_rate", names)
        self.assertTrue(yes["ok"])  # the reply itself is unchanged
        self.assertIn(MARK, yes["untrusted_result"])
        for out in (no, silent, unknown, not_owner):
            self.assertFalse(out["ok"])
        self.assertEqual(len(server_log(self.log)), 1)
        ev = events(p)
        self.assertEqual(ev[0]["event"], "offered")
        calls = [(e["server"], e["tool"], e["state"], e["reason"]) for e in ev if e["event"] == "call"]
        self.assertEqual(calls[0], ("fx", "fx_rate", "answered", "answered"))
        self.assertEqual(calls[1][:3], ("fx", "charge", "not_sent"))
        self.assertTrue(calls[1][3].startswith("not_sent:"), calls[1])
        self.assertTrue(calls[2][3].startswith("not_sent:"), calls[2])
        self.assertEqual(calls[3], ("<other>", "<other>", "not_sent", "not_enabled"))
        self.assertEqual(calls[4][3], "not_owner_or_no_pill")
        self.assertEqual(stat.S_IMODE(p.stat().st_mode), 0o600)
        self.assert_clean(p)


class ConfirmAndLaneCallTests(TraceFileMixin, LiveSessionBase):
    async def test_the_pill_answer_and_the_gate_verdict_are_traced(self):
        p = self.trace_path()
        with traced(p):
            await _agent(self.s)._mcp_specs()
            self.answers = [True, False]  # a yes, a no, then no answer (None: the countdown ran out)
            for _ in range(3):
                await self.s.live_call("fx", "fx_rate", {"base": MARK, "quote": "EUR"})
        ev = events(p)
        self.assertEqual([e["answer"] for e in ev if e["event"] == "confirm"], ["yes", "no", "no_answer"])
        lane = [(e["via"], e["server"], e["tool"], e["verdict"], e["state"]) for e in ev if e["event"] == "lane_call"]
        self.assertEqual(lane, [("live", "fx", "fx_rate", "allow", "answered"),
                                ("live", "fx", "fx_rate", "deny", "not_sent"),
                                ("live", "fx", "fx_rate", "deny", "not_sent")])
        reasons = [e["reason"] for e in ev if e["event"] == "call"]
        self.assertEqual(reasons, ["answered", "not_sent:not_confirmed", "not_sent:not_confirmed"])
        self.assert_clean(p)


class PlannerTraceTests(TraceFileMixin, PlannerBase):
    @pytest.fixture(autouse=True)
    def _mac_brain(self, monkeypatch):
        # PlannerBase.make builds a macOS gate: the brain reads key names like a
        # Mac on every runner (tests/conftest.py), as in test_elements.py.
        as_brain_host(monkeypatch, "macos")

    async def test_planner_calls_are_traced_without_content(self):
        async def yes(cmd, v):
            return True

        p = self.trace_path()
        with traced(p):
            brain, _ = self.make([FX + "\n", f'call fx.secret {{"q": "{MARK}"}}\n', 'done "ok"\n'], confirm=yes)
            await brain.run(f"convert {MARK}")
        ev = [e for e in events(p) if e["event"] == "lane_call"]
        self.assertEqual([(e["via"], e["server"], e["tool"], e["verdict"], e["state"]) for e in ev],
                         [("planner", "fx", "fx_rate", "allow", "answered")])  # fx.secret: refused before _call
        self.assert_clean(p)

    async def test_dry_run_plans_are_traced_as_not_sent(self):
        p = self.trace_path()
        with traced(p):
            brain, _ = self.make([FX + "\n", 'done "ok"\n'], live=False)
            await brain.run("convert")
        ev = [e for e in events(p) if e["event"] == "lane_call"]
        self.assertEqual([(e["verdict"], e["state"]) for e in ev], [("confirm", "not_sent")])


class RelistTests(TraceFileMixin, TempDir, unittest.IsolatedAsyncioTestCase):
    """A server that cannot be listed once (not started yet, slow, crashed) must not hide its
    tools for the rest of the brain's life: the session's lane is rebuilt after RELIST_AFTER_S."""

    def source(self):
        from freefall.config import Config
        from freefall.tool_lane import ToolSource

        flag = self.tmp / "fail-once"
        flag.touch()
        wrapper = self.tmp / "flaky.py"
        wrapper.write_text(
            "import os, runpy, sys\n"
            "if os.path.exists(sys.argv[1]):\n    os.remove(sys.argv[1])\n    sys.exit(3)\n"
            "sys.argv = sys.argv[2:]\nrunpy.run_path(sys.argv[0], run_name='__main__')\n"
        )
        spec = fake_servers(self.tmp / "log", enabled=("fx_rate",))["fx"]
        spec["args"] = [str(wrapper), str(flag)] + spec["args"]
        cfg = Config(provider="fake", decider="fake", risk_check="off")
        cfg.data_dir = str(self.tmp)
        cfg.mcp_servers = {"fx": spec}
        return ToolSource(cfg)

    async def test_a_failed_listing_is_retried_by_a_new_lane_and_traced(self):
        from freefall import tool_lane

        src = self.source()
        p = self.trace_path()
        session = _Sess()
        session.tool_source = src
        with traced(p):
            first = await _agent(session)._mcp_specs()
            self.assertEqual(first, [])
            lane = src.lane()
            self.assertEqual(list(lane.failed), ["fx"])  # the kind only (an exception class name), no text
            self.assertNotIn(" ", lane.failed["fx"])
            self.assertIs(src.lane_for_start(), lane)  # not before RELIST_AFTER_S: no respawn at each start
            with mock.patch.object(tool_lane, "RELIST_AFTER_S", 0.0):
                again = await _agent(session)._mcp_specs()
        self.assertEqual([s.name for s in again], ["mcp__fx__fx_rate"])
        ev = [e for e in events(p) if e["event"] == "offered"]
        self.assertEqual(list(ev[0]["failed"]), ["fx"])
        self.assertEqual(ev[0]["why"], "none_declarable")
        self.assertEqual((ev[1]["names"], ev[1]["failed"]), (["mcp__fx__fx_rate"], {}))
        self.assert_clean(p)

    async def test_a_live_call_never_relists(self):
        from freefall import tool_lane

        src = self.source()
        session = _Sess()
        session.tool_source = src
        await _agent(session)._mcp_specs()  # Live start: the listing fails once
        before = src.lane()
        with mock.patch.object(tool_lane, "RELIST_AFTER_S", 0.0):
            out = await Session.live_call(session, "fx", "fx_rate", {})
            self.assertIs(src.lane(), before)  # a call keeps the lane; only a start lists again
            self.assertIsNot(src.lane_for_start(), before)
        self.assertEqual(out["state"], "not_sent")

    def test_a_replaced_lane_method_still_works_at_a_start(self):
        """Tests (test_tool_lane) replace ToolSource.lane with a no-argument lambda."""
        src = self.source()
        lane = object()
        src.lane = lambda: lane
        self.assertIs(src.lane_for_start(), lane)

    async def test_a_lane_that_listed_fine_is_kept(self):
        from freefall import tool_lane

        src = self.source()
        (self.tmp / "fail-once").unlink()
        lane = src.lane()
        await lane.ready()
        self.assertEqual(len(lane.offered()), 1)
        with mock.patch.object(tool_lane, "RELIST_AFTER_S", 0.0):
            self.assertIs(src.lane_for_start(), lane)


if __name__ == "__main__":
    unittest.main()
