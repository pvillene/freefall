import { CONTRACT_VERSION, type AgentGraphEvent, type EventLog } from "./types.ts";

/**
 * Dependency-free runtime validation of an `EventLog` coming from outside
 * (fixture file today, a real source later). Mirrors
 * `schema/agent-graph-events.v0.schema.json`; `test/schema.test.ts` keeps the
 * two in step on the fixtures.
 */

export const AGENT_STATUSES = [
  "starting",
  "running",
  "waiting_input",
  "idle",
  "done",
  "failed",
  "cancelled",
  "unknown",
] as const;

export const TASK_STATUSES = [
  "queued",
  "running",
  "waiting_input",
  "blocked",
  "done",
  "failed",
  "skipped",
  "cancelled",
  "unknown",
] as const;

export type ValidationResult =
  | { ok: true; log: EventLog }
  | { ok: false; errors: string[] };

const isObj = (v: unknown): v is Record<string, unknown> =>
  typeof v === "object" && v !== null && !Array.isArray(v);
const isStr = (v: unknown): v is string => typeof v === "string" && v.length > 0;
const isOptStr = (v: unknown) => v === undefined || isStr(v);
const isIso = (v: unknown) => isStr(v) && !Number.isNaN(Date.parse(v));
const isWorktree = (v: unknown) => isObj(v) && isStr(v.path) && isOptStr(v.branch);
const isOptWorktree = (v: unknown) => v === undefined || isWorktree(v);
const isCount = (v: unknown): v is number => Number.isInteger(v) && (v as number) >= 0;

function checkEvent(e: unknown, i: number, errors: string[]): e is AgentGraphEvent {
  const at = `events[${i}]`;
  if (!isObj(e)) return void errors.push(`${at}: not an object`), false;
  const before = errors.length;
  const need = (key: string, ok: (v: unknown) => boolean) => {
    if (!ok(e[key])) errors.push(`${at}.${key}: invalid or missing`);
  };
  need("at", isIso);
  if (e.seq !== undefined) need("seq", isCount);
  switch (e.type) {
    case "project.declared":
      need("projectId", isStr);
      need("name", isStr);
      break;
    case "agent.started":
      need("agentId", isStr);
      need("projectId", isStr);
      need("label", isStr);
      need("parentAgentId", isOptStr);
      need("runtime", isOptStr);
      need("sessionId", isOptStr);
      need("worktree", isOptWorktree);
      need("terminal", isOptStr);
      break;
    case "agent.worktree":
      need("agentId", isStr);
      need("worktree", isWorktree);
      break;
    case "agent.heartbeat":
      need("agentId", isStr);
      break;
    case "agent.status":
      need("agentId", isStr);
      need("status", (v) => (AGENT_STATUSES as readonly unknown[]).includes(v));
      need("note", isOptStr);
      break;
    case "task.created":
      need("taskId", isStr);
      need("agentId", isStr);
      need("title", isStr);
      break;
    case "task.progress":
      need("taskId", isStr);
      need("done", isCount);
      need("total", isCount);
      if (isCount(e.done) && isCount(e.total) && e.done > e.total)
        errors.push(`${at}: done > total`);
      break;
    case "task.status":
      need("taskId", isStr);
      need("status", (v) => (TASK_STATUSES as readonly unknown[]).includes(v));
      need("note", isOptStr);
      break;
    default:
      errors.push(`${at}.type: unknown event type ${JSON.stringify(e.type)}`);
  }
  return errors.length === before;
}

export function validateEventLog(input: unknown): ValidationResult {
  const errors: string[] = [];
  if (!isObj(input)) return { ok: false, errors: ["log: not an object"] };
  if (input.contract !== CONTRACT_VERSION)
    errors.push(`contract: expected ${CONTRACT_VERSION}, got ${JSON.stringify(input.contract)}`);
  const src = input.source;
  if (!isObj(src) || !isStr(src.kind) || !isStr(src.label) || typeof src.fixture !== "boolean")
    errors.push("source: needs kind, label and a boolean fixture flag");
  if (!Array.isArray(input.events)) errors.push("events: not an array");
  else input.events.forEach((e, i) => checkEvent(e, i, errors));
  return errors.length ? { ok: false, errors } : { ok: true, log: input as unknown as EventLog };
}
