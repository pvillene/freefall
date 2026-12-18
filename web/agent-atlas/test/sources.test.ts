import assert from "node:assert/strict";
import { describe, it } from "node:test";
import fixture from "../../../packages/agent-graph-contract/fixtures/fixture-multi-project.events.json" with { type: "json" };
import { FIXTURE_URL, loadSnapshot, SourceError } from "../src/sources/load.ts";

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });
const realLog = {
  contract: "agent-graph/v0",
  source: { kind: "file", label: "test log", fixture: false },
  events: [{ type: "agent.started", at: "2026-01-01T00:00:00Z", agentId: "a", projectId: "p", label: "A" }],
};

/** Fake fetch from a URL → response table; records what was asked. */
function fakeFetch(table: Record<string, () => Response>) {
  const asked: string[] = [];
  const f = (async (url: string | URL) => {
    asked.push(String(url));
    const r = table[String(url)];
    if (!r) throw new TypeError("network error");
    return r();
  }) as typeof fetch;
  return { f, asked };
}

describe("loadSnapshot", () => {
  it("prefers the dev server's live source and keeps its own label", async () => {
    const { f } = fakeFetch({ "/api/events": () => json(realLog) });
    const l = await loadSnapshot("", f);
    assert.deepEqual([l.from, l.poll, l.snapshot.source.fixture], ["/api/events", true, false]);
  });

  it("falls back to the fixture, which stays labelled as fixture, when there is no live source", async () => {
    const { f, asked } = fakeFetch({ "/api/events": () => new Response(null, { status: 204 }), [FIXTURE_URL]: () => json(fixture) });
    const l = await loadSnapshot("", f);
    assert.equal(l.snapshot.source.fixture, true);
    assert.equal(l.poll, false);
    assert.deepEqual(asked, ["/api/events", FIXTURE_URL]);
  });

  it("does not probe the API in a static build", async () => {
    const { f, asked } = fakeFetch({ [FIXTURE_URL]: () => json(fixture) });
    await loadSnapshot("", f, { api: false });
    assert.deepEqual(asked, [FIXTURE_URL]);
  });

  it("never falls back silently when an explicit ?events= source is broken or invalid", async () => {
    const { f } = fakeFetch({ "/x.json": () => json({ contract: "nope" }) });
    await assert.rejects(loadSnapshot("?events=/x.json", f), SourceError);
    const { f: f2 } = fakeFetch({});
    await assert.rejects(loadSnapshot("?events=/missing.json", f2));
  });
});
