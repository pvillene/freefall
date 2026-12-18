import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { after, before, describe, it } from "node:test";
import path from "node:path";
import { promisify } from "node:util";
import { startServer } from "../scripts/serve.mjs";
import { ATLAS_DIR, resolveServed } from "../scripts/lib.mjs";

describe("dev server", () => {
  let srv;
  before(async () => (srv = await startServer({ port: 0, eventsPath: undefined })));
  after(() => srv.close());

  it("binds loopback only", () => {
    assert.equal(srv.server.address().address, "127.0.0.1");
  });

  it("serves the page and transpiles TypeScript (no type annotations left)", async () => {
    const page = await fetch(`${srv.url}/web/agent-atlas/index.html`);
    assert.equal(page.status, 200);
    assert.match(await page.text(), /src="\.\/src\/main\.ts"/);
    const mod = await fetch(`${srv.url}/web/agent-atlas/src/command/target.ts`);
    assert.equal(mod.headers.get("content-type"), "text/javascript; charset=utf-8");
    const js = await mod.text();
    assert.doesNotMatch(js, /export type Resolution|: AgentNode\b|import type/);
    assert.match(js, /export function resolveTarget/);
  });

  it("serves the fixture and answers 204 on /api/events without ATLAS_EVENTS", async () => {
    const f = await fetch(`${srv.url}/packages/agent-graph-contract/fixtures/fixture-multi-project.events.json`);
    assert.equal((await f.json()).source.fixture, true);
    assert.equal((await fetch(`${srv.url}/api/events`)).status, 204);
  });

  it("refuses paths outside the served roots, including traversal", async () => {
    for (const p of ["/package.json", "/web/agent-atlas/scripts/serve.mjs", "/web/agent-atlas/src/../../../package.json", "/web/agent-atlas/src/%2e%2e/%2e%2e/%2e%2e/.gitignore", "/src/freefall/config.py"]) {
      assert.equal((await fetch(`${srv.url}${p}`)).status, 404, p);
    }
    assert.equal(resolveServed("/web/agent-atlas/src/../../../package.json"), null);
  });

  it("refuses a foreign Host header (DNS rebinding), on every route", async () => {
    const { request } = await import("node:http");
    const status = (p) =>
      new Promise((resolve, reject) => {
        const r = request({ host: "127.0.0.1", port: srv.port, path: p, headers: { host: "evil.example:80" } }, (res) => (res.resume(), resolve(res.statusCode)));
        r.on("error", reject);
        r.end();
      });
    assert.equal(await status("/api/events"), 421);
    assert.equal(await status("/web/agent-atlas/index.html"), 421);
  });

  it("records only known command fields", async () => {
    await fetch(`${srv.url}/api/command`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ agentId: "a", text: "x", junk: "y".repeat(5000) }) });
    const log = await (await fetch(`${srv.url}/api/commands`)).json();
    assert.equal("junk" in log.commands[0], false);
  });

  it("POST /api/command is a dry run: simulated, not delivered, recorded", async () => {
    const r = await fetch(`${srv.url}/api/command`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ agentId: "fixture-agent-brain-lead", callsign: "Jade", text: "statut ?" }),
    });
    const body = await r.json();
    assert.deepEqual([r.status, body.delivered, body.simulated], [200, false, true]);
    const log = await (await fetch(`${srv.url}/api/commands`)).json();
    assert.equal(log.mode, "dry-run");
    assert.equal(log.commands[0].text, "statut ?");
  });

  it("rejects cross-origin, empty and oversized commands", async () => {
    const post = (body, headers = {}) => fetch(`${srv.url}/api/command`, { method: "POST", headers: { "content-type": "application/json", ...headers }, body });
    assert.equal((await post(JSON.stringify({ agentId: "a", text: "x" }), { origin: "https://evil.example" })).status, 403);
    assert.equal((await post(JSON.stringify({ agentId: "a", text: "  " }))).status, 400);
    assert.equal((await post("x".repeat(20_000))).status, 413);
    assert.equal((await post(JSON.stringify({ agentId: "a", text: "x" }), { "content-type": "text/plain" })).status, 415);
    assert.equal((await post("{not json")).status, 400);
  });

  it("serves ATLAS_EVENTS at /api/events when configured", async () => {
    const fixture = path.resolve(ATLAS_DIR, "../../packages/agent-graph-contract/fixtures/fixture-multi-project.events.json");
    const s2 = await startServer({ port: 0, eventsPath: fixture });
    try {
      const r = await fetch(`${s2.url}/api/events`);
      assert.equal(r.status, 200);
      assert.equal((await r.json()).contract, "agent-graph/v0");
    } finally {
      await s2.close();
    }
  });
});

describe("static build", () => {
  it("writes a dist/ whose modules import .js siblings only", async () => {
    await promisify(execFile)(process.execPath, [path.join(ATLAS_DIR, "scripts/build.mjs")]);
    const dist = path.join(ATLAS_DIR, "dist");
    assert.ok(existsSync(path.join(dist, "index.html")));
    const html = readFileSync(path.join(dist, "web/agent-atlas/index.html"), "utf8");
    assert.match(html, /src="\.\/src\/main\.js"/);
    assert.match(html, /<meta name="atlas-build" content="static" \/>/);
    const main = readFileSync(path.join(dist, "web/agent-atlas/src/main.js"), "utf8");
    assert.doesNotMatch(main, /from\s*["'][^"']+\.ts["']/);
    assert.ok(existsSync(path.join(dist, "packages/agent-graph-contract/src/index.js")));
    assert.ok(existsSync(path.join(dist, "packages/agent-graph-contract/fixtures/fixture-multi-project.events.json")));
  });
});
