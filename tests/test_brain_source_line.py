"""The brain names the folder its code came from at startup, and the app's
launcher for a source build (BrainLaunch.pinBootstrap) runs that folder's
code even when the Python's own install points at another checkout."""

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

import freefall.cli as cli

SRC = Path(cli.__file__).resolve().parent.parent
REPO = SRC.parent


def _bootstrap() -> str:
    # The Swift literal is the source of truth: read it, so the two never drift.
    swift = (REPO / "app/Sources/FreefallCore/BrainLaunch.swift").read_text()
    body = swift.split('public static let pinBootstrap = """\n', 1)[1].split('    """', 1)[0]
    return "\n".join(line[4:] if line.startswith("    ") else line for line in body.splitlines())


def test_source_line_names_the_loaded_code():
    assert cli.source_line() == f"brain code: {SRC / 'freefall'}"
    assert cli.source_line("/x/src/freefall") == "brain code: /x/src/freefall"


def _env(tmp: Path) -> dict:
    # No PYTHONPATH: nothing may hide which copy a Python really imports.
    return {"HOME": str(tmp), "FREEFALL_DATA_DIR": str(tmp / "data"), "PATH": "/usr/bin:/bin"}


def _run(tmp: Path, src: str, *args: str, python: str = sys.executable) -> subprocess.CompletedProcess:
    return subprocess.run(
        [python, "-I", "-u", "-c", _bootstrap(), src, *args],
        capture_output=True,
        text=True,
        env=_env(tmp),
        cwd=tmp,
        timeout=60,
    )


def test_pinned_launcher_runs_this_checkout(tmp_path):
    r = _run(tmp_path, str(SRC), "-m", "freefall.cli", "context", "--json", "instructions", "--", "Be brief")
    assert r.returncode == 0, r.stderr
    assert json.loads(r.stdout.splitlines()[-1])["prefs"]["instructions"] == "Be brief"
    assert json.loads((tmp_path / "data/context.json").read_text())["instructions"] == "Be brief"


def test_pinned_launcher_refuses_another_copy(tmp_path):
    empty = tmp_path / "empty-src"
    empty.mkdir()
    r = _run(tmp_path, str(empty), "-m", "freefall.cli", "--version")
    # Without freefall in that folder, Python must not quietly fall back to an
    # installed copy: either the import fails or the launcher refuses it.
    assert r.returncode != 0
    assert "this app's brain is in" in r.stderr or "No module named" in r.stderr
    bad = _run(tmp_path, str(SRC), "freefall.cli", "--version")
    assert bad.returncode != 0 and "expected -m freefall.cli" in bad.stderr
    assert not os.path.exists(tmp_path / "data/context.json")


def test_pinned_launcher_accepts_a_linked_checkout(tmp_path):
    # The app may reach its checkout through a symlink: the check compares real paths.
    link = tmp_path / "linked-src"
    link.symlink_to(SRC, target_is_directory=True)
    r = _run(tmp_path, str(link), "-m", "freefall.cli", "context", "--json", "show")
    assert r.returncode == 0, r.stderr
    assert json.loads(r.stdout.splitlines()[-1])["ok"] is True


OLD_PYTHON = os.environ.get("FREEFALL_TEST_OLD_PYTHON")


@pytest.mark.skipif(not OLD_PYTHON, reason="set FREEFALL_TEST_OLD_PYTHON to a Python whose editable freefall has no `context`")
def test_an_older_editable_install_never_answers_for_this_checkout(tmp_path):
    # Unpinned, that Python imports the older copy: the case is real.
    plain = subprocess.run(
        [OLD_PYTHON, "-I", "-m", "freefall.cli", "context", "--json", "show"],
        capture_output=True, text=True, env=_env(tmp_path), cwd=tmp_path, timeout=60,
    )
    assert plain.returncode == 2 and "invalid choice: 'context'" in plain.stderr, plain.stderr
    # Pinned to a folder without freefall, the import falls through to the
    # older copy and the launcher itself refuses it (not a plain import error).
    empty = tmp_path / "empty-src"
    empty.mkdir()
    refused = _run(tmp_path, str(empty), "-m", "freefall.cli", "--version", python=OLD_PYTHON)
    assert refused.returncode != 0 and "this app's brain is in" in refused.stderr, refused.stderr
    # Pinned to this checkout, through a link too: this code answers and saves.
    link = tmp_path / "linked-src"
    link.symlink_to(SRC, target_is_directory=True)
    ok = _run(tmp_path, str(link), "-m", "freefall.cli", "context", "--json", "instructions", "--", "Be brief",
              python=OLD_PYTHON)
    assert ok.returncode == 0, ok.stderr
    assert json.loads((tmp_path / "data/context.json").read_text())["instructions"] == "Be brief"
