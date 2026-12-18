import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { isDeepStrictEqual } from "node:util";
import fixture from "../fixtures/fixture-multi-project.events.json" with { type: "json" };
import { deriveSnapshot, validateEventLog, type EventLog } from "../src/index.ts";

/** Like vitest's toMatchObject for flat objects: every given key must match. */
const assertSubset = (actual: object, expected: Record<string, unknown>) =>
  assert.deepEqual(Object.fromEntries(Object.keys(expected).map((k) => [k, (actual as Record<string, unknown>)[k]])), expected);

const log = (events: unknown[]): EventLog =>
  ({ contract: "agent-graph/v0", source: { kind: "fixture", label: "t", fixture: true }, events }) as EventLog;

describe("fixture", () => {
  it("validates and is clearly labelled as fixture", () => {
    const r = validateEventLog(fixture);
    assert.equal(r.ok, true);
    if (!r.ok) return;
    assert.equal(r.log.source.fixture, true);
    const ids = r.log.events.flatMap((e) =>
      Object.entries(e).filter(([k]) => k.endsWith("Id")).map(([, v]) => String(v)),
    );
    assert.equal(ids.every((id) => id.startsWith("fixture-")), true);
  });

  it("derives every state the viewer has to draw", () => {
    const s = deriveSnapshot(fixture as EventLog);
    const a = (id: string) => s.agents.find((x) => x.id === id)!;
    const t = (id: string) => s.tasks.find((x) => x.id === id)!;
    assert.equal(s.projects.filter((p) => !p.inferred).length, 3);
    assert.equal(a("fixture-agent-macos-a11y").freshness, "stale");
    assert.equal(t("fixture-task-macos-4").progress, null);
    assertSubset(a("fixture-agent-unseen"), { status: "unknown", inferred: true });
    assertSubset(a("fixture-agent-atlas-ghost"), { status: "unknown", inferred: true, projectId: "fixture-proj-atlas" });
    assert.ok(s.edges.some((x) => isDeepStrictEqual(x, { from: "fixture-agent-atlas-sub-ui", to: "fixture-agent-atlas-sub-ui-a11y", kind: "spawned" })));
    assert.equal(t("fixture-task-macos-3").status, "skipped");
    assert.ok(s.issues.length > 0);
  });
});

describe("deriveSnapshot", () => {
  it("never reports progress for a task without progress events", () => {
    const s = deriveSnapshot(log([
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" },
      { type: "task.created", at: "2026-01-01T00:00:01Z", taskId: "t", agentId: "a", title: "T" },
    ]));
    assert.equal(s.tasks[0]!.progress, null);
    assertSubset(s.projects[0], { id: "p", inferred: true });
  });

  it("orders by time then seq, not by array position", () => {
    const s = deriveSnapshot(log([
      { type: "agent.status", at: "2026-01-01T00:00:02Z", agentId: "a", status: "done" },
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" },
    ]));
    assert.equal(s.agents[0]!.status, "done");
    assert.equal(s.issues.length, 0);
  });

  it("marks an active agent stale after the threshold, but not a finished one", () => {
    const events = [
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" },
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "b", projectId: "p", label: "B" },
      { type: "agent.status", at: "2026-01-01T00:00:00Z", agentId: "b", status: "done" },
    ];
    const s = deriveSnapshot(log(events), { asOf: "2026-01-01T01:00:00Z", staleAfterMs: 60_000 });
    assert.equal(s.agents.find((x) => x.id === "a")!.freshness, "stale");
    assert.equal(s.agents.find((x) => x.id === "b")!.freshness, "live");
  });

  it("ignores progress for an unknown task and reports it", () => {
    const s = deriveSnapshot(log([{ type: "task.progress", at: "2026-01-01T00:00:00Z", taskId: "x", done: 1, total: 2 }]));
    assert.equal(s.tasks.length, 0);
    assert.match(s.issues[0]!.message, /task x/);
  });

  it("is pure: the input log is not mutated", () => {
    const l = log([{ type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" }]);
    const copy = structuredClone(l);
    deriveSnapshot(l);
    assert.deepEqual(l, copy);
  });
});

describe("worktrees and sessions", () => {
  const W = { path: "/w/shared", branch: "b" };
  it("lets several agents share one worktree and never guesses a missing one", () => {
    const s = deriveSnapshot(log([
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A", worktree: W, sessionId: "s-a" },
      { type: "agent.started", at: "2026-01-01T00:00:01Z", agentId: "b", projectId: "p", label: "B", worktree: W },
      { type: "agent.started", at: "2026-01-01T00:00:02Z", agentId: "c", projectId: "p", label: "C" },
    ]));
    const a = (id: string) => s.agents.find((x) => x.id === id)!;
    assert.deepEqual(a("a").worktree, { path: "/w/shared", branch: "b" });
    assert.deepEqual(a("b").worktree, a("a").worktree);
    assertSubset(a("c"), { worktree: null, sessionId: null, terminal: null });
    assert.equal(a("a").sessionId, "s-a");
  });

  it("attaches a worktree learnt later with agent.worktree, without refreshing liveness", () => {
    const s = deriveSnapshot(log([
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" },
      { type: "agent.worktree", at: "2026-01-01T00:00:05Z", agentId: "a", worktree: { path: "/w/x" } },
    ]));
    assert.deepEqual(s.agents[0]!.worktree, { path: "/w/x", branch: null });
    assert.equal(s.agents[0]!.lastEventAt, "2026-01-01T00:00:00Z", "attaching a worktree is not a sign of life");
  });

  it("fixture shows a shared worktree, an agent without one and an unresumed session", () => {
    const s = deriveSnapshot(fixture as EventLog);
    const byPath = new Map<string, string[]>();
    for (const a of s.agents) if (a.worktree) byPath.set(a.worktree.path, [...(byPath.get(a.worktree.path) ?? []), a.id]);
    assert.ok([...byPath.values()].some((ids) => ids.length >= 3));
    assert.equal(s.agents.find((x) => x.id === "fixture-agent-macos-build")!.worktree, null);
    const stale = s.agents.find((x) => x.id === "fixture-agent-macos-a11y")!;
    assertSubset(stale, { freshness: "stale", sessionId: "fixture-sess-macos-a11y" });
  });
});

describe("validateEventLog", () => {
  it("rejects unknown types, bad statuses and done > total", () => {
    const r = validateEventLog(log([
      { type: "agent.exploded", at: "2026-01-01T00:00:00Z" },
      { type: "agent.status", at: "2026-01-01T00:00:00Z", agentId: "a", status: "happy" },
      { type: "task.progress", at: "2026-01-01T00:00:00Z", taskId: "t", done: 3, total: 2 },
      { type: "agent.heartbeat", at: "not a date", agentId: "a" },
      { type: "agent.worktree", at: "2026-01-01T00:00:00Z", agentId: "a", worktree: { branch: "no-path" } },
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A", worktree: "/not/an/object" },
    ]));
    assert.equal(r.ok, false);
    if (!r.ok) assert.equal(r.errors.length, 6);
  });

  it("requires the fixture flag on the source", () => {
    const r = validateEventLog({ contract: "agent-graph/v0", source: { kind: "x", label: "y" }, events: [] });
    assert.equal(r.ok, false);
  });
});
