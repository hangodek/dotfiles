#!/usr/bin/env python3
"""
Controller CLI for han.spotify Quickshell plugin.
Handles Hyprland special:spotify window management, Chrome extension detection,
and Unix-domain RPC calls to han-spotify-bridge-host.
"""

import hashlib
import json
import os
import re
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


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


LRCLIB_BASE_URL = "https://lrclib.net"
LRCLIB_USER_AGENT = "han.spotify-omarchy/1.0 (https://lrclib.net)"
LYRICS_TIMEOUT_SEC = 4.0
LYRICS_MAX_BYTES = 262144
LYRICS_MAX_LINES = 500
LYRICS_MAX_TEXT_LEN = 200
LYRICS_NOT_FOUND_TTL_SEC = 86400
_LRC_TIME_RE = re.compile(r"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]")
_CTRL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]+")
_FEAT_SUFFIX_RE = re.compile(r"\s*[\(\[](?:feat\.?|ft\.?|with)\s+[^\)\]]+[\)\]]", re.IGNORECASE)
_VERSION_SUFFIX_RE = re.compile(r"\s*-\s*(?:\d{4}\s+)?(?:remaster(?:ed)?|radio edit|single version|bonus track|live.*|acoustic.*|instrumental.*|deluxe.*)$", re.IGNORECASE)


class _StrictLrclibRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        parsed = urllib.parse.urlparse(newurl)
        if parsed.scheme != "https" or parsed.netloc != "lrclib.net":
            raise urllib.error.HTTPError(newurl, code, "blocked_redirect", headers, fp)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def lyrics_cache_dir() -> str:
    base = os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
    return os.path.join(base, "han.spotify", "lyrics")


def _clean_text(value: object, max_len: int = LYRICS_MAX_TEXT_LEN) -> str:
    raw = _CTRL_CHARS_RE.sub(" ", str("" if value is None else value))
    return " ".join(raw.split())[:max_len]


def _normalize_match_text(value: str) -> str:
    s = _clean_text(value, 140).lower()
    s = _FEAT_SUFFIX_RE.sub("", s)
    s = _VERSION_SUFFIX_RE.sub("", s)
    return " ".join(s.split())


def _primary_artist(artist: str) -> str:
    clean = _clean_text(artist, 140)
    if not clean:
        return ""
    for sep in (",", ";", " & ", " feat.", " ft."):
        if sep in clean.lower():
            idx = clean.lower().find(sep)
            part = clean[:idx].strip()
            if part:
                return part
    return clean


def parse_lrc(raw_lrc: str) -> list[dict]:
    if not isinstance(raw_lrc, str) or not raw_lrc.strip():
        return []
    entries: list[dict] = []
    seen: set[tuple[float, str]] = set()
    for raw_line in raw_lrc.splitlines():
        tags = list(_LRC_TIME_RE.finditer(raw_line))
        if not tags:
            continue
        text = _clean_text(_LRC_TIME_RE.sub("", raw_line), LYRICS_MAX_TEXT_LEN)
        if not text:
            continue
        for m in tags:
            mins = int(m.group(1))
            secs = int(m.group(2))
            frac_raw = m.group(3) or "0"
            frac = int(frac_raw) / (10 ** len(frac_raw))
            t = round(mins * 60 + secs + frac, 3)
            if t < 0 or t > 86400:
                continue
            dedupe_key = (t, text)
            if dedupe_key in seen:
                continue
            seen.add(dedupe_key)
            entries.append({"t": t, "text": text})
    entries.sort(key=lambda item: item["t"])
    return entries[:LYRICS_MAX_LINES]


def _lyrics_track_key(title: str, artist: str, duration: float) -> str:
    dur_bucket = int(round(duration)) if duration > 0 else 0
    return f"{title.strip().lower()}|{artist.strip().lower()}|{dur_bucket}"


def _lyrics_cache_path(track_key: str) -> str:
    digest = hashlib.sha256(track_key.encode("utf-8")).hexdigest()[:24]
    return os.path.join(lyrics_cache_dir(), f"{digest}.json")


def _read_lyrics_cache(path: str, track_key: str) -> dict | None:
    try:
        if os.path.getsize(path) > LYRICS_MAX_BYTES:
            return None
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return None
    if not isinstance(data, dict) or data.get("trackKey") != track_key:
        return None
    status = data.get("status")
    if status == "not_found":
        saved_at = float(data.get("cachedAt") or 0)
        if (time.time() - saved_at) > LYRICS_NOT_FOUND_TTL_SEC:
            return None
    if status not in ("synced", "instrumental", "not_found"):
        return None
    raw_lines = data.get("lines")
    lines: list[dict] = []
    if isinstance(raw_lines, list):
        for item in raw_lines[:LYRICS_MAX_LINES]:
            if not isinstance(item, dict):
                continue
            t = item.get("t")
            txt = _clean_text(item.get("text"), LYRICS_MAX_TEXT_LEN)
            if isinstance(t, (int, float)) and 0 <= t <= 86400 and txt:
                lines.append({"t": round(float(t), 3), "text": txt})
    return {
        "ok": True,
        "status": status,
        "source": "cache",
        "trackKey": track_key,
        "lines": lines,
    }


def _write_lyrics_cache(path: str, payload: dict) -> None:
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        record = {
            "trackKey": payload.get("trackKey", ""),
            "status": payload.get("status", "not_found"),
            "lines": payload.get("lines", []),
            "cachedAt": int(time.time()),
        }
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(record, f, ensure_ascii=False, separators=(",", ":"))
        os.replace(tmp, path)
    except Exception:
        pass


def lrclib_get_json(endpoint: str, query: dict) -> tuple[int, dict | list | None]:
    if endpoint not in ("/api/get", "/api/search"):
        return (400, None)
    qs = urllib.parse.urlencode({k: v for k, v in query.items() if v is not None and str(v) != ""})
    url = f"{LRCLIB_BASE_URL}{endpoint}?{qs}"
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": LRCLIB_USER_AGENT,
            "Accept": "application/json",
        },
        method="GET",
    )
    opener = urllib.request.build_opener(_StrictLrclibRedirect())
    try:
        with opener.open(req, timeout=LYRICS_TIMEOUT_SEC) as resp:
            raw = resp.read(LYRICS_MAX_BYTES + 1)
            if len(raw) > LYRICS_MAX_BYTES:
                return (413, None)
            data = json.loads(raw.decode("utf-8", "replace"))
            return (resp.status, data if isinstance(data, (dict, list)) else None)
    except urllib.error.HTTPError as exc:
        return (exc.code, None)
    except Exception:
        return (0, None)


def pick_best_lrclib_match(results: list, title: str, artist: str, duration: float) -> dict | None:
    norm_title = _normalize_match_text(title)
    norm_artist = _normalize_match_text(_primary_artist(artist))
    best = None
    best_score = -1.0
    for item in results:
        if not isinstance(item, dict):
            continue
        synced = item.get("syncedLyrics")
        is_inst = item.get("instrumental") is True
        if not (isinstance(synced, str) and synced.strip()) and not is_inst:
            continue
        cand_title = _normalize_match_text(str(item.get("trackName") or item.get("name") or ""))
        cand_artist = _normalize_match_text(str(item.get("artistName") or ""))
        score = 0.0
        if isinstance(synced, str) and synced.strip():
            score += 40.0
        if cand_title and norm_title:
            if cand_title == norm_title:
                score += 50.0
            elif norm_title in cand_title or cand_title in norm_title:
                score += 25.0
            else:
                continue
        if cand_artist and norm_artist:
            if cand_artist == norm_artist:
                score += 35.0
            elif norm_artist in cand_artist or cand_artist in norm_artist:
                score += 20.0
            else:
                continue
        cand_dur = float(item.get("duration") or 0)
        if duration > 0 and cand_dur > 0:
            diff = abs(cand_dur - duration)
            if diff <= 2.5:
                score += 30.0
            elif diff <= 6.0:
                score += 18.0
            elif diff <= 15.0:
                score += 5.0
            else:
                score -= min(30.0, diff)
        if score > best_score:
            best_score = score
            best = item
    return best if best_score >= 60.0 else None


def _record_to_lyrics_payload(record: dict, track_key: str) -> dict | None:
    if not isinstance(record, dict):
        return None
    raw_synced = record.get("syncedLyrics")
    if isinstance(raw_synced, str) and raw_synced.strip():
        lines = parse_lrc(raw_synced)
        if lines:
            return {
                "ok": True,
                "status": "synced",
                "source": "lrclib",
                "trackKey": track_key,
                "lines": lines,
            }
    if record.get("instrumental") is True:
        return {
            "ok": True,
            "status": "instrumental",
            "source": "lrclib",
            "trackKey": track_key,
            "lines": [],
        }
    return None


def cmd_lyrics(params_json: str = "{}") -> dict:
    try:
        params = json.loads(params_json) if params_json else {}
    except Exception:
        return {"ok": False, "status": "error", "error": "invalid_params_json", "lines": []}
    if not isinstance(params, dict):
        return {"ok": False, "status": "error", "error": "invalid_params_json", "lines": []}

    title = _clean_text(params.get("title"), 140)
    artist = _clean_text(params.get("artist"), 140)
    album = _clean_text(params.get("album"), 120)
    try:
        duration = float(params.get("duration") or 0)
    except Exception:
        duration = 0.0
    if not (0 <= duration <= 86400):
        duration = 0.0

    if not title:
        return {"ok": True, "status": "not_found", "source": "local", "trackKey": "", "lines": []}

    track_key = _lyrics_track_key(title, artist, duration)
    cache_path = _lyrics_cache_path(track_key)
    cached = _read_lyrics_cache(cache_path, track_key)
    if cached is not None:
        return cached

    primary = _primary_artist(artist)
    get_query: dict[str, object] = {"track_name": title, "artist_name": primary or artist}
    if album:
        get_query["album_name"] = album
    if duration > 0:
        get_query["duration"] = int(round(duration))

    saw_network_error = False
    code, data = lrclib_get_json("/api/get", get_query)
    if code == 200 and isinstance(data, dict):
        payload = _record_to_lyrics_payload(data, track_key)
        if payload is not None:
            _write_lyrics_cache(cache_path, payload)
            return payload
    elif code == 0:
        saw_network_error = True

    clean_title = _normalize_match_text(title) or title
    search_queries = [{"track_name": clean_title, "artist_name": primary or artist}]
    if primary and primary != artist:
        search_queries.append({"track_name": clean_title, "artist_name": artist})
    for sq in search_queries:
        scode, sdata = lrclib_get_json("/api/search", sq)
        if scode == 200 and isinstance(sdata, list):
            best = pick_best_lrclib_match(sdata, title, artist, duration)
            if best is not None:
                payload = _record_to_lyrics_payload(best, track_key)
                if payload is not None:
                    _write_lyrics_cache(cache_path, payload)
                    return payload
        elif scode == 0:
            saw_network_error = True

    if saw_network_error:
        return {"ok": False, "status": "error", "error": "lrclib_network_error", "trackKey": track_key, "lines": []}

    not_found = {
        "ok": True,
        "status": "not_found",
        "source": "lrclib",
        "trackKey": track_key,
        "lines": [],
    }
    _write_lyrics_cache(cache_path, not_found)
    return not_found


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(json.dumps({"ok": False, "error": "usage: spotify_ctl.py <status|ensure|toggle-window|hide-window|rpc|lyrics>"}))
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
    if action == "lyrics":
        params_json = argv[2] if len(argv) >= 3 else "{}"
        print(json.dumps(cmd_lyrics(params_json), ensure_ascii=False, separators=(",", ":")))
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
