// Shared by serve.mjs and build.mjs. Zero dependencies: TypeScript is stripped
// with node:module's stripTypeScriptTypes (Node >= 22.13; the contract only
// uses erasable syntax, enforced by `erasableSyntaxOnly` in both tsconfigs).
import { stripTypeScriptTypes } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const ATLAS_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const REPO_DIR = path.resolve(ATLAS_DIR, "../..");

/**
 * URL paths mirror the repo layout so relative imports between the viewer and
 * the contract package resolve the same way in Node, in the browser and in
 * dist/. Only these prefixes are ever served.
 */
export const SERVED = [
  "web/agent-atlas/index.html",
  "web/agent-atlas/styles/",
  "web/agent-atlas/src/",
  "packages/agent-graph-contract/src/",
  "packages/agent-graph-contract/fixtures/",
  "packages/agent-graph-contract/schema/",
];

/** Repo-relative path for a URL path, or null when it is outside SERVED. */
export function resolveServed(urlPath) {
  let rel;
  try {
    rel = decodeURIComponent(urlPath).replace(/^\/+/, "");
  } catch {
    return null;
  }
  const norm = path.posix.normalize(rel);
  if (norm.startsWith("..") || norm.includes("\0")) return null;
  const ok = SERVED.some((p) => (p.endsWith("/") ? norm.startsWith(p) : norm === p));
  return ok ? norm : null;
}

export const TYPES = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".ts": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
};

export function stripTs(source, file) {
  return stripTypeScriptTypes(source, { mode: "strip", sourceUrl: file });
}
