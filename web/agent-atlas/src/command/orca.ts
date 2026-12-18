import type { AgentCommand, CommandChannel } from "./channel.ts";

/**
 * Adapter towards Orca, NOT wired anywhere by default.
 *
 * It maps an order onto the Orca CLI form documented by `orca skills get
 * orca-cli`: `orca terminal send --terminal <handle> --text <order> --enter --json`.
 * The process runner is injected: tests pass a fake, and nothing in Atlas
 * passes a real one yet. Wiring it means choosing who runs it (the dev
 * server, an Orca plugin, an MCP tool), and testing against a throwaway
 * terminal first — see README "Ce qui reste à brancher".
 *
 * Known gaps, checked in the Orca guide, not solved here:
 *  - the contract's `terminal` must be a real Orca handle; Orca warns that
 *    `agentIdentity` is only the agent type, so the handle has to come from
 *    `worktree ps` (paneKey) joined to `terminal list`;
 *  - Orca refuses text+Enter while the agent shows a permission menu
 *    (`agent_prompt_blocked`); that error is surfaced, never retried.
 */
export type Exec = (bin: string, argv: string[]) => Promise<{ code: number; stdout: string; stderr: string }>;

export function buildOrcaSendArgv(cmd: Pick<AgentCommand, "terminal" | "text">): string[] | { error: string } {
  if (!cmd.terminal) return { error: "Aucun terminal connu pour cet agent : l'ordre ne peut pas être adressé." };
  if (!cmd.text) return { error: "Ordre vide." };
  return ["terminal", "send", "--terminal", cmd.terminal, "--text", cmd.text, "--enter", "--json"];
}

export function createOrcaCliChannel(opts: { exec: Exec; bin?: string }): CommandChannel {
  const bin = opts.bin ?? "orca";
  return {
    id: "orca-cli",
    label: "Orca (terminal send)",
    simulated: false,
    async send(cmd) {
      const argv = buildOrcaSendArgv(cmd);
      if (!Array.isArray(argv)) return { delivered: false, simulated: false, channel: "orca-cli", detail: argv.error };
      const r = await opts.exec(bin, argv);
      if (r.code !== 0) {
        const blocked = /agent_prompt_blocked/.test(r.stdout + r.stderr);
        return {
          delivered: false,
          simulated: false,
          channel: "orca-cli",
          detail: blocked ? "L'agent affiche un menu de permission : réponds-y d'abord." : `orca a échoué (${r.code}) : ${r.stderr.trim() || r.stdout.trim()}`,
        };
      }
      return { delivered: true, simulated: false, channel: "orca-cli", detail: `Envoyé au terminal ${cmd.terminal}` };
    },
  };
}
