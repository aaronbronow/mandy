#!/usr/bin/env python3
"""Automated tests for Mandy stdio JSON-RPC 2.0 MCP server."""

import json
import os
from pathlib import Path
import subprocess
import unittest

MANDY_BIN = os.environ.get("MANDY_BIN", "./bin/mandy")
EXPECTED_VERSION = (Path(__file__).resolve().parent.parent / "VERSION").read_text().strip()


def run_mcp(extra_args, requests):
    payload = "\n".join(json.dumps(r) for r in requests) + "\n"
    proc = subprocess.run(
        [MANDY_BIN, "mcp", *extra_args],
        input=payload,
        text=True,
        capture_output=True,
        timeout=20,
        check=True,
    )
    return [json.loads(line) for line in proc.stdout.strip().splitlines() if line.strip()]


class TestMandyMCP(unittest.TestCase):
    def test_default_mcp_mode(self):
        reqs = [
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {},
                    "clientInfo": {"name": "test"},
                },
            },
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": {
                    "name": "discover_local_tool",
                    "arguments": {"intent": "archive files", "keyword": "tar"},
                },
            },
            {
                "jsonrpc": "2.0",
                "id": 4,
                "method": "tools/call",
                "params": {
                    "name": "discover_local_tool",
                    "arguments": {"intent": "archive files", "keyword": "tar"},
                },
            },
        ]
        res = run_mcp([], reqs)
        init_res = res[0]["result"]
        list_res = res[1]["result"]
        call_res = res[2]["result"]
        dup_res = res[3]["result"]

        self.assertEqual(init_res["protocolVersion"], "2024-11-05")
        self.assertEqual(init_res["serverInfo"]["name"], "mandy")
        self.assertEqual(init_res["serverInfo"]["version"], EXPECTED_VERSION)
        instructions = init_res.get("instructions", "")
        self.assertTrue(instructions)
        self.assertNotIn("check_local_command", instructions)

        tools = {t["name"]: t for t in list_res["tools"]}
        self.assertEqual(set(tools.keys()), {"discover_local_tool"})
        d_desc = tools["discover_local_tool"]["description"]
        self.assertTrue(25 <= len(d_desc.split()) <= 40, f"Word count: {len(d_desc.split())}")
        for tok in ("which", "--help", "man", "exit 127"):
            self.assertIn(tok, d_desc)

        self.assertFalse(call_res.get("isError"))
        self.assertIn("RESULTS:", call_res["content"][0]["text"])

        self.assertFalse(dup_res.get("isError"))
        self.assertIn("DUPLICATE_QUERY:", dup_res["content"][0]["text"])

        footprint = len(json.dumps(init_res)) + len(json.dumps(list_res))
        self.assertLess(footprint, 1500)

    def test_expose_check_mcp_mode(self):
        reqs = [
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {},
                    "clientInfo": {"name": "test"},
                },
            },
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": {
                    "name": "check_local_command",
                    "arguments": {"command": "tar -czf a.tar.gz dir/ --exclude=*.log"},
                },
            },
            {
                "jsonrpc": "2.0",
                "id": 4,
                "method": "tools/call",
                "params": {
                    "name": "check_local_command",
                    "arguments": {"command": "ls -la"},
                },
            },
        ]
        res = run_mcp(["--expose-check"], reqs)
        init_res = res[0]["result"]
        list_res = res[1]["result"]
        bad_res = res[2]["result"]
        good_res = res[3]["result"]

        self.assertIn("check_local_command", init_res.get("instructions", ""))

        tools = {t["name"]: t for t in list_res["tools"]}
        self.assertEqual(set(tools.keys()), {"discover_local_tool", "check_local_command"})
        c_desc = tools["check_local_command"]["description"]
        self.assertTrue(25 <= len(c_desc.split()) <= 40, f"Word count: {len(c_desc.split())}")
        self.assertNotIn("PreToolUse", c_desc)
        for tok in ("tar", "rsync", "find -exec", "rm", "apt"):
            self.assertIn(tok, c_desc)

        self.assertIn("BLOCK", bad_res["content"][0]["text"])
        self.assertIn("FLAG_ORDER_ERROR", bad_res["content"][0]["text"])
        self.assertIn("ALLOW", good_res["content"][0]["text"])

        footprint = len(json.dumps(init_res)) + len(json.dumps(list_res))
        self.assertLess(footprint, 2500)


if __name__ == "__main__":
    unittest.main(verbosity=2)
