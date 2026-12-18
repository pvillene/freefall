import {
  deriveSnapshot,
  validateEventLog,
  type AgentGraphSnapshot,
} from "../../../../packages/agent-graph-contract/src/index.ts";

/**
 * Where the map's data comes from, in this order:
 *  1. `?events=<url>`: an explicit event log URL;
 *  2. `/api/events`: what the dev server exposes when started with
 *     ATLAS_EVENTS=<file> (a real source writing contract events);
 *  3. the bundled fixture, which is synthetic and says so.
 * The label shown to the user always comes from the log's own `source`
 * block, so sample data can never pass for real data.
 */
export const FIXTURE_URL = new URL("../../../../packages/agent-graph-contract/fixtures/fixture-multi-project.events.json", import.meta.url).href;

export interface Loaded {
  snapshot: AgentGraphSnapshot;
  from: string;
  /** Re-fetch periodically: true for live sources, false for the static fixture. */
  poll: boolean;
}

export class SourceError extends Error {
  readonly details: string[];
  constructor(message: string, details: string[] = []) {
    super(message);
    this.details = details;
  }
}

async function fetchLog(url: string, fetchImpl: typeof fetch): Promise<unknown | null> {
  const res = await fetchImpl(url, { cache: "no-store" });
  if (res.status === 404 || res.status === 204) return null;
  if (!res.ok) throw new SourceError(`${url} : HTTP ${res.status}`);
  return res.json();
}

export async function loadSnapshot(search: string, fetchImpl: typeof fetch = fetch, opts: { api: boolean } = { api: true }): Promise<Loaded> {
  const explicit = new URLSearchParams(search).get("events");
  const tries: { url: string; poll: boolean }[] = explicit
    ? [{ url: explicit, poll: true }]
    : [...(opts.api ? [{ url: "/api/events", poll: true }] : []), { url: FIXTURE_URL, poll: false }];
  for (const t of tries) {
    let raw: unknown | null;
    try {
      raw = await fetchLog(t.url, fetchImpl);
    } catch (e) {
      // A static host has no /api: fall through to the fixture; an explicit URL must work.
      if (explicit || t.url !== "/api/events") throw e;
      continue;
    }
    if (raw === null) {
      if (explicit) throw new SourceError(`${t.url} : introuvable`);
      continue;
    }
    const v = validateEventLog(raw);
    if (!v.ok) throw new SourceError(`Journal d'événements invalide (${t.url})`, v.errors.slice(0, 8));
    return { snapshot: deriveSnapshot(v.log), from: t.url, poll: t.poll };
  }
  throw new SourceError("Aucune source de données trouvée.");
}
