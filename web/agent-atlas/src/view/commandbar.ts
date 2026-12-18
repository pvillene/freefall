import { sanitizeOrder, type AgentCommand, type CommandChannel, type CommandResult } from "../command/channel.ts";
import { addressability, resolveTarget, type Resolution, type Roster } from "../command/target.ts";
import { createSimulatedVoice, createWebSpeechVoice, webSpeechAvailable, type VoiceInput } from "../command/voice.ts";
import { h, icon, orb, paintVars } from "./dom.ts";

export interface CommandBarDeps {
  channel: CommandChannel;
  roster(): Roster;
  pinned(): string | null;
  onTarget(agentId: string | null): void;
}

/**
 * Bottom command bar: say or type "<nom>, <ordre>". The resolved target is
 * shown live; nothing is sent without an explicit confirmation naming the
 * agent, the order and the channel. Ambiguity blocks until the user picks.
 */
export class CommandBar {
  readonly el: HTMLElement;
  private input: HTMLInputElement;
  private resolveRow: HTMLElement;
  private confirmBox: HTMLElement;
  private history: HTMLElement;
  private sendBtn: HTMLButtonElement;
  private mic: HTMLButtonElement;
  private live: HTMLElement;
  /** Agent picked among ambiguous candidates; honoured only while it is still a candidate. */
  private chosen: string | null = null;
  private origin: AgentCommand["origin"] = "text";
  /** The exact command shown in the confirmation card; send() sends this, never a re-resolution. */
  private pending: AgentCommand | null = null;
  private voice: VoiceInput | null = null;
  private seq = 0;
  private readonly deps: CommandBarDeps;

  constructor(deps: CommandBarDeps) {
    this.deps = deps;
    this.input = h("input", {
      type: "text",
      placeholder: "Dites ou tapez : « Jade, relance les tests »",
      "aria-label": "Ordre à un agent : nom de l'agent puis l'ordre",
      autocomplete: "off",
      spellcheck: "false",
      on: {
        input: () => {
          this.origin = "text";
          this.chosen = null;
          this.closeConfirm();
          this.update();
        },
        keydown: (e) => this.onKey(e as KeyboardEvent),
      },
    }) as HTMLInputElement;
    this.resolveRow = h("div", { class: "resolve", "aria-live": "polite" });
    this.sendBtn = h("button", { class: "send", on: { click: () => this.askConfirm() } }, icon("send"), "Envoyer", h("kbd", {}, "⏎")) as HTMLButtonElement;
    const real = webSpeechAvailable();
    this.mic = h(
      "button",
      {
        class: "mic",
        "data-state": "idle",
        title: real
          ? "Micro du navigateur — expérimental, non testé : le navigateur demandera l'accès au micro"
          : "Pas de reconnaissance vocale dans ce navigateur : utilisez « Simuler la voix »",
        "aria-label": "Dicter un ordre (expérimental)",
        on: { click: () => this.toggleMic() },
      },
      orb(null, 44),
      icon("mic", "glyph"),
    ) as HTMLButtonElement;
    this.confirmBox = h("div", { hidden: true });
    this.history = h("div", { class: "history", role: "log", "aria-label": "Ordres envoyés" });
    this.live = h("div", { class: "sr-only", "aria-live": "assertive" });
    this.el = h(
      "section",
      { class: "command glass", "aria-label": "Donner un ordre à un agent" },
      h("div", { class: "command__row" }, this.mic, h("div", { class: "command__field" }, this.input, this.resolveRow), this.sendBtn),
      this.confirmBox,
      this.history,
      h(
        "div",
        { class: "command__foot" },
        h("span", { class: "chip", title: deps.channel.label }, h("i"), `Canal : ${deps.channel.simulated ? "simulation" : deps.channel.label}`),
        h("span", { class: "chip" }, real ? "Voix : micro navigateur (expérimental)" : "Voix : non disponible ici"),
        h("button", { class: "link-btn", on: { click: () => this.simulateVoice() } }, "Simuler la voix"),
        h("span", { class: "spacer" }),
        h("span", {}, h("kbd", {}, "/"), " pour écrire"),
      ),
      this.live,
    );
    const dot = this.el.querySelector<HTMLElement>(".command__foot .chip i")!;
    dot.style.background = deps.channel.simulated ? "var(--sample)" : "#34d399";
    this.update();
  }

  focus(prefill?: string) {
    if (prefill !== undefined) {
      this.input.value = prefill;
      this.chosen = null;
    }
    this.input.focus();
    this.input.setSelectionRange(this.input.value.length, this.input.value.length);
    this.update();
  }

  /** Data refreshed (live polling): re-evaluate the target; send() re-checks the agent's state. */
  refresh() {
    this.update();
  }

  /** The map selection changed: a pending confirmation may name another target, so drop it. */
  selectionChanged() {
    this.closeConfirm();
    this.update();
  }

  private current(): Resolution {
    const r = this.deps.roster();
    const res = resolveTarget(this.input.value, r, this.deps.pinned());
    if (this.chosen && res.kind === "ambiguous") {
      const pick = res.candidates.find((c) => c.agent.id === this.chosen);
      if (pick) return { kind: "target", ...pick, order: res.order, via: "callsign" };
    }
    return res;
  }

  private update() {
    this.input.placeholder = `Dites ou tapez : « ${this.exampleName()}, relance les tests »`;
    const res = this.current();
    const row = this.resolveRow;
    row.replaceChildren();
    let ok = false;
    if (!this.input.value.trim()) {
      const pinned = this.deps.pinned();
      const cs = pinned ? this.deps.roster().callsigns.get(pinned) : undefined;
      row.append(cs ? h("span", {}, "Cible sélectionnée : ", this.targetChip(cs.name, pinned!), " — nommez un autre agent pour changer.") : "Nommez l'agent au début : son nom est sa couleur sur la carte.");
      this.deps.onTarget(null);
    } else if (res.kind === "target") {
      const can = addressability(res.agent);
      row.append(h("span", {}, "→"), this.targetChip(res.callsign.name, res.agent.id), h("span", {}, res.agent.label));
      if (res.via === "pinned") row.append(h("span", {}, "(sélection sur la carte)"));
      if (!can.ok) row.append(h("span", { class: "err" }, can.reason));
      else if (can.warning) row.append(h("span", { class: "warn" }, can.warning));
      if (can.ok && !sanitizeOrder(res.order)) row.append(h("span", { class: "warn" }, "Il manque l'ordre après le nom."));
      ok = can.ok && !!sanitizeOrder(res.order);
      this.deps.onTarget(res.agent.id);
    } else if (res.kind === "ambiguous") {
      row.append(
        h(
          "span",
          { class: "warn" },
          res.why === "several" ? `« ${res.heard} » désigne plusieurs agents, lequel ?` : `« ${res.heard} » n'est pas un nom exact. Vouliez-vous dire :`,
        ),
        h(
          "span",
          { class: "choices" },
          ...res.candidates.map((c) => {
            const b = h("button", { class: "chip", on: { click: () => ((this.chosen = c.agent.id), this.update(), this.input.focus()) } }, h("i"), `${c.callsign.name} · ${c.agent.label}`);
            paintVars(b, c.callsign);
            return b;
          }),
        ),
      );
      this.deps.onTarget(null);
    } else {
      row.append(h("span", { class: "err" }, "Aucun agent nommé."), h("span", {}, "Commencez par son nom, ex. « " + this.exampleName() + ", … »"));
      this.deps.onTarget(null);
    }
    this.sendBtn.disabled = !ok;
  }

  private exampleName() {
    const r = this.deps.roster();
    const a = r.agents.find((x) => addressability(x).ok);
    return a ? r.callsigns.get(a.id)!.name : "Jade";
  }

  private targetChip(name: string, agentId: string) {
    const cs = this.deps.roster().callsigns.get(agentId)!;
    const chip = h("span", { class: "target" }, orb(cs, 16), name);
    paintVars(chip, cs);
    return chip;
  }

  private onKey(e: KeyboardEvent) {
    if (e.key === "Enter") {
      e.preventDefault();
      if (!this.confirmBox.hidden) void this.send();
      else this.askConfirm();
    } else if (e.key === "Escape") {
      if (!this.confirmBox.hidden) this.closeConfirm();
      else this.input.blur();
    }
  }

  private askConfirm() {
    const res = this.current();
    if (res.kind !== "target" || !addressability(res.agent).ok) return;
    const text = sanitizeOrder(res.order);
    if (!text) return;
    const ch = this.deps.channel;
    this.pending = {
      id: `cmd-${Date.now().toString(36)}-${++this.seq}`,
      agentId: res.agent.id,
      callsign: res.callsign.name,
      text,
      origin: this.origin,
      issuedAt: new Date().toISOString(),
      terminal: res.agent.terminal,
    };
    this.confirmBox.className = "confirm";
    this.confirmBox.hidden = false;
    this.confirmBox.replaceChildren(
      h("div", { class: "resolve" }, "Envoyer à", this.targetChip(res.callsign.name, res.agent.id), h("span", {}, res.agent.label)),
      h("q", {}, text),
      h(
        "div",
        { class: "confirm__actions" },
        h("span", { class: "note" }, ch.simulated ? "Simulation : aucun agent ne recevra cet ordre." : `Canal réel : ${ch.label}`),
        h("button", { class: "btn", on: { click: () => this.closeConfirm() } }, "Annuler ", h("kbd", {}, "Esc")),
        h("button", { class: "btn primary", on: { click: () => void this.send() } }, "Confirmer ", h("kbd", {}, "⏎")),
      ),
    );
    this.live.textContent = `Confirmer l'envoi à ${res.callsign.name} : ${text}`;
  }

  private closeConfirm() {
    this.pending = null;
    this.confirmBox.hidden = true;
    this.confirmBox.replaceChildren();
  }

  /** Sends exactly what the confirmation card showed, if that agent can still take it. */
  private async send() {
    const cmd = this.pending;
    this.closeConfirm();
    if (!cmd) return;
    const agent = this.deps.roster().agents.find((a) => a.id === cmd.agentId);
    const can = agent ? addressability(agent) : { ok: false as const, reason: "Agent disparu de la carte." };
    if (!can.ok) {
      this.live.textContent = `Non envoyé : ${can.reason}`;
      return this.update();
    }
    let result: CommandResult;
    try {
      result = await this.deps.channel.send(cmd);
    } catch (e) {
      result = { delivered: false, simulated: this.deps.channel.simulated, channel: this.deps.channel.id, detail: `Erreur : ${(e as Error).message}` };
    }
    this.pushHistory(cmd, result);
    this.input.value = "";
    this.chosen = null;
    this.update();
  }

  private pushHistory(cmd: AgentCommand, r: CommandResult) {
    const tag = r.simulated ? "simulé" : r.delivered ? "envoyé" : "échec";
    const row = h(
      "div",
      { class: "hrow", "data-simulated": r.simulated, title: r.detail },
      h("span", { class: `tag${!r.simulated && !r.delivered ? " fail" : ""}` }, tag),
      h("span", { class: "txt" }, `${cmd.callsign} · « ${cmd.text} »${cmd.origin === "voice" ? " · dicté" : cmd.origin === "simulated-voice" ? " · voix simulée" : ""}`),
      h("span", { class: "s-when" }, new Date(cmd.issuedAt).toLocaleTimeString("fr-FR", { hour: "2-digit", minute: "2-digit", second: "2-digit" })),
    );
    this.history.prepend(row);
    this.live.textContent = `${tag} : ${cmd.callsign}, ${cmd.text}`;
  }

  // ───────── voice ─────────

  private listenWith(v: VoiceInput) {
    this.voice?.stop();
    this.voice = v;
    this.origin = v.real ? "voice" : "simulated-voice";
    this.chosen = null;
    this.closeConfirm();
    v.start({
      onPartial: (t) => {
        this.input.value = t;
        this.chosen = null;
        this.closeConfirm();
        this.update();
      },
      onFinal: (t) => {
        this.input.value = t;
        this.chosen = null;
        this.closeConfirm();
        this.update();
        this.askConfirm();
      },
      onState: (s, detail) => {
        this.mic.dataset.state = s;
        if (s === "error") this.live.textContent = `Micro : ${detail ?? "erreur"}`;
      },
    });
  }

  /** Simulated voice: plays a sample sentence for a real callsign of the roster. No microphone. */
  simulateVoice(script?: string) {
    const name = this.exampleName();
    this.listenWith(createSimulatedVoice(script ?? `${name} relance les tests puis résume les échecs`));
  }

  private toggleMic() {
    if (this.mic.dataset.state === "listening") {
      this.voice?.stop();
      this.mic.dataset.state = "idle";
      return;
    }
    const v = createWebSpeechVoice("fr-FR");
    if (!v) return this.simulateVoice();
    this.listenWith(v);
  }
}
