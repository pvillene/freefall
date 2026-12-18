/**
 * Agent graph contract, version 0 (draft).
 *
 * Two layers, deliberately separate:
 *  1. Events (`AgentGraphEvent`): what a source observed. Append-only, each one
 *     timestamped. This is the wire contract a real source (Orca, the brain,
 *     a log file) will have to produce later.
 *  2. Snapshot (`AgentGraphSnapshot`): what a viewer draws. Always *derived*
 *     from events by `deriveSnapshot`, never sent by a source directly, so a
 *     viewer can never show a state that no event supports.
 *
 * Missing information is explicit: `"unknown"` statuses, `null` progress,
 * `inferred: true` for entities only referenced by other events. A viewer must
 * render those as unknown, never as 0 % or as "idle".
 */

export const CONTRACT_VERSION = "agent-graph/v0" as const;

/** Where the events came from. `fixture: true` must be shown to the user. */
export interface SourceInfo {
  kind: "fixture" | "orca" | "freefall-brain" | "file" | (string & {});
  label: string;
  fixture: boolean;
}

export type AgentStatus =
  | "starting"
  | "running"
  | "waiting_input"
  | "idle"
  | "done"
  | "failed"
  | "cancelled"
  | "unknown";

export type TaskStatus =
  | "queued"
  | "running"
  | "waiting_input"
  | "blocked"
  | "done"
  | "failed"
  | "skipped"
  | "cancelled"
  | "unknown";

/** live: recent event; stale: last event older than `staleAfterMs`; unknown: no timestamped event. */
export type Freshness = "live" | "stale" | "unknown";

/**
 * The checkout an agent works in. Several agents may share one worktree;
 * nothing in the contract assumes one agent per worktree.
 */
export interface WorktreeRef {
  /** Absolute path as the source reports it. Compared verbatim, never normalized. */
  path: string;
  branch?: string;
}

interface EventBase {
  /** ISO-8601 timestamp of the observation. */
  at: string;
  /** Monotonic per source when available; used to order events with equal `at`. */
  seq?: number;
}

export type AgentGraphEvent =
  | (EventBase & { type: "project.declared"; projectId: string; name: string })
  | (EventBase & {
      type: "agent.started";
      agentId: string;
      projectId: string;
      label: string;
      /** The agent that spawned this one; makes it a sub-agent. */
      parentAgentId?: string;
      runtime?: string;
      /** The resumable session this agent runs in (e.g. a Claude/Codex session id). */
      sessionId?: string;
      worktree?: WorktreeRef;
      /**
       * Opaque handle of the terminal the agent runs in, as the source names
       * it (e.g. an Orca terminal handle). Needed to address an order to it.
       */
      terminal?: string;
    })
  /** Attaches (or moves) an agent to a worktree once the source learns it. */
  | (EventBase & { type: "agent.worktree"; agentId: string; worktree: WorktreeRef })
  | (EventBase & { type: "agent.heartbeat"; agentId: string })
  | (EventBase & { type: "agent.status"; agentId: string; status: AgentStatus; note?: string })
  | (EventBase & { type: "task.created"; taskId: string; agentId: string; title: string })
  | (EventBase & {
      type: "task.progress";
      taskId: string;
      /** Both required together; a source that cannot count sends no progress. */
      done: number;
      total: number;
    })
  | (EventBase & { type: "task.status"; taskId: string; status: TaskStatus; note?: string });

export type AgentGraphEventType = AgentGraphEvent["type"];

export interface EventLog {
  contract: typeof CONTRACT_VERSION;
  source: SourceInfo;
  events: AgentGraphEvent[];
}

export interface ProjectNode {
  id: string;
  name: string;
  /** Declared by a `project.declared` event, or only referenced by an agent. */
  inferred: boolean;
}

export interface AgentNode {
  id: string;
  projectId: string;
  label: string;
  runtime: string | null;
  parentAgentId: string | null;
  status: AgentStatus;
  freshness: Freshness;
  lastEventAt: string | null;
  note: string | null;
  /** null = the source never said which session; never guessed. */
  sessionId: string | null;
  /** null = unknown worktree. Several agents can point at the same path. */
  worktree: { path: string; branch: string | null } | null;
  /** null = no known terminal, so no order can be addressed to it. */
  terminal: string | null;
  /** Referenced (e.g. by a task) but never started by an event. */
  inferred: boolean;
}

export interface Progress {
  done: number;
  total: number;
  /** 0..1 */
  ratio: number;
}

export interface TaskNode {
  id: string;
  agentId: string;
  title: string;
  status: TaskStatus;
  /** null = the source never reported progress. Never render as 0 %. */
  progress: Progress | null;
  updatedAt: string | null;
  note: string | null;
  inferred: boolean;
}

export interface Edge {
  from: string;
  to: string;
  kind: "spawned";
}

export interface DerivationIssue {
  index: number;
  message: string;
}

export interface AgentGraphSnapshot {
  contract: typeof CONTRACT_VERSION;
  source: SourceInfo;
  /** Instant the snapshot was computed for (freshness is relative to it). */
  asOf: string;
  projects: ProjectNode[];
  agents: AgentNode[];
  tasks: TaskNode[];
  edges: Edge[];
  /** Events that were ignored or referenced unknown entities. */
  issues: DerivationIssue[];
}
