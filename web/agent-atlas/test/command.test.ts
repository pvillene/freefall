import assert from "node:assert/strict";
import { describe, it } from "node:test";
import fixture from "../../../packages/agent-graph-contract/fixtures/fixture-multi-project.events.json" with { type: "json" };
import { deriveSnapshot, type AgentNode, type EventLog } from "../../../packages/agent-graph-contract/src/index.ts";
import { assignCallsigns, normalize, PALETTE } from "../src/command/callsigns.ts";
import { addressability, resolveTarget, type Roster } from "../src/command/target.ts";
import { createDryRunChannel, createHttpChannel, sanitizeOrder, type AgentCommand } from "../src/command/channel.ts";
import { buildOrcaSendArgv, createOrcaCliChannel, type Exec } from "../src/command/orca.ts";
import { createSimulatedVoice } from "../src/command/voice.ts";

const snap = () => deriveSnapshot(fixture as EventLog);
const agent = (id: string, over: Partial<AgentNode> = {}): AgentNode => ({
  id, projectId: "p", label: id, runtime: null, parentAgentId: null, status: "running", freshness: "live",
  lastEventAt: null, note: null, sessionId: null, worktree: null, terminal: null, inferred: false, ...over,
});
const rosterOf = (agents: AgentNode[]): Roster => ({ agents, callsigns: assignCallsigns(agents) });
const nameOf = (r: Roster, id: string) => r.callsigns.get(id)!.name;

describe("callsigns", () => {
  it("are unique and stable across re-derivations", () => {
    const a = assignCallsigns(snap().agents);
    const b = assignCallsigns(snap().agents);
    assert.deepEqual([...a.entries()], [...b.entries()]);
    const keys = [...a.values()].map((c) => c.key);
    assert.equal(new Set(keys).size, keys.length);
    assert.equal(new Set([...a.values()].map((c) => c.color)).size, keys.length, "one color per agent");
  });

  it("do not depend on input order, and number the overflow", () => {
    const many = Array.from({ length: PALETTE.length + 3 }, (_, i) => ({ id: `a${i}` }));
    const x = assignCallsigns(many);
    const y = assignCallsigns([...many].reverse());
    assert.deepEqual([...x.entries()].sort(), [...y.entries()].sort());
    assert.equal([...x.values()].filter((c) => / 2$/.test(c.name)).length, 3);
  });

  it("normalizes accents and punctuation", () => {
    assert.equal(normalize("  Orchidée, ÇA va ! "), "orchidee ca va");
  });
});

describe("resolveTarget", () => {
  const agents = [agent("x"), agent("y", { label: "Accessibility audit" }), agent("z", { label: "Accessibility review" })];
  const r = rosterOf(agents);

  it("targets by callsign with a separator and keeps the order verbatim", () => {
    const res = resolveTarget(`${nameOf(r, "x")}, relance les tests !`, r);
    assert.equal(res.kind, "target");
    if (res.kind === "target") {
      assert.equal(res.agent.id, "x");
      assert.equal(res.order, "relance les tests !");
    }
  });

  it("targets a spoken utterance without punctuation and with a lead-in", () => {
    const res = resolveTarget(`dis à ${nameOf(r, "y").toLowerCase()} relance les tests`, r);
    assert.equal(res.kind, "target");
    if (res.kind === "target") assert.deepEqual([res.agent.id, res.order], ["y", "relance les tests"]);
  });

  it("is ambiguous when label words match several agents, and never picks one", () => {
    const res = resolveTarget("l'agent accessibility, lance l'audit", r);
    assert.equal(res.kind, "ambiguous");
    if (res.kind === "ambiguous") assert.deepEqual(res.candidates.map((c) => c.agent.id).sort(), ["y", "z"]);
  });

  it("only suggests (never targets) on a near name or a label, even with one candidate or a pinned agent", () => {
    const agents = [agent("s1", { label: "Code review" }), agent("s2")];
    const cs = (name: string) => ({ name, key: normalize(name), color: "#fff", accent: "#fff" });
    const rr: Roster = { agents, callsigns: new Map([["s1", cs("Sauge")], ["s2", cs("Azur")]]) };
    // The reviewer's case: the French verb "sauve" is one letter from "Sauge".
    const fz = resolveTarget("sauve les changements", rr, "s2");
    assert.equal(fz.kind, "ambiguous");
    if (fz.kind === "ambiguous") assert.deepEqual([fz.why, fz.candidates.map((c) => c.agent.id)], ["approximate", ["s1"]]);
    const lb = resolveTarget("le code, ajoute un test", rr, "s2");
    assert.equal(lb.kind, "ambiguous");
    if (lb.kind === "ambiguous") assert.deepEqual([lb.why, lb.candidates.map((c) => c.agent.id)], ["approximate", ["s1"]]);
    assert.equal(resolveTarget("le codec, ajoute un test", rr, "s2").kind, "none", "labels match whole words, not substrings");
  });

  it("is ambiguous on a short label word shared by several agents (fixture 'sub')", () => {
    const rr = rosterOf(snap().agents);
    const res = resolveTarget("l'agent sub, lance l'audit", rr);
    assert.equal(res.kind, "ambiguous");
    if (res.kind === "ambiguous") assert.ok(res.candidates.length >= 3);
  });

  it("is ambiguous on a misheard name close to two numbered callsigns", () => {
    const many = Array.from({ length: PALETTE.length + 1 }, (_, i) => agent(`a${i}`));
    const rr = rosterOf(many);
    const dup = [...rr.callsigns.values()].find((c) => / 2$/.test(c.name))!;
    const base = dup.key.split(" ")[0]!;
    assert.ok(base.length >= 5, `fuzzy matching needs a 5+ letter name, got ${base}`);
    const misheard = base.slice(0, -1) + (base.endsWith("x") ? "y" : "x");
    assert.equal(resolveTarget(`${misheard} arrête`, rr).kind, "ambiguous");
    assert.equal(resolveTarget(`${base} deux arrête`, rr).kind, "target");
  });

  it("returns none for an unknown name, and uses the pinned agent only when no name is said", () => {
    assert.equal(resolveTarget("Zorglub, fais ceci", r).kind, "none");
    assert.equal(resolveTarget("Zorglub, fais ceci", r, "z").kind, "none", "a clearly given unknown name never falls back to the selection");
    const pinned = resolveTarget("relance les tests", r, "z");
    assert.equal(pinned.kind, "target");
    if (pinned.kind === "target") assert.deepEqual([pinned.via, pinned.order], ["pinned", "relance les tests"]);
    const named = resolveTarget(`${nameOf(r, "x")}, stop`, r, "z");
    assert.equal(named.kind === "target" && named.agent.id, "x", "a spoken name beats the selection");
  });

  it("works on the fixture roster for every callsign", () => {
    const s = snap();
    const rr = rosterOf(s.agents);
    for (const a of s.agents) {
      const res = resolveTarget(`${rr.callsigns.get(a.id)!.name}: statut ?`, rr);
      assert.equal(res.kind === "target" && res.agent.id, a.id);
    }
  });
});

describe("addressability", () => {
  it("refuses finished, failed, inferred and unknown agents with a reason", () => {
    for (const over of [{ status: "done" }, { status: "failed" }, { status: "cancelled" }, { inferred: true }, { status: "unknown" }] as const) {
      const r = addressability(agent("a", over as Partial<AgentNode>));
      assert.equal(r.ok, false);
      if (!r.ok) assert.ok(r.reason.length > 0);
    }
  });
  it("warns for an unresumed (stale) session", () => {
    const r = addressability(agent("a", { freshness: "stale" }));
    assert.ok(r.ok && r.warning && /non reprise/.test(r.warning));
  });
});

const cmd = (over: Partial<AgentCommand> = {}): AgentCommand => ({
  id: "c1", agentId: "a", callsign: "Jade", text: "relance", origin: "text", issuedAt: "2026-01-01T00:00:00Z", terminal: "t-1", ...over,
});

describe("channels (doubles only)", () => {
  it("sanitizes orders to one bounded line", () => {
    assert.equal(sanitizeOrder(" a\nb\r\n\tc\u0007 "), "a b c");
    assert.equal(sanitizeOrder("x".repeat(5000)).length, 2000);
  });

  it("dry-run records and says simulated, not delivered", async () => {
    const ch = createDryRunChannel();
    const r = await ch.send(cmd());
    assert.deepEqual([r.delivered, r.simulated, ch.sent.length], [false, true, 1]);
  });

  it("http channel keeps a server answer simulated unless it says otherwise", async () => {
    const fake = (async () => new Response(JSON.stringify({ delivered: false, detail: "ok" }), { status: 200 })) as typeof fetch;
    const r = await createHttpChannel("/api/command", fake).send(cmd());
    assert.equal(r.simulated, true);
  });

  it("orca adapter builds the documented argv and refuses without a terminal", () => {
    assert.deepEqual(buildOrcaSendArgv(cmd()), ["terminal", "send", "--terminal", "t-1", "--text", "relance", "--enter", "--json"]);
    assert.ok(!Array.isArray(buildOrcaSendArgv(cmd({ terminal: null }))));
  });

  it("orca adapter runs only through the injected exec and surfaces a blocked prompt", async () => {
    const calls: string[][] = [];
    const ok: Exec = async (_bin, argv) => (calls.push(argv), { code: 0, stdout: "{}", stderr: "" });
    const r1 = await createOrcaCliChannel({ exec: ok }).send(cmd());
    assert.deepEqual([r1.delivered, r1.simulated, calls.length], [true, false, 1]);
    const blocked: Exec = async () => ({ code: 1, stdout: '{"error":"agent_prompt_blocked"}', stderr: "" });
    const r2 = await createOrcaCliChannel({ exec: blocked }).send(cmd());
    assert.equal(r2.delivered, false);
    assert.match(r2.detail, /permission/);
    const none = await createOrcaCliChannel({ exec: ok }).send(cmd({ terminal: null }));
    assert.equal(none.delivered, false);
    assert.equal(calls.length, 1, "no process for an agent without terminal");
  });
});

describe("simulated voice", () => {
  it("emits growing partials then one final, without timers when scheduled synchronously", () => {
    const seen: string[] = [];
    const v = createSimulatedVoice("Jade relance les tests", { stepMs: 1, schedule: (fn) => fn() });
    assert.equal(v.real, false);
    v.start({ onPartial: (t) => seen.push(`p:${t}`), onFinal: (t) => seen.push(`f:${t}`), onState: (s) => seen.push(s) });
    assert.deepEqual(seen, ["listening", "p:Jade", "p:Jade relance", "p:Jade relance les", "f:Jade relance les tests", "idle"]);
  });
});
