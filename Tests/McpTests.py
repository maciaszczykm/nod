"""Offline local stdio MCP tests. Invoke /usr/bin/python3 -I Tests/McpTests.py."""

import io
import json
import os
from pathlib import Path
import runpy
import signal
import stat
import subprocess
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
import uuid

CLIENT_PATH = Path(__file__).resolve().parents[1] / "bin" / "nod"
client = runpy.run_path(str(CLIENT_PATH))
McpServer = client["McpServer"]
serve_mcp = client["serve_mcp"]


def git(*args, cwd=None):
    return subprocess.check_output(
        ["/usr/bin/git", *args], cwd=cwd, text=True, stderr=subprocess.PIPE
    ).strip()


def init_repo(path, branch="feat/mcp", origin="https://github.com/example/nod.git"):
    path.mkdir(parents=True, exist_ok=True)
    git("init", "--initial-branch=" + branch, cwd=path)
    git("config", "user.name", "Test", cwd=path)
    git("config", "user.email", "test@example.invalid", cwd=path)
    git("config", "commit.gpgsign", "false", cwd=path)
    git("remote", "add", "origin", origin, cwd=path)
    git("commit", "--allow-empty", "-m", "Initial snapshot", cwd=path)
    return git("rev-parse", "HEAD", cwd=path)


class McpTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        env = patch.dict(
            os.environ,
            {
                "HOME": str(self.home),
                "PATH": "/usr/bin:/bin",
                "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_TERMINAL_PROMPT": "0",
            },
            clear=True,
        )
        env.start()
        self.addCleanup(env.stop)
        self.addCleanup(os.chdir, Path.cwd())
        self.inbox = self.home / "inbox"
        self.inbox.mkdir(0o700)
        self.ready = self.inbox / "ready"
        self.ready.touch(mode=0o600)
        git("config", "--global", "url.git@github.com:.pushInsteadOf", "https://github.com/")
        self.repo = self.home / "repo"
        self.head = init_repo(self.repo)
        os.chdir(self.repo)
        self.server = McpServer(spool=self.inbox)

    def send(self, payload, server=None):
        srv = self.server if server is None else server
        raw = (json.dumps(payload) + "\n").encode("utf-8")
        return srv.handle_message(raw)

    def initialize(self, protocol_version="2025-06-18", server=None):
        srv = self.server if server is None else server
        resp = self.send(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": protocol_version,
                    "capabilities": {},
                    "clientInfo": {"name": "test-agent", "version": "1.0"},
                },
            },
            server=srv,
        )
        self.assertIsNone(
            self.send({"jsonrpc": "2.0", "method": "notifications/initialized"}, server=srv)
        )
        return resp

    def call_tool(self, name, arguments=None, req_id=2, server=None):
        params = {"name": name}
        if arguments is not None:
            params["arguments"] = arguments
        resp = self.send(
            {"jsonrpc": "2.0", "id": req_id, "method": "tools/call", "params": params},
            server=server,
        )
        self.assertIn("result", resp)
        result = resp["result"]
        text_data = json.loads(result["content"][0]["text"])
        if "structuredContent" in result:
            self.assertEqual(result["structuredContent"], text_data)
        return text_data, result["isError"], result

    def write_result(self, request_id, data):
        tmp = self.inbox / (request_id + ".tmp")
        tmp.write_bytes(data)
        tmp.chmod(0o600)
        tmp.rename(self.inbox / (request_id + ".result"))

    def test_lifecycle_protocol_negotiation_and_tool_surface(self):
        # Uninitialized tool calls must be rejected.
        uninit = self.send({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
        self.assertEqual(uninit["error"]["code"], -32002)

        # Ping works even before initialize.
        ping = self.send({"jsonrpc": "2.0", "id": "p1", "method": "ping"})
        self.assertEqual(ping, {"jsonrpc": "2.0", "id": "p1", "result": {}})

        # 2025-06-18 negotiates structured output schemas.
        init_resp = self.initialize("2025-06-18")
        self.assertEqual(init_resp["result"]["protocolVersion"], "2025-06-18")
        self.assertEqual(init_resp["result"]["serverInfo"]["name"], "nod")
        self.assertRegex(init_resp["result"]["serverInfo"]["version"], r"^[0-9]+\.[0-9]+\.[0-9]+$")

        listed = self.send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        tools = {tool["name"]: tool for tool in listed["result"]["tools"]}
        self.assertEqual(set(tools), {"nod_check", "nod_push", "nod_status"})
        for tool in tools.values():
            self.assertIn("outputSchema", tool)
            self.assertIs(tool["inputSchema"]["additionalProperties"], False)

        # Older protocol versions omit outputSchema and structuredContent.
        legacy = McpServer(spool=self.inbox)
        legacy_init = self.initialize("2024-11-05", server=legacy)
        self.assertEqual(legacy_init["result"]["protocolVersion"], "2024-11-05")
        legacy_tools = self.send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, server=legacy)
        for tool in legacy_tools["result"]["tools"]:
            self.assertNotIn("outputSchema", tool)
        data, is_error, raw_result = self.call_tool("nod_check", {}, server=legacy)
        self.assertFalse(is_error)
        self.assertEqual(data["status"], "ready")
        self.assertNotIn("structuredContent", raw_result)

        # Unknown future protocol falls back to latest supported version.
        future = McpServer(spool=self.inbox)
        future_init = self.initialize("2099-01-01", server=future)
        self.assertEqual(future_init["result"]["protocolVersion"], client["DEFAULT_MCP_PROTOCOL"])

    def test_jsonrpc_error_handling_and_size_limit(self):
        self.initialize()
        self.assertEqual(self.server.handle_message(b"{not-json\n")["error"]["code"], -32700)
        self.assertEqual(self.server.handle_message(b"[]\n")["error"]["code"], -32600)
        self.assertEqual(self.send({"jsonrpc": "1.0", "id": 1, "method": "ping"})["error"]["code"], -32600)
        self.assertEqual(self.send({"jsonrpc": "2.0", "id": True, "method": "ping"})["error"]["code"], -32600)
        self.assertEqual(self.send({"jsonrpc": "2.0", "id": 3, "method": "unknown/method"})["error"]["code"], -32601)
        self.assertEqual(
            self.send({"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "nod_approve"}})["error"]["code"],
            -32602,
        )
        # Notifications produce no response.
        self.assertIsNone(self.send({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 1}}))
        self.assertIsNone(self.server.handle_message(b"   \n"))

        # Oversized line is rejected cleanly by serve_mcp without crashing.
        oversized = b'{"jsonrpc":"2.0","id":1,"method":"ping","pad":"' + (b"a" * (client["MAX_MCP_LINE"] + 64)) + b'"}\n'
        valid_ping = b'{"jsonrpc":"2.0","id":2,"method":"ping"}\n'
        out = io.BytesIO()
        code = serve_mcp(io.BytesIO(oversized + valid_ping), out, spool=self.inbox)
        self.assertEqual(code, 0)
        lines = [json.loads(line) for line in out.getvalue().splitlines()]
        self.assertEqual(len(lines), 2)
        self.assertEqual(lines[0]["error"]["code"], -32600)
        self.assertEqual(lines[1], {"jsonrpc": "2.0", "id": 2, "result": {}})

    def test_nod_check_offline_and_rejects_model_claims(self):
        self.initialize()
        # Works completely offline even when inbox does not exist.
        self.ready.unlink()
        self.inbox.rmdir()

        hook = self.repo / ".git" / "hooks" / "post-index-change"
        hook.write_text("#!/bin/sh\ntouch HOOK_RAN\n")
        hook.chmod(0o755)

        data, is_error, _ = self.call_tool("nod_check", {})
        self.assertFalse(is_error)
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["status"], "ready")
        self.assertEqual(data["repository"], "example/nod")
        self.assertEqual(data["branch"], "feat/mcp")
        self.assertEqual(data["destination"], "origin/feat/mcp")
        self.assertEqual(data["head"], self.head)
        self.assertEqual(data["worktree"], str(self.repo.resolve()))
        self.assertFalse((self.repo / "HOOK_RAN").exists())

        # Explicit path works from another working directory and subdirectory.
        subdir = self.repo / "nested"
        subdir.mkdir()
        os.chdir(self.home)
        data, is_error, _ = self.call_tool("nod_check", {"path": str(subdir)})
        self.assertFalse(is_error)
        self.assertEqual(data["head"], self.head)

        # Model-provided snapshot claims are rejected.
        for bad_args in (
            {"repository": "evil/repo"},
            {"branch": "main"},
            {"head": "0" * 40},
            {"approve": True},
        ):
            data, is_error, _ = self.call_tool("nod_check", bad_args)
            self.assertTrue(is_error)
            self.assertEqual(data["status"], "failed")
            self.assertEqual(data["error_code"], "invalid_arguments")

        # Dirty worktree fails cleanly.
        (self.repo / "dirty.txt").write_text("untracked")
        data, is_error, _ = self.call_tool("nod_check", {"path": str(self.repo)})
        self.assertTrue(is_error)
        self.assertEqual(data["status"], "failed")
        self.assertEqual(data["error_code"], "refused")

        # Invalid path fails cleanly.
        data, is_error, _ = self.call_tool("nod_check", {"path": str(self.home / "missing")})
        self.assertTrue(is_error)
        self.assertEqual(data["status"], "failed")

    def test_nod_push_returns_promptly_and_status_tracks_full_lifecycle(self):
        self.initialize()
        other_repo = self.home / "other"
        other_head = init_repo(other_repo, branch="fix/second", origin="git@github.com:example/second.git")

        # Submit two requests from different repos without blocking.
        first, err1, _ = self.call_tool("nod_push", {"path": str(self.repo)})
        second, err2, _ = self.call_tool("nod_push", {"path": str(other_repo)})
        self.assertFalse(err1)
        self.assertFalse(err2)
        self.assertEqual(first["status"], "pending")
        self.assertFalse(first["terminal"])
        self.assertTrue(first["submitted"])
        self.assertEqual(first["repository"], "example/nod")
        self.assertEqual(first["head"], self.head)
        self.assertEqual(second["repository"], "example/second")
        self.assertEqual(second["branch"], "fix/second")
        self.assertEqual(second["head"], other_head)

        id1, id2 = first["request_id"], second["request_id"]
        self.assertEqual(str(uuid.UUID(id1)), id1)
        self.assertEqual(str(uuid.UUID(id2)), id2)
        self.assertNotEqual(id1, id2)

        # Verify request bundle and request.json on disk.
        req_dir = self.inbox / (id1 + ".request")
        self.assertEqual(stat.S_IMODE(req_dir.stat().st_mode), 0o700)
        self.assertEqual(
            json.loads((req_dir / "request.json").read_text()),
            {"repository": "example/nod", "branch": "feat/mcp", "head": self.head},
        )
        self.assertEqual(git("bundle", "list-heads", str(req_dir / "bundle.git")), self.head + " HEAD")

        # Editing the checkout after nod_push does not alter the submitted bundle.
        git("commit", "--allow-empty", "-m", "After submission", cwd=self.repo)
        self.assertEqual(git("bundle", "list-heads", str(req_dir / "bundle.git")), self.head + " HEAD")

        # Status while still queued on disk -> pending.
        st, is_error, _ = self.call_tool("nod_status", {"request_id": id1})
        self.assertFalse(is_error)
        self.assertEqual(st["status"], "pending")
        self.assertFalse(st["terminal"])
        self.assertTrue(st["broker_ready"])
        self.assertFalse(st["timed_out"])

        # Simulate Nod claiming the request (removing .request dir while reviewing in UI).
        (req_dir / "request.json").unlink()
        (req_dir / "bundle.git").unlink()
        req_dir.rmdir()

        # Status after claim and before result -> still pending!
        st, is_error, _ = self.call_tool("nod_status", {"request_id": id1})
        self.assertFalse(is_error)
        self.assertEqual(st["status"], "pending")
        self.assertFalse(st["terminal"])

        # Short wait_seconds timeout returns pending and NEVER writes .cancel or resubmits.
        st, is_error, _ = self.call_tool("nod_status", {"request_id": id1, "wait_seconds": 0.05})
        self.assertFalse(is_error)
        self.assertEqual(st["status"], "pending")
        self.assertTrue(st["timed_out"])
        self.assertFalse((self.inbox / (id1 + ".cancel")).exists())
        self.assertFalse((self.inbox / (id1 + ".request")).exists())

        # Deliver terminal results and verify idempotent repeated reads without resubmitting.
        self.write_result(id1, b'{"status":"pushed","message":"Approved and pushed."}')
        self.write_result(id2, b'{"status":"denied","message":"Request declined or cancelled."}')

        for _ in range(2):
            st1, is_error, _ = self.call_tool("nod_status", {"request_id": id1})
            self.assertFalse(is_error)
            self.assertTrue(st1["ok"])
            self.assertEqual(st1["status"], "pushed")
            self.assertTrue(st1["terminal"])
            self.assertFalse(st1["verify_remote"])
            self.assertEqual(st1["head"], self.head)

        st2, is_error, _ = self.call_tool("nod_status", {"request_id": id2})
        self.assertFalse(is_error)
        self.assertFalse(st2["ok"])
        self.assertEqual(st2["status"], "denied")
        self.assertTrue(st2["terminal"])
        self.assertFalse(st2["verify_remote"])

        # Fresh server instance (simulating MCP server restart) still reads terminal result on disk.
        restarted = McpServer(spool=self.inbox)
        self.initialize(server=restarted)
        st_after_restart, is_error, _ = self.call_tool("nod_status", {"request_id": id1}, server=restarted)
        self.assertFalse(is_error)
        self.assertEqual(st_after_restart["status"], "pushed")
        self.assertTrue(st_after_restart["terminal"])

    def test_nod_status_wait_returns_promptly_when_result_arrives(self):
        self.initialize()
        submitted, is_error, _ = self.call_tool("nod_push", {})
        self.assertFalse(is_error)
        req_id = submitted["request_id"]

        def deliver():
            time.sleep(0.08)
            self.write_result(req_id, b'{"status":"pushed","message":"Approved and pushed."}')

        worker = threading.Thread(target=deliver)
        worker.start()
        try:
            start = time.monotonic()
            st, is_error, _ = self.call_tool("nod_status", {"request_id": req_id, "wait_seconds": 5})
            elapsed = time.monotonic() - start
        finally:
            worker.join()

        self.assertFalse(is_error)
        self.assertEqual(st["status"], "pushed")
        self.assertTrue(st["terminal"])
        self.assertLess(elapsed, 2.0)

    def test_nod_push_and_status_handle_errors_interruptions_and_unknown_safely(self):
        self.initialize()

        # Model claims rejected on nod_push.
        bad, is_error, _ = self.call_tool("nod_push", {"repository": "example/nod", "head": self.head})
        self.assertTrue(is_error)
        self.assertEqual(bad["status"], "failed")
        self.assertFalse(bad["submitted"])

        # Pre-rename interrupt during staging -> refused, no .cancel or .request left.
        with patch.dict(client["stage"].__globals__, {"write_bundle": unittest.mock.Mock(side_effect=KeyboardInterrupt)}):
            interrupted, is_error, _ = self.call_tool("nod_push", {})
        self.assertTrue(is_error)
        self.assertEqual(interrupted["status"], "failed")
        self.assertFalse(interrupted["submitted"])
        self.assertEqual(list(self.inbox.iterdir()), [self.ready])

        # Post-rename interrupt -> unknown outcome, .cancel written, request_id preserved.
        real_rename = os.rename

        def publish_then_interrupt(*args, **kwargs):
            real_rename(*args, **kwargs)
            raise KeyboardInterrupt

        with patch.object(os, "rename", publish_then_interrupt):
            uncertain, is_error, _ = self.call_tool("nod_push", {})
        self.assertTrue(is_error)
        self.assertEqual(uncertain["status"], "unknown")
        self.assertTrue(uncertain["verify_remote"])
        self.assertTrue(uncertain["do_not_retry"])
        self.assertNotIn("submitted", uncertain)
        uncertain_id = uncertain["request_id"]
        self.assertTrue((self.inbox / (uncertain_id + ".request")).is_dir())
        self.assertTrue((self.inbox / (uncertain_id + ".cancel")).is_file())

        # Broker terminal unknown result preserves verify_remote & do_not_retry.
        self.write_result(uncertain_id, b'{"status":"unknown","message":"Push not confirmed."}')
        st, is_error, _ = self.call_tool("nod_status", {"request_id": uncertain_id})
        self.assertFalse(is_error)
        self.assertEqual(st["status"], "unknown")
        self.assertTrue(st["terminal"])
        self.assertTrue(st["verify_remote"])
        self.assertTrue(st["do_not_retry"])

        # Tampered/symlinked result never claims success.
        submitted, is_error, _ = self.call_tool("nod_push", {})
        self.assertFalse(is_error)
        bad_id = submitted["request_id"]
        (self.inbox / (bad_id + ".result")).symlink_to(self.ready)
        st, is_error, _ = self.call_tool("nod_status", {"request_id": bad_id})
        self.assertTrue(is_error)
        self.assertEqual(st["status"], "unknown")
        self.assertTrue(st["verify_remote"])
        self.assertTrue(st["do_not_retry"])

        # Broker stops/becomes stale while request is pending -> unknown, never claims pushed.
        submitted2, is_error, _ = self.call_tool("nod_push", {})
        self.assertFalse(is_error)
        stale_id = submitted2["request_id"]
        os.utime(self.ready, (1, 1))
        st, is_error, _ = self.call_tool("nod_status", {"request_id": stale_id})
        self.assertFalse(is_error)
        self.assertEqual(st["status"], "unknown")
        self.assertFalse(st["broker_ready"])
        self.assertTrue(st["verify_remote"])
        self.assertTrue(st["do_not_retry"])

        # If Nod wrote a terminal result right as it exited, status still returns it.
        self.write_result(stale_id, b'{"status":"denied","message":"Request declined or cancelled."}')
        st, is_error, _ = self.call_tool("nod_status", {"request_id": stale_id})
        self.assertFalse(is_error)
        self.assertEqual(st["status"], "denied")
        self.assertTrue(st["terminal"])

        # Unknown UUID with no local tracking or files -> unknown (never claims pending).
        self.ready.touch(mode=0o600)
        ghost_id = str(uuid.uuid4())
        st, is_error, _ = self.call_tool("nod_status", {"request_id": ghost_id})
        self.assertFalse(is_error)
        self.assertEqual(st["status"], "unknown")
        self.assertFalse(st["known_request"])
        self.assertTrue(st["verify_remote"])

        # Invalid request_id and wait_seconds rejected safely.
        for bad_args in (
            {"request_id": "../ready"},
            {"request_id": str(uuid.uuid4()).upper()},
            {"request_id": ghost_id, "wait_seconds": -1},
            {"request_id": ghost_id, "wait_seconds": 61},
            {"request_id": ghost_id, "wait_seconds": True},
            {"request_id": ghost_id, "wait_seconds": float("nan")},
        ):
            st, is_error, _ = self.call_tool("nod_status", bad_args)
            self.assertTrue(is_error)
            self.assertEqual(st["status"], "failed")
            self.assertEqual(st["error_code"], "invalid_arguments")

    def test_cli_stdio_subprocess_and_completion(self):
        # shell-init includes mcp and parses in zsh.
        completion = subprocess.check_output([str(CLIENT_PATH), "shell-init"], text=True)
        self.assertIn("mcp", completion)
        subprocess.run(["/bin/zsh", "-fn"], input=completion, text=True, check=True)

        # --timeout is rejected with mcp.
        bad_cli = subprocess.run(
            [str(CLIENT_PATH), "mcp", "--timeout", "10"], text=True, capture_output=True
        )
        self.assertNotEqual(bad_cli.returncode, 0)

        # Live stdio subprocess over pipes handles initialize, tools/list, nod_check, and EOF cleanly.
        proc = subprocess.Popen(
            [str(CLIENT_PATH), "mcp"],
            cwd=self.repo,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            requests = [
                {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
                {"jsonrpc": "2.0", "method": "notifications/initialized"},
                {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "nod_check", "arguments": {}}},
            ]
            payload = "".join(json.dumps(req) + "\n" for req in requests).encode("utf-8")
            stdout, stderr = proc.communicate(payload, timeout=10)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()

        self.assertEqual(proc.returncode, 0)
        self.assertEqual(stderr, b"")
        responses = [json.loads(line) for line in stdout.decode("utf-8").splitlines()]
        self.assertEqual([r["id"] for r in responses], [1, 2, 3])
        self.assertEqual(responses[0]["result"]["serverInfo"]["name"], "nod")
        self.assertEqual(
            [t["name"] for t in responses[1]["result"]["tools"]],
            ["nod_check", "nod_push", "nod_status"],
        )
        self.assertEqual(responses[2]["result"]["structuredContent"]["head"], self.head)

        # SIGTERM exits cleanly with code 0.
        proc2 = subprocess.Popen(
            [str(CLIENT_PATH), "mcp"],
            cwd=self.repo,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            proc2.stdin.write(b'{"jsonrpc":"2.0","id":1,"method":"ping"}\n')
            proc2.stdin.flush()
            self.assertEqual(json.loads(proc2.stdout.readline().decode("utf-8"))["result"], {})
            proc2.send_signal(signal.SIGTERM)
            proc2.wait(timeout=5)
        finally:
            if proc2.poll() is None:
                proc2.kill()
                proc2.wait()
            for stream in (proc2.stdin, proc2.stdout, proc2.stderr):
                if stream:
                    stream.close()
        self.assertEqual(proc2.returncode, 0)


if __name__ == "__main__":
    unittest.main()
