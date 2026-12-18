// Static build into web/agent-atlas/dist/, mirroring the repo layout.
// .ts files become .js (types stripped, import specifiers rewritten), so any
// static file host can serve it. Without the dev server, orders stay in the
// page (in-browser dry-run channel) and the map shows the bundled fixture.
import { mkdir, readdir, readFile, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { ATLAS_DIR, REPO_DIR, SERVED, stripTs } from "./lib.mjs";

const DIST = path.join(ATLAS_DIR, "dist");

async function* walk(dir) {
  for (const e of await readdir(dir, { withFileTypes: true })) {
    if (e.name.startsWith(".")) continue; // tool state (.omc, .DS_Store) is never part of the app
    const p = path.join(dir, e.name);
    if (e.isDirectory()) yield* walk(p);
    else yield p;
  }
}

const toJsSpecifiers = (code) => code.replace(/(\bfrom\s*["']|\bimport\s*\(\s*["']|\bimport\s+["'])(\.{1,2}\/[^"']+)\.ts(["'])/g, "$1$2.js$3");

await rm(DIST, { recursive: true, force: true });
let count = 0;
for (const entry of SERVED) {
  const abs = path.join(REPO_DIR, entry);
  const files = entry.endsWith("/") ? walk(abs) : (async function* () { yield abs; })();
  for await (const file of files) {
    const rel = path.relative(REPO_DIR, file);
    let out = path.join(DIST, rel);
    let body = await readFile(file);
    if (file.endsWith(".ts")) {
      body = toJsSpecifiers(stripTs(body.toString("utf8"), rel));
      out = out.replace(/\.ts$/, ".js");
    } else if (file.endsWith(".html")) {
      // The meta tag tells main.ts there is no dev server: no /api probes, in-page dry run.
      body = body
        .toString("utf8")
        .replace(/src="\.\/src\/main\.ts"/, 'src="./src/main.js"')
        .replace("<head>", '<head>\n    <meta name="atlas-build" content="static" />');
    }
    await mkdir(path.dirname(out), { recursive: true });
    await writeFile(out, body);
    count++;
  }
}
await writeFile(path.join(DIST, "index.html"), '<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="0; url=web/agent-atlas/index.html"><a href="web/agent-atlas/index.html">Agent Atlas</a>\n');
console.log(`dist/: ${count + 1} fichiers`);
