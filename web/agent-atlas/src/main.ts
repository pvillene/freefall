import { assignCallsigns } from "./command/callsigns.ts";
import { createDryRunChannel, createHttpChannel, type CommandChannel } from "./command/channel.ts";
import { loadSnapshot, SourceError } from "./sources/load.ts";
import { Atlas } from "./view/atlas.ts";
import { Chrome } from "./view/chrome.ts";
import { CommandBar } from "./view/commandbar.ts";
import { h } from "./view/dom.ts";
import { buildModel, type AtlasModel } from "./view/model.ts";

const POLL_MS = 5000;
/** Set by scripts/build.mjs: no dev server behind this page. */
const STATIC_BUILD = !!document.querySelector('meta[name="atlas-build"][content="static"]');

async function pickChannel(): Promise<CommandChannel> {
  // The dev server answers /api/health; a static build has no server, so orders stay in the page.
  if (STATIC_BUILD) return createDryRunChannel();
  try {
    const r = await fetch("/api/health", { cache: "no-store" });
    if (r.ok) return createHttpChannel("/api/command");
  } catch {
    /* static hosting */
  }
  return createDryRunChannel();
}

async function boot() {
  const app = document.getElementById("app")!;
  const stage = h("main", { class: "stage", "aria-label": "Carte des agents" });
  let model: AtlasModel | null = null;

  const atlas = new Atlas(stage, {
    onSelect: () => bar.selectionChanged(),
    onOrder: (id) => {
      atlas.select(id);
      bar.focus(`${model!.callsigns.get(id)!.name}, `);
    },
    onLevel: (l) => chrome.setLevel(l),
  });
  const chrome = new Chrome({
    level: (l) => atlas.goToLevel(l),
    zoom: (f) => atlas.zoomBy(f),
    fit: () => atlas.fitAll(),
    calm: (on) => document.documentElement.classList.toggle("calm", on),
    goTo: (id) => {
      atlas.select(id);
      atlas.flyToAgent(id);
    },
  });
  const bar = new CommandBar({
    channel: await pickChannel(),
    roster: () => ({ agents: model?.snapshot.agents ?? [], callsigns: model?.callsigns ?? assignCallsigns([]) }),
    pinned: () => atlas.getSelected(),
    onTarget: (id) => atlas.highlight(id),
  });
  app.append(stage, chrome.root, bar.el);

  const show = async (refit: boolean) => {
    const loaded = await loadSnapshot(location.search, fetch, { api: !STATIC_BUILD });
    model = buildModel(loaded.snapshot);
    chrome.setSource(loaded.snapshot.source, loaded.from, loaded.snapshot.asOf);
    chrome.setModel(model);
    atlas.setModel(model, { refit });
    bar.refresh();
    return loaded.poll;
  };

  try {
    if (await show(true))
      setInterval(
        () =>
          void show(false).then(
            () => chrome.setUnreachable(null),
            // Keep the last snapshot on screen, but say it is no longer fresh.
            (e: unknown) => (console.warn("[atlas] live source unreachable:", e), chrome.setUnreachable(new Date())),
          ),
        POLL_MS,
      );
  } catch (e) {
    const details = e instanceof SourceError ? e.details.join("\n") : String(e);
    app.append(h("div", { class: "error-panel" }, h("div", { class: "glass" }, h("h2", {}, "Impossible de charger les données"), h("p", {}, (e as Error).message), h("pre", {}, details))));
  }

  addEventListener("keydown", (e) => {
    const typing = (e.target as HTMLElement).closest("input,textarea");
    if (typing) return;
    if (e.key === "/") {
      e.preventDefault();
      bar.focus();
    } else if (e.key === "+" || e.key === "=") atlas.zoomBy(1.4);
    else if (e.key === "-") atlas.zoomBy(1 / 1.4);
    else if (e.key === "0") atlas.fitAll();
    else if (e.key === "s" || e.key === "S") chrome.toggleDrawer();
    else if (e.key === "Escape") atlas.select(null);
    else if (["1", "2", "3"].includes(e.key)) atlas.goToLevel((Number(e.key) - 1) as 0 | 1 | 2);
  });

  // Exposed for the automated browser check only (read-only handles).
  (window as unknown as { __atlas: unknown }).__atlas = { atlas, bar, getModel: () => model };
}

void boot();
