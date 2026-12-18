# Agent Atlas

A zoomable map of agents grouped by project. Each agent is a colored orb on a ring around its project. Zooming in shows each agent's tasks, then the full todo list, its session and its worktree. A command bar lets you name an agent and give it an order by voice or text.

> **Status: prototype. Everything is simulated.**
> - **Data:** without a live source, the map shows the fixture (`packages/agent-graph-contract/fixtures/…`). It is synthetic, and the yellow banner always says so.
> - **Orders:** no order reaches an agent. The dev server records them (dry run). The static build keeps them in the page.
> - **Voice:** the "Simuler la voix" button replays a scripted sentence and never touches the microphone. The browser mic button exists, but it has never been tested for real (see "Vocal").
> - **Orca:** the Orca adapter exists and is unit-tested with a fake runner. Nothing calls it.

## Run it

No dependencies to install. Node ≥ 22.18 runs the tests; the dev server needs Node ≥ 22.13 (`stripTypeScriptTypes`).

```bash
cd web/agent-atlas
node scripts/serve.mjs                       # http://127.0.0.1:4410/  (fixture, orders simulated)
ATLAS_EVENTS=/path/log.json node scripts/serve.mjs   # serves a real contract log at /api/events (polled every 5 s)
node scripts/build.mjs                       # static dist/ (fixture + in-page simulation)
node --test --experimental-strip-types "test/*.test.ts" "test/*.test.mjs"
tsc --noEmit -p .
```

The dev server listens on 127.0.0.1 only and refuses any other `Host` with 421, which blocks DNS rebinding. It serves only the viewer and the contract package (path traversal is refused) and strips TypeScript on the fly with `node:module`. It sends a strict CSP and `Permissions-Policy: microphone=(self)`. `POST /api/command` requires the same origin and `application/json`, caps the body at 16 KB (413), and records only the known fields.

## What the map shows

| Level | Zoom | Visible |
|---|---|---|
| **Agents** (key 1) | overview | Only the agents: orbs on each project's ring, with name and state. Spawn links (parent → sub-agent) are drawn. |
| **Tâches** (key 2) | ≥ 1.0 | Task satellites on the outer side of each orb, with a progress ring. In-progress tasks are labeled with their %. Worktrees appear as a ◇ node linked to every agent in them ("worktree agent-atlas · 3 agents"). |
| **Détail** (key 3) | ≥ 1.9 | A card for the agent in focus (selected, or nearest the center). It shows the todo list (in progress, to do, closed), progress `done/total` (or "non rapportée", never 0 %), session, worktree with branch and path, the other agents in that worktree (clickable), the terminal, and a "Donner un ordre" button. |

Other controls: wheel/pinch to zoom around the cursor, drag to pan, click an orb to fly to it. `S` opens the sessions drawer, grouped as running, waiting, not resumed, paused, closed and unknown. `0` fits everything, `/` jumps to the command bar.

**States.** Every state is written as text next to the orb, never conveyed by color or motion alone.

| State | Orb |
|---|---|
| travaille / démarre | turning gradient, halo pulse, ripple |
| attend une réponse | amber ring blinking, badge `?` (takes precedence over "stale": an agent waiting for you is silent by design) |
| **session non reprise** | the contract's `stale`: an active agent with no event for 5 min. Grey dashed orb, clock badge, "non reprise · il y a 23 min" |
| en pause | dimmed, pause badge |
| terminé / annulé, en échec | dimmed with a check / red ring with `!` |
| inconnu (inferred or never seen) | dotted empty circle with `?` |

**One color per agent.** The color is also its name: Azur, Corail, Jade, Ambre… (16 names, then "Jade 2"). The assignment is deterministic, so the same log always gives the same names.

**Reduced motion.** With `prefers-reduced-motion: reduce`, or the 〜 button, no animation runs and camera moves are instant. "Travaille" then shows as a solid ring. Checked in a browser: 18 running animations normally, 0 in reduced mode.

## Contract changes (`packages/agent-graph-contract`, still v0 draft)

These are additive and optional, and the validator, JSON Schema and derive stay in step:

- `agent.started` accepts `sessionId`, `worktree: {path, branch?}` and `terminal` (the opaque terminal handle, needed to address an order).
- New `agent.worktree {agentId, worktree}` event, to attach a worktree once the source learns it. It is **not** a sign of life: it does not refresh `lastEventAt`, so it cannot make a stale agent look live. A new `agent.started` for the same agent replaces its session, worktree and terminal (null when omitted).
- `AgentNode` gets `sessionId`, `worktree` and `terminal`. Each is `null` when unknown, never guessed. **Several agents can share one worktree**; tests cover it.
- The fixture gains sessions, a worktree shared by 3 agents, an agent without a worktree, a paused agent and an unresumed session. All ids stay `fixture-`.
- The tests used to import `vitest`, which is not installed: they failed before this work. They now use `node:test`, with the same assertions. The `test` script uses a glob, because under Node 24 `node --test test/` loads the directory as a module.

## Ordering an agent

Design: `src/command/`.

1. **Target.** Say or type `"<nom>, <ordre>"`. Lead-ins are accepted: "dis à Jade…", "agent Jade…". The parser (`target.ts`) resolves in this order:
   1. **an exact callsign: targets directly;**
   2. a name one letter away (misheard speech): **a suggestion only**, which must be clicked even when there is a single candidate. "sauve les changements" is one letter from "Sauge";
   3. the whole words of the agent's label, only before a comma ("l'agent accessibilité, …"): **also a suggestion**;
   4. a name given before a comma that matches nothing: `none`. **It never falls back on the selection;**
   5. no name at all: the agent selected on the map, shown as "(sélection sur la carte)".

   **It never picks silently.** Only an exact name, or the selection when no name is said, targets directly. Several matches mean `ambiguous` and the UI asks which one. A choice made in that list only counts while that agent is still a candidate for the current text. While you type, the targeted orb is highlighted on the map.
2. **Addressability.** Done, failed, cancelled, unknown and inferred agents are refused, with the reason shown. A waiting agent or an unresumed session gets a warning.
3. **Confirmation.** Always required. The card names the agent, the exact order and the channel ("Simulation : aucun agent ne recevra cet ordre"). **The command is frozen when the card opens.** Sending sends exactly that object, after re-checking the agent's state. The card closes as soon as the text, the voice or the map selection changes. The order is sanitized to one line of at most 2000 characters: a newline sent to a terminal with Enter would submit several prompts.
4. **Channel.** `CommandChannel` is an interface. Each result says whether it was `simulated` and whether it was `delivered`, and the history shows "SIMULÉ".
   - `createDryRunChannel()` is the default in the static build.
   - `createHttpChannel('/api/command')` posts to the dev server, which only records the order (`GET /api/commands`).
   - `createOrcaCliChannel({exec})` builds `orca terminal send --terminal <handle> --text <ordre> --enter --json`, the form documented by `orca skills get orca-cli`. It runs through an **injected** runner, refuses an agent without a terminal and surfaces `agent_prompt_blocked`. **It is not wired anywhere.** Not checked: how the Orca CLI parses a `--text` value starting with `-`. Check this before wiring, and switch to `--text=<ordre>` if needed.

### Vocal

What I checked in the Freefall code:

- The brain's WebSocket (`src/freefall/server/__init__.py`) only accepts clients **without an `Origin` header** (`origins=[None]`). Browsers always send one, so a web page cannot connect to it directly.
- `live.transcript {role, text, final}` (`protocol/freefall-protocol.v1.json`) is sent to the session that started live mode. The microphone is the client's: PCM audio arrives in binary frames from the macOS app. A second client would open a separate session; it would not see the app's transcripts.
- **So Atlas does not use Freefall's voice today.** It would take one of two changes outside this work: a brain-side fan-out of the user's transcripts to a local subscriber, or a relay process (no Origin) that forwards `live.transcript role=user final=true` to Atlas.

In Atlas, `voice.ts` offers:

- `createSimulatedVoice`: used by the tests and the button. No microphone.
- `createWebSpeechVoice`: the browser's SpeechRecognition. It starts only on a click on the mic orb, which is when the browser asks for permission. **Never tested, because that would mean granting the mic.** On Chrome the audio goes to Google's servers.

## What remains to wire and test for real

1. **Real data.** A source (Orca, the brain) must write contract events, then run `ATLAS_EVENTS=…`. The real `terminal` handle must come from `orca worktree ps` (`paneKey`) joined with `orca terminal list`. Orca notes that `agentIdentity` is only the agent type.
2. **Orca bridge.** Decide who runs `createOrcaCliChannel`: the dev server behind an explicit opt-in, an Orca plugin, or an MCP tool. Test it first on a throwaway Orca terminal. Then mark the channel `simulated: false`; the UI already shows "Canal réel".
3. **Selection fallback before a real channel.** A voice transcript has no comma, so "Zorglub lance les tests" with an agent selected goes to that agent. The "(sélection sur la carte)" mention and the confirmation card show it, but before a real channel this needs a stricter rule: an explicit confirmation of the target, or refusing when the first word looks like a name.
4. **Freefall voice.** Transcript fan-out on the brain side (see above), or a manual test of the browser mic. Voice confirmation ("confirme") does not exist: confirmation is a click or Enter.
5. **Contract.** If `sessionId`/`worktree`/`terminal` are kept, the Python and Swift sides must produce and validate them (the JSON Schema is updated).

## Design references and licenses

- **SmoothUI Siri Orb** (MIT, Edu Calvo): the idea of an orb made of layered conic gradients turning on an `@property --angle`, with states (idle, listening, thinking…) and `prefers-reduced-motion` support. **Rewritten in CSS here; no code copied, nothing installed.** The original depends on React, Motion and Tailwind.
- **ReUI, "AI Agent Builder" flow blocks**: inspiration for the agent tree with status chips. These blocks require a paid ReUI Pro license and their code is not public. **Nothing reused**, only the general idea.
- **shadcn/ui**: the token spirit (neutral palette, hairline borders, 0.625 rem radius, glass surfaces) is reproduced as plain CSS. No component was installed. shadcn/ui is distributed under MIT; the license file was not reread for this work.

## Tests

`node --test …` covers 45 tests in the viewer and 14 in the contract:

- **Contract:** derive, validator, schema ↔ validator parity, shared worktrees.
- **Callsigns:** unique, stable, independent of order.
- **Resolution:** separator, voice without punctuation, lead-in, ambiguity by label and by misheard name, suggestion only (near name or label, even with a pinned agent), whole-word labels, none, an unknown name never falling back on the selection, every agent of the fixture.
- **Addressability; channels:** dry run, HTTP, Orca adapter with a fake runner (argv, refusal without a terminal, blocked prompt). Simulated voice.
- **Model:** levels, states, session groups, layout, worktrees, todo order, relative time. **Camera.**
- **Loader:** live source vs fixture, static build, explicit source never replaced.
- **Server:** loopback, TS transpilation, traversal, foreign Host (421), dry-run command, known fields only, cross-origin/empty/oversized/non-JSON refused, `ATLAS_EVENTS`. **Build:** `.js` imports.

Browser check in headless Chromium (isolated Playwright, no session, no mic permission):

- the 3 levels;
- the full command flow: target, ambiguous, none, refused, warning, confirmation, simulated send recorded by the server;
- the review cases: an unknown name with an agent selected is refused, "sauve…" is only a suggestion, and editing the text after confirming closes the card. What gets sent is exactly what was shown;
- simulated voice;
- reduced motion;
- static build;
- 0 console errors.

Screenshots: `docs/screenshots/`.

## Known limits

- Layout is a simple grid of rings. At ~10+ agents per project or many projects, labels will collide. No clustering.
- At the Tâches level, at most 6 satellites per agent. The detail card lists everything.
- Relative times use the snapshot instant, not the clock: the fixture always shows "il y a 23 min".
- No persistence of the 〜 toggle, no URL deep link to an agent.
