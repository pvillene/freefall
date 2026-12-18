import type { Callsign } from "../command/callsigns.ts";

type Attrs = Record<string, string | number | boolean | null | undefined>;
type Handlers = Partial<Record<keyof HTMLElementEventMap, (e: Event) => void>>;
/** Attributes, plus `on` for event handlers. */
type Props = { on?: Handlers } & Record<string, string | number | boolean | null | undefined | Handlers>;
type Child = Node | string | null | undefined | false;

/** Tiny element builder: attributes as strings, `on*` handlers, text children escaped by the DOM. */
export function h<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  attrs: Props = {},
  ...children: Child[]
): HTMLElementTagNameMap[K] {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === "on" || v === null || v === undefined || v === false) continue;
    el.setAttribute(k, v === true ? "" : String(v));
  }
  for (const [ev, fn] of Object.entries(attrs.on ?? {})) el.addEventListener(ev, fn as EventListener);
  for (const c of children) if (c) el.append(c);
  return el;
}

const SVG_NS = "http://www.w3.org/2000/svg";
export function svg(tag: string, attrs: Attrs = {}, ...children: (SVGElement | null)[]): SVGElement {
  const el = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v !== null && v !== undefined && v !== false) el.setAttribute(k, String(v));
  for (const c of children) if (c) el.append(c);
  return el;
}

/** Inline icons (24px grid, stroke = currentColor). Drawn for this project. */
const ICONS: Record<string, string> = {
  mic: "M12 3a3 3 0 0 1 3 3v6a3 3 0 0 1-6 0V6a3 3 0 0 1 3-3Z M5.5 11a6.5 6.5 0 0 0 13 0 M12 17.5V21",
  wave: "M3 12h2 M7 8v8 M11 5v14 M15 8v8 M19 10v4 M21 12h0",
  clock: "M12 7v5l3 2 M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18Z",
  pause: "M9 6v12 M15 6v12",
  check: "M5 12.5l4.5 4.5L19 7.5",
  alert: "M12 7v6 M12 17h.01",
  question: "M9.5 9a2.5 2.5 0 1 1 3.5 2.3c-.6.3-1 .9-1 1.6V14 M12 17.5h.01",
  sessions: "M4 6h16 M4 12h16 M4 18h10",
  fit: "M4 9V4h5 M20 9V4h-5 M4 15v5h5 M20 15v5h-5",
  plus: "M12 5v14 M5 12h14",
  minus: "M5 12h14",
  motion: "M3 12c3-6 6 6 9 0s6 6 9 0",
  flask: "M9 3h6 M10 3v6L4.5 18.5A1.5 1.5 0 0 0 5.8 21h12.4a1.5 1.5 0 0 0 1.3-2.5L14 9V3",
  branch: "M6 3v12 M18 9a3 3 0 1 0 0-6 3 3 0 0 0 0 6Z M6 21a3 3 0 1 0 0-6 3 3 0 0 0 0 6Z M18 9a9 9 0 0 1-9 9",
  send: "M4 12l16-8-6 16-2.5-6.5L4 12Z",
  target: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18Z M12 16a4 4 0 1 0 0-8 4 4 0 0 0 0 8Z",
};

export function icon(name: keyof typeof ICONS | string, cls = ""): SVGElement {
  const el = svg("svg", { viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", "stroke-width": 1.8, "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true", class: `ico ${cls}`.trim() });
  el.append(svg("path", { d: ICONS[name] ?? "" }));
  return el;
}

export function paintVars(el: HTMLElement, cs: Callsign): void {
  el.style.setProperty("--c", cs.color);
  el.style.setProperty("--a", cs.accent);
  el.style.setProperty("--c2", `color-mix(in oklab, ${cs.color} 55%, #4fd1ff)`);
}

/** The orb: halo, ripple, clipped gradient body with gloss, status ring, badge. */
export function orb(cs: Callsign | null, size: number, badge: string | null = null): HTMLElement {
  const o = h(
    "span",
    { class: "orb", "aria-hidden": "true" },
    h("span", { class: "orb__halo" }),
    h("span", { class: "orb__ripple" }),
    h("span", { class: "orb__body" }, h("span", { class: "orb__core" }), h("span", { class: "orb__gloss" })),
    h("span", { class: "orb__ring" }),
    badge ? h("span", { class: "orb__badge" }, icon(badge)) : null,
  );
  o.style.setProperty("--size", `${size}px`);
  if (cs) paintVars(o, cs);
  return o;
}
