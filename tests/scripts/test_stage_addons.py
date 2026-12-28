"""stage-addons.sh collects the modules of several directories into one"""

import subprocess
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "stage-addons.sh"


def module(root, name):
    path = root / name
    path.mkdir(parents=True)
    (path / "__manifest__.py").write_text("{}\n")
    return path


def stage(dest, *sources):
    return subprocess.run([SCRIPT, dest, *sources], capture_output=True, text=True, check=False)


def test_modules_of_every_source_are_staged(tmp_path):
    own, extra = tmp_path / "addons", tmp_path / "other-repo"
    module(own, "noodle_website")
    module(extra, "theme_example")
    module(extra, "website_example")

    result = stage(tmp_path / "stage", own, extra)

    assert result.returncode == 0, result.stderr
    assert sorted(p.name for p in (tmp_path / "stage").iterdir()) == [
        "noodle_website",
        "theme_example",
        "website_example",
    ]


def test_only_modules_are_staged(tmp_path):
    own = tmp_path / "addons"
    module(own, "noodle_website")
    (own / "README.md").write_text("docs\n")
    (own / "not_a_module").mkdir()
    cache = own / "noodle_website" / "__pycache__"
    cache.mkdir()
    (cache / "x.pyc").write_text("")

    result = stage(tmp_path / "stage", own)

    assert result.returncode == 0, result.stderr
    assert [p.name for p in (tmp_path / "stage").iterdir()] == ["noodle_website"]
    assert not (tmp_path / "stage" / "noodle_website" / "__pycache__").exists()


def test_stale_modules_are_removed(tmp_path):
    own, dest = tmp_path / "addons", tmp_path / "stage"
    module(own, "noodle_website")
    module(dest, "removed_module")

    assert stage(dest, own).returncode == 0
    assert not (dest / "removed_module").exists()


def test_duplicate_module_is_refused(tmp_path):
    own, extra = tmp_path / "addons", tmp_path / "other-repo"
    module(own, "noodle_website")
    module(extra, "noodle_website")

    result = stage(tmp_path / "stage", own, extra)

    assert result.returncode == 1
    assert "more than one" in result.stderr


def test_missing_directory_is_refused(tmp_path):
    result = stage(tmp_path / "stage", tmp_path / "nowhere")

    assert result.returncode == 1
    assert "not found" in result.stderr


def test_directory_without_modules_is_refused(tmp_path):
    empty = tmp_path / "empty"
    empty.mkdir()

    result = stage(tmp_path / "stage", empty)

    assert result.returncode == 1
    assert "no Odoo modules" in result.stderr
