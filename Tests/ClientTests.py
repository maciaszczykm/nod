"""Offline standalone client tests. Invoke /usr/bin/python3 -I Tests/ClientTests.py."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import runpy
import signal
import stat
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid

client = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin" / "nod"))
push = client["push"]
Refused = client["Refused"]
Uncertain = client["Uncertain"]


def git(*args):
    return subprocess.check_output(["/usr/bin/git", *args], text=True,
                                   stderr=subprocess.PIPE).strip()


class ClientTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name).resolve()
        env = patch.dict(os.environ, {"HOME": str(home), "PATH": "/usr/bin:/bin",
                         "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"}, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.addCleanup(os.chdir, Path.cwd())
        self.inbox = home / "inbox"
        self.inbox.mkdir(0o700)
        self.ready = self.inbox / "ready"
        self.ready.touch(mode=0o600)
        repo = home / "repo"
        repo.mkdir()
        os.chdir(repo)
        git("init", "--initial-branch=feat/export")
        git("config", "user.name", "Test")
        git("config", "user.email", "test@example.invalid")
        git("config", "commit.gpgsign", "false")
        git("config", "--global", "url.git@github.com:.pushInsteadOf", "https://github.com/")
        git("remote", "add", "origin", "https://github.com/example/nod.git")
        git("commit", "--allow-empty", "-m", "Test snapshot")
        self.head = git("rev-parse", "HEAD")

    def denied_locally(self):
        with self.assertRaises(Refused):
            push(0.1, self.inbox)
        self.assertFalse(any(p.name != "ready" for p in self.inbox.iterdir()))

    def await_requests(self, count, pending):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            folders = list(self.inbox.glob("*.request"))
            if len(folders) == count:
                return folders
            for future in pending:
                if future.done():
                    self.fail("Client exited before request appeared: " + str(future.result()))
            time.sleep(0.01)
        self.fail("Request was not submitted")

    def respond(self, folder, data):
        path = self.inbox / (folder.stem + ".tmp")
        path.write_bytes(data)
        path.chmod(0o600)
        path.rename(folder.with_suffix(".result"))

    @patch.dict(os.environ, GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="commit.gpgSign",
                GIT_CONFIG_VALUE_0="false")
    def test_concurrent_requests_and_results(self):
        # A Git hook must never be invoked in the caller's repository.
        hook = Path(".git/hooks/post-index-change")
        hook.write_text("#!/bin/sh\ntouch HOOK_RAN\n")
        hook.chmod(0o755)
        with ThreadPoolExecutor(max_workers=2) as workers:
            pending = [workers.submit(push, 6, self.inbox) for _ in range(2)]
            folders = self.await_requests(2, pending)
            for folder in folders:
                self.assertEqual(str(uuid.UUID(folder.stem)), folder.stem)
                self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
                self.assertEqual({p.name for p in folder.iterdir()}, {"bundle.git", "request.json"})
                request = json.loads((folder / "request.json").read_text())
                self.assertEqual(request, {"repository": "example/nod", "branch": "feat/export",
                                           "head": self.head})
                bundle = str(folder / "bundle.git")
                self.assertEqual(git("bundle", "list-heads", bundle), self.head + " HEAD")
                git("bundle", "verify", bundle)
                self.assertEqual(stat.S_IMODE(os.stat(bundle).st_mode), 0o600)
            self.respond(folders[0], b'{"status":"pushed","message":"done"}')
            self.respond(folders[1], b'{"status":"denied","message":"no"}')
            self.assertEqual({f.result() for f in pending}, {("pushed", "done"), ("denied", "no")})
        self.assertFalse(Path("HOOK_RAN").exists())
        self.assertFalse(list(self.inbox.glob("*.result")))

    def test_reject_dirty_index_untracked_and_detached(self):
        Path("new").touch()
        self.denied_locally()
        git("add", "new")
        self.denied_locally()
        git("commit", "-m", "Test file")
        Path("new").write_text("dirty")
        self.denied_locally()
        Path("new").write_text("")
        git("switch", "--detach")
        self.denied_locally()

    def test_packaged_client_version_and_completion(self):
        tool = Path(__file__).resolve().parents[1] / "bin" / "nod"
        version = subprocess.check_output([str(tool), "--version"], text=True).strip()
        self.assertRegex(version, r"^nod [0-9]+\.[0-9]+\.[0-9]+$")
        completion = subprocess.check_output([str(tool), "shell-init"], text=True)
        self.assertIn("compdef _nod nod", completion)
        subprocess.run(["/bin/zsh", "-fn"], input=completion, text=True, check=True)

    def test_offline_check_without_broker(self):
        tool = Path(__file__).resolve().parents[1] / "bin" / "nod"
        result = subprocess.run([str(tool), "check"], text=True, capture_output=True, check=True)
        self.assertIn("example/nod  feat/export → origin/feat/export  " + self.head, result.stdout)
        self.assertEqual(list(self.inbox.iterdir()), [self.ready])

    def test_origin_with_and_without_git_suffix(self):
        for origin in ("https://github.com/example/nod", "git@github.com:example/nod",
                       "https://github.com/example/nod.git", "git@github.com:example/nod.git"):
            with self.subTest(origin=origin):
                git("config", "remote.origin.url", origin)
                self.assertEqual(client["snapshot"]()["repository"], "example/nod")

    def test_reject_unsafe_and_multiple_destinations(self):
        git("config", "--unset", "remote.origin.url")
        for remote in ("file:///tmp/x", "git@github.com:../nod.git",
                       "https://github.com/example/nod.git.git", "git@github.com:example/.git",
                       "git@github.com:example/nod.GIT", "git@github.com:example/../nod",
                       "git@github.com:example/nod/", "git@github.com.invalid:example/nod",
                       "git@github.com:example/nod.git\nextra", "git@other.invalid:example/nod.git"):
            with self.subTest(remote=remote):
                git("config", "remote.origin.url", remote)
                self.denied_locally()
        git("config", "remote.origin.pushurl", "git@github.com:example/a.git")
        git("config", "--add", "remote.origin.pushurl", "git@github.com:example/b.git")
        self.denied_locally()

    def test_recheck_before_publish(self):
        original = client["write_bundle"]

        def changed(stream, head):
            original(stream, head)
            git("config", "remote.origin.pushurl", "git@github.com:example/other.git")

        with patch.dict(push.__globals__, {"write_bundle": changed}):
            self.denied_locally()
        self.assertEqual(list(self.inbox.iterdir()), [self.ready])

    def test_bundle_limit(self):
        with patch.dict(push.__globals__, {"MAX_BUNDLE": 1}):
            self.denied_locally()

    def test_refuse_repository_or_destination_overrides(self):
        with patch.dict(os.environ, GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="remote.origin.pushurl"):
            self.denied_locally()
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_CONFIG_COUNT", "GIT_CONFIG_GLOBAL"):
            with patch.dict(os.environ, {key: "ignored"}):
                self.denied_locally()

    def test_interrupt_during_preflight_does_not_cancel_unpublished_request(self):
        with patch.object(uuid, "uuid4", side_effect=KeyboardInterrupt):
            self.denied_locally()
        for sig in (signal.SIGINT, signal.SIGTERM):
            previous = signal.signal(sig, client["interrupted"])
            try:
                for step in ("ready", "snapshot"):
                    with self.subTest(signal=sig, step=step):
                        interrupt = unittest.mock.Mock(side_effect=lambda *args: signal.raise_signal(sig))
                        with patch.dict(push.__globals__, {step: interrupt}):
                            self.denied_locally()
                        interrupt.assert_called_once()
            finally:
                signal.signal(sig, previous)

    def test_interrupt_before_and_after_atomic_publish(self):
        with patch.dict(push.__globals__, {"write_bundle": unittest.mock.Mock(side_effect=KeyboardInterrupt)}):
            self.denied_locally()
        rename = os.rename

        def publish_and_interrupt(*args, **kwargs):
            rename(*args, **kwargs)
            raise KeyboardInterrupt

        with patch.object(os, "rename", publish_and_interrupt):
            with self.assertRaises(Uncertain):
                push(0.1, self.inbox)
        request, = self.inbox.glob("*.request")
        self.assertTrue((request / "bundle.git").is_file())
        self.assertTrue(request.with_suffix(".cancel").is_file())

    def test_stale_unsafe_or_missing_inbox(self):
        self.inbox.chmod(0o755)
        self.denied_locally()
        self.inbox.chmod(0o700)
        os.utime(self.ready, (1, 1))
        self.denied_locally()
        self.ready.unlink()
        self.denied_locally()
        self.ready.symlink_to(Path.cwd() / ".git" / "HEAD")
        self.denied_locally()
        alias = self.inbox.with_name("alias")
        alias.symlink_to(self.inbox, target_is_directory=True)
        with self.assertRaises(Refused):
            push(0.1, alias)

    def test_timeout_marks_cancellation_without_requeue(self):
        with self.assertRaises(Uncertain):
            push(0.05, self.inbox)
        request, = self.inbox.glob("*.request")
        self.assertEqual(request.with_suffix(".cancel").read_bytes(), b"")

    def test_unverified_result_never_claims_success(self):
        with ThreadPoolExecutor(max_workers=1) as workers:
            pending = workers.submit(push, 6, self.inbox)
            request, = self.await_requests(1, [pending])
            request.with_suffix(".result").symlink_to(self.ready)
            with self.assertRaises(Uncertain):
                pending.result()
            self.assertTrue(request.with_suffix(".cancel").is_file())
            self.assertTrue(self.ready.is_file())

    def test_result_validation(self):
        request = self.inbox / "mock.request"
        root = os.open(self.inbox, os.O_RDONLY | os.O_DIRECTORY)
        self.addCleanup(os.close, root)
        for data in (b"[]", b"!", b"x"*4097, b'{"status":"pushed"}',
                     b'{"status":"failed","status":"pushed","message":"done"}',
                     b'{"status":"approved","message":"pushed"}',
                     b'{"status":"pushed","message":42}'):
            self.respond(request, data)
            with self.assertRaises(ValueError):
                client["read_result"](root, request.stem)
        self.respond(request, json.dumps({"status":"failed","message":"unsafe\x1b\ntext"}).encode())
        self.assertEqual(client["read_result"](root, request.stem), ("failed", "unsafe  text"))


if __name__ == "__main__":
    unittest.main()
