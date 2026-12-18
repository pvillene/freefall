// Atlas dev server. Local only (127.0.0.1), read-only on the repo.
//   node scripts/serve.mjs            → http://127.0.0.1:4410/
//   ATLAS_EVENTS=/path/log.json …     → also serves that event log at /api/events
//   PORT=0 picks a free port (tests).
//
// POST /api/command is a DRY RUN: it validates and records the order in
// memory and answers { delivered:false, simulated:true }. It never starts a
// process and never talks to Orca or to an agent. Wiring a real channel is
// a deliberate, separate change (README "Ce qui reste à brancher").
import { readFile } from "node:fs/promises";
import http from "node:http";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { REPO_DIR, resolveServed, stripTs, TYPES } from "./lib.mjs";

const MAX_BODY = 16 * 1024;
const MAX_LOG = 200;

export function startServer({ port = 4410, host = "127.0.0.1", eventsPath = process.env.ATLAS_EVENTS } = {}) {
  const commands = [];
  let allowedHosts = new Set();

  const send = (res, status, body, type = "application/json; charset=utf-8", extra = {}) => {
    res.writeHead(status, {
      "content-type": type,
      "cache-control": "no-store",
      "x-content-type-options": "nosniff",
      "referrer-policy": "no-referrer",
      // Same-origin only; the mic may only be requested by this page, after a click.
      "content-security-policy": "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'",
      "permissions-policy": "microphone=(self), camera=(), geolocation=()",
      ...extra,
    });
    res.end(typeof body === "string" || Buffer.isBuffer(body) ? body : JSON.stringify(body));
  };

  // Host must name this loopback server: a page on another domain that
  // re-resolves to 127.0.0.1 (DNS rebinding) carries its own Host and is refused.
  const hostOk = (req) => allowedHosts.has(req.headers.host ?? "");
  const sameOrigin = (req) => {
    const origin = req.headers.origin;
    return !origin || origin === `http://${req.headers.host}`;
  };

  const readJson = (req) =>
    new Promise((resolve, reject) => {
      let size = 0;
      const chunks = [];
      req.on("data", (c) => {
        size += c.length;
        if (size > MAX_BODY) {
          req.pause(); // stop reading; the 413 answer closes the connection
          reject(Object.assign(new Error("body too large"), { status: 413 }));
        } else chunks.push(c);
      });
      req.on("end", () => {
        try {
          resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")));
        } catch {
          reject(new Error("invalid JSON"));
        }
      });
      req.on("error", reject);
    });

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url ?? "/", "http://local");
    if (!hostOk(req)) return send(res, 421, { error: "unexpected Host" });
    try {
      if (url.pathname === "/") return send(res, 302, "", "text/plain", { location: "/web/agent-atlas/index.html" });
      if (url.pathname === "/api/health") return send(res, 200, { ok: true, commandMode: "dry-run" });
      if (url.pathname === "/api/events") {
        // 204, not 404: "no live source" is a normal state, the page falls back to the fixture.
        if (!eventsPath) return send(res, 204, "");
        return send(res, 200, await readFile(eventsPath));
      }
      if (url.pathname === "/api/commands" && req.method === "GET") return send(res, 200, { mode: "dry-run", commands });
      if (url.pathname === "/api/command") {
        if (req.method !== "POST") return send(res, 405, { error: "POST only" });
        if (!sameOrigin(req)) return send(res, 403, { error: "cross-origin request refused" });
        if (!/^application\/json\b/.test(req.headers["content-type"] ?? "")) return send(res, 415, { error: "application/json only" });
        let cmd;
        try {
          cmd = await readJson(req);
        } catch (e) {
          return send(res, e.status ?? 400, { error: e.message }, undefined, e.status === 413 ? { connection: "close" } : {});
        }
        const ok = cmd && typeof cmd.agentId === "string" && typeof cmd.text === "string" && cmd.text.trim() && cmd.text.length <= 2000;
        if (!ok) return send(res, 400, { error: "agentId and a non-empty text (≤ 2000 chars) are required" });
        const str = (v, max) => (typeof v === "string" ? v.slice(0, max) : null);
        commands.unshift({
          id: str(cmd.id, 80),
          agentId: str(cmd.agentId, 200),
          callsign: str(cmd.callsign, 40),
          text: cmd.text,
          origin: str(cmd.origin, 20),
          terminal: str(cmd.terminal, 200),
          receivedAt: new Date().toISOString(),
        });
        commands.length = Math.min(commands.length, MAX_LOG);
        return send(res, 200, {
          delivered: false,
          simulated: true,
          channel: "dev-server-dry-run",
          detail: `Simulé par le serveur Atlas : rien n'a été envoyé à ${cmd.callsign ?? cmd.agentId}.`,
        });
      }

      if (req.method !== "GET" && req.method !== "HEAD") return send(res, 405, { error: "read-only" });
      const rel = resolveServed(url.pathname);
      if (!rel) return send(res, 404, { error: "not found" });
      const file = path.join(REPO_DIR, rel);
      const ext = path.extname(file);
      let body = await readFile(file);
      if (ext === ".ts") body = stripTs(body.toString("utf8"), url.pathname);
      return send(res, 200, body, TYPES[ext] ?? "application/octet-stream");
    } catch (e) {
      if (e && e.code === "ENOENT") return send(res, 404, { error: "not found" });
      console.error(`[atlas] ${req.method} ${url.pathname}:`, e);
      return send(res, 500, { error: String(e && e.message) });
    }
  });

  return new Promise((resolve) => {
    server.listen(port, host, () => {
      const addr = server.address();
      allowedHosts = new Set([`127.0.0.1:${addr.port}`, `localhost:${addr.port}`]);
      resolve({ server, port: addr.port, url: `http://${host}:${addr.port}`, commands, close: () => new Promise((r) => server.close(r)) });
    });
  });
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  const { url } = await startServer({ port: Number(process.env.PORT ?? 4410) });
  console.log(`Agent Atlas → ${url}/  (ordres en simulation uniquement)`);
  if (!process.env.ATLAS_EVENTS) console.log("Pas d'ATLAS_EVENTS : la carte affiche les données d'exemple (fixture).");
}
