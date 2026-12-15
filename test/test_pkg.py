#!/usr/bin/env python3
"""Automated tests for multi-distro POSIX package-manager provenance and guardrails."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parent.parent
MANDY_BIN = os.environ.get("MANDY_BIN", str(REPO_ROOT / "bin" / "mandy"))
TIMEOUT = float(os.environ.get("MANDY_TEST_TIMEOUT", "15"))


def resolved_tar_parts():
    tar_path = shutil.which("tar")
    assert tar_path, "tar must be on PATH for test"
    real_tar = os.path.realpath(tar_path)
    parent = os.path.dirname(real_tar).lstrip("/")
    name = os.path.basename(real_tar)
    rel = f"{parent}/{name}" if parent else name
    return parent, name, rel


class TestMultiDistroProvenance(unittest.TestCase):
    def test_apk_provenance_fixture(self):
        parent, name, _ = resolved_tar_parts()
        with tempfile.NamedTemporaryFile("w", delete=False) as tf:
            tf.write(
                f"P:tar\n"
                f"V:1.35-r2\n"
                f"T:GNU tar archiving utility\n"
                f"F:{parent}\n"
                f"R:{name}\n\n"
            )
            fixture_path = tf.name

        try:
            env = dict(os.environ, MANDY_PM="apk", MANDY_APK_INSTALLED=fixture_path)
            proc = subprocess.run(
                [MANDY_BIN, "discover", "--verbose", "--json", "--keyword", "tar"],
                env=env,
                text=True,
                capture_output=True,
                timeout=TIMEOUT,
                check=True,
            )
            data = json.loads(proc.stdout)
            tar_entry = data["RESULTS"]["tar"]
            self.assertEqual(tar_entry["manager"], "apk")
            self.assertEqual(tar_entry["package"], "tar")
            self.assertEqual(tar_entry["version"], "1.35-r2")
        finally:
            os.unlink(fixture_path)

    def test_pacman_provenance_fixture(self):
        _, _, rel = resolved_tar_parts()
        with tempfile.TemporaryDirectory() as tmpdir:
            pkg_dir = Path(tmpdir) / "tar-1.35-2"
            pkg_dir.mkdir(parents=True)
            (pkg_dir / "desc").write_text(
                "%NAME%\ntar\n\n%VERSION%\n1.35-2\n\n%DESC%\nUtility used to store, backup, and transport files\n",
                encoding="utf-8",
            )
            (pkg_dir / "files").write_text(f"%FILES%\n{rel}\n", encoding="utf-8")

            env = dict(os.environ, MANDY_PM="pacman", MANDY_PACMAN_LOCAL=tmpdir)
            proc = subprocess.run(
                [MANDY_BIN, "discover", "--verbose", "--json", "--keyword", "tar"],
                env=env,
                text=True,
                capture_output=True,
                timeout=TIMEOUT,
                check=True,
            )
            data = json.loads(proc.stdout)
            tar_entry = data["RESULTS"]["tar"]
            self.assertEqual(tar_entry["manager"], "pacman")
            self.assertEqual(tar_entry["package"], "tar")
            self.assertEqual(tar_entry["version"], "1.35-2")

    def test_generic_path_fallback(self):
        env = dict(os.environ, MANDY_PM="path")
        proc = subprocess.run(
            [MANDY_BIN, "discover", "--verbose", "--json", "--keyword", "tar"],
            env=env,
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
            check=True,
        )
        data = json.loads(proc.stdout)
        tar_entry = data["RESULTS"]["tar"]
        self.assertEqual(tar_entry["manager"], "path")
        self.assertIsNone(tar_entry.get("package"))


class TestMultiDistroGuardrailsAndSkill(unittest.TestCase):
    def test_multi_distro_package_installs_blocked(self):
        cmds = [
            "apk add jq",
            "pacman -S jq",
            "dnf install -y jq",
            "brew install jq",
            "npm install -g typescript",
            "cargo install ripgrep",
        ]
        for cmd in cmds:
            proc = subprocess.run(
                [MANDY_BIN, "check", "--json", cmd],
                text=True,
                capture_output=True,
                timeout=TIMEOUT,
            )
            self.assertEqual(proc.returncode, 2, f"Expected exit 2 for {cmd!r}, got {proc.returncode}")
            parsed = json.loads(proc.stdout)
            self.assertEqual(parsed["status"], "block")
            codes = [f["code"] for f in parsed["findings"]]
            self.assertIn("PACKAGE_INSTALL_BLOCKED", codes, f"Missing PACKAGE_INSTALL_BLOCKED for {cmd!r}: {codes}")

    def test_generic_cli_discovery_skill(self):
        skill_path = REPO_ROOT / "skills" / "mandy-cli-discovery" / "SKILL.md"
        text = skill_path.read_text(encoding="utf-8")
        self.assertLessEqual(len(text.splitlines()), 35)
        self.assertIn("discover_local_tool", text)
        self.assertIn("NOT_INSTALLED", text)
        self.assertNotIn("dpkg", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
