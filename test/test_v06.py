#!/usr/bin/env python3
"""Automated tests for v0.6.0 zero-drift shims: init, skill, MCP resources, and upgrade."""

import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import threading
import unittest

REPO_ROOT = Path(__file__).resolve().parent.parent
MANDY_BIN = os.environ.get("MANDY_BIN", str(REPO_ROOT / "bin" / "mandy"))
TIMEOUT = float(os.environ.get("MANDY_TEST_TIMEOUT", "15"))


def detect_platform():
    sys_name = os.uname().sysname.lower()
    os_part = "darwin" if "darwin" in sys_name else "linux"
    mach = os.uname().machine.lower()
    if mach in ("x86_64", "amd64"):
        arch_part = "x64"
    elif mach in ("aarch64", "arm64"):
        arch_part = "arm64"
    else:
        arch_part = mach
    return f"{os_part}-{arch_part}"


class TestInitAndSkill(unittest.TestCase):
    def test_init_bash_syntax_and_live_eval(self):
        proc = subprocess.run(
            [MANDY_BIN, "init", "bash", "--bin", MANDY_BIN],
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
            check=True,
        )
        self.assertIn("command_not_found_handle", proc.stdout)
        self.assertIn(f"export MANDY_BIN='{MANDY_BIN}'", proc.stdout)

        chk = subprocess.run(
            ["bash", "-n"], input=proc.stdout, text=True, capture_output=True, timeout=10
        )
        self.assertEqual(chk.returncode, 0, chk.stderr)

        live_env = dict(os.environ, MANDY_CNF_TIMEOUT="10")
        live = subprocess.run(
            [
                "bash",
                "-c",
                f'eval "$({MANDY_BIN} init bash --bin {MANDY_BIN})"; nonexistent_mandy_cmd_99',
            ],
            env=live_env,
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(live.returncode, 127)
        self.assertEqual(live.stdout, "")
        self.assertIn("NOT_INSTALLED:", live.stderr)

    def test_init_zsh(self):
        proc = subprocess.run(
            [MANDY_BIN, "init", "zsh", "--bin", "/custom/mandy"],
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
            check=True,
        )
        self.assertIn("command_not_found_handler", proc.stdout)
        self.assertIn("export MANDY_BIN='/custom/mandy'", proc.stdout)
        if shutil.which("zsh"):
            chk = subprocess.run(
                ["zsh", "-n"], input=proc.stdout, text=True, capture_output=True, timeout=10
            )
            self.assertEqual(chk.returncode, 0, chk.stderr)

    def test_skill_modes_and_body_only(self):
        mcp = subprocess.run(
            [MANDY_BIN, "skill"], text=True, capture_output=True, timeout=TIMEOUT, check=True
        )
        self.assertIn("name: mandy-cli-discovery", mcp.stdout)
        self.assertIn("discover_local_tool", mcp.stdout)

        hooks = subprocess.run(
            [MANDY_BIN, "skill", "--mode", "hooks"],
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
            check=True,
        )
        self.assertIn("name: mandy-ubuntu-hooks", hooks.stdout)

        body = subprocess.run(
            [MANDY_BIN, "skill", "--body-only"],
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
            check=True,
        )
        self.assertTrue(body.stdout.lstrip().startswith("# Mandy"), body.stdout[:80])


class TestMCPResources(unittest.TestCase):
    def test_mcp_resources_list_and_read(self):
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
            {"jsonrpc": "2.0", "id": 2, "method": "resources/list"},
            {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "resources/read",
                "params": {"uri": "mandy://skill"},
            },
            {
                "jsonrpc": "2.0",
                "id": 4,
                "method": "resources/read",
                "params": {"uri": "mandy://unknown"},
            },
        ]
        payload = "\n".join(json.dumps(r) for r in reqs) + "\n"
        proc = subprocess.run(
            [MANDY_BIN, "mcp"],
            input=payload,
            text=True,
            capture_output=True,
            timeout=TIMEOUT,
            check=True,
        )
        res = [json.loads(line) for line in proc.stdout.strip().splitlines() if line.strip()]
        init_res, list_res, read_ok, read_err = res[0]["result"], res[1]["result"], res[2]["result"], res[3]

        self.assertIn("resources", init_res["capabilities"])
        uris = [r["uri"] for r in list_res["resources"]]
        self.assertIn("mandy://skill", uris)
        self.assertIn("discover_local_tool", read_ok["contents"][0]["text"])
        self.assertEqual(read_err["error"]["code"], -32602)


class TestSelfUpgrade(unittest.TestCase):
    def _build_mock_release(self, version="0.99.0", tamper_sha=False):
        platform = detect_platform()
        tar_name = f"mandy-v{version}-{platform}.tar.gz"
        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode="w:gz") as tf:
            script = f"#!/usr/bin/env bash\necho 'mandy {version}'\n".encode("utf-8")
            ti = tarfile.TarInfo("bin/mandy")
            ti.size = len(script)
            ti.mode = 0o755
            tf.addfile(ti, io.BytesIO(script))
        tar_bytes = buf.getvalue()
        digest = hashlib.sha256(tar_bytes).hexdigest()
        if tamper_sha:
            digest = "0" * 64
        sums_bytes = f"{digest}  {tar_name}\n".encode("utf-8")
        return {
            "/latest.txt": f"v{version}\n".encode("utf-8"),
            f"/{tar_name}": tar_bytes,
            "/SHA256SUMS.txt": sums_bytes,
        }

    def _serve(self, routes):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                body = routes.get(self.path)
                if body is None:
                    self.send_response(404)
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        return srv, f"http://127.0.0.1:{srv.server_port}"

    def test_upgrade_check_and_atomic_apply_and_tamper_abort(self):
        routes = self._build_mock_release("0.99.0", tamper_sha=False)
        srv, base_url = self._serve(routes)
        try:
            with tempfile.TemporaryDirectory() as tmpdir:
                target = Path(tmpdir) / "mandy"
                target.write_text("#!/usr/bin/env bash\necho 'mandy 0.5.0'\n", encoding="utf-8")
                target.chmod(0o755)

                env = dict(
                    os.environ,
                    MANDY_UPGRADE_BASE_URL=base_url,
                    MANDY_UPGRADE_TARGET=str(target),
                )
                chk = subprocess.run(
                    [MANDY_BIN, "upgrade", "--check", "--json"],
                    env=env,
                    text=True,
                    capture_output=True,
                    timeout=TIMEOUT,
                    check=True,
                )
                info = json.loads(chk.stdout)
                self.assertTrue(info["update_available"])
                self.assertEqual(info["latest"], "0.99.0")

                up = subprocess.run(
                    [MANDY_BIN, "upgrade"],
                    env=env,
                    text=True,
                    capture_output=True,
                    timeout=TIMEOUT,
                    check=True,
                )
                self.assertIn("0.99.0", up.stdout)

                ver = subprocess.run(
                    [str(target), "--version"],
                    text=True,
                    capture_output=True,
                    timeout=5,
                    check=True,
                )
                self.assertEqual(ver.stdout.strip(), "mandy 0.99.0")
        finally:
            srv.shutdown()
            srv.server_close()

        # Tampered checksum must abort and leave target untouched
        bad_routes = self._build_mock_release("0.99.1", tamper_sha=True)
        bad_srv, bad_url = self._serve(bad_routes)
        try:
            with tempfile.TemporaryDirectory() as tmpdir:
                target = Path(tmpdir) / "mandy"
                orig = "#!/usr/bin/env bash\necho 'mandy 0.5.0'\n"
                target.write_text(orig, encoding="utf-8")
                target.chmod(0o755)
                env = dict(
                    os.environ,
                    MANDY_UPGRADE_BASE_URL=bad_url,
                    MANDY_UPGRADE_TARGET=str(target),
                )
                bad = subprocess.run(
                    [MANDY_BIN, "upgrade"],
                    env=env,
                    text=True,
                    capture_output=True,
                    timeout=TIMEOUT,
                )
                self.assertNotEqual(bad.returncode, 0)
                self.assertIn("SHA-256 mismatch", bad.stderr)
                self.assertEqual(target.read_text(encoding="utf-8"), orig)
        finally:
            bad_srv.shutdown()
            bad_srv.server_close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
