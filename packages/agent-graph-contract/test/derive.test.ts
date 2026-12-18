import { describe, expect, it } from "vitest";
import fixture from "../fixtures/fixture-multi-project.events.json" with { type: "json" };
import { deriveSnapshot, validateEventLog, type EventLog } from "../src/index.ts";

const log = (events: unknown[]): EventLog =>
  ({ contract: "agent-graph/v0", source: { kind: "fixture", label: "t", fixture: true }, events }) as EventLog;

describe("fixture", () => {
  it("validates and is clearly labelled as fixture", () => {
    const r = validateEventLog(fixture);
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.log.source.fixture).toBe(true);
    const ids = r.log.events.flatMap((e) =>
      Object.entries(e).filter(([k]) => k.endsWith("Id")).map(([, v]) => String(v)),
    );
    expect(ids.every((id) => id.startsWith("fixture-"))).toBe(true);
  });

  it("derives every state the viewer has to draw", () => {
    const s = deriveSnapshot(fixture as EventLog);
    const a = (id: string) => s.agents.find((x) => x.id === id)!;
    const t = (id: string) => s.tasks.find((x) => x.id === id)!;
    expect(s.projects.filter((p) => !p.inferred)).toHaveLength(3);
    expect(a("fixture-agent-macos-a11y").freshness).toBe("stale");
    expect(t("fixture-task-macos-4").progress).toBeNull();
    expect(a("fixture-agent-unseen")).toMatchObject({ status: "unknown", inferred: true });
    expect(a("fixture-agent-atlas-ghost")).toMatchObject({ status: "unknown", inferred: true, projectId: "fixture-proj-atlas" });
    expect(s.edges).toContainEqual({ from: "fixture-agent-atlas-sub-ui", to: "fixture-agent-atlas-sub-ui-a11y", kind: "spawned" });
    expect(t("fixture-task-macos-3").status).toBe("skipped");
    expect(s.issues.length).toBeGreaterThan(0);
  });
});

describe("deriveSnapshot", () => {
  it("never reports progress for a task without progress events", () => {
    const s = deriveSnapshot(log([
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" },
      { type: "task.created", at: "2026-01-01T00:00:01Z", taskId: "t", agentId: "a", title: "T" },
    ]));
    expect(s.tasks[0]!.progress).toBeNull();
    expect(s.projects[0]).toMatchObject({ id: "p", inferred: true });
  });

  it("orders by time then seq, not by array position", () => {
    const s = deriveSnapshot(log([
      { type: "agent.status", at: "2026-01-01T00:00:02Z", agentId: "a", status: "done" },
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" },
    ]));
    expect(s.agents[0]!.status).toBe("done");
    expect(s.issues).toHaveLength(0);
  });

  it("marks an active agent stale after the threshold, but not a finished one", () => {
    const events = [
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" },
      { type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "b", projectId: "p", label: "B" },
      { type: "agent.status", at: "2026-01-01T00:00:00Z", agentId: "b", status: "done" },
    ];
    const s = deriveSnapshot(log(events), { asOf: "2026-01-01T01:00:00Z", staleAfterMs: 60_000 });
    expect(s.agents.find((x) => x.id === "a")!.freshness).toBe("stale");
    expect(s.agents.find((x) => x.id === "b")!.freshness).toBe("live");
  });

  it("ignores progress for an unknown task and reports it", () => {
    const s = deriveSnapshot(log([{ type: "task.progress", at: "2026-01-01T00:00:00Z", taskId: "x", done: 1, total: 2 }]));
    expect(s.tasks).toHaveLength(0);
    expect(s.issues[0]!.message).toMatch(/task x/);
  });

  it("is pure: the input log is not mutated", () => {
    const l = log([{ type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" }]);
    const copy = structuredClone(l);
    deriveSnapshot(l);
    expect(l).toEqual(copy);
  });
});

describe("validateEventLog", () => {
  it("rejects unknown types, bad statuses and done > total", () => {
    const r = validateEventLog(log([
      { type: "agent.exploded", at: "2026-01-01T00:00:00Z" },
      { type: "agent.status", at: "2026-01-01T00:00:00Z", agentId: "a", status: "happy" },
      { type: "task.progress", at: "2026-01-01T00:00:00Z", taskId: "t", done: 3, total: 2 },
      { type: "agent.heartbeat", at: "not a date", agentId: "a" },
    ]));
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.errors).toHaveLength(4);
  });

  it("requires the fixture flag on the source", () => {
    const r = validateEventLog({ contract: "agent-graph/v0", source: { kind: "x", label: "y" }, events: [] });
    expect(r.ok).toBe(false);
  });
});
