#!/usr/bin/env python3
"""Antigravity (agy) multi-account vault and switcher backed by GNOME Keyring.

OAuth credentials never leave the OS Secret Service keyring (except when agy
itself falls back to its token file). Non-secret account metadata is stored in
${XDG_STATE_HOME:-~/.local/state}/han.agy-accounts/accounts.json.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

ACTIVE_SERVICE = "gemini"
ACTIVE_USERNAME = "antigravity"
ACTIVE_KEYRING_LABEL = "Password for 'antigravity' on 'gemini'"

VAULT_SERVICE = "han.agy-accounts"
MAX_ACCOUNTS = 50
MAX_CREDENTIAL_BYTES = 65536
MAX_CACHE_BYTES = 65536
MAX_EMAIL_LEN = 254
MAX_LABEL_LEN = 40
MAX_TIER_LEN = 24
EMAIL_RE = re.compile(r"^[^@\s<>\"'\\]+@[^@\s<>\"'\\]+\.[^@\s<>\"'\\]+$")
CONTROL_RE = re.compile(r"[\x00-\x1f\x7f]")
CONV_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,128}$")
NON_INTERACTIVE_SUBCOMMANDS = frozenset({
    "acp",
    "agent",
    "agents",
    "changelog",
    "conversations",
    "help",
    "install",
    "login",
    "logout",
    "mcp",
    "mic-serve",
    "models",
    "plugin",
    "plugins",
    "remote-control",
    "update",
    "usage",
})
STRIP_VALUE_FLAGS = frozenset({"-r", "--resume", "--conversation", "--prompt-interactive"})
STRIP_BARE_FLAGS = frozenset({"-c", "--continue"})


def now_ms() -> int:
    return int(time.time() * 1000)


def state_dir() -> Path:
    base = Path(os.environ.get("XDG_STATE_HOME") or (Path.home() / ".local" / "state"))
    return base / "han.agy-accounts"


def state_file() -> Path:
    return state_dir() / "accounts.json"


def pending_restart_file() -> Path:
    return state_dir() / "pending-restart.json"


def restart_log_file() -> Path:
    return state_dir() / "restart.log"


def shell_config_file() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return base / "omarchy" / "shell.json"


def read_auto_resume_setting() -> bool:
    """Read han.agy-accounts autoResumeSessions from shell.json (default True)."""
    path = shell_config_file()
    if not path.is_file():
        return True
    try:
        if path.stat().st_size > 262144:
            return True
        parsed = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return True
    if not isinstance(parsed, dict):
        return True
    layout = ((parsed.get("bar") or {}).get("layout"))
    if not isinstance(layout, dict):
        return True
    for entries in layout.values():
        if not isinstance(entries, list):
            continue
        for entry in entries:
            if isinstance(entry, dict) and entry.get("id") == VAULT_SERVICE:
                val = entry.get("autoResumeSessions")
                if isinstance(val, bool):
                    return val
    return True


def log_restart_event(message: str) -> None:
    """Append a bounded non-secret diagnostic line for session restarts."""
    try:
        path = restart_log_file()
        path.parent.mkdir(parents=True, exist_ok=True)
        os.chmod(path.parent, 0o700)
        if path.is_file() and path.stat().st_size > 32768:
            lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()[-100:]
            atomic_write_private(path, "\n".join(lines) + "\n")
        stamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as handle:
            handle.write(f"[{stamp}] {CONTROL_RE.sub(' ', message)}\n")
    except OSError:
        pass


def agy_dir() -> Path:
    return Path(os.environ.get("AGY_DIR") or (Path.home() / ".gemini" / "antigravity-cli"))


def agy_fallback_token_file() -> Path:
    return agy_dir() / "antigravity-oauth-token"


def omarchy_cache_dir() -> Path:
    base = Path(os.environ.get("XDG_CACHE_HOME") or (Path.home() / ".cache"))
    return base / "omarchy" / "agent-usage"


def sanitize_text(value: Any, max_len: int) -> str:
    text = CONTROL_RE.sub("", str(value or "")).strip()
    text = " ".join(text.split())
    return text[:max_len]


def normalize_email(value: Any) -> str:
    email = CONTROL_RE.sub("", str(value or "")).strip().lower()
    if not email or len(email) > MAX_EMAIL_LEN or not EMAIL_RE.match(email):
        return ""
    return email


def default_label_for_email(email: str) -> str:
    local = email.split("@", 1)[0] if "@" in email else email
    return sanitize_text(local, 24) or sanitize_text(email, 24)


def normalize_tier(raw: Any) -> str:
    text = sanitize_text(raw, MAX_TIER_LEN)
    if not text:
        return ""
    lower = text.lower()
    for word in ("ultra", "pro", "free"):
        if word in lower:
            return word.capitalize()
    if lower.startswith("google ai "):
        return sanitize_text(text[10:], MAX_TIER_LEN)
    return text


def decode_jwt_claims(token: Any) -> dict[str, Any]:
    if not isinstance(token, str) or "." not in token:
        return {}
    parts = token.split(".")
    if len(parts) < 2 or not parts[1]:
        return {}
    payload = parts[1]
    payload += "=" * (-len(payload) % 4)
    try:
        raw = base64.urlsafe_b64decode(payload.encode("ascii"))
        parsed = json.loads(raw.decode("utf-8"))
        return parsed if isinstance(parsed, dict) else {}
    except Exception:
        return {}


def parse_credential_metadata(raw_json: str) -> dict[str, str] | None:
    if not raw_json or len(raw_json.encode("utf-8", errors="ignore")) > MAX_CREDENTIAL_BYTES:
        return None
    try:
        data = json.loads(raw_json)
    except (ValueError, TypeError):
        return None
    if not isinstance(data, dict):
        return None

    email = normalize_email(data.get("id_token_email"))
    if not email:
        claims = decode_jwt_claims(data.get("id_token"))
        email = normalize_email(claims.get("email"))
    if not email:
        return None

    token_obj = data.get("token") if isinstance(data.get("token"), dict) else {}
    has_token = bool(
        str(token_obj.get("access_token") or data.get("access_token") or "").strip()
        or str(token_obj.get("refresh_token") or data.get("refresh_token") or "").strip()
    )
    if not has_token:
        return None

    return {
        "email": email,
        "tier": normalize_tier(data.get("user_tier")),
    }


def valid_iso_time(value: Any) -> str:
    raw = sanitize_text(value, 64)
    if not raw:
        return ""
    try:
        parsed = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        if not (2000 <= parsed.year <= 2100):
            return ""
        return parsed.isoformat()
    except (ValueError, OverflowError, OSError):
        return ""


def clamp_pct(value: Any) -> int | None:
    if isinstance(value, bool) or value is None:
        return None
    try:
        num = float(value)
    except (TypeError, ValueError):
        return None
    if num != num:  # NaN
        return None
    return max(0, min(100, round(num)))


class KeyringError(RuntimeError):
    """Raised when Secret Service keyring cannot be accessed."""


def secret_lookup(attributes: dict[str, str]) -> str | None:
    cmd = ["secret-tool", "lookup"]
    for k, v in attributes.items():
        cmd.extend([k, v])
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=4, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise KeyringError("keyring_unavailable") from exc
    if proc.returncode == 0:
        return proc.stdout
    # secret-tool prints nothing to stderr on a normal miss; stderr indicates backend failure.
    if proc.stderr.strip():
        raise KeyringError("keyring_unavailable")
    return None


def secret_store(label: str, attributes: dict[str, str], value: str) -> None:
    cmd = ["secret-tool", "store", f"--label={label}"]
    for k, v in attributes.items():
        cmd.extend([k, v])
    try:
        proc = subprocess.run(cmd, input=value, capture_output=True, text=True, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise KeyringError("keyring_unavailable") from exc
    if proc.returncode != 0:
        raise KeyringError("keyring_store_failed")


def secret_clear(attributes: dict[str, str]) -> None:
    cmd = ["secret-tool", "clear"]
    for k, v in attributes.items():
        cmd.extend([k, v])
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=4, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise KeyringError("keyring_unavailable") from exc
    if proc.returncode not in (0, 1) or (proc.returncode != 0 and proc.stderr.strip()):
        raise KeyringError("keyring_clear_failed")


def read_active_credential() -> tuple[str | None, bool]:
    """Return (raw_json_or_none, keyring_available)."""
    try:
        raw = secret_lookup({"service": ACTIVE_SERVICE, "username": ACTIVE_USERNAME})
        if raw and raw.strip():
            return raw, True
        keyring_ok = True
    except KeyringError:
        keyring_ok = False

    fallback = agy_fallback_token_file()
    if fallback.is_file():
        try:
            if fallback.stat().st_size <= MAX_CREDENTIAL_BYTES:
                content = fallback.read_text(encoding="utf-8")
                if content.strip():
                    return content, keyring_ok
        except OSError:
            pass
    return None, keyring_ok


def write_active_credential(raw_json: str) -> None:
    secret_store(
        ACTIVE_KEYRING_LABEL,
        {"service": ACTIVE_SERVICE, "username": ACTIVE_USERNAME},
        raw_json,
    )
    fallback = agy_fallback_token_file()
    if fallback.is_file():
        atomic_write_private(fallback, raw_json)


def clear_active_credential() -> None:
    try:
        secret_clear({"service": ACTIVE_SERVICE, "username": ACTIVE_USERNAME})
    except KeyringError:
        # Still clear fallback file if present, then re-raise.
        fallback = agy_fallback_token_file()
        if fallback.exists():
            fallback.unlink(missing_ok=True)
        raise
    agy_fallback_token_file().unlink(missing_ok=True)


def read_vault_credential(email: str) -> str | None:
    return secret_lookup({"service": VAULT_SERVICE, "account": email})


def write_vault_credential(email: str, raw_json: str) -> None:
    secret_store(
        f"Antigravity account ({email})",
        {"service": VAULT_SERVICE, "account": email},
        raw_json,
    )


def clear_vault_credential(email: str) -> None:
    secret_clear({"service": VAULT_SERVICE, "account": email})


def atomic_write_private(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    fd, tmp_name = tempfile.mkstemp(prefix=".tmp-", dir=str(path.parent))
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def load_state() -> dict[str, Any]:
    path = state_file()
    if not path.is_file():
        return {"version": 1, "accounts": []}
    try:
        if path.stat().st_size > 262144:
            return {"version": 1, "accounts": []}
        parsed = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"version": 1, "accounts": []}
    if not isinstance(parsed, dict):
        return {"version": 1, "accounts": []}

    accounts: list[dict[str, Any]] = []
    seen: set[str] = set()
    for item in parsed.get("accounts") or []:
        if not isinstance(item, dict):
            continue
        email = normalize_email(item.get("email"))
        if not email or email in seen:
            continue
        seen.add(email)
        label = sanitize_text(item.get("label"), MAX_LABEL_LEN) or default_label_for_email(email)
        tier = normalize_tier(item.get("tier"))
        added_at = int(item.get("addedAtMs") or 0) if isinstance(item.get("addedAtMs"), (int, float)) else 0
        last_used = int(item.get("lastUsedAtMs") or 0) if isinstance(item.get("lastUsedAtMs"), (int, float)) else 0
        quota = sanitize_quota(item.get("quota"))
        accounts.append({
            "email": email,
            "label": label,
            "tier": tier,
            "addedAtMs": max(0, added_at),
            "lastUsedAtMs": max(0, last_used),
            "quota": quota,
        })
        if len(accounts) >= MAX_ACCOUNTS:
            break
    return {"version": 1, "accounts": accounts}


def save_state(state: dict[str, Any]) -> bool:
    payload = {
        "version": 1,
        "accounts": state.get("accounts", [])[:MAX_ACCOUNTS],
    }
    encoded = json.dumps(payload, indent=2) + "\n"
    path = state_file()
    if path.is_file():
        try:
            if path.read_text(encoding="utf-8") == encoded:
                return False
        except OSError:
            pass
    atomic_write_private(path, encoded)
    return True


def sanitize_quota(raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    fetched = raw.get("fetchedAtMs")
    fetched_ms = int(fetched) if isinstance(fetched, (int, float)) and fetched > 0 else 0
    five_h = clamp_pct(raw.get("fiveHourRemaining"))
    weekly = clamp_pct(raw.get("weeklyRemaining"))
    five_reset = valid_iso_time(raw.get("fiveHourResetsAt"))
    weekly_reset = valid_iso_time(raw.get("weeklyResetsAt"))
    if five_h is None and weekly is None:
        return None
    return {
        "fetchedAtMs": fetched_ms,
        "fiveHourRemaining": five_h,
        "fiveHourResetsAt": five_reset,
        "weeklyRemaining": weekly,
        "weeklyResetsAt": weekly_reset,
    }


def read_omarchy_cached_quota(email: str) -> dict[str, Any] | None:
    digest = hashlib.sha256(email.encode("utf-8", "surrogatepass")).hexdigest()[:16]
    path = omarchy_cache_dir() / f"agy-limits-{digest}.json"
    if not path.is_file():
        return None
    try:
        if path.stat().st_size > MAX_CACHE_BYTES:
            return None
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict):
        return None

    fetched_ms = int(data.get("fetchedAtMs") or 0) if isinstance(data.get("fetchedAtMs"), (int, float)) else 0
    five_h = None
    five_reset = ""
    weekly = None
    weekly_reset = ""
    for entry in data.get("limits") or []:
        if not isinstance(entry, dict):
            continue
        title = str(entry.get("title") or entry.get("label") or "").lower()
        used_frac = entry.get("percent")
        if isinstance(used_frac, bool) or not isinstance(used_frac, (int, float)):
            continue
        remaining = clamp_pct((1.0 - float(used_frac)) * 100.0)
        resets_at = valid_iso_time(entry.get("resetsAt"))
        if "5-hour" in title or "session" in title or "5h" in title:
            five_h = remaining
            five_reset = resets_at
        elif "weekly" in title or "7-day" in title:
            weekly = remaining
            weekly_reset = resets_at
    if five_h is None and weekly is None:
        return None
    return {
        "fetchedAtMs": max(0, fetched_ms),
        "fiveHourRemaining": five_h,
        "fiveHourResetsAt": five_reset,
        "weeklyRemaining": weekly,
        "weeklyResetsAt": weekly_reset,
    }


def merge_quota(stored: dict[str, Any] | None, cached: dict[str, Any] | None) -> dict[str, Any] | None:
    if stored and cached:
        return cached if cached.get("fetchedAtMs", 0) >= stored.get("fetchedAtMs", 0) else stored
    return cached or stored


def fetch_live_quota() -> dict[str, Any] | None:
    if not shutil.which("agy"):
        return None
    try:
        proc = subprocess.run(
            ["agy", "usage", "--json"],
            capture_output=True,
            text=True,
            timeout=25,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0 or not proc.stdout.strip():
        return None
    try:
        payload = json.loads(proc.stdout)
    except ValueError:
        return None
    if not isinstance(payload, dict):
        return None

    groups = (((payload.get("command") or {}).get("data") or {}).get("groups")) or []
    five_h = None
    five_reset = ""
    weekly = None
    weekly_reset = ""
    for group in groups:
        if not isinstance(group, dict):
            continue
        for bucket in group.get("buckets") or []:
            if not isinstance(bucket, dict):
                continue
            window = str(bucket.get("window") or "").lower()
            rem = bucket.get("remaining_fraction")
            if isinstance(rem, bool) or not isinstance(rem, (int, float)):
                continue
            pct = clamp_pct(float(rem) * 100.0)
            resets_at = valid_iso_time(bucket.get("reset_time"))
            if window == "5h" and five_h is None:
                five_h = pct
                five_reset = resets_at
            elif window == "weekly" and weekly is None:
                weekly = pct
                weekly_reset = resets_at
    if five_h is None and weekly is None:
        return None
    return {
        "fetchedAtMs": now_ms(),
        "fiveHourRemaining": five_h,
        "fiveHourResetsAt": five_reset,
        "weeklyRemaining": weekly,
        "weeklyResetsAt": weekly_reset,
    }


def find_account(state: dict[str, Any], email: str) -> dict[str, Any] | None:
    for acct in state["accounts"]:
        if acct["email"] == email:
            return acct
    return None


def upsert_account(state: dict[str, Any], email: str, tier: str = "", mark_used: bool = False) -> dict[str, Any]:
    acct = find_account(state, email)
    ts = now_ms()
    if acct is None:
        if len(state["accounts"]) >= MAX_ACCOUNTS:
            raise RuntimeError("max_accounts_reached")
        acct = {
            "email": email,
            "label": default_label_for_email(email),
            "tier": tier,
            "addedAtMs": ts,
            "lastUsedAtMs": ts if mark_used else 0,
            "quota": None,
        }
        state["accounts"].append(acct)
    else:
        if tier:
            acct["tier"] = tier
        if mark_used:
            acct["lastUsedAtMs"] = ts
    return acct


def snapshot_active_into_vault(state: dict[str, Any]) -> tuple[str, bool]:
    """Snapshot active agy credential into the vault. Returns (active_email, keyring_ok)."""
    raw, keyring_ok = read_active_credential()
    if not raw or not keyring_ok:
        return "", keyring_ok
    meta = parse_credential_metadata(raw)
    if not meta:
        return "", keyring_ok

    email = meta["email"]
    if read_vault_credential(email) != raw:
        write_vault_credential(email, raw)
    existed = find_account(state, email) is not None
    upsert_account(state, email, tier=meta["tier"], mark_used=not existed)
    return email, keyring_ok


def trigger_omarchy_usage_refresh() -> None:
    updater = shutil.which("omarchy-agent-usage-update")
    if not updater:
        return
    try:
        subprocess.Popen(
            [updater, "--limits-only", "agy"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def send_notification(title: str, body: str) -> None:
    notifier = shutil.which("omarchy-notification-send")
    if not notifier:
        return
    try:
        subprocess.run(
            [notifier, "-g", "󰀙", title, body],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        pass


def build_resume_argv(orig_argv: list[str], conversation_id: str) -> list[str]:
    """Rebuild interactive agy args preserving options while targeting conversation_id."""
    result = ["agy"]
    i = 1
    while i < len(orig_argv):
        arg = orig_argv[i]
        if arg in STRIP_BARE_FLAGS:
            i += 1
            continue
        if arg in STRIP_VALUE_FLAGS:
            i += 2
            continue
        if any(arg.startswith(flag + "=") for flag in ("--resume", "--conversation", "--prompt-interactive")):
            i += 1
            continue
        result.append(arg)
        i += 1

    if conversation_id and CONV_ID_RE.match(conversation_id):
        result.extend(["--conversation", conversation_id])
    else:
        result.append("--continue")
    return result


def is_interactive_agy_argv(argv: list[str]) -> bool:
    if not argv or Path(argv[0]).name != "agy":
        return False
    for arg in argv[1:]:
        if arg in ("-p", "--print", "--prompt") or arg.startswith(("--print=", "--prompt=")):
            return False
    # Check first non-flag token for subcommands (login, usage, acp, etc.)
    for arg in argv[1:]:
        if arg.startswith("-"):
            continue
        if arg in NON_INTERACTIVE_SUBCOMMANDS:
            return False
        break
    return True


def discover_interactive_agy_sessions(proc_root: Path = Path("/proc")) -> list[dict[str, Any]]:
    """Find live interactive agy TUI processes with their cwd and conversation ID."""
    uid = os.getuid()
    sessions: list[dict[str, Any]] = []
    try:
        entries = list(proc_root.iterdir())
    except OSError:
        return sessions

    for entry in entries:
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        try:
            if entry.stat().st_uid != uid:
                continue
            raw_cmd = (entry / "cmdline").read_bytes()
        except OSError:
            continue
        if not raw_cmd:
            continue
        cmd0 = raw_cmd.split(b"\x00", 1)[0]
        if cmd0 != b"agy" and not cmd0.endswith(b"/agy"):
            continue
        argv = [part.decode("utf-8", errors="ignore") for part in raw_cmd.split(b"\x00") if part]
        if not is_interactive_agy_argv(argv):
            continue

        # Ensure fd/0 is a real terminal pty (filters out headless helpers/subprocesses).
        try:
            stdin_target = os.readlink(entry / "fd" / "0")
        except OSError:
            continue
        if not (stdin_target.startswith("/dev/pts/") or stdin_target.startswith("/dev/tty")):
            continue

        try:
            cwd = os.readlink(entry / "cwd")
        except OSError:
            cwd = str(Path.home())
        if not os.path.isdir(cwd):
            cwd = str(Path.home())

        conv_id = ""
        db_fallback = ""
        try:
            for fd_entry in (entry / "fd").iterdir():
                try:
                    target = os.readlink(fd_entry)
                except OSError:
                    continue
                if "/presence/" in target and target.endswith(".lock"):
                    candidate = Path(target).stem
                    if CONV_ID_RE.match(candidate):
                        conv_id = candidate
                        break
                elif not db_fallback and "/conversations/" in target and target.endswith(".db"):
                    candidate = Path(target).stem
                    if CONV_ID_RE.match(candidate):
                        db_fallback = candidate
        except OSError:
            pass

        chosen_id = conv_id or db_fallback
        sessions.append({
            "pid": pid,
            "cwd": cwd,
            "conversationId": chosen_id,
            "resumeArgv": build_resume_argv(argv, chosen_id),
        })

    sessions.sort(key=lambda s: s["pid"])
    return sessions


def pid_matches_agy(pid: int, proc_root: Path = Path("/proc")) -> bool:
    entry = proc_root / str(pid)
    try:
        if entry.stat().st_uid != os.getuid():
            return False
        raw_cmd = (entry / "cmdline").read_bytes()
    except OSError:
        return False
    argv = [part.decode("utf-8", errors="ignore") for part in raw_cmd.split(b"\x00") if part]
    return is_interactive_agy_argv(argv)


def launch_resumed_session(session: dict[str, Any]) -> bool:
    cwd = str(session.get("cwd") or Path.home())
    if not os.path.isdir(cwd):
        cwd = str(Path.home())
    resume_argv = [str(x) for x in (session.get("resumeArgv") or ["agy", "--continue"])]
    launcher = shutil.which("omarchy-launch-tui")
    if launcher:
        cmd = [launcher, "--app-id=org.omarchy.agy", "--title=◆ Antigravity", *resume_argv]
    else:
        term = shutil.which("xdg-terminal-exec")
        if not term:
            return False
        cmd = [term, "--app-id=org.omarchy.agy", f"--dir={cwd}", "--", *resume_argv]
    try:
        subprocess.Popen(
            cmd,
            cwd=cwd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return True
    except OSError:
        return False


def spawn_restart_worker(sessions: list[dict[str, Any]]) -> None:
    if not sessions:
        return
    try:
        proc = subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()), "restart-worker"],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        if proc.stdin is not None:
            proc.stdin.write(json.dumps(sessions).encode("utf-8"))
            proc.stdin.close()
    except OSError:
        pass


def pid_exited(pid: int) -> bool:
    stat_path = Path(f"/proc/{pid}/stat")
    if not stat_path.exists():
        return True
    try:
        raw = stat_path.read_text(encoding="utf-8", errors="ignore")
        rparen = raw.rfind(")")
        if rparen != -1:
            fields = raw[rparen + 2 :].split()
            if fields and fields[0] == "Z":
                return True
    except OSError:
        return True
    return False


def terminate_session_pid(pid: int) -> bool:
    """Gracefully terminate an interactive agy PID, returning True once exited."""
    if not pid_matches_agy(pid):
        log_restart_event(f"skip pid={pid}: no longer matches interactive agy")
        return False

    for sig, wait_sec in ((signal.SIGTERM, 2.5), (signal.SIGINT, 2.0)):
        try:
            os.kill(pid, sig)
            log_restart_event(f"sent {sig.name} to pid={pid}")
        except ProcessLookupError:
            return True
        except OSError as exc:
            log_restart_event(f"kill {sig.name} pid={pid} failed: {exc}")
            return False

        deadline = time.monotonic() + wait_sec
        while time.monotonic() < deadline:
            if pid_exited(pid):
                log_restart_event(f"pid={pid} exited after {sig.name}")
                return True
            time.sleep(0.05)
    log_restart_event(f"pid={pid} did not exit after SIGTERM+SIGINT")
    return False


def cmd_restart_worker(use_pending_file: bool = False) -> int:
    if use_pending_file:
        pfile = pending_restart_file()
        if not pfile.is_file():
            log_restart_event("restart-worker --pending-file: no pending file")
            return 0
        try:
            raw = pfile.read_text(encoding="utf-8")
            pfile.unlink(missing_ok=True)
        except OSError as exc:
            log_restart_event(f"restart-worker read error: {exc}")
            return 1
    else:
        raw = sys.stdin.read()

    try:
        sessions = json.loads(raw) if raw.strip() else []
    except ValueError:
        log_restart_event("restart-worker: invalid JSON payload")
        return 1
    if not isinstance(sessions, list) or not sessions:
        log_restart_event("restart-worker: empty session list")
        return 0

    still_running = []
    for session in sessions[:16]:
        if not isinstance(session, dict):
            continue
        pid = int(session.get("pid") or 0)
        if pid <= 0:
            continue
        if not terminate_session_pid(pid):
            if pid_matches_agy(pid) and not pid_exited(pid):
                still_running.append(pid)
            continue

        time.sleep(0.15)
        launched = launch_resumed_session(session)
        log_restart_event(f"relaunch pid={pid} conv={session.get('conversationId') or 'continue'} ok={launched}")

    if still_running:
        pids = ", ".join(str(p) for p in still_running)
        send_notification("Antigravity", f"Busy session ({pids}) stayed open; quit and run agy -c to switch")
    return 0


def build_status_response(
    state: dict[str, Any],
    active_email: str,
    keyring_ok: bool,
    error: str = "",
    pending_restart: bool = False,
    with_sessions: bool = False,
) -> dict[str, Any]:
    rows = []
    for acct in state["accounts"]:
        email = acct["email"]
        quota = merge_quota(acct.get("quota"), read_omarchy_cached_quota(email))
        rows.append({
            "email": email,
            "label": acct["label"],
            "tier": acct["tier"],
            "active": bool(active_email and email == active_email),
            "addedAtMs": acct["addedAtMs"],
            "lastUsedAtMs": acct["lastUsedAtMs"],
            "fiveHourRemaining": quota["fiveHourRemaining"] if quota else None,
            "fiveHourResetsAt": quota["fiveHourResetsAt"] if quota else "",
            "weeklyRemaining": quota["weeklyRemaining"] if quota else None,
            "weeklyResetsAt": quota["weeklyResetsAt"] if quota else "",
            "quotaFetchedAtMs": quota["fetchedAtMs"] if quota else 0,
        })
    running_count = len(discover_interactive_agy_sessions()) if with_sessions else 0
    return {
        "ok": error == "",
        "error": error,
        "keyringAvailable": keyring_ok,
        "activeEmail": active_email,
        "runningSessionCount": running_count,
        "pendingRestart": pending_restart,
        "accounts": rows,
    }


def cmd_status(refresh: bool, with_sessions: bool = False) -> int:
    state = load_state()
    try:
        active_email, keyring_ok = snapshot_active_into_vault(state)
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, "", False, str(exc))))
        return 1

    if refresh and active_email:
        live = fetch_live_quota()
        if live:
            acct = find_account(state, active_email)
            if acct is not None:
                acct["quota"] = live
        trigger_omarchy_usage_refresh()

    save_state(state)
    print(json.dumps(build_status_response(state, active_email, keyring_ok, with_sessions=with_sessions)))
    return 0


def cmd_switch(target: str, notify: bool, auto_resume: bool = False, defer_worker: bool = False) -> int:
    state = load_state()
    try:
        active_email, keyring_ok = snapshot_active_into_vault(state)
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, "", False, str(exc))))
        return 1

    if not keyring_ok:
        print(json.dumps(build_status_response(state, active_email, False, "keyring_unavailable")))
        return 1

    accounts = state["accounts"]
    if not accounts:
        print(json.dumps(build_status_response(state, active_email, True, "no_saved_accounts")))
        return 1

    if target == "next":
        emails = [a["email"] for a in accounts]
        if active_email in emails and len(emails) > 1:
            idx = (emails.index(active_email) + 1) % len(emails)
            target_email = emails[idx]
        else:
            target_email = emails[0]
    else:
        target_email = normalize_email(target)

    acct = find_account(state, target_email)
    if acct is None:
        print(json.dumps(build_status_response(state, active_email, True, "account_not_found")))
        return 1

    try:
        cred = read_vault_credential(target_email)
        if not cred or not parse_credential_metadata(cred):
            print(json.dumps(build_status_response(state, active_email, True, "missing_vault_credential")))
            return 1
        if target_email != active_email:
            write_active_credential(cred)
        acct["lastUsedAtMs"] = now_ms()
        save_state(state)
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, active_email, False, str(exc))))
        return 1

    pending_restart = False
    if target_email != active_email:
        trigger_omarchy_usage_refresh()
        sessions = discover_interactive_agy_sessions() if auto_resume else []
        log_restart_event(
            f"switch {active_email or 'none'} -> {target_email} auto_resume={auto_resume} defer={defer_worker} sessions={[s['pid'] for s in sessions]}"
        )
        if sessions:
            if defer_worker:
                atomic_write_private(pending_restart_file(), json.dumps(sessions))
                pending_restart = True
            else:
                spawn_restart_worker(sessions)
        if notify:
            if sessions:
                noun = "session" if len(sessions) == 1 else "sessions"
                send_notification("Antigravity", f"Switched to {acct['label']} (resuming {len(sessions)} {noun})")
            else:
                send_notification("Antigravity", f"Switched to {acct['label']}")

    print(json.dumps(build_status_response(state, target_email, True, pending_restart=pending_restart)))
    return 0


def cmd_rename(email_arg: str, label_arg: str) -> int:
    state = load_state()
    try:
        active_email, keyring_ok = snapshot_active_into_vault(state)
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, "", False, str(exc))))
        return 1

    email = normalize_email(email_arg)
    acct = find_account(state, email)
    if acct is None:
        print(json.dumps(build_status_response(state, active_email, keyring_ok, "account_not_found")))
        return 1

    cleaned = sanitize_text(label_arg, MAX_LABEL_LEN)
    acct["label"] = cleaned or default_label_for_email(email)
    save_state(state)
    print(json.dumps(build_status_response(state, active_email, keyring_ok)))
    return 0


def cmd_remove(email_arg: str) -> int:
    state = load_state()
    try:
        active_email, keyring_ok = snapshot_active_into_vault(state)
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, "", False, str(exc))))
        return 1

    email = normalize_email(email_arg)
    if find_account(state, email) is None:
        print(json.dumps(build_status_response(state, active_email, keyring_ok, "account_not_found")))
        return 1

    try:
        clear_vault_credential(email)
        if active_email == email:
            clear_active_credential()
            active_email = ""
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, active_email, False, str(exc))))
        return 1

    state["accounts"] = [a for a in state["accounts"] if a["email"] != email]
    save_state(state)
    if active_email == "":
        trigger_omarchy_usage_refresh()
    print(json.dumps(build_status_response(state, active_email, keyring_ok)))
    return 0


def run_login_flow(target_email: str = "") -> int:
    """Interactive terminal flow for adding or re-authenticating an agy account."""
    if not shutil.which("agy"):
        print("Antigravity CLI (agy) was not found in PATH.", file=sys.stderr)
        return 1

    state = load_state()
    try:
        previous_email, keyring_ok = snapshot_active_into_vault(state)
    except KeyringError:
        print("Secret Service keyring is unavailable.", file=sys.stderr)
        return 1
    if not keyring_ok:
        print("Secret Service keyring is unavailable.", file=sys.stderr)
        return 1

    save_state(state)
    previous_cred = read_vault_credential(previous_email) if previous_email else None

    if target_email:
        print(f"Re-authenticating Antigravity account ({target_email})...")
    else:
        print("Signing in to a new Antigravity account...")
        if previous_email:
            print(f"Saved current account ({previous_email}) before starting.")

    try:
        clear_active_credential()
    except KeyringError:
        print("Could not clear active Antigravity credential.", file=sys.stderr)
        return 1

    login_exit = 1
    try:
        proc = subprocess.run(["agy", "login"], check=False)
        login_exit = proc.returncode
    except KeyboardInterrupt:
        login_exit = 130

    new_raw, _ = read_active_credential()
    new_meta = parse_credential_metadata(new_raw) if new_raw else None

    if login_exit == 0 and new_raw and new_meta:
        state = load_state()
        new_email = new_meta["email"]
        write_vault_credential(new_email, new_raw)
        acct = upsert_account(state, new_email, tier=new_meta["tier"], mark_used=True)
        save_state(state)
        trigger_omarchy_usage_refresh()
        send_notification("Antigravity", f"Signed in as {acct['label']}")
        print(f"\nSaved and activated: {acct['email']} ({acct['label']})")
        return 0

    # Sign-in cancelled or failed: restore previous active account so the user isn't stranded logged out.
    if previous_email and previous_cred:
        try:
            write_active_credential(previous_cred)
            print(f"\nSign-in did not complete. Restored previous account: {previous_email}")
        except KeyringError:
            print("\nSign-in did not complete, and restoring the previous account failed.", file=sys.stderr)
    else:
        print("\nSign-in did not complete.")
    return 1 if login_exit == 0 else login_exit


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Manage multiple Antigravity (agy) accounts.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_status = sub.add_parser("status", help="Show active and saved accounts as JSON")
    p_status.add_argument("--refresh", action="store_true", help="Fetch live quota for active account")
    p_status.add_argument("--with-sessions", action="store_true", help="Count running interactive agy sessions")

    p_switch = sub.add_parser("switch", help="Switch active account by email or 'next'")
    p_switch.add_argument("target", help="Account email or 'next'")
    p_switch.add_argument("--notify", action="store_true", help="Send desktop notification on switch")
    p_switch.add_argument("--auto-resume", dest="auto_resume", action="store_true", default=None, help="Restart and resume open agy sessions")
    p_switch.add_argument("--no-auto-resume", dest="auto_resume", action="store_false", help="Do not restart open agy sessions")
    p_switch.add_argument("--defer-worker", action="store_true", help="Write pending-restart.json for external worker launch")

    p_rename = sub.add_parser("rename", help="Set friendly label for a saved account")
    p_rename.add_argument("email")
    p_rename.add_argument("label")

    p_remove = sub.add_parser("remove", help="Forget a saved account")
    p_remove.add_argument("email")

    sub.add_parser("add-flow", help="Interactive terminal sign-in for a new account")

    p_reauth = sub.add_parser("reauth-flow", help="Interactive terminal re-authentication")
    p_reauth.add_argument("email")

    p_worker = sub.add_parser("restart-worker", help=argparse.SUPPRESS)
    p_worker.add_argument("--pending-file", action="store_true")

    args = parser.parse_args(argv)
    if args.command == "status":
        return cmd_status(refresh=args.refresh, with_sessions=args.with_sessions)
    if args.command == "switch":
        auto_resume = read_auto_resume_setting() if args.auto_resume is None else args.auto_resume
        return cmd_switch(args.target, notify=args.notify, auto_resume=auto_resume, defer_worker=args.defer_worker)
    if args.command == "rename":
        return cmd_rename(args.email, args.label)
    if args.command == "remove":
        return cmd_remove(args.email)
    if args.command == "add-flow":
        return run_login_flow()
    if args.command == "reauth-flow":
        return run_login_flow(target_email=normalize_email(args.email))
    if args.command == "restart-worker":
        return cmd_restart_worker(use_pending_file=args.pending_file)
    return 2


if __name__ == "__main__":
    sys.exit(main())
