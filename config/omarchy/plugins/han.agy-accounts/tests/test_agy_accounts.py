#!/usr/bin/env python3
import base64
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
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


def make_cred(email: str, tier: str = "PRO", token_secret: str = "secret-tok", unified: bool = False) -> str:
    payload = {
        "auth_method": "consumer",
        "id_token_email": email,
        "token": {
            "access_token": f"access-{token_secret}",
            "refresh_token": f"refresh-{token_secret}",
            "expiry": "2027-01-01T00:00:00Z",
        },
    }
    if unified:
        payload["unified"] = True
        if tier:
            payload["tier_display_name"] = tier
    else:
        payload["id_token"] = make_jwt(email)
        payload["user_tier"] = tier
    return json.dumps(payload)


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
        self._rc_daemon_patch = mock.patch.object(agy_accounts, "sync_remote_control_daemon", return_value=False)
        self.patches = [
            mock.patch.object(agy_accounts, "secret_lookup", side_effect=self.keyring.lookup),
            mock.patch.object(agy_accounts, "secret_store", side_effect=self.keyring.store),
            mock.patch.object(agy_accounts, "secret_clear", side_effect=self.keyring.clear),
            mock.patch.object(agy_accounts, "trigger_omarchy_usage_refresh"),
            mock.patch.object(agy_accounts, "send_notification"),
            self._discover_patch,
            self._rc_daemon_patch,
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
                {"title": "Session", "percent": 0.23, "resetsAt": "2099-12-12T14:49:36+00:00"},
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

    def _make_proc_node(
        self,
        proc_root: Path,
        pid: int,
        comm: str,
        ppid: int,
        argv: list[bytes],
        state: str = "S",
    ) -> None:
        pdir = proc_root / str(pid)
        pdir.mkdir(parents=True, exist_ok=True)
        (pdir / "stat").write_text(f"{pid} ({comm}) {state} {ppid} 1 1 0 -1 0 0 0 0 0\n", encoding="utf-8")
        (pdir / "cmdline").write_bytes(b"\x00".join(argv) + b"\x00")

    def test_match_session_window_direct_and_shell_and_mux(self) -> None:
        proc_root = self.root / "proc"

        # 1. Direct TUI: foot(100) -> agy(101)
        self._make_proc_node(proc_root, 100, "foot", 1, [b"foot"])
        self._make_proc_node(proc_root, 101, "agy", 100, [b"agy"])

        # 2. Interactive shell without other children: foot(200) -> bash(201) -> agy(202)
        self._make_proc_node(proc_root, 200, "foot", 1, [b"foot"])
        self._make_proc_node(proc_root, 201, "bash", 200, [b"/usr/bin/bash"])
        self._make_proc_node(proc_root, 202, "agy", 201, [b"agy"])

        # 3. Interactive shell WITH background child: foot(300) -> bash(301) -> [agy(302), node(303)]
        self._make_proc_node(proc_root, 300, "foot", 1, [b"foot"])
        self._make_proc_node(proc_root, 301, "bash", 300, [b"/usr/bin/bash"])
        self._make_proc_node(proc_root, 302, "agy", 301, [b"agy"])
        self._make_proc_node(proc_root, 303, "node", 301, [b"node", b"dev.js"])

        # 4. Multiplexer: foot(400) -> zellij(401) -> bash(402) -> agy(403)
        self._make_proc_node(proc_root, 400, "foot", 1, [b"foot"])
        self._make_proc_node(proc_root, 401, "zellij", 400, [b"zellij"])
        self._make_proc_node(proc_root, 402, "bash", 401, [b"bash"])
        self._make_proc_node(proc_root, 403, "agy", 402, [b"agy"])

        # 5. Non-interactive sh -c: foot(500) -> sh(501) -> agy(502)
        self._make_proc_node(proc_root, 500, "foot", 1, [b"foot"])
        self._make_proc_node(proc_root, 501, "sh", 500, [b"sh", b"-c", b"agy"])
        self._make_proc_node(proc_root, 502, "agy", 501, [b"agy"])

        clients = [
            {"address": "0x100", "pid": 100, "title": "Antigravity"},
            {"address": "0x200", "pid": 200, "title": "foot"},
            {"address": "0x300", "pid": 300, "title": "foot"},
            {"address": "0x400", "pid": 400, "title": "zellij"},
            {"address": "0x500", "pid": 500, "title": "foot"},
        ]

        c1, shell1 = agy_accounts.match_session_window(101, clients, proc_root=proc_root)
        self.assertEqual(c1["address"], "0x100")
        self.assertIsNone(shell1)

        c2, shell2 = agy_accounts.match_session_window(202, clients, proc_root=proc_root)
        self.assertEqual(c2["address"], "0x200")
        self.assertEqual(shell2, 201)

        c3, shell3 = agy_accounts.match_session_window(302, clients, proc_root=proc_root)
        self.assertIsNone(c3)
        self.assertIsNone(shell3)

        c4, shell4 = agy_accounts.match_session_window(403, clients, proc_root=proc_root)
        self.assertIsNone(c4)
        self.assertIsNone(shell4)

        c5, shell5 = agy_accounts.match_session_window(502, clients, proc_root=proc_root)
        self.assertEqual(c5["address"], "0x500")
        self.assertIsNone(shell5)

    def test_restart_worker_preserves_tiled_left_slot_and_focus(self) -> None:
        old_win = {
            "address": "0xleft",
            "pid": 100,
            "class": "org.omarchy.agy",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "pinned": False,
            "at": [12, 55],
            "size": [1061, 1373],
        }
        right_win = {
            "address": "0xright",
            "pid": 999,
            "class": "google-chrome",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "pinned": False,
            "at": [1087, 55],
            "size": [1061, 1373],
        }
        new_win = {
            "address": "0xnew",
            "pid": 200,
            "class": "org.omarchy.agy",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "mapped": True,
        }

        events: list[str] = []
        state = {"new_mapped": False, "old_gone": False}

        def fake_hypr_json(subcmd: str):
            if subcmd == "clients":
                res = [right_win]
                if not state["old_gone"]:
                    res.append(old_win)
                if state["new_mapped"]:
                    res.append(new_win)
                return res
            if subcmd == "activewindow":
                return right_win
            if subcmd == "monitors":
                return [{"focused": True, "activeWorkspace": {"id": 2, "name": "2"}}]
            return None

        def fake_launch(session, gate_file=None, app_id="org.omarchy.agy"):
            self.assertIsNotNone(gate_file)
            self.assertEqual(gate_file.read_text(encoding="utf-8"), "wait\n")
            events.append(f"launch:{app_id}")
            state["new_mapped"] = True
            return True

        def fake_swap(addr_a: str, addr_b: str) -> bool:
            events.append(f"swap:{addr_a}:{addr_b}")
            return True

        def fake_terminate(pid: int) -> bool:
            events.append(f"term:{pid}")
            state["old_gone"] = True
            return True

        session = {"pid": 101, "cwd": str(self.root), "conversationId": "conv-12345678", "resumeArgv": ["agy", "--conversation", "conv-12345678"]}
        agy_accounts.atomic_write_private(agy_accounts.pending_restart_file(), json.dumps([session]))

        with mock.patch.object(agy_accounts, "hypr_json", side_effect=fake_hypr_json), \
             mock.patch.object(agy_accounts, "match_session_window", return_value=(old_win, None)), \
             mock.patch.object(agy_accounts, "focus_window", side_effect=lambda a: events.append(f"focus:{a}") or True), \
             mock.patch.object(agy_accounts, "launch_resumed_session", side_effect=fake_launch), \
             mock.patch.object(agy_accounts, "wait_for_new_window", return_value=new_win), \
             mock.patch.object(agy_accounts, "swap_windows", side_effect=fake_swap), \
             mock.patch.object(agy_accounts, "terminate_session_pid", side_effect=fake_terminate), \
             mock.patch.object(agy_accounts, "wait_for_window_gone", side_effect=lambda a: events.append(f"gone:{a}") or True):
            rc = agy_accounts.cmd_restart_worker(use_pending_file=True)

        self.assertEqual(rc, 0)
        self.assertEqual(
            events,
            ["focus:0xleft", "launch:org.omarchy.agy", "swap:0xnew:0xleft", "term:101", "gone:0xleft", "focus:0xright"],
        )
        gates = list(agy_accounts.state_dir().glob(".restart-gate-*"))
        self.assertEqual(len(gates), 1)
        self.assertEqual(gates[0].read_text(encoding="utf-8"), "go\n")

    def test_restart_worker_shell_wrapper_closes_old_window_and_focuses_new_when_active(self) -> None:
        old_win = {
            "address": "0xfoot",
            "pid": 200,
            "class": "foot",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "pinned": False,
            "at": [12, 55],
            "size": [1061, 1373],
        }
        new_win = {
            "address": "0xnew",
            "pid": 300,
            "class": "org.omarchy.agy",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "mapped": True,
        }
        events: list[str] = []

        def fake_hypr_json(subcmd: str):
            if subcmd == "clients":
                return [new_win]
            if subcmd == "activewindow":
                return old_win
            if subcmd == "monitors":
                return [{"focused": True, "activeWorkspace": {"id": 2, "name": "2"}}]
            return None

        session = {"pid": 202, "cwd": str(self.root), "conversationId": "conv-12345678", "resumeArgv": ["agy", "--conversation", "conv-12345678"]}
        agy_accounts.atomic_write_private(agy_accounts.pending_restart_file(), json.dumps([session]))

        with mock.patch.object(agy_accounts, "hypr_json", side_effect=fake_hypr_json), \
             mock.patch.object(agy_accounts, "match_session_window", return_value=(old_win, 201)), \
             mock.patch.object(agy_accounts, "focus_window", side_effect=lambda a: events.append(f"focus:{a}") or True), \
             mock.patch.object(agy_accounts, "launch_resumed_session", side_effect=lambda *a, **kw: events.append("launch") or True), \
             mock.patch.object(agy_accounts, "wait_for_new_window", return_value=new_win), \
             mock.patch.object(agy_accounts, "swap_windows", side_effect=lambda a, b: events.append(f"swap:{a}:{b}") or True), \
             mock.patch.object(agy_accounts, "terminate_session_pid", side_effect=lambda p: events.append(f"term:{p}") or True), \
             mock.patch.object(agy_accounts, "proc_has_other_children", return_value=False), \
             mock.patch.object(agy_accounts, "close_window", side_effect=lambda a: events.append(f"close:{a}") or True), \
             mock.patch.object(agy_accounts, "wait_for_window_gone", side_effect=lambda a: events.append(f"gone:{a}") or True):
            rc = agy_accounts.cmd_restart_worker(use_pending_file=True)

        self.assertEqual(rc, 0)
        self.assertEqual(
            events,
            ["focus:0xfoot", "launch", "swap:0xnew:0xfoot", "term:202", "close:0xfoot", "gone:0xfoot", "focus:0xnew"],
        )

    def test_restart_worker_background_workspace_maximized_and_floating(self) -> None:
        # Background workspace maximized tiled window
        old_bg = {
            "address": "0xbg",
            "pid": 400,
            "class": "org.omarchy.agent",
            "workspace": {"id": 3, "name": "3", "type": "normal"},
            "floating": False,
            "fullscreen": 1,
            "pinned": False,
            "at": [12, 55],
            "size": [2136, 1373],
        }
        new_bg = {
            "address": "0xbgnew",
            "pid": 410,
            "class": "org.omarchy.agent",
            "workspace": {"id": 1, "name": "1", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "mapped": True,
        }
        active_ws1 = {
            "address": "0xws1",
            "pid": 900,
            "class": "google-chrome",
            "workspace": {"id": 1, "name": "1", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
        }
        events: list[str] = []

        def fake_hypr_json(subcmd: str):
            if subcmd == "clients":
                return [active_ws1, old_bg]
            if subcmd == "activewindow":
                return active_ws1
            if subcmd == "monitors":
                return [{"focused": True, "activeWorkspace": {"id": 1, "name": "1"}}]
            return None

        session = {"pid": 401, "cwd": str(self.root), "conversationId": "conv-bg", "resumeArgv": ["agy", "--conversation", "conv-bg"]}
        agy_accounts.atomic_write_private(agy_accounts.pending_restart_file(), json.dumps([session]))

        with mock.patch.object(agy_accounts, "hypr_json", side_effect=fake_hypr_json), \
             mock.patch.object(agy_accounts, "match_session_window", return_value=(old_bg, None)), \
             mock.patch.object(agy_accounts, "launch_resumed_session", side_effect=lambda *a, **kw: events.append(f"launch:{kw['app_id']}") or True), \
             mock.patch.object(agy_accounts, "wait_for_new_window", return_value=new_bg), \
             mock.patch.object(agy_accounts, "move_window_to_workspace_silent", side_effect=lambda a, ws: events.append(f"movews:{a}:{ws}") or True), \
             mock.patch.object(agy_accounts, "wait_for_window_workspace", return_value=True), \
             mock.patch.object(agy_accounts, "set_window_fullscreen", side_effect=lambda a, fs, enable: events.append(f"fs:{a}:{fs}:{enable}")), \
             mock.patch.object(agy_accounts, "swap_windows", side_effect=lambda a, b: events.append(f"swap:{a}:{b}") or True), \
             mock.patch.object(agy_accounts, "terminate_session_pid", side_effect=lambda p: events.append(f"term:{p}") or True), \
             mock.patch.object(agy_accounts, "wait_for_window_gone", return_value=True), \
             mock.patch.object(agy_accounts, "focus_window", side_effect=lambda a: events.append(f"focus:{a}") or True):
            rc = agy_accounts.cmd_restart_worker(use_pending_file=True)

        self.assertEqual(rc, 0)
        self.assertEqual(
            events,
            [
                "launch:org.omarchy.agent",
                "movews:0xbgnew:3",
                "fs:0xbg:1:False",
                "swap:0xbgnew:0xbg",
                "term:401",
                "fs:0xbgnew:1:True",
                "focus:0xws1",
            ],
        )

        # Floating pinned window keeps exact pixel geometry without swap
        float_old = {
            "address": "0xfl",
            "pid": 500,
            "class": "org.omarchy.agy",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": True,
            "fullscreen": 0,
            "pinned": True,
            "at": [220, 140],
            "size": [900, 700],
        }
        float_new = {
            "address": "0xflnew",
            "pid": 510,
            "class": "org.omarchy.agy",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "mapped": True,
        }
        events.clear()
        agy_accounts.atomic_write_private(agy_accounts.pending_restart_file(), json.dumps([session]))
        with mock.patch.object(agy_accounts, "hypr_json", side_effect=lambda s: [float_old] if s == "clients" else (float_old if s == "activewindow" else [{"focused": True, "activeWorkspace": {"id": 2, "name": "2"}}])), \
             mock.patch.object(agy_accounts, "match_session_window", return_value=(float_old, None)), \
             mock.patch.object(agy_accounts, "launch_resumed_session", return_value=True), \
             mock.patch.object(agy_accounts, "wait_for_new_window", return_value=float_new), \
             mock.patch.object(agy_accounts, "set_window_floating", side_effect=lambda a, fl: events.append(f"float:{a}:{fl}") or True), \
             mock.patch.object(agy_accounts, "set_window_geometry", side_effect=lambda a, x, y, w, h: events.append(f"geom:{a}:{x},{y},{w}x{h}")), \
             mock.patch.object(agy_accounts, "pin_window", side_effect=lambda a: events.append(f"pin:{a}") or True), \
             mock.patch.object(agy_accounts, "swap_windows", side_effect=lambda a, b: events.append("swap") or True), \
             mock.patch.object(agy_accounts, "terminate_session_pid", return_value=True), \
             mock.patch.object(agy_accounts, "wait_for_window_gone", return_value=True), \
             mock.patch.object(agy_accounts, "focus_window", return_value=True):
            rc = agy_accounts.cmd_restart_worker(use_pending_file=True)

        self.assertEqual(rc, 0)
        self.assertEqual(events, ["float:0xflnew:True", "geom:0xflnew:220,140,900x700", "pin:0xflnew"])

    def test_restart_worker_busy_session_aborts_and_restores_layout(self) -> None:
        old_win = {
            "address": "0xold",
            "pid": 600,
            "class": "org.omarchy.agy",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 1,
            "pinned": False,
            "at": [12, 55],
            "size": [1061, 1373],
        }
        new_win = {
            "address": "0xnew",
            "pid": 610,
            "class": "org.omarchy.agy",
            "workspace": {"id": 2, "name": "2", "type": "normal"},
            "floating": False,
            "fullscreen": 0,
            "mapped": True,
        }
        events: list[str] = []
        session = {"pid": 601, "cwd": str(self.root), "conversationId": "conv-busy", "resumeArgv": ["agy", "--conversation", "conv-busy"]}
        agy_accounts.atomic_write_private(agy_accounts.pending_restart_file(), json.dumps([session]))

        with mock.patch.object(agy_accounts, "hypr_json", side_effect=lambda s: [old_win] if s == "clients" else (old_win if s == "activewindow" else [{"focused": True, "activeWorkspace": {"id": 2, "name": "2"}}])), \
             mock.patch.object(agy_accounts, "match_session_window", return_value=(old_win, None)), \
             mock.patch.object(agy_accounts, "focus_window", return_value=True), \
             mock.patch.object(agy_accounts, "set_window_fullscreen", side_effect=lambda a, fs, enable: events.append(f"fs:{a}:{enable}")), \
             mock.patch.object(agy_accounts, "launch_resumed_session", return_value=True), \
             mock.patch.object(agy_accounts, "wait_for_new_window", return_value=new_win), \
             mock.patch.object(agy_accounts, "swap_windows", side_effect=lambda a, b: events.append(f"swap:{a}:{b}") or True), \
             mock.patch.object(agy_accounts, "terminate_session_pid", return_value=False), \
             mock.patch.object(agy_accounts, "pid_matches_agy", return_value=True), \
             mock.patch.object(agy_accounts, "pid_exited", return_value=False), \
             mock.patch.object(agy_accounts, "close_window", side_effect=lambda a: events.append(f"close:{a}") or True), \
             mock.patch.object(agy_accounts, "send_notification") as notify_mock:
            rc = agy_accounts.cmd_restart_worker(use_pending_file=True)

        self.assertEqual(rc, 0)
        self.assertEqual(
            events,
            ["fs:0xold:False", "swap:0xnew:0xold", "swap:0xold:0xnew", "close:0xnew", "fs:0xold:True"],
        )
        gates = list(agy_accounts.state_dir().glob(".restart-gate-*"))
        self.assertEqual(len(gates), 1)
        self.assertEqual(gates[0].read_text(encoding="utf-8"), "abort\n")
        notify_mock.assert_called_once()

    def test_gate_script_real_sh_go_and_abort(self) -> None:
        gate_go = self.root / "gate-go"
        out_go = self.root / "ran-go"
        agy_accounts.atomic_write_private(gate_go, "wait\n")

        def release_go():
            time.sleep(0.08)
            agy_accounts.atomic_write_private(gate_go, "go\n")

        t = threading.Thread(target=release_go)
        t.start()
        res_go = subprocess.run(
            ["sh", "-c", agy_accounts.GATE_SCRIPT, "_", str(gate_go), "sh", "-c", f"touch {out_go}"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        t.join()
        self.assertEqual(res_go.returncode, 0)
        self.assertTrue(out_go.exists())
        self.assertFalse(gate_go.exists())

        gate_abort = self.root / "gate-abort"
        out_abort = self.root / "ran-abort"
        agy_accounts.atomic_write_private(gate_abort, "wait\n")

        def release_abort():
            time.sleep(0.08)
            agy_accounts.atomic_write_private(gate_abort, "abort\n")

        t2 = threading.Thread(target=release_abort)
        t2.start()
        res_abort = subprocess.run(
            ["sh", "-c", agy_accounts.GATE_SCRIPT, "_", str(gate_abort), "sh", "-c", f"touch {out_abort}"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        t2.join()
        self.assertEqual(res_abort.returncode, 0)
        self.assertFalse(out_abort.exists())
        self.assertFalse(gate_abort.exists())

    def test_unified_credential_snapshot_switch_and_add_flow(self) -> None:
        legacy_cred = make_cred("legacy@example.com", tier="FREE", token_secret="leg")
        unified_cred = make_cred(
            "pro@example.com",
            tier="Google AI Pro · Trial",
            token_secret="uni",
            unified=True,
        )

        # Simulate agy 1.5.31 storing unified login alongside an older legacy keyring entry.
        self.keyring.store("leg", {"service": "gemini", "username": "antigravity"}, legacy_cred)
        self.keyring.store("uni", {"service": "gemini", "username": "antigravity-unified"}, unified_cred)
        agy_accounts.agy_unified_session_file().parent.mkdir(parents=True, exist_ok=True)
        agy_accounts.agy_unified_session_file().write_text("", encoding="utf-8")

        code, out = self._run_cmd(["status"])
        self.assertEqual(code, 0)
        self.assertEqual(out["activeEmail"], "pro@example.com")
        self.assertEqual(out["accounts"][0]["tier"], "Pro")
        self.assertEqual(
            self.keyring.lookup({"service": "han.agy-accounts", "account": "pro@example.com"}),
            unified_cred,
        )

        # Save legacy account in vault too, then switch unified -> legacy -> unified.
        self.keyring.store("v-leg", {"service": "han.agy-accounts", "account": "legacy@example.com"}, legacy_cred)
        state = agy_accounts.load_state()
        agy_accounts.upsert_account(state, "legacy@example.com", tier="Free", mark_used=False)
        agy_accounts.save_state(state)

        code, out = self._run_cmd(["switch", "legacy@example.com", "--no-auto-resume"])
        self.assertEqual(code, 0)
        self.assertEqual(out["activeEmail"], "legacy@example.com")
        self.assertEqual(self.keyring.lookup({"service": "gemini", "username": "antigravity"}), legacy_cred)
        self.assertIsNone(self.keyring.lookup({"service": "gemini", "username": "antigravity-unified"}))
        self.assertFalse(agy_accounts.agy_unified_session_file().exists())

        code, out = self._run_cmd(["switch", "pro@example.com", "--no-auto-resume"])
        self.assertEqual(code, 0)
        self.assertEqual(out["activeEmail"], "pro@example.com")
        self.assertEqual(
            self.keyring.lookup({"service": "gemini", "username": "antigravity-unified"}),
            unified_cred,
        )
        self.assertIsNone(self.keyring.lookup({"service": "gemini", "username": "antigravity"}))
        self.assertTrue(agy_accounts.agy_unified_session_file().exists())

        # add-flow writing to antigravity-unified saves the new account; failure restores unified slot.
        third_cred = make_cred("third@example.com", tier="Google AI Ultra", token_secret="tri", unified=True)

        def fake_unified_login(*_args, **_kwargs):
            self.keyring.store("uni2", {"service": "gemini", "username": "antigravity-unified"}, third_cred)
            agy_accounts.agy_unified_session_file().write_text("", encoding="utf-8")
            return mock.Mock(returncode=0)

        with mock.patch("shutil.which", return_value="/usr/bin/agy"), \
             mock.patch("subprocess.run", side_effect=fake_unified_login), \
             redirect_stdout(io.StringIO()):
            rc = agy_accounts.run_login_flow()
        self.assertEqual(rc, 0)
        self.assertEqual(
            self.keyring.lookup({"service": "han.agy-accounts", "account": "third@example.com"}),
            third_cred,
        )

        # Failed login (e.g. ineligible) restores previous unified account cleanly.
        def fake_failed_login(*_args, **_kwargs):
            return mock.Mock(returncode=1)

        with mock.patch("shutil.which", return_value="/usr/bin/agy"), \
             mock.patch("subprocess.run", side_effect=fake_failed_login), \
             redirect_stdout(io.StringIO()):
            rc_fail = agy_accounts.run_login_flow()
        self.assertEqual(rc_fail, 1)
        self.assertEqual(
            self.keyring.lookup({"service": "gemini", "username": "antigravity-unified"}),
            third_cred,
        )
        self.assertTrue(agy_accounts.agy_unified_session_file().exists())

    def test_parse_usage_payload_proto3_zero_invalid_and_gemini_preference(self) -> None:
        payload = {
            "command": {
                "data": {
                    "groups": [
                        {
                            "name": "Claude",
                            "buckets": [
                                {"window": "5h", "remaining_fraction": 0.99, "reset_time": "2027-01-01T00:00:00Z"},
                                {"window": "weekly", "remaining_fraction": 0.88, "reset_time": "2027-01-07T00:00:00Z"},
                            ],
                        },
                        {
                            "displayName": "Gemini Pro",
                            "buckets": [
                                {"bucketId": "g-5h", "disabled": True, "remaining_fraction": 0.5, "reset_time": "2027-01-01T00:00:00Z"},
                                {"bucketId": "g-5h-active", "resetTime": "2027-01-01T05:00:00Z"},
                                {"window": "weekly", "remaining_fraction": True, "reset_time": "2027-01-07T00:00:00Z"},
                                {"window": "weekly", "remaining_fraction": float("nan"), "reset_time": "2027-01-07T00:00:00Z"},
                                {"name": "Weekly Pool", "remainingFraction": 0.42, "resetTime": "2027-01-07T00:00:00Z"},
                            ],
                        },
                    ],
                },
            },
        }
        parsed = agy_accounts.parse_usage_payload(payload)
        self.assertIsNotNone(parsed)
        assert parsed is not None
        self.assertEqual(parsed["fiveHourRemaining"], 0)
        self.assertEqual(parsed["fiveHourResetsAt"], "2027-01-01T05:00:00+00:00")
        self.assertEqual(parsed["weeklyRemaining"], 42)
        self.assertEqual(parsed["weeklyResetsAt"], "2027-01-07T00:00:00+00:00")
        self.assertGreater(parsed["fetchedAtMs"], 0)

        # Fallback to first group when no Gemini group exists; omit missing rem without valid reset_time.
        fallback_payload = {
            "command": {
                "data": {
                    "groups": [
                        {
                            "name": "Default",
                            "buckets": [
                                {"window": "5h", "reset_time": "not-a-date"},
                                {"window": "weekly", "remaining_fraction": 0.75, "reset_time": "2027-01-08T00:00:00Z"},
                            ],
                        },
                    ],
                },
            },
        }
        fb = agy_accounts.parse_usage_payload(fallback_payload)
        self.assertIsNotNone(fb)
        assert fb is not None
        self.assertIsNone(fb["fiveHourRemaining"])
        self.assertEqual(fb["weeklyRemaining"], 75)

    def test_expire_passed_quota_and_build_status_response(self) -> None:
        raw_quota = {
            "fetchedAtMs": 1700000000000,
            "fiveHourRemaining": 0,
            "fiveHourResetsAt": "2025-01-01T00:00:00+00:00",
            "weeklyRemaining": 65,
            "weeklyResetsAt": "2099-01-01T00:00:00+00:00",
        }
        expired = agy_accounts.expire_passed_quota(raw_quota)
        self.assertIsNotNone(expired)
        assert expired is not None
        self.assertIsNone(expired["fiveHourRemaining"])
        self.assertEqual(expired["fiveHourResetsAt"], "")
        self.assertEqual(expired["weeklyRemaining"], 65)
        self.assertEqual(expired["fetchedAtMs"], 1700000000000)

        state = {
            "version": 1,
            "accounts": [{
                "email": "alice@example.com",
                "label": "Alice",
                "tier": "Pro",
                "addedAtMs": 1,
                "lastUsedAtMs": 1,
                "quota": dict(raw_quota),
            }],
        }
        resp = agy_accounts.build_status_response(state, "alice@example.com", True)
        row = resp["accounts"][0]
        self.assertIsNone(row["fiveHourRemaining"])
        self.assertEqual(row["fiveHourResetsAt"], "")
        self.assertEqual(row["weeklyRemaining"], 65)
        self.assertEqual(row["quotaFetchedAtMs"], 1700000000000)
        # Stored raw quota must not be mutated.
        self.assertEqual(state["accounts"][0]["quota"]["fiveHourRemaining"], 0)

    def test_status_refresh_probes_active_and_inactive_accounts(self) -> None:
        cred_a = make_cred("alice@example.com", "PRO", "secret-active-tok")
        cred_b = make_cred("bob@example.com", "ULTRA", "secret-bob-tok")
        cred_c = make_cred("carol@example.com", "FREE", "secret-carol-tok")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_a)
        self.keyring.store("b", {"service": "han.agy-accounts", "account": "bob@example.com"}, cred_b)
        self.keyring.store("c", {"service": "han.agy-accounts", "account": "carol@example.com"}, cred_c)

        prior_carol_quota = {
            "fetchedAtMs": 1700000000000,
            "fiveHourRemaining": 50,
            "fiveHourResetsAt": "2099-01-01T00:00:00+00:00",
            "weeklyRemaining": 80,
            "weeklyResetsAt": "2099-01-08T00:00:00+00:00",
        }
        agy_accounts.save_state({
            "version": 1,
            "accounts": [
                {"email": "alice@example.com", "label": "Alice", "tier": "Pro", "addedAtMs": 1, "lastUsedAtMs": 1, "quota": None},
                {"email": "bob@example.com", "label": "Bob", "tier": "Ultra", "addedAtMs": 2, "lastUsedAtMs": 0, "quota": None},
                {"email": "carol@example.com", "label": "Carol", "tier": "Free", "addedAtMs": 3, "lastUsedAtMs": 0, "quota": prior_carol_quota},
            ],
        })

        seen_args: list[str | None] = []
        seen_lock = threading.Lock()

        def fake_fetch(sign_in_json: str | None = None):
            with seen_lock:
                seen_args.append(sign_in_json)
            if sign_in_json is None:
                return {
                    "fetchedAtMs": 1800000000000,
                    "fiveHourRemaining": 90,
                    "fiveHourResetsAt": "2099-01-01T00:00:00+00:00",
                    "weeklyRemaining": 95,
                    "weeklyResetsAt": "2099-01-08T00:00:00+00:00",
                }
            if sign_in_json == cred_b:
                return {
                    "fetchedAtMs": 1800000000001,
                    "fiveHourRemaining": 30,
                    "fiveHourResetsAt": "2099-01-01T00:00:00+00:00",
                    "weeklyRemaining": 60,
                    "weeklyResetsAt": "2099-01-08T00:00:00+00:00",
                }
            return None

        with mock.patch.object(agy_accounts, "fetch_live_quota", side_effect=fake_fetch):
            code, out = self._run_cmd(["status", "--refresh"])

        self.assertEqual(code, 0)
        self.assertCountEqual(seen_args, [None, cred_b, cred_c])
        by_email = {a["email"]: a for a in out["accounts"]}
        self.assertEqual(by_email["alice@example.com"]["fiveHourRemaining"], 90)
        self.assertEqual(by_email["bob@example.com"]["fiveHourRemaining"], 30)
        # Carol's probe failed (None), so prior quota is preserved.
        self.assertEqual(by_email["carol@example.com"]["fiveHourRemaining"], 50)
        self.assertEqual(by_email["carol@example.com"]["weeklyRemaining"], 80)

        # Tokens must never leak to stdout or accounts.json.
        out_text = json.dumps(out)
        state_text = agy_accounts.state_file().read_text(encoding="utf-8")
        for secret in ("secret-active-tok", "secret-bob-tok", "secret-carol-tok"):
            self.assertNotIn(secret, out_text)
            self.assertNotIn(secret, state_text)

    def test_fetch_live_quota_with_sign_in_json_uses_isolated_probe_home(self) -> None:
        cred = make_cred("bob@example.com", "PRO", "probe-secret")
        captured: dict = {}

        def fake_run(cmd, **kwargs):
            captured["cmd"] = cmd
            captured["stdin"] = kwargs.get("stdin")
            captured["env"] = kwargs.get("env") or {}
            probe_home = Path(captured["env"]["HOME"])
            token_path = probe_home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
            captured["token_exists"] = token_path.is_file()
            captured["token_mode"] = token_path.stat().st_mode & 0o777
            captured["dir_mode"] = token_path.parent.stat().st_mode & 0o777
            captured["token_content"] = token_path.read_text(encoding="utf-8")
            first_path_dir = Path(captured["env"]["PATH"].split(os.pathsep, 1)[0])
            captured["xdg_open_target"] = os.readlink(first_path_dir / "xdg-open")
            stdout = json.dumps({
                "command": {
                    "data": {
                        "groups": [{
                            "name": "Gemini",
                            "buckets": [
                                {"window": "5h", "remaining_fraction": 0.4, "reset_time": "2099-01-01T00:00:00Z"},
                            ],
                        }],
                    },
                },
            })
            return mock.Mock(returncode=0, stdout=stdout)

        with mock.patch("shutil.which", return_value="/usr/bin/agy"), \
             mock.patch("subprocess.run", side_effect=fake_run):
            result = agy_accounts.fetch_live_quota(sign_in_json=cred)

        self.assertIsNotNone(result)
        assert result is not None
        self.assertEqual(result["fiveHourRemaining"], 40)
        self.assertEqual(
            captured["cmd"],
            ["agy", "-p", "/usage", "--output-format", "json", "--log-file", "/dev/null", "--no-server"],
        )
        self.assertEqual(captured["stdin"], subprocess.DEVNULL)
        self.assertEqual(captured["env"]["DBUS_SESSION_BUS_ADDRESS"], "disabled:")
        self.assertTrue(captured["token_exists"])
        self.assertEqual(captured["token_mode"], 0o600)
        self.assertEqual(captured["dir_mode"], 0o700)
        self.assertEqual(captured["token_content"], cred)
        self.assertEqual(captured["xdg_open_target"], "/usr/bin/true")
        # Temporary probe HOME must be cleaned up.
        self.assertFalse(Path(captured["env"]["HOME"]).exists())

    def test_read_plugin_setting_for_auto_switch_and_sync_rc(self) -> None:
        cfg_dir = self.root / "config" / "omarchy"
        cfg_dir.mkdir(parents=True)
        cfg_file = cfg_dir / "shell.json"
        with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.root / "config")}):
            self.assertFalse(agy_accounts.read_plugin_setting("autoSwitch", False))
            self.assertTrue(agy_accounts.read_plugin_setting("syncRemoteControl", True))
            cfg_file.write_text(json.dumps({
                "bar": {"layout": {"right": [{
                    "id": "han.agy-accounts",
                    "autoSwitch": True,
                    "syncRemoteControl": False,
                }]}}
            }), encoding="utf-8")
            self.assertTrue(agy_accounts.read_plugin_setting("autoSwitch", False))
            self.assertFalse(agy_accounts.read_plugin_setting("syncRemoteControl", True))

    def test_is_quota_exhausted_log_line_strict_matching(self) -> None:
        positives = [
            "E1224 12:33:26.759085 1996 client.go:123] RESOURCE_EXHAUSTED: quota exceeded",
            "W1224 12:33:26.759085 1996 http.go:45] HTTP 429 Too Many Requests",
            "E1224 12:33:26.759085 1996 rpc.go:99] status code: 429",
            "E1224 12:33:26.759085 1996 rpc.go:99] status=429",
            "W1224 12:33:26.759085 1996 pool.go:12] out of quota for this window",
            "E1224 12:33:26.759085 1996 pool.go:12] no quota remaining",
            "W1224 12:33:26.759085 1996 limit.go:12] rate-limit exceeded",
            "E1224 12:33:26.759085 1996 limit.go:12] weekly limit reached",
            "E1224 12:33:26.759085 1996 limit.go:12] daily limit reached",
        ]
        for line in positives:
            self.assertTrue(agy_accounts.is_quota_exhausted_log_line(line), f"Expected match: {line}")

        negatives = [
            "I1224 12:33:26.759085 1996 client.go:123] RESOURCE_EXHAUSTED",
            "I1224 12:33:26.759085 1996 quota_manager.go:74] doRefreshQuota",
            "W1224 12:33:26.759085 1996 quota_manager.go:74] doRefreshQuota failed: context canceled",
            "I1224 12:33:26.759085 1996 auth.go:50] applyAuthResult: email=a@b.com, quotaProject=proj",
            "E1224 12:33:26.759085 1996 remote_control_v2.go:20] stream closed",
            "plain text RESOURCE_EXHAUSTED without glog prefix",
        ]
        for line in negatives:
            self.assertFalse(agy_accounts.is_quota_exhausted_log_line(line), f"Unexpected match: {line}")

    def test_scan_session_logs_watermarks_rotation_and_stale_auth(self) -> None:
        log_dir = self.root / "log"
        log_dir.mkdir(parents=True)
        log_file = log_dir / "cli-1.log"
        log_file.write_text(
            "I1224 10:00:00.000000 100 auth.go:1] applyAuthResult: email=alice@example.com, authMethod=consumer\n"
            "E1224 10:00:01.000000 100 client.go:1] RESOURCE_EXHAUSTED: historical error\n",
            encoding="utf-8",
        )
        sessions = [{"logPath": str(log_file)}]
        auto_state = agy_accounts.load_auto_switch_state()

        # First sight initializes watermark at EOF without tripping on historical error.
        hit, _ = agy_accounts.scan_session_logs_for_exhaustion(sessions, "alice@example.com", auto_state)
        self.assertFalse(hit)
        self.assertEqual(auto_state["logWatermarks"][str(log_file)]["offset"], log_file.stat().st_size)

        # Appending an exhaustion line for a DIFFERENT email must be ignored.
        with log_file.open("a", encoding="utf-8") as fh:
            fh.write(
                "I1224 10:01:00.000000 100 auth.go:1] applyAuthResult: email=old@example.com, authMethod=consumer\n"
                "E1224 10:01:01.000000 100 client.go:1] HTTP 429 Too Many Requests\n"
            )
        hit, _ = agy_accounts.scan_session_logs_for_exhaustion(sessions, "alice@example.com", auto_state)
        self.assertFalse(hit)

        # Appending auth match + exhaustion line for active email must trigger.
        with log_file.open("a", encoding="utf-8") as fh:
            fh.write(
                "I1224 10:02:00.000000 100 auth.go:1] applyAuthResult: email=alice@example.com, authMethod=consumer\n"
                "W1224 10:02:01.000000 100 client.go:1] quota exceeded\n"
            )
        hit, snippet = agy_accounts.scan_session_logs_for_exhaustion(sessions, "alice@example.com", auto_state)
        self.assertTrue(hit)
        self.assertIn("quota exceeded", snippet)

        # Inode rotation resets offset and detects exhaustion in the new file.
        new_log = log_dir / "cli-1-new.log"
        new_log.write_text(
            "E1224 10:03:00.000000 100 client.go:1] RESOURCE_EXHAUSTED after rotate\n",
            encoding="utf-8",
        )
        os.replace(new_log, log_file)
        hit, snippet = agy_accounts.scan_session_logs_for_exhaustion(sessions, "alice@example.com", auto_state)
        self.assertTrue(hit)
        self.assertIn("RESOURCE_EXHAUSTED", snippet)

    def test_detect_remote_control_and_discover_preserves_flag(self) -> None:
        self._discover_patch.stop()
        log_dir = self.root / "log"
        log_dir.mkdir(parents=True)
        log_file = log_dir / "cli-rc.log"
        log_file.write_text(
            "I1224 12:33:26.759085 1996 server.go:10776] [RemoteControl] Session toggle set to true\n"
            "I1224 12:34:00.000000 1996 server.go:10776] [RemoteControl] Session toggle set to false\n"
            "I1224 12:35:00.000000 1996 server.go:10776] [RemoteControl] Session toggle set to true\n",
            encoding="utf-8",
        )

        self.assertTrue(agy_accounts.detect_session_remote_control(str(log_file), ["agy"]))
        self.assertTrue(agy_accounts.detect_session_remote_control("", ["agy", "--remote-control"]))

        with log_file.open("a", encoding="utf-8") as fh:
            fh.write("I1224 12:36:00.000000 1996 server.go:10776] [RemoteControl] Session toggle set to false\n")
        self.assertFalse(agy_accounts.detect_session_remote_control(str(log_file), ["agy"]))

        # build_resume_argv avoids duplicate --remote-control.
        once = agy_accounts.build_resume_argv(["agy", "--remote-control"], "conv-12345678", remote_control=True)
        self.assertEqual(once.count("--remote-control"), 1)
        added = agy_accounts.build_resume_argv(["agy", "--model", "gemini-4"], "conv-12345678", remote_control=True)
        self.assertEqual(added.count("--remote-control"), 1)
        without = agy_accounts.build_resume_argv(["agy", "--model", "gemini-4"], "conv-12345678", remote_control=False)
        self.assertNotIn("--remote-control", without)

        # Toggle back to true and verify discover_interactive_agy_sessions attaches logPath & flag.
        with log_file.open("a", encoding="utf-8") as fh:
            fh.write("I1224 12:37:00.000000 1996 server.go:10776] [RemoteControl] Session toggle set to true\n")
        proc_root = self.root / "proc"
        work_dir = self.root / "proj"
        work_dir.mkdir(parents=True)
        p1 = proc_root / "5150"
        (p1 / "fd").mkdir(parents=True)
        (p1 / "cmdline").write_bytes(b"agy\x00--dangerously-skip-permissions\x00")
        os.symlink("/dev/pts/1", p1 / "fd" / "0")
        os.symlink(str(log_file), p1 / "fd" / "1")
        os.symlink(str(work_dir), p1 / "cwd")
        os.symlink("/home/han/.gemini/antigravity-cli/presence/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.lock", p1 / "fd" / "9")

        sessions_sync = agy_accounts.discover_interactive_agy_sessions(proc_root, sync_remote_control=True)
        self.assertEqual(sessions_sync[0]["logPath"], str(log_file))
        self.assertTrue(sessions_sync[0]["remoteControl"])
        self.assertIn("--remote-control", sessions_sync[0]["resumeArgv"])

        sessions_nosync = agy_accounts.discover_interactive_agy_sessions(proc_root, sync_remote_control=False)
        self.assertTrue(sessions_nosync[0]["remoteControl"])
        self.assertNotIn("--remote-control", sessions_nosync[0]["resumeArgv"])

    def test_sync_remote_control_daemon_systemd_and_cli_fallback(self) -> None:
        self._rc_daemon_patch.stop()
        calls: list[list[str]] = []

        # 1. Active systemd unit gets restarted.
        def fake_systemd_active(cmd, **_kwargs):
            calls.append(cmd)
            return mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=fake_systemd_active):
            self.assertTrue(agy_accounts.sync_remote_control_daemon())
        self.assertEqual(
            calls,
            [
                ["systemctl", "--user", "is-active", "--quiet", "antigravity-cli-daemon.service"],
                ["systemctl", "--user", "restart", "antigravity-cli-daemon.service"],
            ],
        )

        # 2. Inactive systemd + inactive CLI status is a no-op.
        calls.clear()

        def fake_all_inactive(cmd, **_kwargs):
            calls.append(cmd)
            if cmd[0] == "systemctl":
                return mock.Mock(returncode=3, stdout="", stderr="")
            return mock.Mock(returncode=0, stdout="Daemon status: inactive\n", stderr="")

        with mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=fake_all_inactive):
            self.assertFalse(agy_accounts.sync_remote_control_daemon())
        self.assertEqual(len(calls), 2)

        # 3. Inactive systemd + active CLI fallback restarts preserving --name.
        calls.clear()

        def fake_cli_active(cmd, **_kwargs):
            calls.append(cmd)
            if cmd[0] == "systemctl":
                return mock.Mock(returncode=3, stdout="", stderr="")
            if cmd == ["agy", "remote-control", "status"]:
                return mock.Mock(returncode=0, stdout="Daemon status: active\nName: workbox\n", stderr="")
            return mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=fake_cli_active):
            self.assertTrue(agy_accounts.sync_remote_control_daemon())
        self.assertEqual(
            calls,
            [
                ["systemctl", "--user", "is-active", "--quiet", "antigravity-cli-daemon.service"],
                ["agy", "remote-control", "status"],
                ["agy", "remote-control", "stop"],
                ["agy", "remote-control", "start", "--name", "workbox"],
            ],
        )

    def test_choose_rotation_target_ranking_and_tiebreak(self) -> None:
        now_dt = agy_accounts.parse_iso_dt("2026-12-24T06:00:00Z")
        assert now_dt is not None
        now_ms_val = int(now_dt.timestamp() * 1000)

        def q(five, week):
            return {
                "fetchedAtMs": now_ms_val,
                "fiveHourRemaining": five,
                "fiveHourResetsAt": "2026-12-24T11:00:00+00:00",
                "weeklyRemaining": week,
                "weeklyResetsAt": "2026-12-31T06:00:00+00:00",
            }

        state = {
            "version": 1,
            "accounts": [
                {"email": "a@example.com", "label": "A", "tier": "Pro", "addedAtMs": 1, "lastUsedAtMs": 1, "quota": q(0, 50)},
                {"email": "b@example.com", "label": "B", "tier": "Pro", "addedAtMs": 2, "lastUsedAtMs": 0, "quota": q(0, 90)},  # 0% 5h -> skip
                {"email": "c@example.com", "label": "C", "tier": "Pro", "addedAtMs": 3, "lastUsedAtMs": 0, "quota": q(40, 80)},  # min=40
                {"email": "d@example.com", "label": "D", "tier": "Pro", "addedAtMs": 4, "lastUsedAtMs": 0, "quota": None},       # unknown
                {"email": "e@example.com", "label": "E", "tier": "Pro", "addedAtMs": 5, "lastUsedAtMs": 0, "quota": q(70, 55)},  # min=55
                {"email": "f@example.com", "label": "F", "tier": "Pro", "addedAtMs": 6, "lastUsedAtMs": 0, "quota": q(55, 90)},  # min=55 (later in RR)
            ],
        }
        auto_state = agy_accounts.load_auto_switch_state()
        self.assertEqual(agy_accounts.choose_rotation_target(state, "a@example.com", auto_state, now_ms_val, now_dt), "e@example.com")

        # Mark e exhausted -> f wins (min 55 > c min 40).
        auto_state["exhausted"]["e@example.com"] = {"reason": "log_exhausted", "markedAtMs": now_ms_val, "untilMs": now_ms_val + 60_000}
        self.assertEqual(agy_accounts.choose_rotation_target(state, "a@example.com", auto_state, now_ms_val, now_dt), "f@example.com")

        # Mark f and c exhausted -> falls back to unknown-quota d.
        auto_state["exhausted"]["f@example.com"] = {"reason": "quota_zero", "markedAtMs": now_ms_val, "untilMs": now_ms_val + 60_000}
        auto_state["exhausted"]["c@example.com"] = {"reason": "quota_zero", "markedAtMs": now_ms_val, "untilMs": now_ms_val + 60_000}
        self.assertEqual(agy_accounts.choose_rotation_target(state, "a@example.com", auto_state, now_ms_val, now_dt), "d@example.com")

        # Mark d exhausted -> all exhausted ("").
        auto_state["exhausted"]["d@example.com"] = {"reason": "log_exhausted", "markedAtMs": now_ms_val, "untilMs": now_ms_val + 60_000}
        self.assertEqual(agy_accounts.choose_rotation_target(state, "a@example.com", auto_state, now_ms_val, now_dt), "")

    def test_auto_check_quota_zero_log_cooldown_and_all_exhausted(self) -> None:
        cred_a = make_cred("alice@example.com", "PRO", "tok-a")
        cred_b = make_cred("bob@example.com", "ULTRA", "tok-b")
        self.keyring.store("active", {"service": "gemini", "username": "antigravity"}, cred_a)
        self.keyring.store("b", {"service": "han.agy-accounts", "account": "bob@example.com"}, cred_b)

        log_dir = self.root / "log"
        log_dir.mkdir(parents=True)
        log_file = log_dir / "cli-auto.log"
        log_file.write_text("I1224 10:00:00.000000 100 main.go:1] started\n", encoding="utf-8")
        fake_sessions = [{
            "pid": 777,
            "cwd": str(self.root),
            "conversationId": "conv-auto-1234",
            "logPath": str(log_file),
            "remoteControl": True,
            "resumeArgv": ["agy", "--remote-control", "--conversation", "conv-auto-1234"],
        }]
        self._discover_patch.stop()
        self.patches.remove(self._discover_patch)
        disc_patch = mock.patch.object(agy_accounts, "discover_interactive_agy_sessions", return_value=fake_sessions)
        disc_patch.start()
        self.addCleanup(disc_patch.stop)

        zero_quota = {
            "fetchedAtMs": agy_accounts.now_ms(),
            "fiveHourRemaining": 0,
            "fiveHourResetsAt": "2099-01-01T05:00:00+00:00",
            "weeklyRemaining": 80,
            "weeklyResetsAt": "2099-01-08T00:00:00+00:00",
        }
        good_quota = {
            "fetchedAtMs": agy_accounts.now_ms(),
            "fiveHourRemaining": 85,
            "fiveHourResetsAt": "2099-01-01T05:00:00+00:00",
            "weeklyRemaining": 90,
            "weeklyResetsAt": "2099-01-08T00:00:00+00:00",
        }
        agy_accounts.save_state({
            "version": 1,
            "accounts": [
                {"email": "alice@example.com", "label": "Alice", "tier": "Pro", "addedAtMs": 1, "lastUsedAtMs": 1, "quota": zero_quota},
                {"email": "bob@example.com", "label": "Bob", "tier": "Ultra", "addedAtMs": 2, "lastUsedAtMs": 0, "quota": good_quota},
            ],
        })

        # 1. Quota 0% triggers auto-switch to Bob, defers worker, syncs daemon, advances watermark.
        with mock.patch.object(agy_accounts, "sync_remote_control_daemon", return_value=True) as rc_mock, \
             mock.patch.object(agy_accounts, "send_notification") as notify_mock:
            code, out = self._run_cmd(["auto-check", "--notify", "--auto-resume", "--defer-worker", "--sync-rc"])
        self.assertEqual(code, 0)
        self.assertTrue(out["autoSwitched"])
        self.assertEqual(out["switchReason"], "quota_zero")
        self.assertEqual(out["switchedFrom"], "alice@example.com")
        self.assertEqual(out["activeEmail"], "bob@example.com")
        self.assertTrue(out["pendingRestart"])
        self.assertFalse(out["allExhausted"])
        rc_mock.assert_called_once()
        notify_mock.assert_called_once()
        self.assertEqual(self.keyring.lookup({"service": "gemini", "username": "antigravity"}), cred_b)
        self.assertTrue(agy_accounts.pending_restart_file().is_file())
        auto_state = agy_accounts.load_auto_switch_state()
        self.assertEqual(auto_state["logWatermarks"][str(log_file)]["offset"], log_file.stat().st_size)

        # 2. Log exhaustion on Bob during cooldown does NOT switch.
        with log_file.open("a", encoding="utf-8") as fh:
            fh.write("E1224 10:05:00.000000 100 client.go:1] RESOURCE_EXHAUSTED: rate limit\n")
        code, out = self._run_cmd(["auto-check", "--notify"])
        self.assertEqual(code, 0)
        self.assertFalse(out["autoSwitched"])
        self.assertEqual(out["switchReason"], "cooldown")
        self.assertEqual(out["activeEmail"], "bob@example.com")

        # 3. After cooldown expires, with Alice still exhausted -> all_exhausted notifies once.
        auto_state = agy_accounts.load_auto_switch_state()
        auto_state["lastAutoSwitchAtMs"] = 1
        auto_state["lastExhaustedNotifyAtMs"] = 0
        agy_accounts.save_auto_switch_state(auto_state)

        with log_file.open("a", encoding="utf-8") as fh:
            fh.write("E1224 10:06:00.000000 100 client.go:1] quota exceeded\n")
        with mock.patch.object(agy_accounts, "send_notification") as notify_mock:
            code, out = self._run_cmd(["auto-check", "--notify"])
        self.assertEqual(code, 0)
        self.assertFalse(out["autoSwitched"])
        self.assertTrue(out["allExhausted"])
        self.assertEqual(out["switchReason"], "all_exhausted")
        self.assertEqual(notify_mock.call_count, 1)

        # Repeat immediately -> notification cooldown suppresses duplicate toast.
        with mock.patch.object(agy_accounts, "send_notification") as notify_mock2:
            code, out = self._run_cmd(["auto-check", "--notify"])
        self.assertEqual(code, 0)
        self.assertTrue(out["allExhausted"])
        self.assertEqual(notify_mock2.call_count, 0)

        # 4. Log exhaustion switches when an eligible target exists and cooldown elapsed.
        state = agy_accounts.load_state()
        state["accounts"][0]["quota"] = good_quota
        agy_accounts.save_state(state)
        auto_state = agy_accounts.load_auto_switch_state()
        auto_state["exhausted"].pop("alice@example.com", None)
        auto_state["lastAutoSwitchAtMs"] = 1
        agy_accounts.save_auto_switch_state(auto_state)
        with log_file.open("a", encoding="utf-8") as fh:
            fh.write("E1224 10:09:00.000000 100 client.go:1] HTTP 429 Too Many Requests\n")
        code, out = self._run_cmd(["auto-check", "--no-auto-resume", "--no-sync-rc"])
        self.assertEqual(code, 0)
        self.assertTrue(out["autoSwitched"])
        self.assertEqual(out["switchReason"], "log_exhausted")
        self.assertEqual(out["activeEmail"], "alice@example.com")


if __name__ == "__main__":
    unittest.main()
