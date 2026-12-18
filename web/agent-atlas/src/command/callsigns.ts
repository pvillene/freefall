import type { AgentNode } from "../../../../packages/agent-graph-contract/src/index.ts";

/**
 * Every agent gets a speakable callsign that is also its color: you see
 * "Jade" glowing on the map and you say "Jade, relance les tests".
 * Names are short, phonetically distinct in French, and free of accents so a
 * speech transcript can match them after normalization.
 */
export interface Callsign {
  /** Display name, e.g. "Jade" or "Jade 2" when the palette runs out. */
  name: string;
  /** Normalized key the parser matches against ("jade", "jade 2"). */
  key: string;
  /** Main hue of the orb. */
  color: string;
  /** Secondary hue for the orb's inner gradient. */
  accent: string;
}

export const PALETTE: readonly { name: string; color: string; accent: string }[] = [
  { name: "Azur", color: "#4fa3ff", accent: "#9fd0ff" },
  { name: "Corail", color: "#ff7a66", accent: "#ffc2a8" },
  { name: "Jade", color: "#34d399", accent: "#a7f3d0" },
  { name: "Ambre", color: "#ffb547", accent: "#ffe2a8" },
  { name: "Lilas", color: "#b794f6", accent: "#e2d4ff" },
  { name: "Lagon", color: "#22d3ee", accent: "#a5f3fc" },
  { name: "Rubis", color: "#f25c8a", accent: "#ffb3cb" },
  { name: "Citron", color: "#e8e45a", accent: "#fbf8b0" },
  { name: "Cobalt", color: "#5b7cfa", accent: "#b4c3ff" },
  { name: "Orchidee", color: "#e879f9", accent: "#f8c7ff" },
  { name: "Cuivre", color: "#d9895b", accent: "#f3c9a8" },
  { name: "Sauge", color: "#9bc59d", accent: "#d6ead6" },
  { name: "Glacier", color: "#a5d8ff", accent: "#e3f2ff" },
  { name: "Prune", color: "#9d6bcb", accent: "#d5bdf0" },
  { name: "Menthe", color: "#6ee7c8", accent: "#c8fbe9" },
  { name: "Safran", color: "#f4c430", accent: "#fbe7a1" },
];

/** Lowercase, strip accents and punctuation, collapse spaces. */
export function normalize(text: string): string {
  return text
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9\s]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

function hash(s: string): number {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) h = Math.imul(h ^ s.charCodeAt(i), 16777619);
  return h >>> 0;
}

/**
 * Deterministic, unique callsigns for a set of agents. Agents are processed in
 * id order and each starts at the palette slot its id hashes to, probing for a
 * free one, so the same log always yields the same names. Past 16 agents a
 * number is appended ("Jade 2").
 */
export function assignCallsigns(agents: readonly Pick<AgentNode, "id">[]): Map<string, Callsign> {
  const out = new Map<string, Callsign>();
  const used = new Set<string>();
  const ids = [...new Set(agents.map((a) => a.id))].sort();
  for (const id of ids) {
    const start = hash(id) % PALETTE.length;
    for (let round = 1; ; round++) {
      let picked: Callsign | null = null;
      for (let k = 0; k < PALETTE.length && !picked; k++) {
        const p = PALETTE[(start + k) % PALETTE.length]!;
        const name = round === 1 ? p.name : `${p.name} ${round}`;
        const key = normalize(name);
        if (!used.has(key)) picked = { name, key, color: p.color, accent: p.accent };
      }
      if (picked) {
        used.add(picked.key);
        out.set(id, picked);
        break;
      }
    }
  }
  return out;
}
