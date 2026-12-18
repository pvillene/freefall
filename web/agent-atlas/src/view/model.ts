import type {
  AgentGraphSnapshot,
  AgentNode,
  TaskNode,
  TaskStatus,
} from "../../../../packages/agent-graph-contract/src/index.ts";
import { assignCallsigns, type Callsign } from "../command/callsigns.ts";

/**
 * Pure view model: everything the renderer needs, computed from a snapshot.
 * No DOM here so it is tested under node.
 */

export type Level = 0 | 1 | 2;
export const LEVEL_NAMES = ["Agents", "Tâches", "Détail"] as const;
/**
 * Scale at which tasks appear, then the todo list of the agent in focus.
 * Chosen from on-screen room: at 1.0 two neighbours on a ring are
 * AGENT_SPACING = 200px apart, enough for task satellites and their labels.
 */
export const LEVEL_THRESHOLDS = [1.0, 1.9] as const;

export function levelForScale(scale: number): Level {
  if (scale >= LEVEL_THRESHOLDS[1]) return 2;
  if (scale >= LEVEL_THRESHOLDS[0]) return 1;
  return 0;
}

/** A scale that lands in the middle of a level, used by the level buttons. */
export function scaleForLevel(level: Level): number {
  return [0.6, 1.3, 2.5][level]!;
}

/**
 * What a viewer must convey about an agent, as one word family. `tone` drives
 * the orb's look and motion; `label` is always shown as text too, so state
 * never relies on color or motion alone.
 */
export type Tone = "working" | "waiting" | "unresumed" | "paused" | "done" | "failed" | "unknown";

export interface StatusView {
  tone: Tone;
  label: string;
  /** Animated (pulse/blink) when motion is allowed. */
  animated: boolean;
}

export function agentStatusView(a: AgentNode): StatusView {
  if (a.inferred || a.status === "unknown") return { tone: "unknown", label: "inconnu", animated: false };
  // An agent waiting for a human is silent by design: the contract marks it
  // stale after a while, but "waiting for you" is the more useful truth.
  if (a.status === "waiting_input") return { tone: "waiting", label: "attend une réponse", animated: true };
  if (a.freshness === "stale") return { tone: "unresumed", label: "session non reprise", animated: false };
  switch (a.status) {
    case "starting":
      return { tone: "working", label: "démarre", animated: true };
    case "running":
      return { tone: "working", label: "travaille", animated: true };
    case "idle":
      return { tone: "paused", label: "en pause", animated: false };
    case "done":
      return { tone: "done", label: "terminé", animated: false };
    case "failed":
      return { tone: "failed", label: "en échec", animated: false };
    case "cancelled":
      return { tone: "done", label: "annulé", animated: false };
    default:
      return { tone: "unknown", label: "inconnu", animated: false };
  }
}

export const TASK_LABELS: Record<TaskStatus, string> = {
  queued: "à faire",
  running: "en cours",
  waiting_input: "attend une réponse",
  blocked: "bloquée",
  done: "faite",
  failed: "échouée",
  skipped: "sautée",
  cancelled: "annulée",
  unknown: "inconnue",
};

/** Todo order: what is moving first, then what is next, then what is closed. */
const TASK_RANK: Record<TaskStatus, number> = {
  running: 0,
  waiting_input: 1,
  blocked: 2,
  queued: 3,
  unknown: 4,
  failed: 5,
  done: 6,
  skipped: 7,
  cancelled: 8,
};
export const isOpenTask = (t: TaskNode) => TASK_RANK[t.status] <= 4;
export const isActiveTask = (t: TaskNode) => TASK_RANK[t.status] <= 2;

export function todoOrder(tasks: readonly TaskNode[]): TaskNode[] {
  return [...tasks].sort((a, b) => TASK_RANK[a.status] - TASK_RANK[b.status] || (a.updatedAt ?? "").localeCompare(b.updatedAt ?? ""));
}

export interface Vec {
  x: number;
  y: number;
}

export interface AgentPlace extends Vec {
  agent: AgentNode;
  callsign: Callsign;
  status: StatusView;
  tasks: TaskNode[];
  /** Ring index: 0 for agents spawned by nobody in the project, 1 for sub-agents. */
  ring: number;
  /** Angle around the project center, used to fan tasks outward. */
  angle: number;
}

export interface ProjectPlace extends Vec {
  id: string;
  name: string;
  inferred: boolean;
  radius: number;
  agents: AgentPlace[];
}

export interface WorktreeGroup {
  path: string;
  name: string;
  branches: string[];
  agentIds: string[];
}

/** Last path segment, the name people use for a worktree. */
export const worktreeName = (path: string) => path.split("/").filter(Boolean).at(-1) ?? path;

export interface AtlasModel {
  snapshot: AgentGraphSnapshot;
  projects: ProjectPlace[];
  agents: Map<string, AgentPlace>;
  worktrees: WorktreeGroup[];
  callsigns: Map<string, Callsign>;
  bounds: { minX: number; minY: number; maxX: number; maxY: number };
}

/** World units between two agents on a ring, and around/between project halos. */
const AGENT_SPACING = 200;
const RING_MIN = 130;
const PROJECT_PADDING = 110;
const PROJECT_MIN_RADIUS = 150;
const PROJECT_GAP = 120;

export function buildModel(snapshot: AgentGraphSnapshot): AtlasModel {
  const callsigns = assignCallsigns(snapshot.agents);
  const tasksByAgent = new Map<string, TaskNode[]>();
  for (const t of snapshot.tasks) tasksByAgent.set(t.agentId, [...(tasksByAgent.get(t.agentId) ?? []), t]);

  const projectIds = [...new Set([...snapshot.projects.map((p) => p.id), ...snapshot.agents.map((a) => a.projectId)])];
  const agents = new Map<string, AgentPlace>();

  // 1. Each project is a ring of its agents, in tree order (a sub-agent sits
  //    right after its parent), so spawn links stay short arcs on the ring.
  const rings = projectIds.map((pid) => {
    const members = snapshot.agents.filter((a) => a.projectId === pid).sort((a, b) => a.id.localeCompare(b.id));
    const inProject = new Set(members.map((a) => a.id));
    const ordered: { agent: AgentNode; depth: number }[] = [];
    const visit = (a: AgentNode, depth: number) => {
      ordered.push({ agent: a, depth });
      for (const c of members) if (c.parentAgentId === a.id && !ordered.some((o) => o.agent === c)) visit(c, depth + 1);
    };
    for (const a of members) if (!a.parentAgentId || !inProject.has(a.parentAgentId)) visit(a, 0);
    for (const a of members) if (!ordered.some((o) => o.agent === a)) visit(a, 0); // spawn cycles: never drop an agent
    const ringR = ordered.length <= 1 ? 0 : Math.max(RING_MIN, (ordered.length * AGENT_SPACING) / (2 * Math.PI));
    return { pid, ordered, ringR, radius: Math.max(PROJECT_MIN_RADIUS, ringR + PROJECT_PADDING) };
  });

  // 2. Projects on a staggered grid sized by the largest ring, so halos never overlap.
  const cols = Math.max(1, Math.ceil(Math.sqrt(projectIds.length)));
  const rows = Math.ceil(projectIds.length / cols);
  const cell = 2 * Math.max(...rings.map((r) => r.radius), PROJECT_MIN_RADIUS) + PROJECT_GAP;
  const projects = rings.map(({ pid, ordered, ringR, radius }, i) => {
    const meta = snapshot.projects.find((p) => p.id === pid);
    const col = i % cols;
    const row = Math.floor(i / cols);
    // Odd rows shift half a cell: the map reads as a constellation, not a table.
    const shift = rows > 1 && row % 2 ? cell / 2 : 0;
    const cx = (col - (cols - 1) / 2) * cell + shift - (rows > 1 ? cell / 4 : 0);
    const cy = (row - (rows - 1) / 2) * cell * 0.88;
    const places = ordered.map(({ agent, depth }, k) => {
      const angle = -Math.PI / 2 + (k * 2 * Math.PI) / Math.max(1, ordered.length);
      const p: AgentPlace = {
        agent,
        callsign: callsigns.get(agent.id)!,
        status: agentStatusView(agent),
        tasks: todoOrder(tasksByAgent.get(agent.id) ?? []),
        ring: depth,
        angle,
        x: cx + Math.cos(angle) * ringR,
        y: cy + Math.sin(angle) * ringR,
      };
      agents.set(agent.id, p);
      return p;
    });
    return { id: pid, name: meta?.name ?? pid, inferred: meta?.inferred ?? true, radius, x: cx, y: cy, agents: places };
  });

  const byPath = new Map<string, WorktreeGroup>();
  for (const a of snapshot.agents) {
    if (!a.worktree) continue;
    const g = byPath.get(a.worktree.path) ?? {
      path: a.worktree.path,
      name: worktreeName(a.worktree.path),
      branches: [],
      agentIds: [],
    };
    g.agentIds.push(a.id);
    if (a.worktree.branch && !g.branches.includes(a.worktree.branch)) g.branches.push(a.worktree.branch);
    byPath.set(a.worktree.path, g);
  }

  const xs = projects.flatMap((p) => [p.x - p.radius, p.x + p.radius]);
  const ys = projects.flatMap((p) => [p.y - p.radius, p.y + p.radius]);
  return {
    snapshot,
    projects,
    agents,
    worktrees: [...byPath.values()],
    callsigns,
    bounds: { minX: Math.min(0, ...xs), minY: Math.min(0, ...ys), maxX: Math.max(0, ...xs), maxY: Math.max(0, ...ys) },
  };
}

/** Other agents in the same worktree; empty when unknown or alone. */
export function coTenants(model: AtlasModel, agentId: string): string[] {
  const a = model.agents.get(agentId)?.agent;
  if (!a?.worktree) return [];
  return model.worktrees.find((w) => w.path === a.worktree!.path)?.agentIds.filter((id) => id !== agentId) ?? [];
}

export type SessionGroupKey = "working" | "waiting" | "unresumed" | "paused" | "closed" | "unknown";
export const SESSION_GROUPS: { key: SessionGroupKey; title: string }[] = [
  { key: "working", title: "Agents qui tournent" },
  { key: "waiting", title: "En attente d'une réponse" },
  { key: "unresumed", title: "Sessions non reprises" },
  { key: "paused", title: "En pause" },
  { key: "closed", title: "Terminées ou en échec" },
  { key: "unknown", title: "État inconnu" },
];

export function sessionGroup(tone: Tone): SessionGroupKey {
  if (tone === "done" || tone === "failed") return "closed";
  return tone === "working" ? "working" : tone;
}

export function countsByTone(model: AtlasModel): Record<Tone, number> {
  const c: Record<Tone, number> = { working: 0, waiting: 0, unresumed: 0, paused: 0, done: 0, failed: 0, unknown: 0 };
  for (const p of model.agents.values()) c[p.status.tone]++;
  return c;
}

/** "il y a 23 min" relative to the snapshot instant, never to the wall clock. */
export function ago(at: string | null, asOf: string): string {
  if (!at) return "jamais";
  const s = Math.max(0, Math.round((Date.parse(asOf) - Date.parse(at)) / 1000));
  if (s < 60) return "à l'instant";
  const m = Math.round(s / 60);
  if (m < 60) return `il y a ${m} min`;
  const h = Math.floor(m / 60);
  if (h < 48) return `il y a ${h} h ${String(m % 60).padStart(2, "0")}`;
  return `il y a ${Math.floor(h / 24)} j`;
}
