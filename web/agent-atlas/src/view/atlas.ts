import type { TaskNode } from "../../../../packages/agent-graph-contract/src/index.ts";
import { addressability } from "../command/target.ts";
import { clampScale, fit, lerpCamera, nearestToCenter, toScreen, zoomAt, type Camera } from "./camera.ts";
import { h, icon, orb, paintVars, svg } from "./dom.ts";
import {
  ago,
  coTenants,
  isActiveTask,
  isOpenTask,
  LEVEL_THRESHOLDS,
  levelForScale,
  scaleForLevel,
  TASK_LABELS,
  type AgentPlace,
  type AtlasModel,
  type Level,
  type Tone,
  worktreeName,
} from "./model.ts";

const BADGE: Record<Tone, string | null> = {
  working: null,
  waiting: "question",
  unresumed: "clock",
  paused: "pause",
  done: "check",
  failed: "alert",
  unknown: "question",
};

export interface AtlasCallbacks {
  onSelect(agentId: string | null): void;
  onOrder(agentId: string): void;
  onLevel(level: Level): void;
}

export const prefersCalm = () =>
  document.documentElement.classList.contains("calm") || matchMedia("(prefers-reduced-motion: reduce)").matches;

/**
 * The map. Positions are recomputed in screen space on every camera change
 * (semantic zoom: orbs grow gently, labels stay readable, detail appears by
 * level) rather than scaling one big layer, which would blur text.
 */
export class Atlas {
  private model: AtlasModel | null = null;
  private cam: Camera = { x: 0, y: 0, scale: 1 };
  private level: Level = 0;
  private selected: string | null = null;
  private focus: string | null = null;
  private agentEls = new Map<string, HTMLButtonElement>();
  private taskEls = new Map<string, HTMLElement>();
  private projectEls = new Map<string, HTMLElement>();
  private card: HTMLElement | null = null;
  private cardFor: string | null = null;
  private frame = 0;
  private flight = 0;
  private readonly links: SVGSVGElement;
  private readonly world: HTMLElement;
  private readonly grid: HTMLElement;
  private readonly stage: HTMLElement;
  private readonly cb: AtlasCallbacks;

  constructor(stage: HTMLElement, cb: AtlasCallbacks) {
    this.stage = stage;
    this.cb = cb;
    this.grid = h("div", { class: "stage__grid" });
    this.links = svg("svg", { class: "links", "aria-hidden": "true" }) as SVGSVGElement;
    this.world = h("div", { class: "world", role: "list", "aria-label": "Agents par projet" });
    stage.append(this.grid, this.links, this.world, h("div", { class: "stage__vignette" }));
    this.bindPointer();
    new ResizeObserver(() => this.request()).observe(stage);
  }

  get size() {
    return { w: this.stage.clientWidth || innerWidth, h: this.stage.clientHeight || innerHeight };
  }

  setModel(model: AtlasModel, opts: { refit: boolean }) {
    const first = !this.model;
    this.model = model;
    this.buildStatic();
    if (first || opts.refit) this.cam = this.fitCamera();
    if (this.selected && !model.agents.has(this.selected)) this.select(null);
    this.cardFor = null;
    this.request();
  }

  private fitCamera(): Camera {
    const { w, h: hh } = this.size;
    // Leave room for the top bar (~60px) and the command bar (~110px): the
    // usable band is centered 25px above the viewport center.
    const c = fit(this.model!.bounds, w, hh - 170, 60);
    return { ...c, y: c.y + 25 / c.scale };
  }

  // ───────── building (once per model) ─────────

  private buildStatic() {
    const m = this.model!;
    this.world.replaceChildren();
    this.agentEls.clear();
    this.taskEls.clear();
    this.projectEls.clear();
    this.card = null;
    for (const p of m.projects) {
      const label = h(
        "div",
        { class: "project-label" },
        p.name,
        h("small", {}, `${p.agents.length} agent${p.agents.length > 1 ? "s" : ""}${p.inferred ? " · projet déduit" : ""}`),
      );
      this.projectEls.set(p.id, label);
      this.world.append(label);
    }
    for (const p of m.agents.values()) {
      const a = p.agent;
      const el = h(
        "button",
        {
          class: "agent",
          role: "listitem",
          "data-tone": p.status.tone,
          "data-agent": a.id,
          "aria-label": `${p.callsign.name}, ${a.label}, ${p.status.label}, projet ${m.projects.find((x) => x.id === a.projectId)?.name ?? a.projectId}`,
          on: {
            click: (e) => {
              e.stopPropagation();
              this.select(a.id);
              this.flyToAgent(a.id, Math.max(this.cam.scale, scaleForLevel(2)));
            },
            pointerdown: (e) => e.stopPropagation(),
          },
        },
        orb(p.callsign, 40, BADGE[p.status.tone]),
        h("span", { class: "agent__name" }, p.callsign.name),
        h("span", { class: "agent__state" }, h("i"), p.status.tone === "unresumed" ? `non reprise · ${ago(a.lastEventAt, m.snapshot.asOf)}` : p.status.label),
        h("span", { class: "agent__label" }, a.label),
      ) as HTMLButtonElement;
      paintVars(el, p.callsign);
      if (a.id === this.selected) el.classList.add("selected");
      this.agentEls.set(a.id, el);
      this.world.append(el);
    }
  }

  // ───────── camera ─────────

  getCamera(): Camera {
    return { ...this.cam };
  }

  setCamera(c: Camera) {
    cancelAnimationFrame(this.flight);
    this.cam = { ...c, scale: clampScale(c.scale) };
    this.request();
  }

  flyTo(target: Camera) {
    cancelAnimationFrame(this.flight);
    target = { ...target, scale: clampScale(target.scale) };
    if (prefersCalm()) return this.setCamera(target);
    const from = { ...this.cam };
    const t0 = performance.now();
    const dur = 650;
    const step = (t: number) => {
      const k = Math.min(1, (t - t0) / dur);
      this.cam = lerpCamera(from, target, k);
      this.render();
      if (k < 1) this.flight = requestAnimationFrame(step);
    };
    this.flight = requestAnimationFrame(step);
  }

  flyToAgent(id: string, scale = scaleForLevel(2)) {
    const p = this.model?.agents.get(id);
    if (!p) return;
    // At detail level, nudge the agent left so its card fits on the right.
    const shift = levelForScale(scale) === 2 ? 150 / scale : 0;
    this.flyTo({ x: p.x + shift, y: p.y + 40 / scale, scale });
  }

  zoomBy(factor: number) {
    const { w, h: hh } = this.size;
    this.flyTo(zoomAt(this.cam, factor, { x: w / 2, y: hh / 2 }, w, hh));
  }

  goToLevel(level: Level) {
    const target = scaleForLevel(level);
    if (level === 0) return this.flyTo(this.fitCamera());
    const { w, h: hh } = this.size;
    const places = [...this.model!.agents.values()];
    const near = nearestToCenter(this.cam, places, w, hh);
    const id = this.selected ?? this.focus ?? (near >= 0 ? places[near]!.agent.id : null);
    if (!id) return this.flyTo({ ...this.cam, scale: target });
    if (level === 2) return this.flyToAgent(id, target);
    // Tasks level: frame the whole project of the agent in focus.
    const project = this.model!.projects.find((p) => p.id === this.model!.agents.get(id)!.agent.projectId)!;
    // Fit the project in the band between the top bar and the command bar, but stay within the tasks level.
    const scale = Math.max(LEVEL_THRESHOLDS[0] + 0.05, Math.min(target, (hh - 230) / (2 * project.radius + 60)));
    this.flyTo({ x: project.x, y: project.y + 30 / scale, scale });
  }

  fitAll() {
    this.flyTo(this.fitCamera());
  }

  select(id: string | null) {
    this.selected = id;
    for (const [k, el] of this.agentEls) el.classList.toggle("selected", k === id);
    this.cb.onSelect(id);
    this.request();
  }

  getSelected() {
    return this.selected;
  }

  /** Marks the agent the command bar currently resolves to (null clears). */
  highlight(id: string | null) {
    for (const [k, el] of this.agentEls) el.classList.toggle("targeted", k === id);
  }

  // ───────── pointer ─────────

  private bindPointer() {
    const s = this.stage;
    let drag: { x: number; y: number; cam: Camera; id: number; moved: boolean } | null = null;
    s.addEventListener("pointerdown", (e) => {
      if ((e.target as HTMLElement).closest(".card")) return;
      drag = { x: e.clientX, y: e.clientY, cam: { ...this.cam }, id: e.pointerId, moved: false };
      s.setPointerCapture(e.pointerId);
    });
    s.addEventListener("pointermove", (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      const dx = e.clientX - drag.x;
      const dy = e.clientY - drag.y;
      if (!drag.moved && Math.hypot(dx, dy) < 4) return;
      drag.moved = true;
      s.classList.add("dragging");
      this.setCamera({ ...drag.cam, x: drag.cam.x - dx / this.cam.scale, y: drag.cam.y - dy / this.cam.scale });
    });
    const end = (e: PointerEvent) => {
      if (!drag || e.pointerId !== drag.id) return;
      if (!drag.moved && !(e.target as HTMLElement).closest(".agent,.card")) this.select(null);
      drag = null;
      s.classList.remove("dragging");
    };
    s.addEventListener("pointerup", end);
    s.addEventListener("pointercancel", end);
    s.addEventListener(
      "wheel",
      (e) => {
        if ((e.target as HTMLElement).closest(".card")) return;
        e.preventDefault();
        const r = s.getBoundingClientRect();
        const factor = Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0018));
        this.setCamera(zoomAt(this.cam, factor, { x: e.clientX - r.left, y: e.clientY - r.top }, r.width, r.height));
      },
      { passive: false },
    );
    s.addEventListener("dblclick", (e) => {
      if ((e.target as HTMLElement).closest(".agent,.card")) return;
      const r = s.getBoundingClientRect();
      this.flyTo(zoomAt(this.cam, 1.8, { x: e.clientX - r.left, y: e.clientY - r.top }, r.width, r.height));
    });
  }

  // ───────── render (every camera change) ─────────

  request() {
    if (this.frame) return;
    this.frame = requestAnimationFrame(() => {
      this.frame = 0;
      this.render();
    });
  }

  private render() {
    const m = this.model;
    if (!m) return;
    const { w, h: hh } = this.size;
    const c = this.cam;
    const level = levelForScale(c.scale);
    if (level !== this.level) {
      this.level = level;
      this.cb.onLevel(level);
    }
    this.stage.classList.remove("lvl-0", "lvl-1", "lvl-2");
    this.stage.classList.add(`lvl-${level}`);

    // Background grid drifts with the camera for a sense of depth.
    const g = 32 * Math.pow(c.scale, 0.5);
    this.grid.style.setProperty("--grid", `${g}px`);
    this.grid.style.setProperty("--gx", `${(-c.x * c.scale * 0.6 + w / 2) % g}px`);
    this.grid.style.setProperty("--gy", `${(-c.y * c.scale * 0.6 + hh / 2) % g}px`);

    const orbSize = Math.max(28, Math.min(72, 40 * Math.pow(c.scale, 0.5)));
    const places = [...m.agents.values()];

    // Focus: the selected agent if on screen, else the one nearest the center.
    this.focus = null;
    if (level === 2) {
      const sel = this.selected ? m.agents.get(this.selected) : undefined;
      const s = sel && toScreen(c, sel, w, hh);
      if (sel && s && s.x > -50 && s.x < w + 50 && s.y > -50 && s.y < hh + 50) this.focus = sel.agent.id;
      else {
        const i = nearestToCenter(c, places, w, hh, Math.min(w, hh) * 0.45);
        this.focus = i >= 0 ? places[i]!.agent.id : null;
      }
    }

    this.drawLinks(w, hh, orbSize);

    for (const p of m.projects) {
      const el = this.projectEls.get(p.id)!;
      // Above the halo: agent labels are fixed-size on screen, so the ring's middle is not free at low zoom.
      const s = toScreen(c, { x: p.x, y: p.y - p.radius }, w, hh);
      el.style.transform = `translate(${s.x}px, ${s.y}px) translate(-50%, -60%)`;
      el.style.opacity = String(level === 0 ? 0.95 : 0.6);
    }

    for (const p of places) {
      const el = this.agentEls.get(p.agent.id)!;
      const s = toScreen(c, p, w, hh);
      el.style.setProperty("--size", `${orbSize}px`);
      (el.firstElementChild as HTMLElement).style.setProperty("--size", `${orbSize}px`);
      el.style.transform = `translate(${s.x}px, ${s.y}px) translate(-50%, ${-orbSize / 2}px)`;
    }

    this.drawTasks(level, orbSize, w, hh);
    this.drawCard(level, orbSize, w, hh);
  }

  private drawLinks(w: number, hh: number, orbSize: number) {
    const m = this.model!;
    const c = this.cam;
    const level = this.level;
    const out: SVGElement[] = [];
    const defs = svg("defs", {});
    const halo = svg(
      "radialGradient",
      { id: "halo" },
      svg("stop", { offset: "0%", "stop-color": "#8ea2ff", "stop-opacity": 0.07 }),
      svg("stop", { offset: "70%", "stop-color": "#8ea2ff", "stop-opacity": 0.025 }),
      svg("stop", { offset: "100%", "stop-color": "#8ea2ff", "stop-opacity": 0 }),
    );
    defs.append(halo);
    out.push(defs);

    for (const p of m.projects) {
      const s = toScreen(c, p, w, hh);
      const r = p.radius * c.scale;
      out.push(svg("circle", { cx: s.x, cy: s.y, r: r * 1.08, fill: "url(#halo)" }));
      out.push(svg("circle", { cx: s.x, cy: s.y, r, fill: "none", stroke: "rgba(255,255,255,0.075)", "stroke-dasharray": p.inferred ? "2 6" : "1 0" }));
    }

    // Spawn links: soft curves from parent to sub-agent, in the parent's color.
    m.snapshot.edges.forEach((e, i) => {
      const a = m.agents.get(e.from);
      const b = m.agents.get(e.to);
      if (!a || !b) return;
      const sa = toScreen(c, a, w, hh);
      const sb = toScreen(c, b, w, hh);
      const mx = (sa.x + sb.x) / 2 + (sb.y - sa.y) * 0.18;
      const my = (sa.y + sb.y) / 2 - (sb.x - sa.x) * 0.18;
      const id = `lg${i}`;
      defs.append(
        svg(
          "linearGradient",
          { id, gradientUnits: "userSpaceOnUse", x1: sa.x, y1: sa.y, x2: sb.x, y2: sb.y },
          svg("stop", { offset: "0%", "stop-color": a.callsign.color, "stop-opacity": 0.55 }),
          svg("stop", { offset: "100%", "stop-color": b.callsign.color, "stop-opacity": 0.55 }),
        ),
      );
      out.push(svg("path", { d: `M${sa.x},${sa.y} Q${mx},${my} ${sb.x},${sb.y}`, fill: "none", stroke: `url(#${id})`, "stroke-width": 1.4, "stroke-dasharray": b.agent.inferred || a.agent.inferred ? "3 5" : null }));
    });

    // Worktrees (level 1+): one node per checkout, tethered to every agent in it.
    if (level >= 1) {
      for (const wt of m.worktrees) {
        const members = wt.agentIds.map((id) => m.agents.get(id)).filter((x): x is AgentPlace => !!x);
        if (!members.length) continue;
        const cx = members.reduce((s, p) => s + p.x, 0) / members.length;
        const cy = members.reduce((s, p) => s + p.y, 0) / members.length;
        // A lone agent's worktree sits just below it; a shared one at the members' centroid.
        const node = toScreen(c, { x: cx, y: cy + (members.length === 1 ? 70 / c.scale + 30 : 0) }, w, hh);
        for (const p of members) {
          const s = toScreen(c, p, w, hh);
          const d = Math.hypot(node.x - s.x, node.y - s.y) || 1;
          const k = orbSize / 2 / d;
          out.push(svg("line", { x1: s.x + (node.x - s.x) * k, y1: s.y + (node.y - s.y) * k, x2: node.x, y2: node.y, stroke: "rgba(220,228,255,0.28)", "stroke-width": 1, "stroke-dasharray": "1 4", "stroke-linecap": "round" }));
        }
        out.push(svg("rect", { x: node.x - 5, y: node.y - 5, width: 10, height: 10, rx: 2, transform: `rotate(45 ${node.x} ${node.y})`, fill: "#0c0f1a", stroke: "rgba(220,228,255,0.6)", "stroke-width": 1.2 }));
        const text = svg("text", { x: node.x, y: node.y + 20, "text-anchor": "middle", fill: "rgba(220,228,255,0.72)", "font-size": 10.5, "font-family": "ui-monospace, SF Mono, Menlo, monospace", "paint-order": "stroke", stroke: "#07080d", "stroke-width": 4 });
        text.textContent = `worktree ${wt.name}${members.length > 1 ? ` · ${members.length} agents` : ""}`;
        out.push(text);
      }
    }
    this.links.replaceChildren(...out);
  }

  private drawTasks(level: Level, orbSize: number, w: number, hh: number) {
    const m = this.model!;
    const c = this.cam;
    const want = new Set<string>();
    if (level >= 1) {
      for (const p of m.agents.values()) {
        if (p.agent.id === this.focus) continue; // its card shows the full list
        const s = toScreen(c, p, w, hh);
        if (s.x < -200 || s.x > w + 200 || s.y < -200 || s.y > hh + 200) continue;
        const shown = p.tasks.slice(0, 6);
        const project = m.projects.find((x) => x.id === p.agent.projectId)!;
        // A short arc on the side facing away from the project center, level
        // with the orb, so it never covers the name and state shown below it.
        const side = p.x >= project.x ? 0 : Math.PI;
        const r = orbSize / 2 + 30 + (c.scale - 1) * 10;
        const step = 22 / r;
        shown.forEach((t, i) => {
          const ang = side + (i - (shown.length - 1) / 2) * step * (side === 0 ? 1 : -1);
          const x = s.x + Math.cos(ang) * r;
          const y = s.y - orbSize * 0.1 + Math.sin(ang) * r;
          const key = t.id;
          want.add(key);
          let el = this.taskEls.get(key);
          if (!el) {
            el = this.taskNode(t, p);
            this.taskEls.set(key, el);
            this.world.prepend(el);
          }
          const left = side !== 0;
          el.classList.toggle("left", left);
          const pill = el.querySelector<HTMLElement>(".task__pill")!;
          // Labels: always for tasks in progress, for all of them once zoomed further.
          pill.style.display = isActiveTask(t) || c.scale > 1.5 ? "" : "none";
          el.style.transform = `translate(${x}px, ${y}px) translate(${left ? "calc(-100% + 7px)" : "-7px"}, -7px)`;
        });
      }
    }
    for (const [k, el] of this.taskEls)
      if (!want.has(k)) {
        el.remove();
        this.taskEls.delete(k);
      }
  }

  private taskNode(t: TaskNode, p: AgentPlace): HTMLElement {
    const R = 5.5;
    const C = 2 * Math.PI * R;
    const ratio = t.progress?.ratio ?? null;
    const color = t.status === "failed" ? "var(--danger)" : t.status === "waiting_input" || t.status === "blocked" ? "var(--waiting)" : p.callsign.color;
    const dot = svg(
      "svg",
      { class: "task__dot", viewBox: "0 0 14 14", "aria-hidden": "true" },
      svg("circle", { cx: 7, cy: 7, r: R, stroke: "rgba(255,255,255,0.16)", "stroke-width": 1.5 }),
      ratio === null
        ? svg("circle", { cx: 7, cy: 7, r: R, stroke: color, "stroke-width": 1.5, "stroke-dasharray": "1.5 2.5", opacity: 0.8 })
        : svg("circle", { cx: 7, cy: 7, r: R, stroke: color, "stroke-width": 1.8, "stroke-dasharray": `${C * ratio} ${C}`, transform: "rotate(-90 7 7)", "stroke-linecap": "round" }),
      svg("circle", { class: "task__core", cx: 7, cy: 7, r: t.status === "done" ? 2.4 : isActiveTask(t) ? 2.6 : 1.6, fill: t.status === "done" ? "rgba(255,255,255,0.5)" : color, opacity: isOpenTask(t) ? null : 0.6 }),
    );
    const pct = ratio === null ? "—" : `${Math.round(ratio * 100)} %`;
    const el = h(
      "div",
      { class: "task", "data-active": isActiveTask(t), title: `${t.title} · ${TASK_LABELS[t.status]} · ${ratio === null ? "progression non rapportée" : pct}` },
      dot,
      h("span", { class: "task__pill" }, t.title, h("b", {}, isActiveTask(t) ? pct : TASK_LABELS[t.status])),
    );
    paintVars(el, p.callsign);
    return el;
  }

  // ───────── detail card (level 2) ─────────

  private drawCard(level: Level, orbSize: number, w: number, hh: number) {
    const id = level === 2 ? this.focus : null;
    if (!id) {
      this.card?.remove();
      this.card = null;
      this.cardFor = null;
      return;
    }
    const p = this.model!.agents.get(id)!;
    if (this.cardFor !== id || !this.card) {
      this.card?.remove();
      this.card = this.buildCard(p);
      this.cardFor = id;
      this.world.append(this.card);
    }
    const s = toScreen(this.cam, p, w, hh);
    // Between the top bar and state counters (~118px) and the command bar (~135px).
    const top = 118;
    const bottom = hh - 135;
    this.card.style.maxHeight = `${Math.max(160, bottom - top)}px`;
    const cw = 330;
    const ch = this.card.offsetHeight || 360;
    let x = s.x + orbSize / 2 + 28;
    if (x + cw > w - 16) x = s.x - orbSize / 2 - 28 - cw;
    const y = Math.max(top, Math.min(s.y - 110, bottom - ch));
    this.card.style.transform = `translate(${x}px, ${y}px)`;
  }

  private buildCard(p: AgentPlace): HTMLElement {
    const m = this.model!;
    const a = p.agent;
    const project = m.projects.find((x) => x.id === a.projectId);
    const tenants = coTenants(m, a.id);
    const parent = a.parentAgentId ? m.agents.get(a.parentAgentId) : undefined;
    const can = addressability(a);
    const active = p.tasks.filter(isActiveTask);
    const next = p.tasks.filter((t) => isOpenTask(t) && !isActiveTask(t));
    const closed = p.tasks.filter((t) => !isOpenTask(t));
    const sessionState =
      p.status.tone === "unresumed"
        ? `non reprise · dernier signe ${ago(a.lastEventAt, m.snapshot.asOf)}`
        : p.status.tone === "working" || p.status.tone === "waiting"
          ? `active · ${ago(a.lastEventAt, m.snapshot.asOf)}`
          : `${p.status.label} · ${ago(a.lastEventAt, m.snapshot.asOf)}`;
    const unknown = (txt: string) => h("span", { class: "unknown-val" }, txt);

    const item = (t: TaskNode) => {
      const ratio = t.progress?.ratio ?? null;
      const li = h(
        "li",
        { "data-active": isActiveTask(t), class: isOpenTask(t) ? "" : "closed" },
        icon(t.status === "done" ? "check" : t.status === "failed" ? "alert" : isActiveTask(t) ? "target" : "pause"),
        h("span", { class: "t-title" }, t.title),
        h("span", { class: "t-state" }, `${TASK_LABELS[t.status]}${ratio !== null ? ` · ${t.progress!.done}/${t.progress!.total}` : ""}`),
      );
      if (isOpenTask(t)) {
        const bar = h("div", { class: `bar${ratio === null ? " none" : ""}`, title: ratio === null ? "Progression non rapportée par la source" : `${Math.round(ratio * 100)} %` });
        if (ratio !== null) {
          const fill = h("span");
          fill.style.width = `${ratio * 100}%`;
          bar.append(fill);
        }
        li.append(bar);
      }
      if (t.note) li.append(h("span", { class: "t-note" }, t.note));
      return li;
    };

    const card = h(
      "aside",
      { class: "card glass", "data-tone": p.status.tone, "aria-label": `Détail de ${p.callsign.name}` },
      h(
        "div",
        { class: "card__head" },
        orb(p.callsign, 34),
        h(
          "div",
          {},
          h("div", { class: "card__title" }, p.callsign.name),
          h("div", { class: "card__sub" }, a.label),
        ),
      ),
      h(
        "div",
        { class: "tenants" },
        h("span", { class: "chip" }, h("i"), p.status.label),
        a.runtime ? h("span", { class: "chip" }, a.runtime) : null,
        parent ? h("span", { class: "chip" }, `sous-agent de ${parent.callsign.name}`) : null,
      ),
      h(
        "dl",
        { class: "meta" },
        h("dt", {}, "Projet"),
        h("dd", {}, project?.name ?? a.projectId),
        h("dt", {}, "Session"),
        h("dd", {}, a.sessionId ? h("div", { class: "mono" }, a.sessionId) : unknown("non communiquée"), h("div", {}, sessionState)),
        h("dt", {}, "Worktree"),
        h(
          "dd",
          {},
          a.worktree
            ? h(
                "div",
                {},
                h("div", { class: "wt-name" }, icon("branch"), worktreeName(a.worktree.path)),
                a.worktree.branch ? h("div", { class: "mono" }, `branche ${a.worktree.branch}`) : h("div", { class: "unknown-val" }, "branche inconnue"),
                h("div", { class: "mono" }, a.worktree.path),
                tenants.length
                  ? h(
                      "div",
                      { class: "tenants" },
                      h("span", { class: "card__sub" }, "partagé avec"),
                      ...tenants.map((tid) => {
                        const o = m.agents.get(tid)!;
                        const b = h("button", { class: "chip", on: { click: () => (this.select(tid), this.flyToAgent(tid)) } }, h("i"), o.callsign.name);
                        paintVars(b, o.callsign);
                        return b;
                      }),
                    )
                  : null,
              )
            : unknown("inconnu (la source ne l'a pas indiqué)"),
        ),
        h("dt", {}, "Terminal"),
        h("dd", {}, a.terminal ? h("span", { class: "mono" }, a.terminal) : unknown("inconnu")),
      ),
      h(
        "div",
        { class: "todo" },
        p.tasks.length === 0 ? h("p", { class: "card__sub" }, "Aucune tâche rapportée.") : null,
        active.length ? h("h4", {}, `En cours · ${active.length}`) : null,
        active.length ? h("ul", {}, ...active.map(item)) : null,
        next.length ? h("h4", {}, `À faire · ${next.length}`) : null,
        next.length ? h("ul", {}, ...next.map(item)) : null,
        closed.length ? h("h4", {}, `Fermées · ${closed.length}`) : null,
        closed.length ? h("ul", {}, ...closed.map(item)) : null,
      ),
      h(
        "button",
        {
          class: "card__cta",
          disabled: !can.ok,
          title: can.ok ? (can.warning ?? "") : can.reason,
          on: { click: () => this.cb.onOrder(a.id) },
        },
        icon("mic"),
        can.ok ? `Donner un ordre à ${p.callsign.name}` : can.reason,
      ),
    );
    paintVars(card, p.callsign);
    card.addEventListener("pointerdown", (e) => e.stopPropagation());
    return card;
  }
}
