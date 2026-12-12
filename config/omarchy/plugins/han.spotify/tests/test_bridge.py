import importlib.machinery
import importlib.util
import json
import os
import pathlib
import socket
import struct
import subprocess
import tempfile
import threading
import time
import unittest

PLUGIN_DIR = pathlib.Path(__file__).resolve().parent.parent
DOTFILES_DIR = PLUGIN_DIR.parent.parent.parent.parent
HOST_SCRIPT = DOTFILES_DIR / "local" / "bin" / "han-spotify-bridge-host"
CTL_SCRIPT = PLUGIN_DIR / "spotify_ctl.py"


def load_module(name: str, path: pathlib.Path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(name, loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class TestSpotifyBridge(unittest.TestCase):
    def test_native_message_framing(self):
        host = load_module("han_spotify_bridge_host", HOST_SCRIPT)
        payload = {"id": "abc", "method": "ping", "params": {}}
        frame = host.encode_native_message(payload)
        (length,) = struct.unpack("<I", frame[:4])
        self.assertEqual(length, len(frame) - 4)
        self.assertEqual(json.loads(frame[4:].decode("utf-8")), payload)

    def test_atomic_state_write(self):
        host = load_module("han_spotify_bridge_host", HOST_SCRIPT)
        with tempfile.TemporaryDirectory() as tmp:
            target = os.path.join(tmp, "han.spotify", "bridge-state.json")
            host.atomic_write_json(target, {"connected": True, "trackTitle": "Test Track"})
            with open(target, "r", encoding="utf-8") as f:
                data = json.load(f)
            self.assertEqual(data["connected"], True)
            self.assertEqual(data["trackTitle"], "Test Track")
            mode = os.stat(target).st_mode & 0o777
            self.assertEqual(mode, 0o600)

    def test_ctl_offline_rpc_graceful(self):
        ctl = load_module("spotify_ctl", CTL_SCRIPT)
        old_xdg = os.environ.get("XDG_RUNTIME_DIR")
        try:
            with tempfile.TemporaryDirectory() as tmp:
                os.environ["XDG_RUNTIME_DIR"] = tmp
                res = ctl.cmd_rpc("getLibrary", "{}")
                self.assertFalse(res.get("ok"))
                self.assertEqual(res.get("error"), "bridge_offline")
                self.assertIn("status", res)
                self.assertFalse(res["status"]["bridgeSocketPresent"])
        finally:
            if old_xdg is None:
                os.environ.pop("XDG_RUNTIME_DIR", None)
            else:
                os.environ["XDG_RUNTIME_DIR"] = old_xdg

    def test_extension_manifest_key_matches_allowed_origin(self):
        import base64
        import hashlib

        manifest_path = DOTFILES_DIR / "config" / "chrome" / "spotify-bridge" / "manifest.json"
        with open(manifest_path, "r", encoding="utf-8") as f:
            manifest = json.load(f)
        der = base64.b64decode(manifest["key"])
        digest = hashlib.sha256(der).hexdigest()[:32]
        ext_id = "".join(chr(ord("a") + int(c, 16)) for c in digest)
        self.assertEqual(ext_id, "fiodbbhllgnhclgnicidlmpgffagkahi")
        self.assertEqual(manifest["host_permissions"], ["https://open.spotify.com/*"])

    def test_live_host_unix_to_native_roundtrip(self):
        host_mod = load_module("han_spotify_bridge_host_e2e", HOST_SCRIPT)
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ)
            env["XDG_RUNTIME_DIR"] = tmp
            env["XDG_STATE_HOME"] = tmp
            proc = subprocess.Popen(
                ["python3", str(HOST_SCRIPT)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
            )
            try:
                sock_file = os.path.join(tmp, "han-spotify-bridge.sock")
                for _ in range(40):
                    if os.path.exists(sock_file):
                        break
                    time.sleep(0.05)
                self.assertTrue(os.path.exists(sock_file))

                # Push state frame over native stdin -> atomic state file
                assert proc.stdin is not None and proc.stdout is not None
                proc.stdin.write(
                    host_mod.encode_native_message(
                        {"type": "state", "data": {"connected": True, "trackTitle": "Roundtrip Song"}}
                    )
                )
                proc.stdin.flush()

                state_file = os.path.join(tmp, "han.spotify", "bridge-state.json")
                for _ in range(40):
                    if os.path.exists(state_file):
                        break
                    time.sleep(0.05)
                self.assertTrue(os.path.exists(state_file))
                with open(state_file, "r", encoding="utf-8") as f:
                    self.assertEqual(json.load(f)["trackTitle"], "Roundtrip Song")

                # Act as fake Chrome responder on stdout/stdin while a Unix client queries RPC.
                rpc_result = {}

                def client_call():
                    ctl = load_module("spotify_ctl_e2e", CTL_SCRIPT)
                    old = os.environ.get("XDG_RUNTIME_DIR")
                    os.environ["XDG_RUNTIME_DIR"] = tmp
                    try:
                        rpc_result["reply"] = ctl.cmd_rpc("ping", "{}")
                    finally:
                        if old is None:
                            os.environ.pop("XDG_RUNTIME_DIR", None)
                        else:
                            os.environ["XDG_RUNTIME_DIR"] = old

                t = threading.Thread(target=client_call)
                t.start()

                hdr = proc.stdout.read(4)
                (n,) = struct.unpack("<I", hdr)
                req = json.loads(proc.stdout.read(n).decode("utf-8"))
                self.assertEqual(req["method"], "ping")
                proc.stdin.write(
                    host_mod.encode_native_message({"id": req["id"], "ok": True, "result": {"pong": True}})
                )
                proc.stdin.flush()
                t.join(timeout=3.0)
                self.assertTrue(rpc_result.get("reply", {}).get("ok"))
                self.assertEqual(rpc_result["reply"]["result"]["pong"], True)

                # Close native stdin cleanly -> socket must unlink on shutdown.
                proc.stdin.close()
                proc.wait(timeout=3.0)
                self.assertFalse(os.path.exists(sock_file))
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=2.0)

    def test_parse_chrome_cmdline_space_joined_argv0(self):
        ctl = load_module("spotify_ctl_cmd", CTL_SCRIPT)
        old_raw = b"/opt/google/chrome/chrome --ozone-platform=wayland --load-extension=/usr/share/omarchy/ext --no-first-run\x00"
        self.assertEqual(ctl.parse_chrome_cmdline(old_raw), (True, True, False))
        new_raw = b"/usr/bin/chromium --ozone-platform=wayland --load-extension=/usr/share/omarchy/ext,/home/han/.config/han-spotify-bridge --no-first-run\x00"
        self.assertEqual(ctl.parse_chrome_cmdline(new_raw), (True, False, True))
        renderer_raw = b"/opt/google/chrome/chrome --type=renderer --load-extension=/home/han/.config/han-spotify-bridge\x00"
        self.assertEqual(ctl.parse_chrome_cmdline(renderer_raw), (False, False, False))

    def test_extension_registered_in_chrome_profile(self):
        ctl = load_module("spotify_ctl_prof", CTL_SCRIPT)
        with tempfile.TemporaryDirectory() as tmp:
            prof = os.path.join(tmp, "Default")
            os.makedirs(prof, exist_ok=True)
            prefs = {
                "extensions": {
                    "settings": {
                        ctl.EXTENSION_ID: {"disable_reasons": [], "state": 1}
                    }
                }
            }
            with open(os.path.join(prof, "Preferences"), "w", encoding="utf-8") as f:
                json.dump(prefs, f)
            self.assertTrue(ctl.extension_registered_in_chrome_profile(tmp))

            prefs["extensions"]["settings"][ctl.EXTENSION_ID]["disable_reasons"] = [1]
            with open(os.path.join(prof, "Preferences"), "w", encoding="utf-8") as f:
                json.dump(prefs, f)
            self.assertFalse(ctl.extension_registered_in_chrome_profile(tmp))

    def test_hypr_lua_dispatcher_invocation(self):
        from unittest import mock

        ctl = load_module("spotify_ctl_hypr", CTL_SCRIPT)
        calls = []

        def fake_run(cmd, **_kwargs):
            calls.append(cmd)
            m = mock.Mock()
            m.returncode = 0
            if cmd[:2] == ["hyprctl", "monitors"]:
                m.stdout = json.dumps([
                    {"id": 0, "focused": False, "activeWorkspace": {"id": 1}},
                    {"id": 1, "focused": True, "activeWorkspace": {"id": 3}},
                ])
            else:
                m.stdout = "ok\n"
            m.stderr = ""
            return m

        with mock.patch.object(ctl.subprocess, "run", side_effect=fake_run):
            ctl.toggle_special_spotify()
            ctl.move_window_to_special_spotify("0x1234")
            ctl.show_window_on_active_workspace("0x1234")

        self.assertEqual(calls[0], ["hyprctl", "dispatch", 'hl.dsp.workspace.toggle_special("spotify")'])
        self.assertEqual(
            calls[1],
            [
                "hyprctl",
                "dispatch",
                'hl.dsp.window.move({ workspace = "special:spotify", follow = false, window = "address:0x1234" })',
            ],
        )
        self.assertEqual(calls[2], ["hyprctl", "monitors", "-j"])
        self.assertEqual(
            calls[3],
            [
                "hyprctl",
                "dispatch",
                'hl.dsp.window.move({ workspace = "3", follow = false, window = "address:0x1234" })',
            ],
        )
        self.assertEqual(
            calls[4],
            [
                "hyprctl",
                "dispatch",
                'hl.dsp.focus({ window = "address:0x1234" })',
            ],
        )


if __name__ == "__main__":
    unittest.main()
