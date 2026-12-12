#!/usr/bin/env python3
import base64
import hashlib
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

PLUGIN_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PLUGIN_DIR))

import agy_accounts  # noqa: E402


def make_jwt(email: str) -> str:
    header = base64.urlsafe_b64encode(b'{"alg":"RS256"}').rstrip(b"=").decode("ascii")
    payload = base64.urlsafe_b64encode(json.dumps({"email": email}).encode("utf-8")).rstrip(b"=").decode("ascii")
    return f"{header}.{payload}.sig"


def make_cred(email: str, tier: str = "PRO", token_secret: str = "secret-tok") -> str:
    return json.dumps({
        "auth_method": "consumer",
        "id_token": make_jwt(email),
        "id_token_email": email,
        "user_tier": tier,
        "token": {
            "access_token": f"access-{token_secret}",
            "refresh_token": f"refresh-{token_secret}",
            "expiry": "2027-01-01T00:00:00Z",
        },
    })


class FakeKeyring:
    def __init__(self) -> None:
        self.items: dict[tuple[tuple[str, str], ...], str] = {}

    def _key(self, attrs: dict[str, str]) -> tuple[tuple[str, str], ...]:
        return tuple(sorted(attrs.items()))

    def lookup(self, attrs: dict[str, str]) -> str | None:
        return self.items.get(self._key(attrs))

    def store(self, label: str, attrs: dict[str, str], value: str) -> None:
        self.items[self._key(attrs)] = value

    def clear(self, attrs: dict[str, str]) -> None:
        self.items.pop(self._key(attrs), None)


class TestAgyAccounts(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.keyring = FakeKeyring()
        self.env_patch = mock.patch.dict(
            os.environ,
            {
                "XDG_STATE_HOME": str(self.root / "state"),
                "XDG_CACHE_HOME": str(self.root / "cache"),
                "AGY_DIR": str(self.root / "agy"),
            },
        )
        self.env_patch.start()
        self._discover_patch = mock.patch.object(agy_accounts, "discover_interactive_agy_sessions", return_value=[])
        self.patches = [
            mock.patch.object(agy_accounts, "secret_lookup", side_effect=self.keyring.lookup),
            mock.patch.object(agy_accounts, "secret_store", side_effect=self.keyring.store),
            mock.patch.object(agy_accounts, "secret_clear", side_effect=self.keyring.clear),
            mock.patch.object(agy_accounts, "trigger_omarchy_usage_refresh"),
            mock.patch.object(agy_accounts, "send_notification"),
            self._discover_patch,
        ]
        for p in self.patches:
            p.start()

    def tearDown(self) -> None:
        for p in reversed(self.patches):
            p.stop()
        self.env_patch.stop()
        self.tmp.cleanup()

    def _run_cmd(self, argv: list[str]) -> tuple[int, dict]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            code = agy_accounts.main(argv)
        return code, json.loads(buf.getvalue())

    def test_status_auto_snapshots_active_and_hides_tokens(self) -> None:
        cred = make_cred("Alice@Example.com", tier="Google AI Pro", token_secret="super-secret-123")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred)

        code, out = self._run_cmd(["status"])
        self.assertEqual(code, 0)
        self.assertTrue(out["ok"])
        self.assertEqual(out["activeEmail"], "alice@example.com")
        self.assertEqual(len(out["accounts"]), 1)
        self.assertEqual(out["accounts"][0]["label"], "alice")
        self.assertEqual(out["accounts"][0]["tier"], "Pro")

        # Secrets must never appear in stdout JSON or state file.
        self.assertNotIn("super-secret-123", json.dumps(out))
        state_text = agy_accounts.state_file().read_text(encoding="utf-8")
        self.assertNotIn("super-secret-123", state_text)
        # Vault must now hold the credential.
        self.assertEqual(self.keyring.lookup({"service": "han.agy-accounts", "account": "alice@example.com"}), cred)

    def test_switch_between_two_accounts_and_cycle_next(self) -> None:
        cred_a = make_cred("alice@example.com", "PRO", "tok-a")
        cred_b = make_cred("bob@example.com", "ULTRA", "tok-b")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_a)
        self.keyring.store("b", {"service": "han.agy-accounts", "account": "bob@example.com"}, cred_b)
        state = {
            "version": 1,
            "accounts": [
                {"email": "alice@example.com", "label": "Personal", "tier": "Pro", "addedAtMs": 1, "lastUsedAtMs": 1, "quota": None},
                {"email": "bob@example.com", "label": "Work", "tier": "Ultra", "addedAtMs": 2, "lastUsedAtMs": 0, "quota": None},
            ],
        }
        agy_accounts.save_state(state)

        # Switch explicitly to Bob.
        code, out = self._run_cmd(["switch", "bob@example.com", "--notify"])
        self.assertEqual(code, 0)
        self.assertEqual(out["activeEmail"], "bob@example.com")
        self.assertEqual(
            self.keyring.lookup({"service": "gemini", "username": "antigravity"}),
            cred_b,
        )
        # Alice's credential remains preserved in vault.
        self.assertEqual(
            self.keyring.lookup({"service": "han.agy-accounts", "account": "alice@example.com"}),
            cred_a,
        )

        # Cycle next back to Alice.
        code, out = self._run_cmd(["switch", "next"])
        self.assertEqual(code, 0)
        self.assertEqual(out["activeEmail"], "alice@example.com")
        self.assertEqual(
            self.keyring.lookup({"service": "gemini", "username": "antigravity"}),
            cred_a,
        )

    def test_rename_sanitizes_markup_and_control_chars(self) -> None:
        cred = make_cred("alice@example.com", "FREE", "tok")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred)
        self._run_cmd(["status"])

        code, out = self._run_cmd(["rename", "alice@example.com", "  Work\n\x00  Account  "])
        self.assertEqual(code, 0)
        self.assertEqual(out["accounts"][0]["label"], "Work Account")

        # Empty rename resets to default local-part.
        code, out = self._run_cmd(["rename", "alice@example.com", "   "])
        self.assertEqual(code, 0)
        self.assertEqual(out["accounts"][0]["label"], "alice")

    def test_remove_active_clears_active_and_vault(self) -> None:
        cred = make_cred("alice@example.com", "FREE", "tok")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred)
        self._run_cmd(["status"])

        code, out = self._run_cmd(["remove", "alice@example.com"])
        self.assertEqual(code, 0)
        self.assertEqual(out["activeEmail"], "")
        self.assertEqual(out["accounts"], [])
        self.assertIsNone(self.keyring.lookup({"service": "gemini", "username": "antigravity"}))
        self.assertIsNone(self.keyring.lookup({"service": "han.agy-accounts", "account": "alice@example.com"}))

    def test_add_flow_restores_previous_account_on_cancel(self) -> None:
        cred_a = make_cred("alice@example.com", "PRO", "tok-a")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_a)

        def fake_cancelled_login(*_args, **_kwargs):
            return mock.Mock(returncode=130)

        with mock.patch("shutil.which", return_value="/usr/bin/agy"), \
             mock.patch("subprocess.run", side_effect=fake_cancelled_login), \
             redirect_stdout(io.StringIO()):
            code = agy_accounts.run_login_flow()

        self.assertEqual(code, 130)
        self.assertEqual(
            self.keyring.lookup({"service": "gemini", "username": "antigravity"}),
            cred_a,
        )

    def test_add_flow_saves_new_account_on_success(self) -> None:
        cred_a = make_cred("alice@example.com", "PRO", "tok-a")
        cred_b = make_cred("bob@example.com", "ULTRA", "tok-b")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_a)

        def fake_login(*_args, **_kwargs):
            self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_b)
            return mock.Mock(returncode=0)

        with mock.patch("shutil.which", return_value="/usr/bin/agy"), \
             mock.patch("subprocess.run", side_effect=fake_login), \
             redirect_stdout(io.StringIO()):
            code = agy_accounts.run_login_flow()

        self.assertEqual(code, 0)
        self.assertEqual(
            self.keyring.lookup({"service": "gemini", "username": "antigravity"}),
            cred_b,
        )
        self.assertEqual(
            self.keyring.lookup({"service": "han.agy-accounts", "account": "alice@example.com"}),
            cred_a,
        )
        self.assertEqual(
            self.keyring.lookup({"service": "han.agy-accounts", "account": "bob@example.com"}),
            cred_b,
        )

    def test_cached_quota_and_bounds(self) -> None:
        cred = make_cred("alice@example.com", "PRO", "tok-a")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred)

        digest = hashlib.sha256(b"alice@example.com").hexdigest()[:16]
        cache_dir = self.root / "cache" / "omarchy" / "agent-usage"
        cache_dir.mkdir(parents=True)
        (cache_dir / f"agy-limits-{digest}.json").write_text(json.dumps({
            "fetchedAtMs": 1797068976841,
            "limits": [
                {"title": "Session", "percent": 0.23, "resetsAt": "2026-12-12T14:49:36+00:00"},
                {"title": "Weekly", "percent": 1.2, "resetsAt": "1969-01-01T00:00:00Z"},
            ],
        }), encoding="utf-8")

        code, out = self._run_cmd(["status"])
        self.assertEqual(code, 0)
        acct = out["accounts"][0]
        self.assertEqual(acct["fiveHourRemaining"], 77)
        self.assertEqual(acct["weeklyRemaining"], 0)
        self.assertEqual(acct["weeklyResetsAt"], "")

    def test_is_interactive_and_build_resume_argv(self) -> None:
        self.assertTrue(agy_accounts.is_interactive_agy_argv(["agy", "--dangerously-skip-permissions"]))
        self.assertFalse(agy_accounts.is_interactive_agy_argv(["agy", "usage", "--json"]))
        self.assertFalse(agy_accounts.is_interactive_agy_argv(["agy", "login"]))
        self.assertFalse(agy_accounts.is_interactive_agy_argv(["agy", "-p", "/usage"]))

        rebuilt = agy_accounts.build_resume_argv(
            ["agy", "--dangerously-skip-permissions", "-c", "--model", "gemini-4-hydrogen", "--conversation", "old-id"],
            "be51d597-50c3-464f-b267-9a6e080e90d0",
        )
        self.assertEqual(
            rebuilt,
            ["agy", "--dangerously-skip-permissions", "--model", "gemini-4-hydrogen", "--conversation", "be51d597-50c3-464f-b267-9a6e080e90d0"],
        )

        fallback = agy_accounts.build_resume_argv(["agy"], "")
        self.assertEqual(fallback, ["agy", "--continue"])

    def test_discover_interactive_agy_sessions(self) -> None:
        self._discover_patch.stop()
        proc_root = self.root / "proc"
        work_dir = self.root / "proj"
        work_dir.mkdir(parents=True)

        # Interactive agy session with pty + presence lock
        p1 = proc_root / "4414"
        (p1 / "fd").mkdir(parents=True)
        (p1 / "cmdline").write_bytes(b"agy\x00--dangerously-skip-permissions\x00")
        os.symlink("/dev/pts/0", p1 / "fd" / "0")
        os.symlink(str(work_dir), p1 / "cwd")
        os.symlink("/home/han/.gemini/antigravity-cli/presence/be51d597-50c3-464f-b267-9a6e080e90d0.lock", p1 / "fd" / "41")

        # Non-interactive agy usage process (no pty, subcommand)
        p2 = proc_root / "4499"
        (p2 / "fd").mkdir(parents=True)
        (p2 / "cmdline").write_bytes(b"agy\x00usage\x00--json\x00")
        os.symlink("/dev/null", p2 / "fd" / "0")
        os.symlink(str(work_dir), p2 / "cwd")

        sessions = agy_accounts.discover_interactive_agy_sessions(proc_root)
        self.assertEqual(len(sessions), 1)
        self.assertEqual(sessions[0]["pid"], 4414)
        self.assertEqual(sessions[0]["cwd"], str(work_dir))
        self.assertEqual(sessions[0]["conversationId"], "be51d597-50c3-464f-b267-9a6e080e90d0")
        self.assertEqual(
            sessions[0]["resumeArgv"],
            ["agy", "--dangerously-skip-permissions", "--conversation", "be51d597-50c3-464f-b267-9a6e080e90d0"],
        )

    def test_switch_with_auto_resume_spawns_restart_worker(self) -> None:
        cred_a = make_cred("alice@example.com", "PRO", "tok-a")
        cred_b = make_cred("bob@example.com", "ULTRA", "tok-b")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_a)
        self.keyring.store("b", {"service": "han.agy-accounts", "account": "bob@example.com"}, cred_b)
        agy_accounts.save_state({
            "version": 1,
            "accounts": [
                {"email": "alice@example.com", "label": "Personal", "tier": "Pro", "addedAtMs": 1, "lastUsedAtMs": 1, "quota": None},
                {"email": "bob@example.com", "label": "Work", "tier": "Ultra", "addedAtMs": 2, "lastUsedAtMs": 0, "quota": None},
            ],
        })

        fake_sessions = [{"pid": 4414, "cwd": str(self.root), "conversationId": "conv-12345678", "resumeArgv": ["agy", "--conversation", "conv-12345678"]}]
        with mock.patch.object(agy_accounts, "discover_interactive_agy_sessions", return_value=fake_sessions), \
             mock.patch.object(agy_accounts, "spawn_restart_worker") as spawn_mock:
            code, out = self._run_cmd(["switch", "bob@example.com", "--auto-resume"])

        self.assertEqual(code, 0)
        self.assertEqual(out["activeEmail"], "bob@example.com")
        spawn_mock.assert_called_once_with(fake_sessions)

    def test_switch_defer_worker_and_pending_file_restart(self) -> None:
        cred_a = make_cred("alice@example.com", "PRO", "tok-a")
        cred_b = make_cred("bob@example.com", "ULTRA", "tok-b")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_a)
        self.keyring.store("b", {"service": "han.agy-accounts", "account": "bob@example.com"}, cred_b)
        agy_accounts.save_state({
            "version": 1,
            "accounts": [
                {"email": "alice@example.com", "label": "Personal", "tier": "Pro", "addedAtMs": 1, "lastUsedAtMs": 1, "quota": None},
                {"email": "bob@example.com", "label": "Work", "tier": "Ultra", "addedAtMs": 2, "lastUsedAtMs": 0, "quota": None},
            ],
        })

        fake_sessions = [{"pid": 4414, "cwd": str(self.root), "conversationId": "conv-12345678", "resumeArgv": ["agy", "--conversation", "conv-12345678"]}]
        with mock.patch.object(agy_accounts, "discover_interactive_agy_sessions", return_value=fake_sessions):
            code, out = self._run_cmd(["switch", "bob@example.com", "--auto-resume", "--defer-worker"])

        self.assertEqual(code, 0)
        self.assertTrue(out["pendingRestart"])
        self.assertTrue(agy_accounts.pending_restart_file().is_file())

        with mock.patch.object(agy_accounts, "terminate_session_pid", return_value=True) as term_mock, \
             mock.patch.object(agy_accounts, "launch_resumed_session", return_value=True) as launch_mock:
            rc = agy_accounts.cmd_restart_worker(use_pending_file=True)

        self.assertEqual(rc, 0)
        self.assertFalse(agy_accounts.pending_restart_file().exists())
        term_mock.assert_called_once_with(4414)
        launch_mock.assert_called_once()

    def test_read_auto_resume_setting_from_shell_json(self) -> None:
        cfg_dir = self.root / "config" / "omarchy"
        cfg_dir.mkdir(parents=True)
        cfg_file = cfg_dir / "shell.json"
        with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.root / "config")}):
            self.assertTrue(agy_accounts.read_auto_resume_setting())
            cfg_file.write_text(json.dumps({
                "bar": {"layout": {"right": [{"id": "han.agy-accounts", "autoResumeSessions": False}]}}
            }), encoding="utf-8")
            self.assertFalse(agy_accounts.read_auto_resume_setting())
            cfg_file.write_text(json.dumps({
                "bar": {"layout": {"right": [{"id": "han.agy-accounts", "autoResumeSessions": True}]}}
            }), encoding="utf-8")
            self.assertTrue(agy_accounts.read_auto_resume_setting())

    def test_status_avoids_redundant_store_write_and_session_scan(self) -> None:
        cred = make_cred("alice@example.com", "PRO", "tok-a")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred)

        # First call vaults credential and saves state; session scan skipped without --with-sessions.
        with mock.patch.object(agy_accounts, "write_vault_credential", wraps=agy_accounts.write_vault_credential) as store_spy, \
             mock.patch.object(agy_accounts, "discover_interactive_agy_sessions", return_value=[{"pid": 99}]) as disc_spy:
            code, out = self._run_cmd(["status"])
            self.assertEqual(code, 0)
            self.assertEqual(out["runningSessionCount"], 0)
            self.assertEqual(store_spy.call_count, 1)
            self.assertEqual(disc_spy.call_count, 0)

        # Second unchanged status call must skip secret store write and file rewrite.
        mtime_before = agy_accounts.state_file().stat().st_mtime_ns
        with mock.patch.object(agy_accounts, "write_vault_credential") as store_spy2, \
             mock.patch.object(agy_accounts, "discover_interactive_agy_sessions", return_value=[{"pid": 99}]) as disc_spy2:
            code, out = self._run_cmd(["status", "--with-sessions"])
            self.assertEqual(code, 0)
            self.assertEqual(out["runningSessionCount"], 1)
            self.assertEqual(store_spy2.call_count, 0)
            self.assertEqual(disc_spy2.call_count, 1)
        self.assertEqual(agy_accounts.state_file().stat().st_mtime_ns, mtime_before)


if __name__ == "__main__":
    unittest.main()
