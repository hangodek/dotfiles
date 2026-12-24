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
import math
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

ACTIVE_SERVICE = "gemini"
ACTIVE_USERNAME = "antigravity"
ACTIVE_KEYRING_LABEL = "Password for 'antigravity' on 'gemini'"
UNIFIED_USERNAME = "antigravity-unified"
UNIFIED_KEYRING_LABEL = "Password for 'antigravity-unified' on 'gemini'"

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

AUTO_SWITCH_THRESHOLD_PCT = 0
AUTO_SWITCH_COOLDOWN_MS = 180_000
LOG_EXHAUSTED_BACKOFF_MS = 1_800_000
ALL_EXHAUSTED_NOTIFY_COOLDOWN_MS = 900_000
MAX_LOG_READ_BYTES = 262_144
MAX_RC_LOG_READ_BYTES = 1_048_576
MAX_LOG_WATERMARKS = 32
RC_DAEMON_UNIT = "antigravity-cli-daemon.service"

RC_TOGGLE_RE = re.compile(r"\[RemoteControl\] Session toggle set to (true|false)")
GLOG_WARN_ERR_RE = re.compile(r"^[EW]\d{4}\s+\d{2}:\d{2}:\d{2}")
QUOTA_EXHAUSTED_RE = re.compile(
    r"RESOURCE_EXHAUSTED"
    r"|\bquota\s+(?:exceeded|exhausted)\b"
    r"|\bout\s+of\s+quota\b"
    r"|\bno\s+quota\s+remaining\b"
    r"|\bHTTP\s+429\b|\bstatus(?:\s+code)?[:=]\s*429\b|\bToo Many Requests\b"
    r"|\brate[- ]limit(?:ed)?\s+exceeded\b|\b(?:daily|weekly)\s+limit\s+reached\b",
    re.IGNORECASE,
)
APPLY_AUTH_EMAIL_RE = re.compile(r"applyAuthResult:\s*email=([^\s,]+)")
RC_DAEMON_ACTIVE_RE = re.compile(r"Daemon status:\s*(active|running)\b", re.IGNORECASE)
RC_DAEMON_NAME_RE = re.compile(r"(?:^|\n)\s*(?:Instance|Name|Daemon name|Server name):\s*([^\r\n]+)", re.IGNORECASE)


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


def auto_switch_state_file() -> Path:
    return state_dir() / "auto-switch.json"


def shell_config_file() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    return base / "omarchy" / "shell.json"


def read_plugin_setting(key: str, default: bool) -> bool:
    """Read a boolean han.agy-accounts bar setting from shell.json."""
    path = shell_config_file()
    if not path.is_file():
        return default
    try:
        if path.stat().st_size > 262144:
            return default
        parsed = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default
    if not isinstance(parsed, dict):
        return default
    layout = ((parsed.get("bar") or {}).get("layout"))
    if not isinstance(layout, dict):
        return default
    for entries in layout.values():
        if not isinstance(entries, list):
            continue
        for entry in entries:
            if isinstance(entry, dict) and entry.get("id") == VAULT_SERVICE:
                val = entry.get(key)
                if isinstance(val, bool):
                    return val
    return default


def read_auto_resume_setting() -> bool:
    """Read han.agy-accounts autoResumeSessions from shell.json (default True)."""
    return read_plugin_setting("autoResumeSessions", True)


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


def agy_unified_session_file() -> Path:
    return agy_dir().parent / "antigravity-unified-session"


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
        "tier": normalize_tier(data.get("user_tier") or data.get("tier_display_name")),
    }


def is_unified_credential(raw_json: str) -> bool:
    try:
        data = json.loads(raw_json)
    except (ValueError, TypeError):
        return False
    return isinstance(data, dict) and data.get("unified") is True


def parse_iso_dt(value: Any) -> datetime | None:
    raw = sanitize_text(value, 64)
    if not raw:
        return None
    try:
        parsed = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        if not (2000 <= parsed.year <= 2100):
            return None
        return parsed
    except (ValueError, OverflowError, OSError):
        return None


def valid_iso_time(value: Any) -> str:
    parsed = parse_iso_dt(value)
    return parsed.isoformat() if parsed is not None else ""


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
    usernames = (
        (UNIFIED_USERNAME, ACTIVE_USERNAME)
        if agy_unified_session_file().exists()
        else (ACTIVE_USERNAME, UNIFIED_USERNAME)
    )
    try:
        for username in usernames:
            raw = secret_lookup({"service": ACTIVE_SERVICE, "username": username})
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
    if is_unified_credential(raw_json):
        secret_store(
            UNIFIED_KEYRING_LABEL,
            {"service": ACTIVE_SERVICE, "username": UNIFIED_USERNAME},
            raw_json,
        )
        secret_clear({"service": ACTIVE_SERVICE, "username": ACTIVE_USERNAME})
        atomic_write_private(agy_unified_session_file(), "", dir_mode=None)
    else:
        secret_store(
            ACTIVE_KEYRING_LABEL,
            {"service": ACTIVE_SERVICE, "username": ACTIVE_USERNAME},
            raw_json,
        )
        secret_clear({"service": ACTIVE_SERVICE, "username": UNIFIED_USERNAME})
        agy_unified_session_file().unlink(missing_ok=True)
    fallback = agy_fallback_token_file()
    if fallback.is_file():
        atomic_write_private(fallback, raw_json)


def clear_active_credential() -> None:
    err: KeyringError | None = None
    for username in (UNIFIED_USERNAME, ACTIVE_USERNAME):
        try:
            secret_clear({"service": ACTIVE_SERVICE, "username": username})
        except KeyringError as exc:
            err = exc
    agy_unified_session_file().unlink(missing_ok=True)
    agy_fallback_token_file().unlink(missing_ok=True)
    if err is not None:
        raise err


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


def atomic_write_private(path: Path, text: str, dir_mode: int | None = 0o700) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if dir_mode is not None:
        os.chmod(path.parent, dir_mode)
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


def _empty_auto_switch_state() -> dict[str, Any]:
    return {
        "version": 1,
        "lastAutoSwitchAtMs": 0,
        "lastExhaustedNotifyAtMs": 0,
        "exhausted": {},
        "logWatermarks": {},
    }


def load_auto_switch_state() -> dict[str, Any]:
    path = auto_switch_state_file()
    if not path.is_file():
        return _empty_auto_switch_state()
    try:
        if path.stat().st_size > 262144:
            return _empty_auto_switch_state()
        parsed = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return _empty_auto_switch_state()
    if not isinstance(parsed, dict):
        return _empty_auto_switch_state()

    def _safe_ms(val: Any) -> int:
        if isinstance(val, bool) or not isinstance(val, (int, float)):
            return 0
        return max(0, int(val))

    exhausted: dict[str, dict[str, Any]] = {}
    raw_exhausted = parsed.get("exhausted")
    if isinstance(raw_exhausted, dict):
        for raw_email, entry in raw_exhausted.items():
            email = normalize_email(raw_email)
            if not email or not isinstance(entry, dict):
                continue
            reason = sanitize_text(entry.get("reason"), 32)
            exhausted[email] = {
                "reason": reason,
                "markedAtMs": _safe_ms(entry.get("markedAtMs")),
                "untilMs": _safe_ms(entry.get("untilMs")),
            }
            if len(exhausted) >= MAX_ACCOUNTS:
                break

    watermarks: dict[str, dict[str, int]] = {}
    raw_wm = parsed.get("logWatermarks")
    if isinstance(raw_wm, dict):
        for raw_path, entry in raw_wm.items():
            if not isinstance(raw_path, str) or not raw_path or not isinstance(entry, dict):
                continue
            watermarks[raw_path] = {
                "inode": _safe_ms(entry.get("inode")),
                "offset": _safe_ms(entry.get("offset")),
            }
            if len(watermarks) >= MAX_LOG_WATERMARKS:
                break

    return {
        "version": 1,
        "lastAutoSwitchAtMs": _safe_ms(parsed.get("lastAutoSwitchAtMs")),
        "lastExhaustedNotifyAtMs": _safe_ms(parsed.get("lastExhaustedNotifyAtMs")),
        "exhausted": exhausted,
        "logWatermarks": watermarks,
    }


def save_auto_switch_state(auto_state: dict[str, Any]) -> bool:
    payload = {
        "version": 1,
        "lastAutoSwitchAtMs": max(0, int(auto_state.get("lastAutoSwitchAtMs") or 0)),
        "lastExhaustedNotifyAtMs": max(0, int(auto_state.get("lastExhaustedNotifyAtMs") or 0)),
        "exhausted": dict(list((auto_state.get("exhausted") or {}).items())[:MAX_ACCOUNTS]),
        "logWatermarks": dict(list((auto_state.get("logWatermarks") or {}).items())[:MAX_LOG_WATERMARKS]),
    }
    encoded = json.dumps(payload, indent=2) + "\n"
    path = auto_switch_state_file()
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


def parse_usage_payload(payload: dict[str, Any]) -> dict[str, Any] | None:
    if not isinstance(payload, dict):
        return None
    groups = (((payload.get("command") or {}).get("data") or {}).get("groups")) or []
    valid_groups = [g for g in groups if isinstance(g, dict)]
    if not valid_groups:
        return None

    gemini_groups = [
        g for g in valid_groups
        if "gemini" in f"{g.get('name') or ''} {g.get('displayName') or ''}".lower()
    ]
    group = gemini_groups[0] if gemini_groups else valid_groups[0]

    five_h = None
    five_reset = ""
    weekly = None
    weekly_reset = ""
    for bucket in group.get("buckets") or []:
        if not isinstance(bucket, dict) or bucket.get("disabled") is True:
            continue
        resets_at = valid_iso_time(bucket.get("reset_time") or bucket.get("resetTime"))
        rem = bucket.get("remaining_fraction")
        if rem is None:
            rem = bucket.get("remainingFraction")
        if rem is None:
            if not resets_at:
                continue
            pct = 0
        elif isinstance(rem, bool) or not isinstance(rem, (int, float)) or not math.isfinite(float(rem)):
            continue
        else:
            pct = clamp_pct(float(rem) * 100.0)
        if pct is None:
            continue

        window = str(bucket.get("window") or "").lower()
        bucket_id = str(bucket.get("id") or bucket.get("bucketId") or "").lower()
        bucket_name = f"{bucket.get('name') or ''} {bucket.get('displayName') or ''}".lower()
        if (window == "5h" or "5h" in bucket_id or "five" in bucket_name) and five_h is None:
            five_h = pct
            five_reset = resets_at
        elif (window == "weekly" or "weekly" in bucket_id or "week" in bucket_name) and weekly is None:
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


def expire_passed_quota(
    quota: dict[str, Any] | None,
    now_dt: datetime | None = None,
) -> dict[str, Any] | None:
    if quota is None:
        return None
    now = now_dt or datetime.now(timezone.utc)
    five_h = quota.get("fiveHourRemaining")
    five_reset = quota.get("fiveHourResetsAt") or ""
    weekly = quota.get("weeklyRemaining")
    weekly_reset = quota.get("weeklyResetsAt") or ""

    five_dt = parse_iso_dt(five_reset)
    if five_dt is not None and five_dt <= now:
        five_h = None
        five_reset = ""

    weekly_dt = parse_iso_dt(weekly_reset)
    if weekly_dt is not None and weekly_dt <= now:
        weekly = None
        weekly_reset = ""

    return {
        "fetchedAtMs": quota.get("fetchedAtMs", 0),
        "fiveHourRemaining": five_h,
        "fiveHourResetsAt": five_reset,
        "weeklyRemaining": weekly,
        "weeklyResetsAt": weekly_reset,
    }


def fetch_live_quota(sign_in_json: str | None = None) -> dict[str, Any] | None:
    if not shutil.which("agy"):
        return None
    try:
        if sign_in_json is None:
            proc = subprocess.run(
                ["agy", "usage", "--json"],
                capture_output=True,
                text=True,
                timeout=25,
                check=False,
            )
        else:
            with tempfile.TemporaryDirectory(prefix="agy-acct-probe-") as tmp:
                tmp_path = Path(tmp)
                no_browser = tmp_path / "bin"
                no_browser.mkdir(mode=0o700)
                os.symlink("/usr/bin/true", no_browser / "xdg-open")
                probe_home = tmp_path / "home"
                token_dir = probe_home / ".gemini" / "antigravity-cli"
                token_dir.mkdir(parents=True, mode=0o700)
                os.chmod(token_dir, 0o700)
                token_file = token_dir / "antigravity-oauth-token"
                fd = os.open(token_file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fd, "w", encoding="utf-8") as handle:
                    handle.write(sign_in_json)
                env = {
                    **os.environ,
                    "PATH": str(no_browser) + os.pathsep + os.environ.get("PATH", os.defpath),
                    "HOME": str(probe_home),
                    "DBUS_SESSION_BUS_ADDRESS": "disabled:",
                }
                proc = subprocess.run(
                    ["agy", "-p", "/usage", "--output-format", "json", "--log-file", "/dev/null", "--no-server"],
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                    env=env,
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
    return parse_usage_payload(payload)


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


def detect_session_remote_control(log_path: str, orig_argv: list[str]) -> bool:
    """Return True if a session enabled Remote Control via flag or /remote-control toggle."""
    if "--remote-control" in orig_argv:
        return True
    if not log_path:
        return False
    path = Path(log_path)
    try:
        st = path.stat()
        if not os.path.isfile(path):
            return False
        with path.open("rb") as handle:
            if st.st_size > MAX_RC_LOG_READ_BYTES:
                handle.seek(st.st_size - MAX_RC_LOG_READ_BYTES)
            chunk = handle.read(MAX_RC_LOG_READ_BYTES)
    except OSError:
        return False
    text = chunk.decode("utf-8", errors="ignore")
    matches = RC_TOGGLE_RE.findall(text)
    if not matches:
        return False
    return matches[-1] == "true"


def is_quota_exhausted_log_line(line: str) -> bool:
    """Return True only for glog warning/error lines indicating quota exhaustion."""
    return bool(GLOG_WARN_ERR_RE.match(line) and QUOTA_EXHAUSTED_RE.search(line))


def _read_log_tail_auth_email(path: Path, end_offset: int) -> str:
    if end_offset <= 0:
        return ""
    start = max(0, end_offset - MAX_LOG_READ_BYTES)
    try:
        with path.open("rb") as handle:
            handle.seek(start)
            chunk = handle.read(end_offset - start)
    except OSError:
        return ""
    matches = APPLY_AUTH_EMAIL_RE.findall(chunk.decode("utf-8", errors="ignore"))
    if not matches:
        return ""
    return normalize_email(matches[-1])


def _prune_log_watermarks(watermarks: dict[str, dict[str, int]], live_paths: list[str]) -> None:
    if len(watermarks) <= MAX_LOG_WATERMARKS:
        return
    live_set = set(live_paths)
    kept: dict[str, dict[str, int]] = {}
    for p in live_paths:
        if p in watermarks:
            kept[p] = watermarks[p]
    for p, val in reversed(list(watermarks.items())):
        if len(kept) >= MAX_LOG_WATERMARKS:
            break
        if p not in live_set:
            kept[p] = val
    watermarks.clear()
    watermarks.update(kept)


def advance_log_watermarks(sessions: list[dict[str, Any]], auto_state: dict[str, Any]) -> None:
    """Advance saved log watermarks for live sessions to EOF."""
    watermarks = auto_state.setdefault("logWatermarks", {})
    live_paths: list[str] = []
    seen: set[str] = set()
    for session in sessions:
        log_path = str(session.get("logPath") or "")
        if not log_path or log_path in seen:
            continue
        seen.add(log_path)
        live_paths.append(log_path)
        try:
            st = os.stat(log_path)
        except OSError:
            continue
        watermarks[log_path] = {"inode": int(st.st_ino), "offset": int(st.st_size)}
    _prune_log_watermarks(watermarks, live_paths)


def scan_session_logs_for_exhaustion(
    sessions: list[dict[str, Any]],
    active_email: str,
    auto_state: dict[str, Any],
) -> tuple[bool, str]:
    """Scan new bytes of live session logs for quota exhaustion errors."""
    active_norm = normalize_email(active_email)
    watermarks = auto_state.setdefault("logWatermarks", {})
    live_paths: list[str] = []
    seen: set[str] = set()
    exhausted_hit = False
    snippet = ""

    for session in sessions:
        log_path = str(session.get("logPath") or "")
        if not log_path or log_path in seen:
            continue
        seen.add(log_path)
        live_paths.append(log_path)

        path = Path(log_path)
        try:
            st = path.stat()
            if not path.is_file():
                continue
        except OSError:
            continue

        ino = int(st.st_ino)
        size = int(st.st_size)
        if log_path not in watermarks:
            watermarks[log_path] = {"inode": ino, "offset": size}
            continue

        prev = watermarks[log_path]
        prev_ino = int(prev.get("inode") or 0)
        prev_off = int(prev.get("offset") or 0)
        if prev_ino != ino or prev_off > size or prev_off < 0:
            start_off = max(0, size - MAX_LOG_READ_BYTES)
        else:
            start_off = prev_off

        if size <= start_off:
            watermarks[log_path] = {"inode": ino, "offset": size}
            continue

        read_off = (size - MAX_LOG_READ_BYTES) if (size - start_off > MAX_LOG_READ_BYTES) else start_off
        try:
            with path.open("rb") as handle:
                handle.seek(read_off)
                chunk = handle.read(MAX_LOG_READ_BYTES)
        except OSError:
            continue

        watermarks[log_path] = {"inode": ino, "offset": size}
        line_auth_email = _read_log_tail_auth_email(path, read_off) if read_off > 0 else ""

        for line in chunk.decode("utf-8", errors="ignore").splitlines():
            auth_match = APPLY_AUTH_EMAIL_RE.search(line)
            if auth_match:
                line_auth_email = normalize_email(auth_match.group(1))
                continue
            if not is_quota_exhausted_log_line(line):
                continue
            if active_norm and line_auth_email and line_auth_email != active_norm:
                continue
            if not exhausted_hit:
                exhausted_hit = True
                snippet = sanitize_text(line, 160)

    _prune_log_watermarks(watermarks, live_paths)
    return exhausted_hit, snippet


def quota_exhausted_until_ms(
    quota: dict[str, Any] | None,
    now_dt: datetime,
) -> tuple[bool, int]:
    """Return (True, until_ms) if any non-expired quota bucket is at 0%."""
    expired = expire_passed_quota(quota, now_dt)
    if not expired:
        return False, 0
    now_epoch_ms = int(now_dt.timestamp() * 1000)
    future_resets: list[int] = []
    zeroed = False
    for pct_key, reset_key in (
        ("fiveHourRemaining", "fiveHourResetsAt"),
        ("weeklyRemaining", "weeklyResetsAt"),
    ):
        pct = expired.get(pct_key)
        if pct is not None and pct <= AUTO_SWITCH_THRESHOLD_PCT:
            zeroed = True
            dt = parse_iso_dt(expired.get(reset_key))
            if dt is not None and dt > now_dt:
                future_resets.append(int(dt.timestamp() * 1000))
    if not zeroed:
        return False, 0
    until_ms = min(future_resets) if future_resets else (now_epoch_ms + LOG_EXHAUSTED_BACKOFF_MS)
    return True, until_ms


def _earliest_future_reset_ms(quota: dict[str, Any] | None, now_dt: datetime) -> int:
    expired = expire_passed_quota(quota, now_dt)
    if not expired:
        return 0
    future_resets: list[int] = []
    for reset_key in ("fiveHourResetsAt", "weeklyResetsAt"):
        dt = parse_iso_dt(expired.get(reset_key))
        if dt is not None and dt > now_dt:
            future_resets.append(int(dt.timestamp() * 1000))
    return min(future_resets) if future_resets else 0


def rank_rotation_candidates(
    state: dict[str, Any],
    active_email: str,
    auto_state: dict[str, Any],
    now_ms_val: int,
    now_dt: datetime,
) -> list[str]:
    """Rank eligible rotation target emails in priority + round-robin order."""
    accounts = state.get("accounts") or []
    if len(accounts) < 2:
        return []
    emails = [a["email"] for a in accounts]
    if active_email in emails:
        start_idx = (emails.index(active_email) + 1) % len(accounts)
        ordered = [accounts[(start_idx + offset) % len(accounts)] for offset in range(len(accounts))]
    else:
        ordered = list(accounts)

    exhausted_map = auto_state.get("exhausted") or {}
    scored: list[tuple[tuple[int, int, int], str]] = []
    for rr_idx, acct in enumerate(ordered):
        email = acct["email"]
        if email == active_email:
            continue
        ex_entry = exhausted_map.get(email)
        if isinstance(ex_entry, dict) and int(ex_entry.get("untilMs") or 0) > now_ms_val:
            continue
        merged = merge_quota(acct.get("quota"), read_omarchy_cached_quota(email))
        effective = expire_passed_quota(merged, now_dt)
        values: list[int] = []
        if effective is not None:
            for pct_key in ("fiveHourRemaining", "weeklyRemaining"):
                val = effective.get(pct_key)
                if val is not None:
                    values.append(int(val))
        if any(v <= AUTO_SWITCH_THRESHOLD_PCT for v in values):
            continue
        if values:
            min_rem = min(values)
            key = (0, -min_rem, rr_idx)
        else:
            key = (1, 0, rr_idx)
        scored.append((key, email))

    scored.sort(key=lambda item: item[0])
    return [email for _, email in scored]


def choose_rotation_target(
    state: dict[str, Any],
    active_email: str,
    auto_state: dict[str, Any],
    now_ms_val: int,
    now_dt: datetime,
) -> str:
    """Return the highest-ranked eligible rotation target email, or ''."""
    candidates = rank_rotation_candidates(state, active_email, auto_state, now_ms_val, now_dt)
    return candidates[0] if candidates else ""


def sync_remote_control_daemon() -> bool:
    """Restart an active Remote Control daemon so it picks up the new account."""
    try:
        if shutil.which("systemctl"):
            check = subprocess.run(
                ["systemctl", "--user", "is-active", "--quiet", RC_DAEMON_UNIT],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if check.returncode == 0:
                restart = subprocess.run(
                    ["systemctl", "--user", "restart", RC_DAEMON_UNIT],
                    capture_output=True,
                    text=True,
                    timeout=15,
                    check=False,
                )
                ok = restart.returncode == 0
                log_restart_event(f"remote-control systemd restart unit={RC_DAEMON_UNIT} ok={ok}")
                return ok

        if shutil.which("agy"):
            status = subprocess.run(
                ["agy", "remote-control", "status"],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            stdout = status.stdout or ""
            if status.returncode != 0 or not RC_DAEMON_ACTIVE_RE.search(stdout):
                return False
            name_match = RC_DAEMON_NAME_RE.search(stdout)
            instance_name = ""
            if name_match:
                candidate = sanitize_text(name_match.group(1), 64)
                if candidate and not candidate.startswith("-"):
                    instance_name = candidate
            stop = subprocess.run(
                ["agy", "remote-control", "stop"],
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
            )
            if stop.returncode != 0:
                log_restart_event(f"remote-control cli stop failed rc={stop.returncode}")
                return False
            start_cmd = ["agy", "remote-control", "start"]
            if instance_name:
                start_cmd.extend(["--name", instance_name])
            start = subprocess.run(
                start_cmd,
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
            )
            ok = start.returncode == 0
            log_restart_event(f"remote-control cli restart name={instance_name or 'default'} ok={ok}")
            return ok
    except (OSError, subprocess.TimeoutExpired) as exc:
        log_restart_event(f"remote-control daemon sync error: {exc}")
    return False


def build_resume_argv(
    orig_argv: list[str],
    conversation_id: str,
    remote_control: bool = False,
) -> list[str]:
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

    if remote_control and "--remote-control" not in result:
        result.append("--remote-control")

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


def discover_interactive_agy_sessions(
    proc_root: Path = Path("/proc"),
    sync_remote_control: bool = False,
) -> list[dict[str, Any]]:
    """Find live interactive agy TUI processes with their cwd, conversation ID, and log path."""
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

        log_path = ""
        for fd_name in ("1", "2"):
            try:
                target = os.readlink(entry / "fd" / fd_name)
            except OSError:
                continue
            if target.endswith(".log") and "/log/" in target:
                log_path = target
                break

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
        remote_control = detect_session_remote_control(log_path, argv)
        sessions.append({
            "pid": pid,
            "cwd": cwd,
            "conversationId": chosen_id,
            "logPath": log_path,
            "remoteControl": remote_control,
            "resumeArgv": build_resume_argv(
                argv,
                chosen_id,
                remote_control=(sync_remote_control and remote_control),
            ),
        })

    sessions.sort(key=lambda s: s["pid"])
    return sessions


SHELL_NAMES = frozenset({"sh", "bash", "zsh", "fish", "dash", "ksh", "ash", "mksh"})
MUX_NAMES = frozenset({"tmux", "tmux: server", "tmux: client", "screen", "zellij"})
GATE_SCRIPT = (
    'gate="$1"; shift; n=0; '
    'while [ "$n" -lt 500 ]; do '
    'state=""; '
    'if [ -r "$gate" ]; then IFS= read -r state < "$gate" 2>/dev/null || state=""; fi; '
    'case "$state" in go) break ;; abort) rm -f "$gate" 2>/dev/null || true; exit 0 ;; esac; '
    'sleep 0.02; n=$((n + 1)); '
    'done; '
    'rm -f "$gate" 2>/dev/null || true; '
    'exec "$@"'
)


def read_proc_stat(pid: int, proc_root: Path = Path("/proc")) -> tuple[str, int, str] | None:
    """Return (comm, ppid, state) from /proc/<pid>/stat, or None if unavailable."""
    try:
        raw = (proc_root / str(pid) / "stat").read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return None
    lparen = raw.find("(")
    rparen = raw.rfind(")")
    if lparen == -1 or rparen == -1 or rparen <= lparen:
        return None
    comm = raw[lparen + 1 : rparen]
    fields = raw[rparen + 2 :].split()
    if len(fields) < 2:
        return None
    try:
        ppid = int(fields[1])
    except ValueError:
        return None
    return comm, ppid, fields[0]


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


def proc_ancestors(pid: int, proc_root: Path = Path("/proc")) -> list[tuple[int, str]]:
    """Return [(pid, comm), ...] walking upward from pid toward init."""
    chain: list[tuple[int, str]] = []
    seen: set[int] = set()
    cur = pid
    while cur > 1 and cur not in seen and len(chain) < 32:
        seen.add(cur)
        info = read_proc_stat(cur, proc_root)
        if info is None:
            break
        comm, ppid, _ = info
        chain.append((cur, comm))
        if ppid <= 1 or ppid == cur:
            break
        cur = ppid
    return chain


def proc_has_other_children(parent_pid: int, exclude_pid: int = 0, proc_root: Path = Path("/proc")) -> bool:
    """Return True if parent_pid has any live non-zombie child other than exclude_pid."""
    try:
        entries = list(proc_root.iterdir())
    except OSError:
        return True
    for entry in entries:
        if not entry.name.isdigit():
            continue
        child_pid = int(entry.name)
        if child_pid == exclude_pid:
            continue
        info = read_proc_stat(child_pid, proc_root)
        if info is None:
            continue
        _, ppid, state = info
        if ppid == parent_pid and state != "Z":
            return True
    return False


def is_non_interactive_sh_c(pid: int, proc_root: Path = Path("/proc")) -> bool:
    try:
        raw_cmd = (proc_root / str(pid) / "cmdline").read_bytes()
    except OSError:
        return False
    argv = [part.decode("utf-8", errors="ignore") for part in raw_cmd.split(b"\x00") if part]
    return any(arg == "-c" or (arg.startswith("-") and not arg.startswith("--") and "c" in arg[1:]) for arg in argv[1:])


def match_session_window(
    pid: int,
    clients: list[dict[str, Any]],
    proc_root: Path = Path("/proc"),
    claimed_addrs: set[str] | None = None,
) -> tuple[dict[str, Any] | None, int | None]:
    """Match an agy PID to its Hyprland client window and optional sole-child shell PID.

    Returns (client, close_shell_pid). Returns (None, None) when no unique Hyprland
    window matches or closing the host window could destroy a multiplexer/sibling job.
    """
    if not clients:
        return None, None
    claimed = claimed_addrs or set()
    by_pid: dict[int, list[dict[str, Any]]] = {}
    for client in clients:
        if not isinstance(client, dict):
            continue
        addr = str(client.get("address") or "")
        cpid = int(client.get("pid") or 0)
        if not addr or addr in claimed or cpid <= 0:
            continue
        by_pid.setdefault(cpid, []).append(client)

    ancestors = proc_ancestors(pid, proc_root)
    if len(ancestors) < 2:
        return None, None

    for idx in range(1, len(ancestors)):
        anc_pid, _ = ancestors[idx]
        matches = by_pid.get(anc_pid)
        if not matches:
            continue

        if len(matches) == 1:
            client = matches[0]
        else:
            title_matches = [c for c in matches if "antigravity" in str(c.get("title") or "").lower()]
            if len(title_matches) != 1:
                return None, None
            client = title_matches[0]

        middle = ancestors[1:idx]
        if not middle:
            return client, None

        for pos, (m_pid, m_comm) in enumerate(middle, start=1):
            if m_comm in MUX_NAMES or m_comm not in (SHELL_NAMES | {"env", "agyd"}):
                return None, None
            child_below = ancestors[pos - 1][0]
            if proc_has_other_children(m_pid, exclude_pid=child_below, proc_root=proc_root):
                return None, None

        top_middle_pid = middle[-1][0]
        if proc_has_other_children(anc_pid, exclude_pid=top_middle_pid, proc_root=proc_root):
            return None, None

        if all(is_non_interactive_sh_c(m_pid, proc_root) for m_pid, m_comm in middle if m_comm in SHELL_NAMES):
            return client, None
        return client, top_middle_pid

    return None, None


def lua_quote(value: str) -> str:
    escaped = str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "")
    return f'"{escaped}"'


def hypr_json(subcmd: str) -> Any:
    if not shutil.which("hyprctl"):
        return None
    try:
        res = subprocess.run(
            ["hyprctl", subcmd, "-j"],
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        )
        if res.returncode == 0 and res.stdout.strip():
            return json.loads(res.stdout)
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass
    return None


def hypr_dispatch(lua_expr: str) -> bool:
    if not shutil.which("hyprctl"):
        return False
    try:
        res = subprocess.run(
            ["hyprctl", "dispatch", lua_expr],
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        )
        return res.returncode == 0 and res.stdout.strip() == "ok"
    except (OSError, subprocess.TimeoutExpired):
        return False


def workspace_target(client: dict[str, Any]) -> str:
    ws = client.get("workspace")
    if not isinstance(ws, dict):
        return ""
    name = str(ws.get("name") or "")
    if ws.get("type") == "special" or name.startswith("special:"):
        return name
    wid = ws.get("id")
    if isinstance(wid, int) and wid > 0:
        return str(wid)
    return name


def active_workspace_target(monitors: Any) -> str:
    if not isinstance(monitors, list):
        return ""
    for focused_only in (True, False):
        for mon in monitors:
            if not isinstance(mon, dict):
                continue
            if focused_only and not mon.get("focused"):
                continue
            ws = mon.get("activeWorkspace") or {}
            wid = ws.get("id")
            if isinstance(wid, int) and wid > 0:
                return str(wid)
            name = str(ws.get("name") or "")
            if name:
                return name
    return ""


def proc_tree_contains_token(root_pid: int, token_bytes: bytes, proc_root: Path = Path("/proc")) -> bool:
    """Return True if root_pid or any descendant process has token_bytes in cmdline."""
    if root_pid <= 0:
        return False
    try:
        entries = list(proc_root.iterdir())
    except OSError:
        return False

    children_of: dict[int, list[int]] = {}
    for entry in entries:
        if not entry.name.isdigit():
            continue
        p = int(entry.name)
        info = read_proc_stat(p, proc_root)
        if info is not None:
            children_of.setdefault(info[1], []).append(p)

    queue = [root_pid]
    seen: set[int] = set()
    while queue:
        cur = queue.pop(0)
        if cur in seen:
            continue
        seen.add(cur)
        try:
            raw_cmd = (proc_root / str(cur) / "cmdline").read_bytes()
            if token_bytes in raw_cmd:
                return True
        except OSError:
            pass
        queue.extend(children_of.get(cur, ()))
    return False


def wait_for_new_window(
    before_addrs: set[str],
    gate_file: Path,
    app_id: str,
    timeout: float = 3.0,
) -> dict[str, Any] | None:
    token_bytes = str(gate_file).encode("utf-8", errors="ignore")
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        clients = hypr_json("clients")
        if isinstance(clients, list):
            new_clients = [
                c for c in clients
                if isinstance(c, dict)
                and c.get("address")
                and c.get("mapped", True)
                and str(c["address"]) not in before_addrs
            ]
            for client in new_clients:
                if proc_tree_contains_token(int(client.get("pid") or 0), token_bytes):
                    return client
            class_matches = [
                c for c in new_clients
                if c.get("class") == app_id or c.get("initialClass") == app_id
            ]
            if len(class_matches) == 1:
                return class_matches[0]
        time.sleep(0.025)
    return None


def wait_for_window_gone(addr: str, timeout: float = 1.5) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        clients = hypr_json("clients")
        if isinstance(clients, list):
            if not any(isinstance(c, dict) and c.get("address") == addr for c in clients):
                return True
        time.sleep(0.025)
    return False


def wait_for_window_workspace(addr: str, target_ws: str, timeout: float = 0.6) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        clients = hypr_json("clients")
        if isinstance(clients, list):
            for c in clients:
                if isinstance(c, dict) and c.get("address") == addr and workspace_target(c) == target_ws:
                    return True
        time.sleep(0.02)
    return False


def focus_window(addr: str) -> bool:
    return hypr_dispatch(f"hl.dsp.focus({{ window = {lua_quote('address:' + addr)} }})")


def swap_windows(addr_a: str, addr_b: str) -> bool:
    return hypr_dispatch(
        f"hl.dsp.window.swap({{ window = {lua_quote('address:' + addr_a)}, target = {lua_quote('address:' + addr_b)} }})"
    )


def move_window_to_workspace_silent(addr: str, ws: str) -> bool:
    return hypr_dispatch(
        f"hl.dsp.window.move({{ workspace = {lua_quote(ws)}, follow = false, window = {lua_quote('address:' + addr)} }})"
    )


def set_window_floating(addr: str, floating: bool) -> bool:
    action = "on" if floating else "off"
    return hypr_dispatch(
        f"hl.dsp.window.float({{ action = {lua_quote(action)}, window = {lua_quote('address:' + addr)} }})"
    )


def set_window_geometry(addr: str, x: int, y: int, w: int, h: int) -> None:
    target = lua_quote("address:" + addr)
    hypr_dispatch(f"hl.dsp.window.resize({{ window = {target}, x = {int(w)}, y = {int(h)}, relative = false }})")
    hypr_dispatch(f"hl.dsp.window.move({{ window = {target}, x = {int(x)}, y = {int(y)}, relative = false }})")


def set_window_fullscreen(addr: str, fs_bits: int, enable: bool) -> None:
    target = lua_quote("address:" + addr)
    action = "set" if enable else "unset"
    modes = ("maximized", "fullscreen") if enable else ("fullscreen", "maximized")
    for mode in modes:
        bit = 1 if mode == "maximized" else 2
        if fs_bits & bit:
            hypr_dispatch(
                f"hl.dsp.window.fullscreen({{ window = {target}, mode = {lua_quote(mode)}, action = {lua_quote(action)} }})"
            )


def close_window(addr: str) -> bool:
    return hypr_dispatch(f"hl.dsp.window.close({{ window = {lua_quote('address:' + addr)} }})")


def pin_window(addr: str) -> bool:
    return hypr_dispatch(f"hl.dsp.window.pin({{ window = {lua_quote('address:' + addr)} }})")


def launch_resumed_session(
    session: dict[str, Any],
    gate_file: Path | None = None,
    app_id: str = "org.omarchy.agy",
) -> bool:
    cwd = str(session.get("cwd") or Path.home())
    if not os.path.isdir(cwd):
        cwd = str(Path.home())
    resume_argv = [str(x) for x in (session.get("resumeArgv") or ["agy", "--continue"])]
    inner_argv = (
        ["sh", "-c", GATE_SCRIPT, "_", str(gate_file), *resume_argv]
        if gate_file is not None
        else resume_argv
    )
    launcher = shutil.which("omarchy-launch-tui")
    if launcher:
        cmd = [launcher, f"--app-id={app_id}", "--title=◆ Antigravity", *inner_argv]
    else:
        term = shutil.which("xdg-terminal-exec")
        if not term:
            return False
        cmd = [term, f"--app-id={app_id}", f"--dir={cwd}", "--", *inner_argv]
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


def pid_exited(pid: int, proc_root: Path = Path("/proc")) -> bool:
    info = read_proc_stat(pid, proc_root)
    if info is None:
        return True
    return info[2] == "Z"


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


def prune_stale_gate_files() -> None:
    sdir = state_dir()
    if not sdir.is_dir():
        return
    cutoff = time.time() - 120.0
    try:
        for item in sdir.glob(".restart-gate-*"):
            try:
                if item.stat().st_mtime < cutoff:
                    item.unlink(missing_ok=True)
            except OSError:
                pass
    except OSError:
        pass


def make_restart_gate() -> Path:
    sdir = state_dir()
    sdir.mkdir(parents=True, exist_ok=True)
    os.chmod(sdir, 0o700)
    fd, gate_tmp = tempfile.mkstemp(prefix=".restart-gate-", dir=str(sdir))
    os.close(fd)
    gate_file = Path(gate_tmp)
    atomic_write_private(gate_file, "wait\n")
    return gate_file


def restart_session_preserving_layout(
    session: dict[str, Any],
    old_win: dict[str, Any],
    close_shell_pid: int | None,
    active_ws: str,
) -> tuple[bool, str, bool]:
    """Replace old_win in-place in Hyprland before old_win closes, keeping exact slot/layout.

    Returns (restarted_ok, new_addr, busy_still_running).
    """
    pid = int(session.get("pid") or 0)
    old_addr = str(old_win["address"])
    old_ws = workspace_target(old_win)
    old_floating = bool(old_win.get("floating"))
    old_fullscreen = int(old_win.get("fullscreen") or 0)
    old_pinned = bool(old_win.get("pinned"))
    old_at = old_win.get("at") if isinstance(old_win.get("at"), list) and len(old_win.get("at")) >= 2 else [0, 0]
    old_size = old_win.get("size") if isinstance(old_win.get("size"), list) and len(old_win.get("size")) >= 2 else [0, 0]
    old_class = str(old_win.get("class") or "")
    app_id = old_class if old_class in ("org.omarchy.agy", "org.omarchy.agent") else "org.omarchy.agy"

    snapshot_clients = hypr_json("clients") or []
    other_fs: list[tuple[str, int]] = []
    if isinstance(snapshot_clients, list):
        for c in snapshot_clients:
            if not isinstance(c, dict):
                continue
            c_addr = str(c.get("address") or "")
            c_fs = int(c.get("fullscreen") or 0)
            if c_addr and c_addr != old_addr and c_fs != 0 and workspace_target(c) == old_ws:
                other_fs.append((c_addr, c_fs))

    gate_file = make_restart_gate()
    before_addrs = {
        str(c["address"]) for c in snapshot_clients
        if isinstance(c, dict) and c.get("address")
    }

    if not old_floating and old_ws and old_ws == active_ws:
        if old_fullscreen != 0:
            set_window_fullscreen(old_addr, old_fullscreen, enable=False)
        focus_window(old_addr)

    if not launch_resumed_session(session, gate_file=gate_file, app_id=app_id):
        gate_file.unlink(missing_ok=True)
        log_restart_event(f"relaunch pid={pid} addr={old_addr} ok=False (launch failed)")
        return False, "", False

    new_win = wait_for_new_window(before_addrs, gate_file, app_id)
    if new_win is None:
        # Hyprland did not report the new window in time; fall back to terminating and releasing gate.
        exited = terminate_session_pid(pid)
        if exited:
            if close_shell_pid is not None and not proc_has_other_children(close_shell_pid, exclude_pid=pid):
                close_window(old_addr)
            atomic_write_private(gate_file, "go\n")
            log_restart_event(f"relaunch pid={pid} addr={old_addr}->unknown ws={old_ws} ok=True (window wait fallback)")
            return True, "", False
        atomic_write_private(gate_file, "abort\n")
        if old_fullscreen != 0:
            set_window_fullscreen(old_addr, old_fullscreen, enable=True)
        busy = pid_matches_agy(pid) and not pid_exited(pid)
        return False, "", busy

    new_addr = str(new_win["address"])
    new_ws = workspace_target(new_win)
    if old_ws and new_ws != old_ws:
        move_window_to_workspace_silent(new_addr, old_ws)
        wait_for_window_workspace(new_addr, old_ws)

    swapped = False
    if old_floating:
        if not new_win.get("floating"):
            set_window_floating(new_addr, True)
        if old_size[0] > 0 and old_size[1] > 0:
            set_window_geometry(new_addr, int(old_at[0]), int(old_at[1]), int(old_size[0]), int(old_size[1]))
        if old_pinned:
            pin_window(new_addr)
    else:
        if new_win.get("floating"):
            set_window_floating(new_addr, False)
        if old_fullscreen != 0 and old_ws != active_ws:
            set_window_fullscreen(old_addr, old_fullscreen, enable=False)
        swapped = swap_windows(new_addr, old_addr)

    if not terminate_session_pid(pid):
        atomic_write_private(gate_file, "abort\n")
        if not old_floating and swapped:
            swap_windows(old_addr, new_addr)
        close_window(new_addr)
        if old_fullscreen != 0:
            set_window_fullscreen(old_addr, old_fullscreen, enable=True)
        busy = pid_matches_agy(pid) and not pid_exited(pid)
        return False, "", busy

    if close_shell_pid is not None:
        if not proc_has_other_children(close_shell_pid, exclude_pid=pid):
            close_window(old_addr)
            wait_for_window_gone(old_addr)
        else:
            # A background child appeared under the shell while stopping agy; keep old_win in its slot.
            if not old_floating and swapped:
                swap_windows(old_addr, new_addr)
    else:
        wait_for_window_gone(old_addr)
    atomic_write_private(gate_file, "go\n")

    if old_fullscreen != 0:
        set_window_fullscreen(new_addr, old_fullscreen, enable=True)

    if other_fs:
        post_clients = hypr_json("clients") or []
        if isinstance(post_clients, list):
            fs_now = {str(c.get("address") or ""): int(c.get("fullscreen") or 0) for c in post_clients if isinstance(c, dict)}
            for c_addr, orig_fs in other_fs:
                if c_addr in fs_now and fs_now[c_addr] != orig_fs:
                    set_window_fullscreen(c_addr, orig_fs, enable=True)

    log_restart_event(
        f"relaunch pid={pid} conv={session.get('conversationId') or 'continue'} "
        f"addr={old_addr}->{new_addr} ws={old_ws} swapped={swapped} ok=True"
    )
    return True, new_addr, False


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

    prune_stale_gate_files()
    clients = hypr_json("clients")
    clients_list = clients if isinstance(clients, list) else []
    active_win = hypr_json("activewindow")
    orig_active_addr = str(active_win.get("address") or "") if isinstance(active_win, dict) else ""
    active_ws = active_workspace_target(hypr_json("monitors"))
    target_focus_addr = orig_active_addr
    claimed_addrs: set[str] = set()

    still_running = []
    for session in sessions[:16]:
        if not isinstance(session, dict):
            continue
        pid = int(session.get("pid") or 0)
        if pid <= 0:
            continue

        old_win, close_shell_pid = match_session_window(pid, clients_list, claimed_addrs=claimed_addrs)
        if old_win is not None:
            old_addr = str(old_win["address"])
            claimed_addrs.add(old_addr)
            ok, new_addr, busy = restart_session_preserving_layout(session, old_win, close_shell_pid, active_ws)
            if ok and new_addr and target_focus_addr == old_addr:
                target_focus_addr = new_addr
            if busy:
                still_running.append(pid)
            continue

        if not terminate_session_pid(pid):
            if pid_matches_agy(pid) and not pid_exited(pid):
                still_running.append(pid)
            continue

        time.sleep(0.15)
        launched = launch_resumed_session(session)
        log_restart_event(f"relaunch pid={pid} conv={session.get('conversationId') or 'continue'} ok={launched}")

    if target_focus_addr and clients_list:
        post_clients = hypr_json("clients")
        if isinstance(post_clients, list):
            for c in post_clients:
                if isinstance(c, dict) and c.get("address") == target_focus_addr:
                    if not active_ws or workspace_target(c) == active_ws:
                        focus_window(target_focus_addr)
                    break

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
    auto_switched: bool = False,
    switch_reason: str = "",
    switched_from: str = "",
    all_exhausted: bool = False,
) -> dict[str, Any]:
    rows = []
    for acct in state["accounts"]:
        email = acct["email"]
        quota = expire_passed_quota(merge_quota(acct.get("quota"), read_omarchy_cached_quota(email)))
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
        "autoSwitched": auto_switched,
        "switchReason": switch_reason,
        "switchedFrom": switched_from,
        "allExhausted": all_exhausted,
        "accounts": rows,
    }


def cmd_status(refresh: bool, with_sessions: bool = False) -> int:
    state = load_state()
    try:
        active_email, keyring_ok = snapshot_active_into_vault(state)
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, "", False, str(exc))))
        return 1

    if refresh:
        probes: list[tuple[str, str | None]] = []
        for acct in state["accounts"]:
            email = acct["email"]
            if active_email and email == active_email:
                probes.append((email, None))
                continue
            try:
                cred = read_vault_credential(email)
            except KeyringError:
                cred = None
            if cred and cred.strip():
                probes.append((email, cred))
        if probes:
            with ThreadPoolExecutor(max_workers=3) as executor:
                futures = {
                    email: executor.submit(fetch_live_quota, sign_in_json)
                    for email, sign_in_json in probes
                }
                for email, future in futures.items():
                    try:
                        live = future.result()
                    except Exception:
                        live = None
                    if live:
                        acct = find_account(state, email)
                        if acct is not None:
                            acct["quota"] = live
        if active_email:
            trigger_omarchy_usage_refresh()

    save_state(state)
    print(json.dumps(build_status_response(state, active_email, keyring_ok, with_sessions=with_sessions)))
    return 0


def cmd_switch(
    target: str,
    notify: bool,
    auto_resume: bool = False,
    defer_worker: bool = False,
    sync_rc: bool = True,
) -> int:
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
        if sync_rc:
            sync_remote_control_daemon()
        sessions = discover_interactive_agy_sessions(sync_remote_control=sync_rc) if auto_resume else []
        if sessions or auto_switch_state_file().is_file():
            wm_sessions = (
                sessions
                if auto_resume
                else discover_interactive_agy_sessions(sync_remote_control=False)
            )
            auto_state = load_auto_switch_state()
            advance_log_watermarks(wm_sessions, auto_state)
            save_auto_switch_state(auto_state)
        log_restart_event(
            f"switch {active_email or 'none'} -> {target_email} auto_resume={auto_resume} defer={defer_worker} sync_rc={sync_rc} sessions={[s['pid'] for s in sessions]}"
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


def cmd_auto_check(
    refresh_active: bool = False,
    notify: bool = False,
    auto_resume: bool = False,
    defer_worker: bool = False,
    sync_rc: bool = True,
) -> int:
    state = load_state()
    try:
        active_email, keyring_ok = snapshot_active_into_vault(state)
    except KeyringError as exc:
        print(json.dumps(build_status_response(state, "", False, str(exc))))
        return 1

    if not keyring_ok or not active_email or len(state["accounts"]) < 2:
        print(json.dumps(build_status_response(state, active_email, keyring_ok)))
        return 0

    now_dt = datetime.now(timezone.utc)
    now_ms_val = int(now_dt.timestamp() * 1000)
    auto_state = load_auto_switch_state()
    auto_state["exhausted"] = {
        email: entry
        for email, entry in (auto_state.get("exhausted") or {}).items()
        if int(entry.get("untilMs") or 0) > now_ms_val
    }

    sessions = discover_interactive_agy_sessions(sync_remote_control=sync_rc)
    log_exhausted, log_snippet = scan_session_logs_for_exhaustion(sessions, active_email, auto_state)

    active_acct = find_account(state, active_email)
    if refresh_active and active_acct is not None:
        live = fetch_live_quota(None)
        if live:
            active_acct["quota"] = live
            save_state(state)

    active_quota = merge_quota(
        active_acct.get("quota") if active_acct is not None else None,
        read_omarchy_cached_quota(active_email),
    )
    quota_zero, quota_until = quota_exhausted_until_ms(active_quota, now_dt)
    if quota_zero:
        reason = "quota_zero"
        until_ms = quota_until
    elif log_exhausted:
        reason = "log_exhausted"
        future_reset = _earliest_future_reset_ms(active_quota, now_dt)
        until_ms = future_reset if future_reset > now_ms_val else (now_ms_val + LOG_EXHAUSTED_BACKOFF_MS)
    else:
        active_ex = auto_state["exhausted"].get(active_email)
        if (
            isinstance(active_ex, dict)
            and int(active_ex.get("untilMs") or 0) > now_ms_val
            and not rank_rotation_candidates(state, active_email, auto_state, now_ms_val, now_dt)
        ):
            save_auto_switch_state(auto_state)
            print(json.dumps(build_status_response(
                state,
                active_email,
                True,
                auto_switched=False,
                switch_reason="all_exhausted",
                all_exhausted=True,
            )))
            return 0
        save_auto_switch_state(auto_state)
        print(json.dumps(build_status_response(state, active_email, True)))
        return 0

    auto_state["exhausted"][active_email] = {
        "reason": reason,
        "markedAtMs": now_ms_val,
        "untilMs": until_ms,
    }

    last_switch = int(auto_state.get("lastAutoSwitchAtMs") or 0)
    if last_switch > 0 and (now_ms_val - last_switch) < AUTO_SWITCH_COOLDOWN_MS:
        save_auto_switch_state(auto_state)
        print(json.dumps(build_status_response(state, active_email, True, switch_reason="cooldown")))
        return 0

    target_email = ""
    target_cred: str | None = None
    for candidate in rank_rotation_candidates(state, active_email, auto_state, now_ms_val, now_dt):
        try:
            cred = read_vault_credential(candidate)
        except KeyringError:
            cred = None
        if cred and parse_credential_metadata(cred):
            target_email = candidate
            target_cred = cred
            break

    if target_email and target_cred:
        target_acct = find_account(state, target_email)
        try:
            write_active_credential(target_cred)
            if target_acct is not None:
                target_acct["lastUsedAtMs"] = now_ms_val
            save_state(state)
        except KeyringError as exc:
            save_auto_switch_state(auto_state)
            print(json.dumps(build_status_response(state, active_email, False, str(exc))))
            return 1

        auto_state["lastAutoSwitchAtMs"] = now_ms_val
        auto_state["exhausted"].pop(target_email, None)
        advance_log_watermarks(sessions, auto_state)
        save_auto_switch_state(auto_state)

        trigger_omarchy_usage_refresh()
        if sync_rc:
            sync_remote_control_daemon()

        pending_restart = False
        active_sessions = sessions if auto_resume else []
        if active_sessions:
            if defer_worker:
                atomic_write_private(pending_restart_file(), json.dumps(active_sessions))
                pending_restart = True
            else:
                spawn_restart_worker(active_sessions)

        log_restart_event(
            f"auto-switch {active_email} -> {target_email} reason={reason} "
            f"snippet={log_snippet!r} auto_resume={auto_resume} defer={defer_worker} "
            f"sync_rc={sync_rc} sessions={[s['pid'] for s in active_sessions]}"
        )
        if notify:
            label = target_acct["label"] if target_acct is not None else default_label_for_email(target_email)
            reason_text = "0% quota" if reason == "quota_zero" else "limit error"
            if active_sessions:
                noun = "session" if len(active_sessions) == 1 else "sessions"
                send_notification(
                    "Antigravity",
                    f"Auto-switched to {label} ({reason_text}; resuming {len(active_sessions)} {noun})",
                )
            else:
                send_notification("Antigravity", f"Auto-switched to {label} ({reason_text})")

        print(json.dumps(build_status_response(
            state,
            target_email,
            True,
            pending_restart=pending_restart,
            auto_switched=True,
            switch_reason=reason,
            switched_from=active_email,
            all_exhausted=False,
        )))
        return 0

    # No eligible candidate left.
    last_notify = int(auto_state.get("lastExhaustedNotifyAtMs") or 0)
    if notify and (last_notify == 0 or (now_ms_val - last_notify) >= ALL_EXHAUSTED_NOTIFY_COOLDOWN_MS):
        reset_candidates = [
            int(entry.get("untilMs") or 0)
            for entry in auto_state["exhausted"].values()
            if int(entry.get("untilMs") or 0) > now_ms_val
        ]
        if reset_candidates:
            earliest_ms = min(reset_candidates)
            mins = max(1, round((earliest_ms - now_ms_val) / 60_000))
            hint = f" (next check in ~{mins}m)" if mins < 120 else f" (next check in ~{round(mins / 60)}h)"
        else:
            hint = ""
        send_notification("Antigravity", f"All saved Antigravity accounts are exhausted{hint}")
        auto_state["lastExhaustedNotifyAtMs"] = now_ms_val

    save_auto_switch_state(auto_state)
    print(json.dumps(build_status_response(
        state,
        active_email,
        True,
        auto_switched=False,
        switch_reason="all_exhausted",
        all_exhausted=True,
    )))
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
    if sys.stdin.isatty() and sys.stdout.isatty() and login_exit != 130:
        try:
            input("\nPress Enter to close...")
        except (EOFError, KeyboardInterrupt):
            pass
    return 1 if login_exit == 0 else login_exit


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Manage multiple Antigravity (agy) accounts.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_status = sub.add_parser("status", help="Show active and saved accounts as JSON")
    p_status.add_argument("--refresh", action="store_true", help="Fetch live quota for all saved accounts")
    p_status.add_argument("--with-sessions", action="store_true", help="Count running interactive agy sessions")

    p_switch = sub.add_parser("switch", help="Switch active account by email or 'next'")
    p_switch.add_argument("target", help="Account email or 'next'")
    p_switch.add_argument("--notify", action="store_true", help="Send desktop notification on switch")
    p_switch.add_argument("--auto-resume", dest="auto_resume", action="store_true", default=None, help="Restart and resume open agy sessions")
    p_switch.add_argument("--no-auto-resume", dest="auto_resume", action="store_false", help="Do not restart open agy sessions")
    p_switch.add_argument("--defer-worker", action="store_true", help="Write pending-restart.json for external worker launch")
    p_switch.add_argument("--sync-rc", dest="sync_rc", action="store_true", default=None, help="Sync Remote Control on switch")
    p_switch.add_argument("--no-sync-rc", dest="sync_rc", action="store_false", help="Do not sync Remote Control on switch")

    p_auto = sub.add_parser("auto-check", help="Check active account exhaustion and auto-switch if eligible")
    p_auto.add_argument("--refresh-active", action="store_true", help="Fetch live quota for the active account first")
    p_auto.add_argument("--notify", action="store_true", help="Send desktop notification on auto-switch or all-exhausted")
    p_auto.add_argument("--auto-resume", dest="auto_resume", action="store_true", default=None, help="Restart and resume open agy sessions")
    p_auto.add_argument("--no-auto-resume", dest="auto_resume", action="store_false", help="Do not restart open agy sessions")
    p_auto.add_argument("--defer-worker", action="store_true", help="Write pending-restart.json for external worker launch")
    p_auto.add_argument("--sync-rc", dest="sync_rc", action="store_true", default=None, help="Sync Remote Control on switch")
    p_auto.add_argument("--no-sync-rc", dest="sync_rc", action="store_false", help="Do not sync Remote Control on switch")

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
        sync_rc = read_plugin_setting("syncRemoteControl", True) if args.sync_rc is None else args.sync_rc
        return cmd_switch(
            args.target,
            notify=args.notify,
            auto_resume=auto_resume,
            defer_worker=args.defer_worker,
            sync_rc=sync_rc,
        )
    if args.command == "auto-check":
        auto_resume = read_auto_resume_setting() if args.auto_resume is None else args.auto_resume
        sync_rc = read_plugin_setting("syncRemoteControl", True) if args.sync_rc is None else args.sync_rc
        return cmd_auto_check(
            refresh_active=args.refresh_active,
            notify=args.notify,
            auto_resume=auto_resume,
            defer_worker=args.defer_worker,
            sync_rc=sync_rc,
        )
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
