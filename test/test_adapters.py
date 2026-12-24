#!/usr/bin/env python3
"""Automated tests for Mandy skills, INSTALL.md, hook manifests, and Open WebUI Filter."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import unittest

REPO_ROOT = Path(__file__).resolve().parent.parent
MANDY_BIN = os.environ.get("MANDY_BIN", str(REPO_ROOT / "bin" / "mandy"))
TIMEOUT = float(os.environ.get("MANDY_TEST_TIMEOUT", "10"))


def load_open_webui_filter():
    filter_path = REPO_ROOT / "adapters" / "open-webui" / "mandy_guardrail_filter.py"
    spec = importlib.util.spec_from_file_location("mandy_guardrail_filter", filter_path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.Filter


class TestSkillsAndDocs(unittest.TestCase):
    def test_mcp_skill_is_concise_and_runtime_only(self):
        text = (REPO_ROOT / "skills" / "mandy-ubuntu-discovery" / "SKILL.md").read_text()
        self.assertLessEqual(len(text.splitlines()), 35)
        self.assertIn("discover_local_tool", text)
        self.assertIn("NOT_INSTALLED", text)
        self.assertNotIn("opencode.json", text)
        self.assertNotIn("PreToolUse", text)

    def test_hooks_skill_is_concise(self):
        text = (REPO_ROOT / "skills" / "mandy-ubuntu-hooks" / "SKILL.md").read_text()
        self.assertLessEqual(len(text.splitlines()), 35)
        self.assertIn("preflight", text)
        self.assertIn("NOT_INSTALLED", text)

    def test_install_md_references_all_adapters(self):
        text = (REPO_ROOT / "INSTALL.md").read_text()
        for ref in (
            "adapters/claude-code",
            "adapters/gemini-cli",
            "adapters/bash",
            "adapters/open-webui",
        ):
            self.assertIn(ref, text)


class TestAdapterManifestsAndHooks(unittest.TestCase):
    def test_claude_and_gemini_json_manifests(self):
        claude = json.loads((REPO_ROOT / "adapters" / "claude-code" / "settings.json").read_text())
        self.assertIn("UserPromptSubmit", claude["hooks"])
        self.assertIn("PreToolUse", claude["hooks"])

        gemini = json.loads((REPO_ROOT / "adapters" / "gemini-cli" / "settings.json").read_text())
        self.assertIn("BeforeTool", gemini["hooks"])

    def test_hook_stdin_check_and_preflight(self):
        p_bash = subprocess.run(
            [MANDY_BIN, "check", "--hook-stdin"],
            input=json.dumps({
                "tool_name": "Bash",
                "tool_input": {"command": "tar -czf a.tar.gz dir/ --exclude=*.log"},
            }),
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(p_bash.returncode, 2)
        self.assertIn("FLAG_ORDER_ERROR", p_bash.stderr)

        p_cmd = subprocess.run(
            [MANDY_BIN, "check", "--hook-stdin"],
            input=json.dumps({
                "tool_name": "run_command",
                "tool_input": {"cmd": "tar -czf a.tar.gz dir/ --exclude=*.log"},
            }),
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(p_cmd.returncode, 2)
        self.assertIn("FLAG_ORDER_ERROR", p_cmd.stderr)

        p_other = subprocess.run(
            [MANDY_BIN, "check", "--hook-stdin"],
            input=json.dumps({
                "tool_name": "read_file",
                "tool_input": {"command": "tar -czf a.tar.gz dir/ --exclude=*.log"},
            }),
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(p_other.returncode, 0)

        p_pre = subprocess.run(
            [MANDY_BIN, "preflight", "--hook-stdin"],
            input=json.dumps({"prompt": "Find files using `nonexistent_mandy_cli_xyz`"}),
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(p_pre.returncode, 0)
        self.assertIn("NOT_INSTALLED:", p_pre.stdout)

    def test_open_webui_docker_recipe_invariants(self):
        owui_dir = REPO_ROOT / "adapters" / "open-webui"
        dockerfile = (owui_dir / "Dockerfile").read_text()
        compose = (owui_dir / "docker-compose.yml").read_text()
        env_example = (owui_dir / ".env.example").read_text()

        self.assertIn("ARG MANDY_TAG=latest", dockerfile)
        self.assertIn("ghcr.io/aaronbronow/mandy:${MANDY_TAG}", dockerfile)
        self.assertIn("ghcr.io/open-webui/open-terminal:latest", dockerfile)
        self.assertIn("BASH_ENV=/etc/profile.d/mandy-cnf.sh", dockerfile)
        self.assertIn("mcp-proxy", dockerfile)

        for token in (
            "open-terminal:",
            "mandy-mcp:",
            "mcp-proxy",
            "--stateless",
            "--allowed-host",
            "--expose-check",
            "mandy-mcp:8001",
        ):
            self.assertIn(token, compose)

        self.assertIn("OPEN_TERMINAL_API_KEY", env_example)
        self.assertIn("MANDY_MCP_ALLOWED_HOST", env_example)

        skill_dir = REPO_ROOT / "skills" / "mandy-cli-discovery"
        self.assertEqual((skill_dir / "Dockerfile").read_text(), dockerfile)
        self.assertEqual((skill_dir / "docker-compose.yml").read_text(), compose)

        reg_script = skill_dir / "scripts" / "register-openwebui.py"
        compile(reg_script.read_text(), str(reg_script), "exec")

        smoke_script = REPO_ROOT / "scripts" / "smoke-test-open-terminal.sh"
        self.assertTrue(smoke_script.is_file())
        self.assertTrue(os.access(smoke_script, os.X_OK), "smoke-test-open-terminal.sh must be executable")
        p_syn = subprocess.run(["bash", "-n", str(smoke_script)], text=True, capture_output=True)
        self.assertEqual(p_syn.returncode, 0, p_syn.stderr)

        for wf_name in ("release.yml", "publish-open-terminal.yml"):
            wf_text = (REPO_ROOT / ".github" / "workflows" / wf_name).read_text()
            self.assertIn("smoke-test-open-terminal.sh", wf_text)


class TestOpenWebUIFilter(unittest.TestCase):
    def setUp(self):
        self.Filter = load_open_webui_filter()

    def _make_filter(self, **valve_overrides):
        flt = self.Filter()
        flt.valves.mandy_bin = MANDY_BIN
        flt.valves.timeout_seconds = TIMEOUT
        for k, v in valve_overrides.items():
            setattr(flt.valves, k, v)
        return flt

    def test_disabled_passthrough(self):
        flt = self._make_filter(enabled=False)
        body = {
            "messages": [
                {"role": "system", "content": "Admin prompt"},
                {"role": "user", "content": "Find files using `nonexistent_mandy_cli_xyz`"},
            ]
        }
        out = flt.inlet(body)
        self.assertIs(out, body)
        self.assertEqual(len(body["messages"]), 2)

    def test_missing_binary_passthrough(self):
        flt = self._make_filter(mandy_bin="/nonexistent/mandy")
        body_in = {"messages": [{"role": "user", "content": "Find files using `nonexistent_mandy_cli_xyz`"}]}
        self.assertIs(flt.inlet(body_in), body_in)
        self.assertEqual(len(body_in["messages"]), 1)

        body_out = {"messages": [{"role": "assistant", "content": "```bash\ntar -czf a.tar.gz dir/ --exclude=*.log\n```"}]}
        self.assertIs(flt.outlet(body_out), body_out)
        self.assertNotIn("Mandy Guardrail Warning", body_out["messages"][0]["content"])

    def test_inlet_routine_and_absent_tool_preflight(self):
        flt = self._make_filter()
        routine = {
            "messages": [
                {"role": "system", "content": "Admin prompt"},
                {"role": "user", "content": "Hello, explain HTTP 200."},
            ]
        }
        flt.inlet(routine)
        self.assertEqual(len(routine["messages"]), 2)
        self.assertEqual(routine["messages"][0]["content"], "Admin prompt")

        absent = {
            "messages": [
                {"role": "system", "content": "Admin prompt"},
                {"role": "user", "content": "Find files using `nonexistent_mandy_cli_xyz`"},
            ]
        }
        flt.inlet(absent)
        self.assertEqual(len(absent["messages"]), 3)
        self.assertEqual(absent["messages"][0], {"role": "system", "content": "Admin prompt"})
        self.assertEqual(absent["messages"][1]["role"], "system")
        self.assertIn("[mandy-preflight]", absent["messages"][1]["content"])

        # Idempotent on repeated inlet call
        flt.inlet(absent)
        self.assertEqual(len(absent["messages"]), 3)

    def test_outlet_warn_and_block_modes(self):
        flt_warn = self._make_filter(block_on_violation=False)
        body_fence = {
            "messages": [
                {
                    "role": "assistant",
                    "content": "Run:\n```bash\ntar -czf a.tar.gz dir/ --exclude=*.log\n```",
                }
            ]
        }
        flt_warn.outlet(body_fence)
        self.assertIn("> **Mandy Guardrail Warning**", body_fence["messages"][0]["content"])
        self.assertIn("FLAG_ORDER_ERROR", body_fence["messages"][0]["content"])

        body_tc = {
            "messages": [
                {
                    "role": "assistant",
                    "content": None,
                    "tool_calls": [
                        {
                            "function": {
                                "name": "run_command",
                                "arguments": json.dumps({"command": "tar -czf a.tar.gz dir/ --exclude=*.log"}),
                            }
                        }
                    ],
                }
            ]
        }
        flt_warn.outlet(body_tc)
        self.assertIn("> **Mandy Guardrail Warning**", body_tc["messages"][0]["content"])

        flt_block = self._make_filter(block_on_violation=True)
        with self.assertRaises(ValueError) as ctx:
            flt_block.outlet({
                "messages": [
                    {"role": "assistant", "content": "```bash\ntar -czf a.tar.gz dir/ --exclude=*.log\n```"}
                ]
            })
        self.assertIn("FLAG_ORDER_ERROR", str(ctx.exception))

        body_safe = {"messages": [{"role": "assistant", "content": "```bash\nls -la\n```"}]}
        flt_warn.outlet(body_safe)
        self.assertNotIn("Mandy Guardrail Warning", body_safe["messages"][0]["content"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
