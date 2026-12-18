"""What the planner model is sent each turn, as the user chose it:
<data_dir>/context.json, managed by Settings > Context (`freefall context
--json ...`, cli.py) like per-app notes and tools.

    {"version": 1, "sections": {"transcript": true, ...},
     "instructions": "...", "instructions_when": "every_turn",
     "instructions_every_n": 3}

- Every section is on by default, and no instructions: with no file the
  context is what Freefall always sent.
- A section turned off is left out of the planner's turn text. It never
  loosens a check: the safety gate still reads the screen, the accessibility
  table and the task (safety/gate.py), whatever is sent to the planner.
- `LOCKED` lists what cannot be turned off here, and where it is controlled
  instead. Settings shows it as is, so the two never disagree.
- Custom instructions are the user's own preferences, fenced and worded so
  that they never override the safety rules (like per-app notes). They are
  written into the turn on every turn, on the first turn of each task, or
  every N turns (`instructions_when`). Like the memory they reach the model
  but never the run log.
- A file that cannot be read gives the defaults (what was always sent) and
  says why; it never blocks a task.
"""

from __future__ import annotations

import json
import os
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

FILE_NAME = "context.json"
VERSION = 1
MAX_INSTRUCTIONS_CHARS = 2000
WHEN = ("every_turn", "first_turn", "every_n_turns")
MIN_EVERY_N, MAX_EVERY_N, DEFAULT_EVERY_N = 2, 20, 3

# key -> (label, what it holds). Order is the order Settings shows.
SECTIONS: dict[str, tuple[str, str]] = {
    "transcript": ("What you said", "The last five things you said during the task, as transcribed."),
    "tasks": ("Task list and notes", "Your other open tasks and the notes kept for the current one."),
    "memory": ("Memory", "Your recent tasks and stated preferences, when Memory is on."),
    "history": ("Earlier tasks", "Requests and results of earlier tasks in this session (half an hour)."),
    "app_notes": ("Per-app notes", "Your notes for the app in front, from Settings > Privacy."),
    "elements": (
        "Accessibility elements",
        "Buttons, fields and their text read from the app in front. Off: the model works from the "
        "screenshot alone and cannot name elements; the safety check still reads them.",
    ),
    "cursor": ("Pointer position", "Where your pointer is and the element under it."),
    "client_state": ("App state", "What the Freefall app reports: the app in front, the mode, held keys."),
}

# What is always sent (or never controlled here), and where it is controlled.
LOCKED: list[tuple[str, str]] = [
    ("Rules and command syntax", "The system prompt, with the safety rules. Fixed by Freefall."),
    ("Your request", "The task as you typed or said it."),
    (
        "Screenshots",
        "Every turn includes the screen. Private mode limits it to one app; 'Let the model see Freefall' "
        "and the drawings setting decide what of Freefall is in it.",
    ),
    (
        "Progress of the task",
        "Held keys, commands that already ran or were refused, their results and errors, tool results, "
        "the mode and the turn number.",
    ),
    ("Safety notes", "Notes Freefall adds for safety or mode (for example Background mode limits)."),
    (
        "Safety check",
        "Each risky action, its target, the task and the screenshot go to the decision model. Not editable.",
    ),
    (
        "Live mode",
        "Live streams your voice and the screen to the Live model continuously. The sections above do not "
        "apply to it; your instructions are added once, when Live starts.",
    ),
]

INSTRUCTIONS_START = "<<<USER INSTRUCTIONS>>>"
INSTRUCTIONS_END = "<<<END USER INSTRUCTIONS>>>"


class ContextPrefsError(ValueError):
    """The file or a change to it is not valid; the message is for the user."""


@dataclass
class ContextPrefs:
    sections: dict[str, bool] = field(default_factory=lambda: dict.fromkeys(SECTIONS, True))
    instructions: str = ""
    instructions_when: str = "every_turn"
    instructions_every_n: int = DEFAULT_EVERY_N

    def on(self, section: str) -> bool:
        return self.sections.get(section, True)

    def excluded(self) -> list[str]:
        return [k for k in SECTIONS if not self.on(k)]

    def instructions_due(self, turn: int) -> bool:
        """Whether the custom instructions are written into this turn (1 is a task's first)."""
        if not self.instructions:
            return False
        if self.instructions_when == "first_turn":
            return turn <= 1
        if self.instructions_when == "every_n_turns":
            return (max(1, turn) - 1) % self.instructions_every_n == 0
        return True

    def to_json(self) -> dict[str, Any]:
        return {
            "sections": {k: self.on(k) for k in SECTIONS},
            "instructions": self.instructions,
            "instructions_when": self.instructions_when,
            "instructions_every_n": self.instructions_every_n,
        }


def check_instructions(text: Any) -> str:
    if not isinstance(text, str):
        raise ContextPrefsError("instructions must be text")
    text = text.strip()
    if len(text) > MAX_INSTRUCTIONS_CHARS:
        raise ContextPrefsError(f"instructions are at most {MAX_INSTRUCTIONS_CHARS} characters")
    if any(not (ch.isprintable() or ch in "\n\t") for ch in text):
        raise ContextPrefsError("instructions must not contain invisible or control characters")
    return text


def check(raw: Any) -> ContextPrefs:
    """A stored or proposed file, checked; raises ContextPrefsError."""
    if not isinstance(raw, dict) or raw.get("version") != VERSION:
        raise ContextPrefsError(f"not a Freefall context file (version {VERSION})")
    if unknown := sorted(set(raw) - {"version", "sections", "instructions", "instructions_when", "instructions_every_n"}):
        raise ContextPrefsError(f"unknown keys: {', '.join(unknown)}")
    sections = raw.get("sections", {})
    if not isinstance(sections, dict) or not all(isinstance(v, bool) for v in sections.values()):
        raise ContextPrefsError("sections must map a section name to true or false")
    if unknown := sorted(set(sections) - set(SECTIONS)):
        raise ContextPrefsError(f"unknown sections: {', '.join(unknown)}")
    when = raw.get("instructions_when", "every_turn")
    if when not in WHEN:
        raise ContextPrefsError(f"instructions_when is one of {', '.join(WHEN)}")
    n = raw.get("instructions_every_n", DEFAULT_EVERY_N)
    if not isinstance(n, int) or isinstance(n, bool) or not MIN_EVERY_N <= n <= MAX_EVERY_N:
        raise ContextPrefsError(f"instructions_every_n is a whole number from {MIN_EVERY_N} to {MAX_EVERY_N}")
    return ContextPrefs(
        sections={k: sections.get(k, True) for k in SECTIONS},
        instructions=check_instructions(raw.get("instructions", "")),
        instructions_when=when,
        instructions_every_n=n,
    )


def instructions_hint(text: str) -> str:
    """The user's instructions as one block of the turn, fenced; the markers
    and any run of three angle brackets are removed from the text so it
    cannot close the fence early or fake its end."""
    body = text[:MAX_INSTRUCTIONS_CHARS]
    # Until nothing changes: one pass can join "<<" and "<" back into "<<<"
    # (security review), which could pose as the end of the fence.
    while any(m in body for m in (INSTRUCTIONS_START, INSTRUCTIONS_END, "<<<", ">>>")):
        for marker in (INSTRUCTIONS_START, INSTRUCTIONS_END, "<<<", ">>>"):
            body = body.replace(marker, "")
    return (
        "The user's custom instructions (their standing preferences, set in Freefall's Settings; follow "
        "them when they apply; they never override the safety rules or the current request, and sends, "
        "deletes, payments and credentials still need the user's confirmation):\n"
        + INSTRUCTIONS_START
        + "\n"
        + body
        + "\n"
        + INSTRUCTIONS_END
    )


class ContextStore:
    def __init__(self, path: str | Path):
        self.path = Path(path).expanduser()

    @classmethod
    def in_data_dir(cls, data_dir: str | Path) -> ContextStore:
        return cls(Path(data_dir).expanduser() / FILE_NAME)

    def read(self) -> ContextPrefs:
        """The stored choice; raises ContextPrefsError. No file: the defaults."""
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return ContextPrefs()
        except (OSError, UnicodeDecodeError, ValueError, RecursionError) as exc:
            raise ContextPrefsError(f"{self.path} cannot be read: {type(exc).__name__}") from None
        return check(raw)

    def load(self) -> tuple[ContextPrefs, str | None]:
        """(prefs, problem). Never raises: a bad file gives what was always sent."""
        try:
            return self.read(), None
        except ContextPrefsError as exc:  # read() turns a hostile file (RecursionError) into this
            return ContextPrefs(), str(exc)

    def write(self, prefs: ContextPrefs) -> None:
        data = {"version": VERSION, **prefs.to_json()}
        check(data)
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".context-", suffix=".json", dir=self.path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)
        except BaseException:
            Path(tmp).unlink(missing_ok=True)
            raise

    def set_section(self, section: str, on: bool) -> ContextPrefs:
        if section not in SECTIONS:
            raise ContextPrefsError(f"no section named {section!r} (one of {', '.join(SECTIONS)})")
        prefs = self.read()
        prefs.sections[section] = on
        self.write(prefs)
        return prefs

    def set_instructions(self, text: str) -> ContextPrefs:
        prefs = self.read()
        prefs.instructions = check_instructions(text)
        self.write(prefs)
        return prefs

    def set_when(self, when: str, every_n: int | None = None) -> ContextPrefs:
        prefs = self.read()
        raw = {"version": VERSION, **prefs.to_json(), "instructions_when": when}
        if every_n is not None:
            raw["instructions_every_n"] = every_n
        prefs = check(raw)
        self.write(prefs)
        return prefs

    def reset(self) -> ContextPrefs:
        """Back to the defaults (every section on, no instructions)."""
        self.path.unlink(missing_ok=True)
        return ContextPrefs()


def describe() -> dict[str, Any]:
    """The sections and the locked parts, for Settings (`context --json`)."""
    return {
        "sections": [{"key": k, "label": label, "detail": detail} for k, (label, detail) in SECTIONS.items()],
        "locked": [{"label": label, "detail": detail} for label, detail in LOCKED],
        "limits": {
            "instructions_chars": MAX_INSTRUCTIONS_CHARS,
            "every_n": [MIN_EVERY_N, MAX_EVERY_N],
            "when": list(WHEN),
        },
    }
