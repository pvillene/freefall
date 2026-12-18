/**
 * Where an order goes once the user confirmed it. The view only knows this
 * interface, so swapping the simulation for a real bridge (Orca, the Freefall
 * brain, anything else) does not touch the UI.
 *
 * Honesty rule: `simulated: true` on a channel or a result means no agent
 * received anything. The UI must say so next to every such order.
 */
export interface AgentCommand {
  id: string;
  agentId: string;
  callsign: string;
  /** Single line, already sanitized by `sanitizeOrder`. */
  text: string;
  /** "simulated-voice" = the scripted test voice, never a microphone. */
  origin: "voice" | "simulated-voice" | "text";
  issuedAt: string;
  /** Terminal handle from the contract; null when the source never reported one. */
  terminal: string | null;
}

export interface CommandResult {
  delivered: boolean;
  simulated: boolean;
  channel: string;
  detail: string;
}

export interface CommandChannel {
  id: string;
  label: string;
  simulated: boolean;
  send(cmd: AgentCommand): Promise<CommandResult>;
}

export const MAX_ORDER_LENGTH = 2000;

/**
 * One line, no control characters, bounded. A newline sent to a terminal with
 * Enter would submit several prompts, so it is folded into a space.
 */
export function sanitizeOrder(text: string): string {
  return text
    .replace(/[\r\n\t]+/g, " ")
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, MAX_ORDER_LENGTH);
}

/** Test double and default channel: records, delivers nothing. */
export function createDryRunChannel(): CommandChannel & { sent: AgentCommand[] } {
  const sent: AgentCommand[] = [];
  return {
    id: "dry-run",
    label: "Simulation (aucun agent ne reçoit l'ordre)",
    simulated: true,
    sent,
    async send(cmd) {
      sent.push(cmd);
      return { delivered: false, simulated: true, channel: "dry-run", detail: `Simulé : « ${cmd.text} » pour ${cmd.callsign}` };
    },
  };
}

/**
 * Posts the command to the Atlas dev server (`/api/command`). The server
 * decides what happens; today it only records it (dry-run). The result it
 * returns is passed through as is, so a simulated answer stays labelled.
 */
export function createHttpChannel(url: string, fetchImpl: typeof fetch = fetch): CommandChannel {
  return {
    id: "http",
    label: `Serveur Atlas (${url})`,
    simulated: true,
    async send(cmd) {
      const res = await fetchImpl(url, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(cmd),
      });
      const body = (await res.json()) as Partial<CommandResult> & { error?: string };
      if (!res.ok) return { delivered: false, simulated: true, channel: "http", detail: body.error ?? `HTTP ${res.status}` };
      return {
        delivered: body.delivered === true,
        // Anything the server does not explicitly mark as real stays simulated.
        simulated: body.simulated !== false,
        channel: body.channel ?? "http",
        detail: body.detail ?? "",
      };
    },
  };
}
