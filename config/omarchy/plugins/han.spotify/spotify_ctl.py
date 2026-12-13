#!/usr/bin/env python3
"""
Controller CLI for han.spotify Quickshell plugin.
Handles Hyprland special:spotify window management, Chrome extension detection,
and Unix-domain RPC calls to han-spotify-bridge-host.
"""

import json
import os
import socket
import subprocess
import sys
import time


def runtime_dir() -> str:
    return os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"


def sock_path() -> str:
    return os.path.join(runtime_dir(), "han-spotify-bridge.sock")


def socket_is_alive(path: str) -> bool:
    if not os.path.exists(path):
        return False
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(0.25)
    try:
        sock.connect(path)
        return True
    except ConnectionRefusedError:
        try:
            os.unlink(path)
        except OSError:
            pass
        return False
    except OSError:
        return False
    finally:
        sock.close()


EXTENSION_ID = "fiodbbhllgnhclgnicidlmpgffagkahi"
CHROME_POLICY_FILE = "/etc/opt/chrome/policies/managed/han-spotify.json"
SYSTEM_CRX_FILE = "/usr/local/share/han-spotify-bridge/han-spotify-bridge.crx"
SYSTEM_UPDATES_XML = "/usr/local/share/han-spotify-bridge/updates.xml"


def read_policy_extension_id(policy_file: str = CHROME_POLICY_FILE) -> str | None:
    try:
        with open(policy_file, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return None
    for entry in data.get("ExtensionInstallForcelist") or []:
        if not isinstance(entry, str) or ";" not in entry:
            continue
        ext_id, url = entry.split(";", 1)
        if len(ext_id) == 32 and ext_id.isalpha() and "han-spotify-bridge" in url:
            return ext_id
    return None


def known_extension_ids(policy_file: str = CHROME_POLICY_FILE, ext_id_file: str | None = None) -> list[str]:
    ids: list[str] = []
    pol_id = read_policy_extension_id(policy_file)
    if pol_id:
        ids.append(pol_id)
    local_id_path = ext_id_file or os.path.expanduser("~/.local/share/han-spotify-bridge/extension-id")
    try:
        with open(local_id_path, "r", encoding="utf-8") as f:
            raw_id = f.read().strip()
        if len(raw_id) == 32 and raw_id.isalpha() and raw_id not in ids:
            ids.append(raw_id)
    except OSError:
        pass
    if EXTENSION_ID not in ids:
        ids.append(EXTENSION_ID)
    return ids


def policy_extension_installed(
    policy_file: str = CHROME_POLICY_FILE,
    crx_file: str = SYSTEM_CRX_FILE,
    updates_file: str = SYSTEM_UPDATES_XML,
) -> bool:
    return bool(read_policy_extension_id(policy_file)) and os.path.isfile(crx_file) and os.path.isfile(updates_file)


def extension_registered_in_chrome_profile(profile_dir: str | None = None, ext_ids: list[str] | None = None) -> bool:
    """Check Chrome Preferences / Secure Preferences for an enabled Han Spotify Bridge install."""
    base = profile_dir or os.path.expanduser("~/.config/google-chrome")
    if not os.path.isdir(base):
        return False
    candidates = ext_ids if ext_ids is not None else known_extension_ids()
    for prof in ("Default", "Profile 1", "Profile 2"):
        for fname in ("Preferences", "Secure Preferences"):
            fpath = os.path.join(base, prof, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as f:
                    data = json.load(f)
            except Exception:
                continue
            exts = (data.get("extensions") or {}).get("settings") or {}
            for eid in candidates:
                entry = exts.get(eid)
                if isinstance(entry, dict):
                    reasons = entry.get("disable_reasons")
                    state = entry.get("state")
                    if (reasons is None or reasons == []) and (state is None or state == 1):
                        return True
    return False


def parse_chrome_cmdline(raw: bytes) -> tuple[bool, bool, bool]:
    """Return (is_browser_root, is_google_chrome_branded, has_load_ext_flag)."""
    if not raw:
        return (False, False, False)
    # Chromium/Chrome rewrites argv[0] to hold space-separated flags in /proc/<pid>/cmdline.
    toks = raw.replace(b"\x00", b" ").decode("utf-8", "replace").split()
    if not toks:
        return (False, False, False)
    exe = toks[0]
    if not (
        exe.endswith("/chrome")
        or exe.endswith("/chromium")
        or exe in ("chrome", "chromium", "google-chrome", "google-chrome-stable")
    ):
        return (False, False, False)
    if any(t.startswith("--type=") for t in toks[1:]):
        return (False, False, False)
    is_branded_chrome = "/opt/google/chrome/" in exe or "google-chrome" in exe
    has_ext = any(
        t.startswith("--load-extension=") and ("spotify-bridge" in t or "han-spotify-bridge" in t)
        for t in toks[1:]
    )
    return (True, is_branded_chrome, has_ext)


def chrome_extension_status() -> dict:
    """Inspect running Chrome/Chromium, policy CRX, & profile Preferences to tell whether extension is loaded."""
    chrome_running = False
    branded_chrome = False
    flag_loaded = False
    try:
        for entry in os.scandir("/proc"):
            if not entry.name.isdigit():
                continue
            cmdline_file = os.path.join(entry.path, "cmdline")
            try:
                with open(cmdline_file, "rb") as f:
                    raw = f.read(16384)
            except OSError:
                continue
            is_root, is_branded, has_flag = parse_chrome_cmdline(raw)
            if not is_root:
                continue
            chrome_running = True
            if is_branded:
                branded_chrome = True
            if has_flag:
                flag_loaded = True
            if not is_branded and has_flag:
                break
    except OSError:
        pass

    policy_loaded = policy_extension_installed()
    profile_loaded = extension_registered_in_chrome_profile() if (branded_chrome or os.path.isdir(os.path.expanduser("~/.config/google-chrome"))) else False
    any_loaded = policy_loaded or profile_loaded
    # Branded Google Chrome ignores --load-extension; it honors Managed Policy CRX or Load unpacked.
    extension_loaded = any_loaded if branded_chrome else (flag_loaded or any_loaded)
    needs_unpacked_setup = branded_chrome and not any_loaded and not os.path.exists(sock_path())
    needs_restart = (not branded_chrome) and chrome_running and not flag_loaded

    return {
        "chromeRunning": chrome_running,
        "brandedChrome": branded_chrome,
        "extensionLoaded": extension_loaded,
        "needsChromeRestart": needs_restart,
        "needsExtensionSetup": needs_unpacked_setup,
    }


def hypr_json(subcmd: str):
    try:
        res = subprocess.run(
            ["hyprctl", subcmd, "-j"],
            capture_output=True,
            text=True,
            timeout=1.5,
        )
        if res.returncode == 0 and res.stdout.strip():
            return json.loads(res.stdout)
    except Exception:
        pass
    return None


def dispatch_hypr(lua_expr: str, fallback_args: list[str] | None = None) -> bool:
    try:
        res = subprocess.run(
            ["hyprctl", "dispatch", lua_expr],
            capture_output=True,
            text=True,
            timeout=1.5,
        )
        out = (res.stdout + "\n" + res.stderr).lower()
        if res.returncode == 0 and "error:" not in out:
            return True
    except Exception:
        pass

    if fallback_args:
        try:
            res = subprocess.run(
                ["hyprctl", "dispatch", *fallback_args],
                capture_output=True,
                text=True,
                timeout=1.5,
            )
            out = (res.stdout + "\n" + res.stderr).lower()
            return res.returncode == 0 and "error:" not in out
        except Exception:
            pass
    return False


def move_window_to_special_spotify(addr: str) -> None:
    if not addr:
        return
    dispatch_hypr(
        f'hl.dsp.window.move({{ workspace = "special:spotify", follow = false, window = "address:{addr}" }})',
        ["movetoworkspacesilent", f"special:spotify,address:{addr}"],
    )


def active_workspace_id() -> str:
    monitors = hypr_json("monitors")
    if isinstance(monitors, list):
        for m in monitors:
            if m.get("focused"):
                wid = (m.get("activeWorkspace") or {}).get("id")
                if isinstance(wid, int) and wid > 0:
                    return str(wid)
        for m in monitors:
            wid = (m.get("activeWorkspace") or {}).get("id")
            if isinstance(wid, int) and wid > 0:
                return str(wid)
    return "1"


def show_window_on_active_workspace(addr: str) -> None:
    if not addr:
        return
    ws = active_workspace_id()
    dispatch_hypr(
        f'hl.dsp.window.move({{ workspace = "{ws}", follow = false, window = "address:{addr}" }})',
        ["movetoworkspacesilent", f"{ws},address:{addr}"],
    )
    dispatch_hypr(
        f'hl.dsp.focus({{ window = "address:{addr}" }})',
        ["focuswindow", f"address:{addr}"],
    )


def toggle_special_spotify() -> None:
    dispatch_hypr(
        'hl.dsp.workspace.toggle_special("spotify")',
        ["togglespecialworkspace", "spotify"],
    )


def find_spotify_window() -> dict | None:
    clients = hypr_json("clients")
    if not isinstance(clients, list):
        return None
    for c in clients:
        cls = str(c.get("class") or "")
        init_cls = str(c.get("initialClass") or "")
        if "open.spotify.com" in cls or "open.spotify.com" in init_cls:
            return c
    return None


def special_spotify_visible() -> bool:
    monitors = hypr_json("monitors")
    if not isinstance(monitors, list):
        return False
    for m in monitors:
        sw = m.get("specialWorkspace") or {}
        if str(sw.get("name") or "") == "special:spotify":
            return True
    return False


def launch_spotify_webapp() -> None:
    subprocess.Popen(
        ["setsid", "omarchy-launch-webapp", "https://open.spotify.com/"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def get_status() -> dict:
    win = find_spotify_window()
    ext = chrome_extension_status()
    sp = sock_path()
    bridge_sock = socket_is_alive(sp)
    return {
        "windowExists": win is not None,
        "windowAddress": str(win.get("address") or "") if win else "",
        "windowWorkspace": str((win.get("workspace") or {}).get("name") or "") if win else "",
        "bridgeSocketPresent": bridge_sock,
        **ext,
    }


def cmd_ensure_running(show_overlay: bool = False) -> dict:
    win = find_spotify_window()
    if win is None:
        launch_spotify_webapp()
        for _ in range(20):
            time.sleep(0.15)
            win = find_spotify_window()
            if win is not None:
                break
        if win is not None:
            addr = str(win.get("address") or "")
            ws_name = str((win.get("workspace") or {}).get("name") or "")
            if not show_overlay and ws_name != "special:spotify" and addr:
                move_window_to_special_spotify(addr)
            elif show_overlay and addr:
                show_window_on_active_workspace(addr)
    else:
        addr = str(win.get("address") or "")
        ws_name = str((win.get("workspace") or {}).get("name") or "")
        if not show_overlay and ws_name != "special:spotify" and addr:
            move_window_to_special_spotify(addr)
        elif show_overlay and addr:
            show_window_on_active_workspace(addr)

    return get_status()


def cmd_toggle_window() -> dict:
    win = find_spotify_window()
    if win is None:
        return cmd_ensure_running(show_overlay=True)

    addr = str(win.get("address") or "")
    ws_name = str((win.get("workspace") or {}).get("name") or "")
    if ws_name.startswith("special:") and addr:
        # Moving onto the active numbered workspace enables Hyprland titlebar minimize (-) and Super+M!
        show_window_on_active_workspace(addr)
        return get_status()

    if addr:
        move_window_to_special_spotify(addr)
    return get_status()


def cmd_hide_window() -> dict:
    win = find_spotify_window()
    if win:
        addr = str(win.get("address") or "")
        ws_name = str((win.get("workspace") or {}).get("name") or "")
        if ws_name != "special:spotify" and addr:
            move_window_to_special_spotify(addr)
        elif special_spotify_visible():
            toggle_special_spotify()
    elif special_spotify_visible():
        toggle_special_spotify()
    return get_status()


def cmd_setup_extension() -> dict:
    """Copy ~/.config/han-spotify-bridge path to clipboard and open chrome://extensions in Chrome."""
    ext_path = os.path.realpath(os.path.expanduser("~/.config/han-spotify-bridge"))
    try:
        subprocess.run(["wl-copy", ext_path], check=False, timeout=1.5)
    except Exception:
        pass
    subprocess.Popen(
        ["omarchy-launch-browser", "chrome://extensions"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    return get_status()


def cmd_restart_prewarm() -> dict:
    """Cleanly terminate resident Chrome prewarm + restart omarchy-browser-prewarm with new flags."""
    subprocess.run(
        ["omarchy-restart-browser", "--force"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=15.0,
    )
    time.sleep(0.6)
    launch_spotify_webapp()
    for _ in range(16):
        time.sleep(0.15)
        if find_spotify_window() is not None:
            break
    return get_status()


def cmd_rpc(method: str, params_json: str = "{}") -> dict:
    try:
        params = json.loads(params_json) if params_json else {}
    except Exception:
        return {"ok": False, "error": "invalid_params_json"}
    if not isinstance(params, dict):
        params = {}

    sp = sock_path()
    if not socket_is_alive(sp):
        return {"ok": False, "error": "bridge_offline", "status": get_status()}

    timeout_sec = 10.0 if method == "openContext" else (7.0 if method in ("search", "playContext", "playRow", "getQueue") else 3.0)
    payload = json.dumps({"method": method, "params": params, "timeout": timeout_sec}, separators=(",", ":")) + "\n"
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout_sec + 1.5)
    try:
        sock.connect(sp)
        sock.sendall(payload.encode("utf-8"))
        chunks = []
        total = 0
        while total < 524288:
            chunk = sock.recv(8192)
            if not chunk:
                break
            chunks.append(chunk)
            total += len(chunk)
            if b"\n" in chunk:
                break
        raw = b"".join(chunks).decode("utf-8", "replace").strip()
        if not raw:
            return {"ok": False, "error": "empty_reply", "status": get_status()}
        reply = json.loads(raw.splitlines()[0])
        if isinstance(reply, dict):
            return reply
        return {"ok": False, "error": "malformed_reply"}
    except Exception as exc:
        return {"ok": False, "error": f"socket_error:{exc}", "status": get_status()}
    finally:
        sock.close()


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(json.dumps({"ok": False, "error": "usage: spotify_ctl.py <status|ensure|toggle-window|hide-window|rpc>"}))
        return 1

    action = argv[1]
    if action == "status":
        print(json.dumps({"ok": True, "status": get_status()}, separators=(",", ":")))
        return 0
    if action == "ensure":
        show = "--show" in argv[2:]
        print(json.dumps({"ok": True, "status": cmd_ensure_running(show_overlay=show)}, separators=(",", ":")))
        return 0
    if action == "toggle-window":
        print(json.dumps({"ok": True, "status": cmd_toggle_window()}, separators=(",", ":")))
        return 0
    if action == "hide-window":
        print(json.dumps({"ok": True, "status": cmd_hide_window()}, separators=(",", ":")))
        return 0
    if action == "restart-prewarm":
        print(json.dumps({"ok": True, "status": cmd_restart_prewarm()}, separators=(",", ":")))
        return 0
    if action == "setup-extension":
        print(json.dumps({"ok": True, "status": cmd_setup_extension()}, separators=(",", ":")))
        return 0
    if action == "rpc":
        if len(argv) < 3:
            print(json.dumps({"ok": False, "error": "missing_rpc_method"}))
            return 1
        method = argv[2]
        params_json = argv[3] if len(argv) >= 4 else "{}"
        print(json.dumps(cmd_rpc(method, params_json), separators=(",", ":")))
        return 0

    print(json.dumps({"ok": False, "error": f"unknown_action:{action}"}))
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
