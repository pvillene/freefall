import type { Vec } from "./model.ts";

/** Pan/zoom state. `x,y` is the world point shown at the viewport center. */
export interface Camera {
  x: number;
  y: number;
  scale: number;
}

export const MIN_SCALE = 0.35;
export const MAX_SCALE = 6;

export const clampScale = (s: number) => Math.min(MAX_SCALE, Math.max(MIN_SCALE, s));

export function toScreen(c: Camera, p: Vec, vw: number, vh: number): Vec {
  return { x: (p.x - c.x) * c.scale + vw / 2, y: (p.y - c.y) * c.scale + vh / 2 };
}

export function toWorld(c: Camera, s: Vec, vw: number, vh: number): Vec {
  return { x: (s.x - vw / 2) / c.scale + c.x, y: (s.y - vh / 2) / c.scale + c.y };
}

/** Zoom by `factor` keeping the world point under `anchor` (screen) still. */
export function zoomAt(c: Camera, factor: number, anchor: Vec, vw: number, vh: number): Camera {
  const scale = clampScale(c.scale * factor);
  const w = toWorld(c, anchor, vw, vh);
  return { scale, x: w.x - (anchor.x - vw / 2) / scale, y: w.y - (anchor.y - vh / 2) / scale };
}

export function fit(bounds: { minX: number; minY: number; maxX: number; maxY: number }, vw: number, vh: number, pad = 80): Camera {
  const w = Math.max(1, bounds.maxX - bounds.minX);
  const h = Math.max(1, bounds.maxY - bounds.minY);
  const scale = clampScale(Math.min((vw - pad * 2) / w, (vh - pad * 2) / h));
  return { x: (bounds.minX + bounds.maxX) / 2, y: (bounds.minY + bounds.maxY) / 2, scale };
}

/** Smooth step between two cameras; zoom interpolated in log space so it feels even. */
export function lerpCamera(a: Camera, b: Camera, t: number): Camera {
  const e = t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
  return {
    x: a.x + (b.x - a.x) * e,
    y: a.y + (b.y - a.y) * e,
    scale: Math.exp(Math.log(a.scale) + (Math.log(b.scale) - Math.log(a.scale)) * e),
  };
}

/** Index of the point closest to the viewport center, within `maxDist` screen px. */
export function nearestToCenter(c: Camera, points: readonly Vec[], vw: number, vh: number, maxDist = Infinity): number {
  let best = -1;
  let bestD = maxDist;
  points.forEach((p, i) => {
    const s = toScreen(c, p, vw, vh);
    const d = Math.hypot(s.x - vw / 2, s.y - vh / 2);
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  });
  return best;
}
