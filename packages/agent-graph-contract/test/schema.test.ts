import assert from "node:assert/strict";
import { describe, it } from "node:test";
import schema from "../schema/agent-graph-events.v0.schema.json" with { type: "json" };
import { AGENT_STATUSES, TASK_STATUSES } from "../src/index.ts";

// Keeps the language-neutral JSON Schema and the TS validator in step.
describe("JSON Schema", () => {
  it("lists the same statuses as the validator", () => {
    assert.deepEqual(schema.$defs.agentStatus.enum, [...AGENT_STATUSES]);
    assert.deepEqual(schema.$defs.taskStatus.enum, [...TASK_STATUSES]);
  });
  it("covers the same event types as the validator", () => {
    const types = schema.$defs.event.oneOf.map((o) => o.properties.type.const).sort();
    assert.deepEqual(types, [
      "agent.heartbeat", "agent.started", "agent.status", "agent.worktree",
      "project.declared", "task.created", "task.progress", "task.status",
    ]);
  });
});
