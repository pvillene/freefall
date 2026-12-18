import type { SourceInfo } from "../../../../packages/agent-graph-contract/src/index.ts";
import { h, icon, orb, paintVars } from "./dom.ts";
import { ago, countsByTone, LEVEL_NAMES, SESSION_GROUPS, sessionGroup, worktreeName, type AtlasModel, type Level } from "./model.ts";

export interface ChromeActions {
  level(l: Level): void;
  zoom(f: number): void;
  fit(): void;
  calm(on: boolean): void;
  goTo(agentId: string): void;
}

/** Top bar, sample-data banner, state counters, sessions drawer and legend. */
export class Chrome {
  readonly root: HTMLElement;
  private levelBtns: HTMLButtonElement[];
  private brandSrc = h("span", { class: "brand__src" });
  private banner = h("div", { class: "sample", role: "status" });
  private stats = h("div", { class: "stats" });
  private drawer = h("nav", { class: "drawer glass", "aria-label": "Sessions", id: "sessions" });
  private drawerBtn: HTMLButtonElement;
  private calmBtn: HTMLButtonElement;
  private readonly act: ChromeActions;

  constructor(act: ChromeActions) {
    this.act = act;
    this.levelBtns = LEVEL_NAMES.map(
      (name, i) => h("button", { "aria-pressed": i === 0 ? "true" : "false", title: `Niveau ${i} : ${name}`, on: { click: () => act.level(i as Level) } }, name) as HTMLButtonElement,
    );
    this.drawerBtn = h(
      "button",
      { class: "icon-btn", "aria-pressed": "false", "aria-controls": "sessions", title: "Sessions (S)", on: { click: () => this.toggleDrawer() } },
      icon("sessions"),
    ) as HTMLButtonElement;
    const osCalm = matchMedia("(prefers-reduced-motion: reduce)").matches;
    this.calmBtn = h(
      "button",
      {
        class: "icon-btn",
        "aria-pressed": String(osCalm),
        disabled: osCalm,
        title: osCalm ? "Animations réduites par le système" : "Réduire les animations",
        on: {
          click: () => {
            const on = this.calmBtn.getAttribute("aria-pressed") !== "true";
            this.calmBtn.setAttribute("aria-pressed", String(on));
            act.calm(on);
          },
        },
      },
      icon("motion"),
    ) as HTMLButtonElement;
    const brandOrb = orb({ name: "", key: "", color: "#7c8cff", accent: "#e0d4ff" }, 22);
    this.root = h(
      "div",
      {},
      h(
        "header",
        { class: "topbar" },
        h("div", { class: "brand glass" }, brandOrb, h("div", {}, h("div", { class: "brand__name" }, "Agent Atlas"), this.brandSrc)),
        h("div", { class: "controls glass" }, this.drawerBtn),
        this.banner,
        h("span", { class: "spacer" }),
        h(
          "div",
          { class: "controls glass" },
          h("div", { class: "seg", role: "group", "aria-label": "Niveau de zoom" }, ...this.levelBtns),
          h("span", { class: "divider" }),
          h("button", { class: "icon-btn", title: "Dézoomer (−)", "aria-label": "Dézoomer", on: { click: () => act.zoom(1 / 1.5) } }, icon("minus")),
          h("button", { class: "icon-btn", title: "Zoomer (+)", "aria-label": "Zoomer", on: { click: () => act.zoom(1.5) } }, icon("plus")),
          h("button", { class: "icon-btn", title: "Tout voir (0)", "aria-label": "Tout voir", on: { click: () => act.fit() } }, icon("fit")),
          h("span", { class: "divider" }),
          this.calmBtn,
        ),
      ),
      this.stats,
      this.drawer,
      h(
        "div",
        { class: "legend glass", "aria-label": "Légende" },
        h("span", {}, h("i", { class: "lg working" }), "travaille (pulse)"),
        h("span", {}, h("i", { class: "lg waiting" }), "attend une réponse (clignote)"),
        h("span", {}, h("i", { class: "lg unresumed" }), "session non reprise"),
        h("span", {}, h("i", { class: "lg paused" }), "en pause"),
        h("span", {}, h("i", { class: "lg done" }), "terminé"),
        h("span", {}, h("i", { class: "lg failed" }), "en échec"),
        h("span", {}, h("i", { class: "lg unknown" }), "inconnu"),
      ),
    );
  }

  toggleDrawer(force?: boolean) {
    const open = force ?? !this.drawer.classList.contains("open");
    this.drawer.classList.toggle("open", open);
    this.drawerBtn.setAttribute("aria-pressed", String(open));
  }

  /** Live source failed to refresh: the map shows the last snapshot, and says so. */
  setUnreachable(since: Date | null) {
    this.brandSrc.classList.toggle("stale", !!since);
    this.brandSrc.dataset.unreachable = since
      ? ` · source injoignable depuis ${since.toLocaleTimeString("fr-FR", { hour: "2-digit", minute: "2-digit" })}`
      : "";
  }

  setLevel(level: Level) {
    this.levelBtns.forEach((b, i) => b.setAttribute("aria-pressed", String(i === level)));
  }

  setSource(src: SourceInfo, from: string, asOf: string) {
    const when = new Date(asOf).toLocaleString("fr-FR", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
    this.brandSrc.textContent = `${src.label} · instantané ${when}`;
    this.brandSrc.title = `Source : ${from}`;
    this.banner.replaceChildren();
    if (src.fixture) {
      this.banner.className = "sample";
      this.banner.append(icon("flask"), h("span", {}, "Données d'exemple"), h("span", { class: "long" }, "· synthétiques, pas l'état réel de vos agents"));
    } else {
      this.banner.className = "sample real";
      this.banner.append(h("span", {}, `Source : ${src.kind}`));
    }
  }

  setModel(m: AtlasModel) {
    const c = countsByTone(m);
    const stat = (n: number, label: string, color: string, glow = false) => {
      const i = h("i");
      i.style.background = color;
      if (glow) i.style.boxShadow = `0 0 8px ${color}`;
      return h("div", { class: "stat glass" }, i, h("b", {}, String(n)), label);
    };
    this.stats.replaceChildren(
      stat(c.working, "travaillent", "#7c8cff", true),
      stat(c.waiting, "attendent", "var(--waiting)"),
      stat(c.unresumed, "non reprises", "#8a90a2"),
      stat(c.paused + c.done + c.failed, "en pause / fermés", "#4a5064"),
      ...(c.unknown ? [stat(c.unknown, "inconnus", "transparent")] : []),
    );

    const rows = new Map(SESSION_GROUPS.map((g) => [g.key, [] as HTMLElement[]]));
    for (const p of [...m.agents.values()].sort((a, b) => (b.agent.lastEventAt ?? "").localeCompare(a.agent.lastEventAt ?? ""))) {
      const a = p.agent;
      const row = h(
        "button",
        { class: "srow", "data-tone": p.status.tone, on: { click: () => this.act.goTo(a.id) } },
        h("i"),
        h("span", {}, h("b", {}, p.callsign.name), " ", h("span", { class: "s-label" }, a.label)),
        h("span", { class: "s-when" }, ago(a.lastEventAt, m.snapshot.asOf)),
        h("span", { class: "s-sess" }, `${a.sessionId ?? "session non communiquée"}${a.worktree ? ` · worktree ${worktreeName(a.worktree.path)}` : ""}`),
      );
      paintVars(row, p.callsign);
      rows.get(sessionGroup(p.status.tone))!.push(row);
    }
    this.drawer.replaceChildren(
      h("h3", {}, "Sessions"),
      ...SESSION_GROUPS.flatMap((g) => {
        const list = rows.get(g.key)!;
        return list.length ? [h("h4", {}, h("span", {}, g.title), h("span", {}, String(list.length))), ...list] : [];
      }),
    );
  }
}
