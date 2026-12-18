/**
 * Voice input for the command bar, behind one small interface so the source
 * can change without touching the UI.
 *
 *  - `simulated`: replays a scripted utterance word by word. Used by tests and
 *    by the "Simuler la voix" button. Never touches the microphone.
 *  - `web-speech`: the browser's SpeechRecognition. Only constructed when the
 *    user clicks the mic, which is when the browser asks for permission.
 *    EXPERIMENTAL: not exercised by any automated test (that would need a mic
 *    permission), and on Chrome the audio is sent to Google's servers.
 *  - Freefall's own voice is NOT available here: the brain's WebSocket only
 *    accepts clients without an Origin header (browsers always send one) and
 *    `live.transcript` frames go to the session that started live mode. See
 *    README "Vocal Freefall".
 */
export interface VoiceEvents {
  onPartial(text: string): void;
  onFinal(text: string): void;
  onState(state: "listening" | "idle" | "error", detail?: string): void;
}

export interface VoiceInput {
  kind: "simulated" | "web-speech";
  label: string;
  /** True when audio really comes from a microphone. */
  real: boolean;
  start(events: VoiceEvents): void;
  stop(): void;
}

/** Splits the script into growing partial transcripts, then a final one. */
export function createSimulatedVoice(
  script: string,
  timing: { stepMs: number; schedule?: (fn: () => void, ms: number) => unknown; cancel?: (h: unknown) => void } = { stepMs: 140 },
): VoiceInput {
  const schedule = timing.schedule ?? ((fn, ms) => setTimeout(fn, ms));
  const cancel = timing.cancel ?? ((h) => clearTimeout(h as ReturnType<typeof setTimeout>));
  let handles: unknown[] = [];
  return {
    kind: "simulated",
    label: "Voix simulée (aucun micro)",
    real: false,
    start(ev) {
      const words = script.split(/\s+/).filter(Boolean);
      ev.onState("listening");
      words.forEach((_, i) => {
        handles.push(
          schedule(() => {
            const text = words.slice(0, i + 1).join(" ");
            if (i < words.length - 1) ev.onPartial(text);
            else {
              ev.onFinal(text);
              ev.onState("idle");
            }
          }, timing.stepMs * (i + 1)),
        );
      });
      if (words.length === 0) ev.onState("idle");
    },
    stop() {
      handles.forEach(cancel);
      handles = [];
    },
  };
}

interface SpeechRecognitionLike {
  lang: string;
  interimResults: boolean;
  continuous: boolean;
  onresult: ((e: { resultIndex: number; results: ArrayLike<{ isFinal: boolean; 0: { transcript: string } }> }) => void) | null;
  onerror: ((e: { error: string }) => void) | null;
  onend: (() => void) | null;
  start(): void;
  stop(): void;
}

type SpeechCtor = new () => SpeechRecognitionLike;

export function webSpeechAvailable(w: unknown = globalThis): boolean {
  const g = w as { SpeechRecognition?: SpeechCtor; webkitSpeechRecognition?: SpeechCtor };
  return typeof (g.SpeechRecognition ?? g.webkitSpeechRecognition) === "function";
}

export function createWebSpeechVoice(lang = "fr-FR", w: unknown = globalThis): VoiceInput | null {
  const g = w as { SpeechRecognition?: SpeechCtor; webkitSpeechRecognition?: SpeechCtor };
  const Ctor = g.SpeechRecognition ?? g.webkitSpeechRecognition;
  if (!Ctor) return null;
  let rec: SpeechRecognitionLike | null = null;
  return {
    kind: "web-speech",
    label: "Micro du navigateur (expérimental, non testé)",
    real: true,
    start(ev) {
      rec = new Ctor();
      rec.lang = lang;
      rec.interimResults = true;
      rec.continuous = false;
      rec.onresult = (e) => {
        let text = "";
        let final = false;
        for (let i = 0; i < e.results.length; i++) {
          text += e.results[i]![0].transcript;
          final = e.results[i]!.isFinal;
        }
        (final ? ev.onFinal : ev.onPartial)(text.trim());
      };
      rec.onerror = (e) => ev.onState("error", e.error);
      rec.onend = () => ev.onState("idle");
      ev.onState("listening");
      rec.start();
    },
    stop() {
      rec?.stop();
      rec = null;
    },
  };
}
