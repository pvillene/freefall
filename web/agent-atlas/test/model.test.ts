import assert from "node:assert/strict";
import { describe, it } from "node:test";
import fixture from "../../../packages/agent-graph-contract/fixtures/fixture-multi-project.events.json" with { type: "json" };
import { deriveSnapshot, type EventLog } from "../../../packages/agent-graph-contract/src/index.ts";
import { fit, lerpCamera, nearestToCenter, toScreen, toWorld, zoomAt } from "../src/view/camera.ts";
import { agentStatusView, ago, buildModel, coTenants, levelForScale, scaleForLevel, SESSION_GROUPS, sessionGroup, todoOrder } from "../src/view/model.ts";

const model = () => buildModel(deriveSnapshot(fixture as EventLog));

describe("levels", () => {
  it("are a pure function of the zoom scale: agents, then tasks, then detail", () => {
    assert.deepEqual([0.4, 0.99, 1, 1.5, 1.89, 1.9, 5].map(levelForScale), [0, 0, 1, 1, 1, 2, 2]);
    for (const l of [0, 1, 2] as const) assert.equal(levelForScale(scaleForLevel(l)), l);
  });
});

describe("status view", () => {
  it("tells running agents apart from unresumed sessions, in words too", () => {
    const m = model();
    const tone = (id: string) => m.agents.get(id)!.status;
    assert.deepEqual(tone("fixture-agent-brain-lead"), { tone: "working", label: "travaille", animated: true });
    assert.deepEqual(tone("fixture-agent-macos-a11y"), { tone: "unresumed", label: "session non reprise", animated: false });
    // Waiting for approval for 6 min: the contract says stale, the view says "waiting for you".
    assert.equal(m.snapshot.agents.find((a) => a.id === "fixture-agent-macos-settings")!.freshness, "stale");
    assert.equal(tone("fixture-agent-macos-settings").tone, "waiting");
    assert.equal(tone("fixture-agent-unseen").tone, "unknown");
    assert.equal(tone("fixture-agent-brain-review").tone, "paused");
    for (const p of m.agents.values()) assert.ok(p.status.label.length > 0);
  });

  it("never animates a state that is not working or waiting", () => {
    const base = { id: "a", projectId: "p", label: "A", runtime: null, parentAgentId: null, lastEventAt: null, note: null, sessionId: null, worktree: null, terminal: null, inferred: false } as const;
    for (const status of ["idle", "done", "failed", "cancelled", "unknown"] as const)
      assert.equal(agentStatusView({ ...base, status, freshness: "live" }).animated, false, status);
    assert.equal(agentStatusView({ ...base, status: "running", freshness: "stale" }).animated, false);
  });

  it("groups every agent into exactly one session group", () => {
    const m = model();
    const keys = new Set(SESSION_GROUPS.map((g) => g.key));
    for (const p of m.agents.values()) assert.ok(keys.has(sessionGroup(p.status.tone)));
  });
});

describe("layout", () => {
  it("places every agent once, around its own project, with a distinct color", () => {
    const m = model();
    const s = m.snapshot;
    assert.equal(m.agents.size, s.agents.length);
    for (const p of m.projects)
      for (const a of p.agents) {
        assert.equal(a.agent.projectId, p.id);
        assert.ok(Math.hypot(a.x - p.x, a.y - p.y) < p.radius, `${a.agent.id} inside its project halo`);
      }
    assert.equal(new Set([...m.agents.values()].map((p) => p.callsign.color)).size, m.agents.size);
  });

  it("is deterministic", () => {
    const a = model();
    const b = model();
    for (const [id, p] of a.agents) assert.deepEqual([p.x, p.y, p.callsign.name], [b.agents.get(id)!.x, b.agents.get(id)!.y, b.agents.get(id)!.callsign.name]);
  });

  it("groups worktrees by path and lists co-tenants without assuming one agent per worktree", () => {
    const m = model();
    const atlas = m.worktrees.find((w) => w.name === "agent-atlas")!;
    assert.equal(atlas.agentIds.length, 3);
    assert.deepEqual(coTenants(m, "fixture-agent-atlas-lead").sort(), ["fixture-agent-atlas-sub-ui", "fixture-agent-atlas-sub-ui-a11y"]);
    assert.deepEqual(coTenants(m, "fixture-agent-macos-build"), []);
  });

  it("orders a todo list with work in progress first and closed tasks last", () => {
    const m = model();
    const brain = m.agents.get("fixture-agent-brain-lead")!.tasks.map((t) => t.status);
    assert.deepEqual(brain, [...brain].sort((x, y) => (x === "done" ? 1 : 0) - (y === "done" ? 1 : 0)));
    const sub = todoOrder(m.agents.get("fixture-agent-atlas-sub-ui")!.tasks).map((t) => t.status);
    assert.equal(sub[0], "running");
    assert.equal(sub.at(-1), "done");
  });

  it("says how long ago relative to the snapshot, never the wall clock", () => {
    assert.equal(ago("2026-12-17T09:07:00.000Z", "2026-12-17T09:30:00.000Z"), "il y a 23 min");
    assert.equal(ago(null, "2026-12-17T09:30:00.000Z"), "jamais");
  });
});

describe("camera", () => {
  const c = { x: 10, y: -20, scale: 2 };
  it("round-trips world and screen", () => {
    const w = toWorld(c, toScreen(c, { x: 33, y: 44 }, 800, 600), 800, 600);
    assert.ok(Math.abs(w.x - 33) < 1e-9 && Math.abs(w.y - 44) < 1e-9);
  });
  it("keeps the anchor still when zooming", () => {
    const anchor = { x: 123, y: 456 };
    const before = toWorld(c, anchor, 800, 600);
    const after = toWorld(zoomAt(c, 1.7, anchor, 800, 600), anchor, 800, 600);
    assert.ok(Math.abs(before.x - after.x) < 1e-9 && Math.abs(before.y - after.y) < 1e-9);
  });
  it("fits bounds and interpolates to the exact target", () => {
    const f = fit({ minX: -100, minY: -50, maxX: 100, maxY: 50 }, 800, 600, 0);
    assert.equal(f.scale, 4); // limited by width: 800 / 200
    assert.deepEqual(lerpCamera(c, f, 1), f);
    assert.equal(nearestToCenter(f, [{ x: 500, y: 0 }, { x: 1, y: 1 }], 800, 600), 1);
  });
});
