import {
  CONTRACT_VERSION,
  type AgentGraphEvent,
  type AgentGraphSnapshot,
  type AgentNode,
  type DerivationIssue,
  type EventLog,
  type Freshness,
  type ProjectNode,
  type TaskNode,
} from "./types.ts";

export interface DeriveOptions {
  /** Instant the snapshot is computed for. Defaults to the latest event time. */
  asOf?: string;
  /** An active agent with no event for this long is `stale`. Default 5 min. */
  staleAfterMs?: number;
}

const ACTIVE = new Set(["starting", "running", "waiting_input"]);
export const UNKNOWN_PROJECT_ID = "unknown-project";
const UNKNOWN_AGENT: AgentNode = {
  id: "",
  projectId: UNKNOWN_PROJECT_ID,
  label: "",
  runtime: null,
  parentAgentId: null,
  status: "unknown",
  freshness: "unknown",
  lastEventAt: null,
  note: null,
  sessionId: null,
  worktree: null,
  terminal: null,
  inferred: true,
};
const DEFAULT_STALE_MS = 5 * 60_000;

/** Stable order: by time, then seq, then original index. Events are never mutated. */
export function orderEvents(events: readonly AgentGraphEvent[]): AgentGraphEvent[] {
  return events
    .map((e, i) => ({ e, i, t: Date.parse(e.at) }))
    .sort((a, b) => a.t - b.t || (a.e.seq ?? 0) - (b.e.seq ?? 0) || a.i - b.i)
    .map((x) => x.e);
}

/**
 * Pure reducer: event log -> snapshot. Never invents a known state:
 *  - an agent or project referenced but never declared is `inferred`, status `unknown`;
 *  - a task without progress events has `progress: null`;
 *  - an active agent whose last event is older than `staleAfterMs` keeps its
 *    last status but is marked `stale` (the viewer says "last seen …").
 */
export function deriveSnapshot(log: EventLog, opts: DeriveOptions = {}): AgentGraphSnapshot {
  const events = orderEvents(log.events);
  const projects = new Map<string, ProjectNode>();
  const agents = new Map<string, AgentNode>();
  const tasks = new Map<string, TaskNode>();
  const issues: DerivationIssue[] = [];
  const indexOf = new Map(log.events.map((e, i) => [e, i]));
  const issue = (e: AgentGraphEvent, message: string) =>
    issues.push({ index: indexOf.get(e) ?? -1, message });

  const project = (id: string): ProjectNode => {
    let p = projects.get(id);
    if (!p) projects.set(id, (p = { id, name: id, inferred: true }));
    return p;
  };
  const agent = (id: string, e: AgentGraphEvent): AgentNode => {
    let a = agents.get(id);
    if (!a) {
      issue(e, `agent ${id} referenced before agent.started`);
      a = { ...UNKNOWN_AGENT, id, label: id };
      project(a.projectId);
      agents.set(id, a);
    }
    return a;
  };
  const touch = (a: AgentNode, at: string) => {
    a.lastEventAt = at;
  };
  const task = (id: string, e: AgentGraphEvent): TaskNode | undefined => {
    const t = tasks.get(id);
    if (!t) issue(e, `task ${id} referenced before task.created; event ignored`);
    return t;
  };

  for (const e of events) {
    switch (e.type) {
      case "project.declared": {
        const p = project(e.projectId);
        p.name = e.name;
        p.inferred = false;
        break;
      }
      case "agent.started": {
        // A restart replaces the agent: session, worktree and terminal are the
        // new start's (null if it omits them), never carried over from before.
        project(e.projectId);
        const prev = agents.get(e.agentId);
        agents.set(e.agentId, {
          id: e.agentId,
          projectId: e.projectId,
          label: e.label,
          runtime: e.runtime ?? null,
          parentAgentId: e.parentAgentId ?? null,
          status: "starting",
          freshness: "unknown",
          lastEventAt: e.at,
          note: null,
          sessionId: e.sessionId ?? null,
          worktree: e.worktree ? { path: e.worktree.path, branch: e.worktree.branch ?? null } : null,
          terminal: e.terminal ?? null,
          inferred: false,
        });
        if (prev && !prev.inferred) issue(e, `agent ${e.agentId} started twice; restarted`);
        break;
      }
      case "agent.worktree": {
        // Where the agent works is not a sign that it is alive: no touch(),
        // so attaching a worktree cannot turn a stale agent live.
        agent(e.agentId, e).worktree = { path: e.worktree.path, branch: e.worktree.branch ?? null };
        break;
      }
      case "agent.heartbeat":
        touch(agent(e.agentId, e), e.at);
        break;
      case "agent.status": {
        const a = agent(e.agentId, e);
        a.status = e.status;
        a.note = e.note ?? null;
        touch(a, e.at);
        break;
      }
      case "task.created": {
        const a = agent(e.agentId, e);
        touch(a, e.at);
        tasks.set(e.taskId, {
          id: e.taskId,
          agentId: e.agentId,
          title: e.title,
          status: "queued",
          progress: null,
          updatedAt: e.at,
          note: null,
          inferred: false,
        });
        break;
      }
      case "task.progress": {
        const t = task(e.taskId, e);
        if (!t) break;
        t.progress = e.total > 0 ? { done: e.done, total: e.total, ratio: e.done / e.total } : null;
        t.updatedAt = e.at;
        if (t.status === "queued") t.status = "running";
        const a = agents.get(t.agentId);
        if (a) touch(a, e.at);
        break;
      }
      case "task.status": {
        const t = task(e.taskId, e);
        if (!t) break;
        t.status = e.status;
        t.note = e.note ?? null;
        t.updatedAt = e.at;
        const a = agents.get(t.agentId);
        if (a) touch(a, e.at);
        break;
      }
    }
  }

  const last = events.at(-1);
  const asOf = opts.asOf ?? last?.at ?? new Date(0).toISOString();
  const now = Date.parse(asOf);
  const staleMs = opts.staleAfterMs ?? DEFAULT_STALE_MS;
  // A sub-agent whose parent never started keeps the link; the parent is inferred, status unknown.
  const edges: AgentGraphSnapshot["edges"] = [];
  for (const a of [...agents.values()]) {
    if (!a.parentAgentId) continue;
    if (!agents.has(a.parentAgentId)) {
      issues.push({ index: -1, message: `parent ${a.parentAgentId} of ${a.id} never started` });
      agents.set(a.parentAgentId, {
        ...UNKNOWN_AGENT,
        id: a.parentAgentId,
        label: a.parentAgentId,
        projectId: a.projectId,
      });
    }
    edges.push({ from: a.parentAgentId, to: a.id, kind: "spawned" });
  }
  for (const a of agents.values()) a.freshness = freshness(a, now, staleMs);

  return {
    contract: CONTRACT_VERSION,
    source: log.source,
    asOf,
    projects: [...projects.values()],
    agents: [...agents.values()],
    tasks: [...tasks.values()],
    edges,
    issues,
  };
}

function freshness(a: AgentNode, now: number, staleMs: number): Freshness {
  if (!a.lastEventAt || a.inferred) return "unknown";
  if (!ACTIVE.has(a.status)) return "live";
  return now - Date.parse(a.lastEventAt) > staleMs ? "stale" : "live";
}
