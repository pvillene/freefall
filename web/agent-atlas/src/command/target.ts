import type { AgentNode } from "../../../../packages/agent-graph-contract/src/index.ts";
import { normalize, type Callsign } from "./callsigns.ts";

/**
 * Turns "Jade, relance les tests" into a target agent and an order.
 *
 * Rule: never pick an agent silently. Only an exact callsign, or the agent
 * selected on the map when no name was said at all, targets directly.
 * Anything approximate (a misheard name, words of a label) becomes a
 * `suggest` the user must click, even with a single candidate; several
 * exact-looking matches are `ambiguous`; nothing is `none`. The order is the
 * text after the name, kept as said (only trimmed).
 */
export type Resolution =
  | { kind: "target"; agent: AgentNode; callsign: Callsign; order: string; via: "callsign" | "pinned" }
  | {
      kind: "ambiguous";
      /** approximate: heard something close to these names or labels; several: one word, several agents. */
      why: "approximate" | "several";
      candidates: { agent: AgentNode; callsign: Callsign }[];
      order: string;
      heard: string;
    }
  | { kind: "none"; order: string; heard: string };

export interface Roster {
  agents: readonly AgentNode[];
  callsigns: ReadonlyMap<string, Callsign>;
}

/** Words people say before a name: "dis à Jade", "agent Jade", "ok Jade". */
const LEAD_IN = /^(?:(?:ok|hey|eh|alors|bon)\s+)?(?:(?:dis|demande|ordonne|envoie)\s+(?:a|au|aux)\s+|(?:a|pour)\s+)?(?:l\s+)?(?:agent\s+)?/;

/** Words too common to identify an agent by its label. */
const STOP_WORDS = new Set(["les", "des", "une", "qui", "sur", "pour", "avec", "the", "and"]);

const NUMBER_WORDS: Record<string, string> = { un: "1", une: "1", deux: "2", trois: "3", quatre: "4", cinq: "5", six: "6", sept: "7", huit: "8", neuf: "9" };

function levenshtein(a: string, b: string): number {
  const d = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    let prev = d[0]!;
    d[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const tmp = d[j]!;
      d[j] = Math.min(d[j]! + 1, d[j - 1]! + 1, prev + (a[i - 1] === b[j - 1] ? 0 : 1));
      prev = tmp;
    }
  }
  return d[b.length]!;
}

/**
 * Splits the raw text into the part that names the agent and the order.
 * A separator ("," ":" "—") is the clearest signal; without one (voice
 * transcripts rarely have commas) the name is matched on the first words.
 */
function splitRaw(raw: string): { head: string | null; rest: string } {
  const m = raw.match(/^\s*([^,:;—–\n]{1,60})\s*[,:;—–]\s*([\s\S]*)$/);
  return m ? { head: m[1]!, rest: m[2]!.trim() } : { head: null, rest: raw.trim() };
}

/**
 * Removes the first `n` words of `raw` (as counted on the normalized text).
 * Words are split on whitespace and punctuation so "Jade." counts as one.
 */
function dropWords(raw: string, n: number): string {
  const parts = raw.trim().split(/\s+/);
  let dropped = 0;
  let i = 0;
  while (i < parts.length && dropped < n) {
    dropped += normalize(parts[i]!).split(" ").filter(Boolean).length || 0;
    i++;
  }
  return parts.slice(i).join(" ").replace(/^[\s,:;.—–-]+/, "").trim();
}

export function resolveTarget(text: string, roster: Roster, pinnedAgentId?: string | null): Resolution {
  const raw = text.trim();
  const entries = roster.agents
    .map((agent) => ({ agent, callsign: roster.callsigns.get(agent.id)! }))
    .filter((e) => e.callsign);

  const { head, rest } = splitRaw(raw);
  const leadInLen = (s: string) => (normalize(s).match(LEAD_IN)?.[0] ?? "").split(" ").filter(Boolean).length;
  const words = normalize(head ?? raw)
    .replace(LEAD_IN, "")
    .split(" ")
    .filter(Boolean)
    .map((w) => NUMBER_WORDS[w] ?? w);
  const orderAfter = (nameWords: number) =>
    head !== null ? rest : dropWords(raw, leadInLen(raw) + nameWords);

  // 1. Exact callsign, longest first so "jade 2" wins over "jade".
  for (const len of [2, 1]) {
    const key = words.slice(0, len).join(" ");
    const hit = entries.filter((e) => e.callsign.key === key);
    if (len === 1 && hit.length === 1) {
      // "jade" when "jade 2" also exists and the next word is not a number: still Jade.
      return { kind: "target", ...hit[0]!, order: orderAfter(1), via: "callsign" };
    }
    if (len === 2 && hit.length === 1 && /^\d+$/.test(words[1] ?? "")) {
      return { kind: "target", ...hit[0]!, order: orderAfter(2), via: "callsign" };
    }
  }

  // 2. Close spelling of a name (speech engines mishear): distance 1 on names of 5+ letters.
  const first = words[0] ?? "";
  if (first.length >= 4) {
    const near = entries.filter((e) => {
      const base = e.callsign.key.split(" ")[0]!;
      return base.length >= 5 && levenshtein(first, base) === 1;
    });
    // Never auto-targets: "sauve les changements" is one letter from "Sauge".
    if (near.length) return { kind: "ambiguous", why: "approximate", candidates: near, order: orderAfter(1), heard: first };
  }

  // 3. Whole words of the agent's label, only when the speaker clearly separated a name ("l'agent accessibilité, …").
  if (head !== null && words.length > 0) {
    const significant = words.filter((w) => w.length >= 3 && !STOP_WORDS.has(w));
    const byLabel = entries.filter((e) => {
      const labelWords = new Set(normalize(e.agent.label).split(" "));
      return significant.length > 0 && significant.every((w) => labelWords.has(w));
    });
    if (byLabel.length)
      return { kind: "ambiguous", why: byLabel.length > 1 ? "several" : "approximate", candidates: byLabel, order: rest, heard: words.join(" ") };
    // A name was clearly given ("Zorg, …") and matched nobody: do not fall back on the selection.
    return { kind: "none", order: rest, heard: words.slice(0, 2).join(" ") };
  }

  // 4. No name at all, but the user selected an agent on the map: the whole text is the order.
  const pinned = pinnedAgentId ? entries.find((e) => e.agent.id === pinnedAgentId) : undefined;
  if (pinned) return { kind: "target", ...pinned, order: raw, via: "pinned" };

  return { kind: "none", order: raw, heard: words.slice(0, 2).join(" ") };
}

export type Addressability =
  | { ok: true; warning: string | null }
  | { ok: false; reason: string };

/** Whether an order to this agent makes sense at all, independent of the channel. */
export function addressability(agent: AgentNode): Addressability {
  if (agent.inferred) return { ok: false, reason: "Agent seulement déduit des événements : jamais vu démarrer, état inconnu." };
  if (agent.status === "done") return { ok: false, reason: "Agent terminé." };
  if (agent.status === "failed") return { ok: false, reason: "Agent en échec : sa session est arrêtée." };
  if (agent.status === "cancelled") return { ok: false, reason: "Agent annulé." };
  if (agent.status === "unknown") return { ok: false, reason: "État inconnu." };
  if (agent.status === "waiting_input") return { ok: true, warning: "L'agent attend une réponse : l'ordre sera lu comme cette réponse." };
  if (agent.freshness === "stale")
    return { ok: true, warning: "Session non reprise : plus aucun signe de vie, l'ordre risque de ne pas être lu." };
  return { ok: true, warning: null };
}
