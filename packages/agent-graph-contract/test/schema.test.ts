import { describe, expect, it } from "vitest";
import schema from "../schema/agent-graph-events.v0.schema.json" with { type: "json" };
import { AGENT_STATUSES, TASK_STATUSES } from "../src/index.ts";

// Keeps the language-neutral JSON Schema and the TS validator in step.
describe("JSON Schema", () => {
  it("lists the same statuses as the validator", () => {
    expect(schema.$defs.agentStatus.enum).toEqual([...AGENT_STATUSES]);
    expect(schema.$defs.taskStatus.enum).toEqual([...TASK_STATUSES]);
  });
  it("covers the same event types as the validator", () => {
    const types = schema.$defs.event.oneOf.map((o) => o.properties.type.const).sort();
    expect(types).toEqual([
      "agent.heartbeat", "agent.started", "agent.status",
      "project.declared", "task.created", "task.progress", "task.status",
    ]);
  });
});
