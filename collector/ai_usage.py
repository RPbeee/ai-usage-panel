#!/usr/bin/env python3
"""AI usage collector: Claude Code / Codex / Antigravity (Gemini) quotas.

Reads each service's *own* quota source (no model calls except where noted):

  Claude Code : GET https://api.anthropic.com/api/oauth/usage
                with the OAuth token Claude Code itself stores in
                ~/.claude/.credentials.json or macOS Keychain
                ("Claude Code-credentials").
                Fallback: parse `claude -p "/usage"` text output.
  Codex       : GET https://chatgpt.com/backend-api/wham/usage
                with the access token from ~/.codex/auth.json or macOS Keychain
                ("Codex Auth").
                Fallback: latest `rate_limits` in ~/.codex/sessions/**/rollout-*.jsonl
                (the same numbers `/status` shows; as fresh as your last request).
  Antigravity : `agy -p "/usage" --output-format json`
                The CLI answers this itself: 0 turns, 0 tokens, no quota spent.

Output: one unified JSON document.
  --write-cache (default)  write ~/.cache/ai-usage-panel/usage.json (+ print it)
  --json                   print only
  --argos                  print Argos/BitBar/SwiftBar panel format

On failure a provider keeps its previous cached windows with stale=true,
so the panel never goes blank just because the network hiccuped.
Exit code is always 0 unless the arguments are invalid.
"""

import argparse
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone

CACHE_DIR = os.path.expanduser("~/.cache/ai-usage-panel")
CACHE_FILE = os.path.join(CACHE_DIR, "usage.json")
HTTP_TIMEOUT = 20
AGY_TIMEOUT = 60
CLAUDE_CLI_TIMEOUT = 90
KEYCHAIN_TIMEOUT = 10

_FRAC_SEC_RE = re.compile(r"(\.\d+)([+-]\d\d:\d\d)$")
_HEX_RE = re.compile(r"^(?:0x)?[0-9a-fA-F]+$")


# ---------------------------------------------------------------- utilities

def now_iso():
    return datetime.now(timezone.utc).isoformat()


def _normalize_iso_fraction(s):
    """Normalise fractional seconds to 6 digits for Python 3.9/3.10 compat."""
    def _repl(m):
        frac = m.group(1)[1:]
        tz = m.group(2)
        if len(frac) > 6:
            frac = frac[:6]
        else:
            frac = frac.ljust(6, "0")
        return f".{frac}{tz}"
    return _FRAC_SEC_RE.sub(_repl, s)


def parse_iso(ts):
    """Parse an ISO-8601 timestamp (str) or epoch seconds (int/float)."""
    if ts is None:
        return None
    if isinstance(ts, (int, float)):
        try:
            return datetime.fromtimestamp(ts, tz=timezone.utc)
        except (OverflowError, OSError, ValueError):
            return None
    if not isinstance(ts, str):
        return None
    s = ts.strip()
    if not s:
        return None
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    s = _normalize_iso_fraction(s)
    try:
        dt = datetime.fromisoformat(s)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt


def fmt_reset(dt):
    """'resets in 2h13m' / 'resets in 3d4h' style countdown, or ''."""
    if dt is None:
        return ""
    delta = dt - datetime.now(timezone.utc)
    secs = int(delta.total_seconds())
    if secs <= 0:
        return "reset済みのはず"
    if secs < 3600:
        return f"あと{max(1, secs // 60)}分でreset"
    if secs < 86400:
        return f"あと{secs // 3600}時間{(secs % 3600) // 60}分でreset"
    return f"あと{secs // 86400}日{(secs % 86400) // 3600}時間でreset"


def window(kind, label, remaining_pct, resets_at=None, reset_text=None, extra_label=None):
    dt = parse_iso(resets_at) if not isinstance(resets_at, datetime) else resets_at
    clamped = None if remaining_pct is None else round(max(0.0, min(100.0, float(remaining_pct))), 1)
    w = {
        "kind": kind,                      # "5h" | "weekly"
        "label": label,                    # "5時間" | "週"
        "remaining_pct": clamped,
        "resets_at": dt.isoformat() if dt else None,
        "reset_text": reset_text or (fmt_reset(dt) if dt else None),
    }
    if extra_label:
        w["extra_label"] = extra_label   # e.g. "Sonnetのみ" / "Claude・GPT枠"
    return w


def sort_windows(windows):
    """Order windows consistently: 5h first, then weekly (overall before scoped)."""
    def _key(w):
        kind = w.get("kind")
        scoped = 1 if w.get("extra_label") else 0
        if kind == "5h":
            return (0, scoped)
        if kind == "weekly":
            return (1, scoped)
        return (2, scoped)
    return sorted([w for w in windows if w is not None], key=_key)


def provider(pid, label, short, windows, source, error=None, extra_groups=None,
             reset_credits=None):
    p = {
        "id": pid,
        "label": label,
        "short": short,
        "windows": sort_windows(windows),
        "source": source,
        "error": error,
        "stale": False,
    }
    if reset_credits:
        # {"available": int, "applicable": int|None, "stale": bool}
        p["reset_credits"] = reset_credits
    if extra_groups:
        p["extra_groups"] = [
            {**g, "windows": sort_windows(g.get("windows") or [])}
            for g in extra_groups
        ]
    return p


def _http_get_json_curl(url, headers):
    curl = _which("curl")
    if not curl:
        raise RuntimeError("curl が見つからない")
    cmd = [curl, "-fsS", "--max-time", str(HTTP_TIMEOUT)]
    for k, v in headers.items():
        cmd.extend(["-H", f"{k}: {v}"])
    cmd.append(url)
    out = subprocess.run(cmd, capture_output=True, text=True, timeout=HTTP_TIMEOUT + 5,
                         stdin=subprocess.DEVNULL)
    if out.returncode != 0:
        msg = (out.stderr or "").strip() or f"curl exit {out.returncode}"
        raise RuntimeError(msg)
    return json.loads(out.stdout)


def http_get_json(url, headers):
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
            return json.loads(resp.read().decode("utf-8", "replace"))
    except urllib.error.URLError as e:
        if "CERTIFICATE_VERIFY_FAILED" in str(e):
            return _http_get_json_curl(url, headers)
        raise


def extract_json_object(text):
    """First complete JSON object in text (CLI output may have noise around it)."""
    if not text:
        return None
    dec = json.JSONDecoder()
    for i, ch in enumerate(text):
        if ch == "{":
            try:
                obj, _ = dec.raw_decode(text[i:])
                if isinstance(obj, dict):
                    return obj
            except json.JSONDecodeError:
                continue
    return None


def parse_keychain_json(raw):
    """Decode macOS `security -w` output (plain JSON or hex-encoded UTF-8 JSON)."""
    if not raw:
        return None
    s = raw.strip()
    if not s:
        return None
    try:
        obj = json.loads(s)
        if isinstance(obj, dict):
            return obj
    except json.JSONDecodeError:
        pass
    # macOS `security -w` emits hex when the secret contains non-ASCII or newlines
    hex_str = s[2:] if s.lower().startswith("0x") else s
    if len(hex_str) >= 4 and len(hex_str) % 2 == 0 and _HEX_RE.match(s):
        try:
            decoded = bytes.fromhex(hex_str).decode("utf-8", "replace")
            obj = json.loads(decoded)
            if isinstance(obj, dict):
                return obj
            return extract_json_object(decoded)
        except (ValueError, json.JSONDecodeError):
            pass
    return extract_json_object(s)


def read_macos_keychain_json(service):
    """Read a JSON secret from macOS Keychain via `security`."""
    if sys.platform != "darwin":
        return None
    try:
        out = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", service, "-w"],
            capture_output=True, text=True, timeout=KEYCHAIN_TIMEOUT,
            stdin=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0:
        return None
    return parse_keychain_json(out.stdout)


# ------------------------------------------------------------------- Claude

def parse_claude_usage_payload(data):
    """api.anthropic.com/api/oauth/usage payload -> windows list.

    Handles both shapes seen in the wild:
      flat:   {"five_hour": {"utilization": 37.0, "resets_at": "..."},
               "seven_day": {...}, "seven_day_sonnet": {...}|null, ...}
      limits: {"limits": [{"kind": "session"|"weekly_all"|"weekly_scoped",
                           "percent": 37, "resets_at": "...",
                           "scope": {"model": {"display_name": "Sonnet"}}}, ...]}
    `utilization`/`percent` are USED percent (0-100).
    """
    wins = []
    limits = data.get("limits")
    if isinstance(limits, list) and limits:
        for lim in limits:
            if not isinstance(lim, dict) or lim.get("percent") is None:
                continue
            remaining = 100.0 - float(lim["percent"])
            kind = lim.get("kind")
            if kind == "session":
                wins.append(window("5h", "5時間", remaining, lim.get("resets_at")))
            elif kind == "weekly_all":
                wins.append(window("weekly", "週", remaining, lim.get("resets_at")))
            elif kind == "weekly_scoped":
                name = (((lim.get("scope") or {}).get("model") or {}).get("display_name"))
                wins.append(window("weekly", "週", remaining, lim.get("resets_at"),
                                   extra_label=f"{name}のみ" if name else "モデル別"))
        if wins:
            return sort_windows(wins)
    flat_map = [
        ("five_hour", "5h", "5時間", None),
        ("seven_day", "weekly", "週", None),
        ("seven_day_opus", "weekly", "週", "Opusのみ"),
        ("seven_day_sonnet", "weekly", "週", "Sonnetのみ"),
        ("seven_day_fable", "weekly", "週", "Fableのみ"),
    ]
    for key, kind, label, extra in flat_map:
        entry = data.get(key)
        if isinstance(entry, dict) and entry.get("utilization") is not None:
            wins.append(window(kind, label, 100.0 - float(entry["utilization"]),
                               entry.get("resets_at"), extra_label=extra))
    return sort_windows(wins)


def load_claude_credentials():
    """Load Claude OAuth credentials from file or macOS Keychain."""
    config_dir = os.environ.get("CLAUDE_CONFIG_DIR")
    base_dir = os.path.expanduser(config_dir) if config_dir else os.path.expanduser("~/.claude")
    cred_path = os.path.join(base_dir, ".credentials.json")
    try:
        with open(cred_path, encoding="utf-8") as f:
            creds = json.load(f)
        if isinstance(creds, dict):
            return creds
    except (OSError, json.JSONDecodeError):
        pass

    if sys.platform == "darwin":
        services = []
        if config_dir:
            digest = hashlib.sha256(base_dir.encode("utf-8")).hexdigest()[:8]
            services.append(f"Claude Code-credentials-{digest}")
        services.append("Claude Code-credentials")
        for svc in services:
            creds = read_macos_keychain_json(svc)
            if isinstance(creds, dict):
                return creds
    return None


def claude_from_api():
    creds = load_claude_credentials()
    if not creds:
        hint = "Keychain または ~/.claude/.credentials.json" if sys.platform == "darwin" else "~/.claude/.credentials.json"
        raise RuntimeError(f"{hint} に認証情報が無い")
    token = ((creds.get("claudeAiOauth") or {}).get("accessToken")
             or creds.get("accessToken"))
    if not token:
        raise RuntimeError("Claude 認証情報に accessToken が無い")
    data = http_get_json(
        "https://api.anthropic.com/api/oauth/usage",
        {
            "Authorization": f"Bearer {token}",
            "anthropic-beta": "oauth-2025-04-20",
            "Accept": "application/json",
            "User-Agent": "claude-code/2.0.32",
        },
    )
    wins = parse_claude_usage_payload(data)
    if not wins:
        raise RuntimeError("usage APIの応答に上限データが無かった")
    return wins


_CLAUDE_SESSION_RE = re.compile(
    r"Current session:\s*([\d.]+)%\s*used(?:\s*·\s*resets\s*(.+))?", re.I)
_CLAUDE_WEEK_RE = re.compile(
    r"Current week \(all models\):\s*([\d.]+)%\s*used(?:\s*·\s*resets\s*(.+))?", re.I)


def parse_claude_cli_text(text):
    wins = []
    m = _CLAUDE_SESSION_RE.search(text or "")
    if m:
        wins.append(window("5h", "5時間", 100.0 - float(m.group(1)),
                           reset_text=(f"reset: {m.group(2).strip()}" if m.group(2) else None)))
    m = _CLAUDE_WEEK_RE.search(text or "")
    if m:
        wins.append(window("weekly", "週", 100.0 - float(m.group(1)),
                           reset_text=(f"reset: {m.group(2).strip()}" if m.group(2) else None)))
    return wins


def claude_from_cli():
    exe = _which("claude")
    if not exe:
        raise RuntimeError("claude コマンドが見つからない")
    out = subprocess.run(
        [exe, "-p", "/usage"], capture_output=True, text=True,
        timeout=CLAUDE_CLI_TIMEOUT, stdin=subprocess.DEVNULL,
        env=_subprocess_env(os.path.dirname(exe)),
    )
    wins = parse_claude_cli_text(out.stdout + "\n" + out.stderr)
    if not wins:
        raise RuntimeError("claude -p /usage の出力を解釈できなかった")
    return wins


def get_claude():
    errors = []
    for fn, src in ((claude_from_api, "oauth-usage-api"),
                    (claude_from_cli, "claude-cli /usage")):
        try:
            return provider("claude", "Claude", "C", fn(), src)
        except Exception as e:  # noqa: BLE001 - report and try next source
            errors.append(f"{src}: {e}")
    return provider("claude", "Claude", "C", [], "none",
                    error=" / ".join(errors))


# -------------------------------------------------------------------- Codex

def _codex_window(win, fallback_seconds):
    if not isinstance(win, dict):
        return None
    used = win.get("used_percent")
    if used is None:
        used = win.get("usedPercent")
    if used is None:
        return None
    # wham uses limit_window_seconds (18000 / 604800);
    # session logs use window_minutes (300 / 10080). Normalise to minutes.
    minutes = None
    if isinstance(win.get("limit_window_seconds"), (int, float)):
        minutes = win["limit_window_seconds"] / 60
    elif isinstance(win.get("window_minutes"), (int, float)):
        minutes = win["window_minutes"]
    elif isinstance(win.get("window_duration_mins"), (int, float)):
        minutes = win["window_duration_mins"]
    kind = "5h"
    label = "5時間"
    ref_minutes = minutes if minutes is not None else fallback_seconds / 60
    if ref_minutes >= 60 * 24 * 3:         # ~7 days, not 5 hours
        kind, label = "weekly", "週"
    resets = win.get("reset_at") or win.get("resets_at")
    remaining = 100.0 - float(used)
    dt = parse_iso(resets)
    if dt is not None and dt <= datetime.now(timezone.utc):
        remaining = 100.0  # window already rolled over since the snapshot
    return window(kind, label, remaining, dt)


def parse_codex_wham_payload(data):
    rl = data.get("rate_limit") or data.get("rateLimits") or {}
    wins = []
    for key, fb in (("primary_window", 5 * 3600), ("secondary_window", 7 * 86400),
                    ("primary", 5 * 3600), ("secondary", 7 * 86400)):
        w = _codex_window(rl.get(key), fb)
        if w:
            wins.append(w)
    return sort_windows(wins)


def load_codex_auth():
    """Load Codex auth from auth.json or macOS Keychain."""
    auth_path = os.path.join(os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex"),
                             "auth.json")
    try:
        with open(auth_path, encoding="utf-8") as f:
            auth = json.load(f)
        if isinstance(auth, dict):
            tokens = auth.get("tokens") or {}
            if tokens.get("access_token") or auth.get("access_token") or auth.get("OPENAI_API_KEY"):
                return auth
    except (OSError, json.JSONDecodeError):
        pass

    if sys.platform == "darwin":
        auth = read_macos_keychain_json("Codex Auth")
        if isinstance(auth, dict):
            return auth
    return None


def codex_from_wham():
    auth = load_codex_auth()
    if not auth:
        hint = "~/.codex/auth.json / Keychain" if sys.platform == "darwin" else "~/.codex/auth.json"
        raise RuntimeError(f"{hint} に認証情報が無い")
    tokens = auth.get("tokens") or {}
    token = tokens.get("access_token") or auth.get("access_token") \
        or auth.get("OPENAI_API_KEY")
    if not token:
        raise RuntimeError("Codex 認証情報に access_token が無い（APIキーのみ？）")
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/json",
        "User-Agent": "codex-cli",
    }
    account = tokens.get("account_id") or tokens.get("accountId")
    if account:
        headers["ChatGPT-Account-Id"] = account
    data = http_get_json("https://chatgpt.com/backend-api/wham/usage", headers)
    wins = parse_codex_wham_payload(data)
    if not wins:
        raise RuntimeError("wham/usage の応答に rate_limit が無かった")
    return wins, parse_codex_reset_credits(data)


def _as_int(v):
    if isinstance(v, bool) or v is None:
        return None
    try:
        return int(v)
    except (TypeError, ValueError):
        return None


def parse_codex_reset_credits(data):
    """wham/usage `rate_limit_reset_credits` -> {"available", "applicable"} or None.

      "rate_limit_reset_credits": {"available_count": 1,
                                   "applicable_available_count": 1}
    available  = rate-limit resets you still hold
    applicable = how many of them can be used on the current limit right now
    """
    rc = data.get("rate_limit_reset_credits") or data.get("rateLimitResetCredits")
    if not isinstance(rc, dict):
        return None
    available = _as_int(rc.get("available_count", rc.get("availableCount")))
    if available is None:
        return None
    applicable = _as_int(rc.get("applicable_available_count",
                                rc.get("applicableAvailableCount")))
    return {"available": available, "applicable": applicable, "stale": False}


def parse_codex_rate_limits(rate_limits):
    """rate_limits object from a session-log token_count event."""
    wins = []
    for key, fb in (("primary", 5 * 3600), ("secondary", 7 * 86400)):
        w = _codex_window(rate_limits.get(key), fb)
        if w:
            wins.append(w)
    return sort_windows(wins)


def codex_from_session_log():
    home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    files = glob.glob(os.path.join(home, "sessions", "**", "rollout-*.jsonl"),
                      recursive=True)
    if not files:
        raise RuntimeError("~/.codex/sessions にセッションログが無い")
    files.sort(key=lambda p: os.path.getmtime(p), reverse=True)
    for path in files[:5]:
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                lines = f.readlines()
        except OSError:
            continue
        for line in reversed(lines):
            if '"token_count"' not in line and '"rate_limits"' not in line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            payload = obj.get("payload") or obj
            rl = payload.get("rate_limits") or payload.get("rateLimits")
            if isinstance(rl, dict):
                wins = parse_codex_rate_limits(rl)
                if wins:
                    return wins, None  # session logs carry no reset-credit count
    raise RuntimeError("セッションログに rate_limits が見つからなかった")


def get_codex():
    errors = []
    for fn, src in ((codex_from_wham, "wham-usage-api"),
                    (codex_from_session_log, "session-log")):
        try:
            wins, reset_credits = fn()
            return provider("codex", "Codex", "X", wins, src,
                            reset_credits=reset_credits)
        except Exception as e:  # noqa: BLE001
            errors.append(f"{src}: {e}")
    return provider("codex", "Codex", "X", [], "none",
                    error=" / ".join(errors))


# --------------------------------------------------------------- Antigravity

def parse_agy_usage_payload(data):
    """agy -p "/usage" --output-format json payload.

    Shape (CLI >= 1.1.11):
      {"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": [
          {"name": "Gemini Models", "buckets": [
              {"id": "gemini-weekly", "remaining_fraction": 0.87,
               "reset_time": "2026-..Z", "window": "weekly"}, ...]},
          {"name": "Claude and GPT models", "buckets": [
              {"id": "3p-weekly", ...}, {"id": "3p-5h", ...}]}]}}}
    Returns (gemini_windows, extra_groups) where extra_groups is a list of
    {"label": str, "windows": [...]} for the non-Gemini groups.
    """
    if isinstance(data.get("status"), str) and data["status"].upper() != "SUCCESS":
        raise RuntimeError(f"agy /usage が失敗: {data['status']}")
    cmd = data.get("command") or {}
    if cmd.get("name") and cmd["name"] != "usage":
        raise RuntimeError("agy /usage 以外の応答が返った")
    container = (cmd.get("data") or data.get("response") or data.get("data") or data)
    groups = container.get("groups") or []
    gemini_wins, extras = [], []
    for group in groups:
        gname = (group.get("name") or "").strip()
        wins = []
        for b in group.get("buckets") or []:
            if b.get("disabled"):
                continue
            frac = b.get("remaining_fraction")
            if frac is None:
                frac = b.get("remainingFraction")
            if frac is None and isinstance(b.get("remaining"), dict):
                frac = b["remaining"].get("fraction")
            if frac is None:
                continue
            bid = (b.get("id") or b.get("bucketId") or "").lower()
            win_name = (b.get("window") or "").lower()
            if "week" in bid or win_name == "weekly":
                kind, label = "weekly", "週"
            elif "5h" in bid or win_name in ("5h", "five_hour", "five-hour"):
                kind, label = "5h", "5時間"
            else:
                continue
            wins.append(window(kind, label, float(frac) * 100.0,
                               b.get("reset_time") or b.get("resetTime")))
        if not wins:
            continue
        wins = sort_windows(wins)
        if "gemini" in gname.lower():
            gemini_wins = wins
        else:
            extras.append({"label": gname or "その他", "windows": wins})
    return gemini_wins, extras


def get_antigravity():
    exe = _which("agy")
    if not exe:
        return provider("antigravity", "Gemini (Antigravity)", "G", [], "none",
                        error="agy コマンドが見つからない")
    try:
        out = subprocess.run(
            [exe, "-p", "/usage", "--output-format", "json",
             "--print-timeout", "30s"],
            capture_output=True, text=True, timeout=AGY_TIMEOUT,
            stdin=subprocess.DEVNULL,
            env=_subprocess_env(os.path.dirname(exe)),
        )
        data = extract_json_object(out.stdout) or extract_json_object(out.stderr)
        if data is None:
            raise RuntimeError("agy /usage のJSONを読み取れなかった")
        wins, extras = parse_agy_usage_payload(data)
        if not wins and not extras:
            raise RuntimeError("agy /usage にバケットが無かった")
        return provider("antigravity", "Gemini (Antigravity)", "G", wins,
                        "agy /usage", extra_groups=extras or None)
    except Exception as e:  # noqa: BLE001
        return provider("antigravity", "Gemini (Antigravity)", "G", [], "none",
                        error=str(e))


# -------------------------------------------------------------------- misc

def _extra_bin_dirs():
    """Common CLI install locations (important when launched from macOS GUI/LaunchAgent)."""
    dirs = [
        os.path.expanduser("~/.local/bin"),
        os.path.expanduser("~/.antigravity/bin"),
        os.path.expanduser("~/bin"),
        "/opt/homebrew/bin",
        "/opt/homebrew/sbin",
        "/usr/local/bin",
        "/usr/local/sbin",
        os.path.expanduser("~/.npm-global/bin"),
        os.path.expanduser("~/.volta/bin"),
        os.path.expanduser("~/.asdf/shims"),
        os.path.expanduser("~/.mise/shims"),
        os.path.expanduser("~/.bun/bin"),
        os.path.expanduser("~/.cargo/bin"),
        "/Applications/Antigravity.app/Contents/Resources/app/bin",
        os.path.expanduser("~/Applications/Antigravity.app/Contents/Resources/app/bin"),
    ]
    nvm_bins = sorted(glob.glob(os.path.expanduser("~/.nvm/versions/node/*/bin")), reverse=True)
    dirs.extend(nvm_bins)
    return dirs


def _subprocess_env(extra_dir=None):
    """Build subprocess environment with enriched PATH so #!/usr/bin/env node works."""
    env = os.environ.copy()
    existing = [p for p in env.get("PATH", "").split(os.pathsep) if p]
    seen = set(existing)
    additions = []
    if extra_dir:
        additions.append(extra_dir)
    additions.extend(d for d in _extra_bin_dirs() if os.path.isdir(d))
    for d in additions:
        if d and d not in seen:
            existing.append(d)
            seen.add(d)
    env["PATH"] = os.pathsep.join(existing)
    return env


def _which(name):
    search_dirs = [p for p in os.environ.get("PATH", "").split(os.pathsep) if p]
    search_dirs.extend(_extra_bin_dirs())
    seen = set()
    for base in search_dirs:
        if not base or base in seen:
            continue
        seen.add(base)
        cand = os.path.join(base, name)
        if os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return None


def load_previous():
    try:
        with open(CACHE_FILE, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return None


def collect():
    prev = {p["id"]: p for p in (load_previous() or {}).get("providers", [])}
    providers = []
    for getter in (get_claude, get_codex, get_antigravity):
        p = getter()
        if not p["windows"] and p["id"] in prev and prev[p["id"]].get("windows"):
            old = prev[p["id"]]
            old["windows"] = sort_windows(old.get("windows") or [])
            if old.get("extra_groups"):
                old["extra_groups"] = [
                    {**g, "windows": sort_windows(g.get("windows") or [])}
                    for g in old["extra_groups"]
                ]
            old["stale"] = True
            old["error"] = p["error"]
            if isinstance(old.get("reset_credits"), dict):
                old["reset_credits"]["stale"] = True
            providers.append(old)
        else:
            # Windows came from a fallback source that has no reset count
            # (e.g. Codex session log): keep the last known count, flagged.
            prev_rc = (prev.get(p["id"]) or {}).get("reset_credits")
            if "reset_credits" not in p and isinstance(prev_rc, dict):
                p["reset_credits"] = {**prev_rc, "stale": True}
            providers.append(p)
    return {"updated_at": now_iso(), "providers": providers}


def bar(pct, width=10):
    if pct is None:
        return "?" * width
    filled = int(round(max(0.0, min(100.0, pct)) / 100.0 * width))
    return "█" * filled + "░" * (width - filled)


def reset_credits_text(rc):
    txt = f"残りリセット回数: {rc['available']}回"
    applicable = rc.get("applicable")
    if applicable is not None and applicable != rc["available"]:
        txt += f"（今使えるのは{applicable}回）"
    if rc.get("stale"):
        txt += " (古い値)"
    return txt


def argos_output(doc):
    """Argos/BitBar/SwiftBar format: first line(s) = panel, then ---, then dropdown."""
    panel_parts = []
    for p in doc["providers"]:
        w5 = next((w for w in p["windows"] if w["kind"] == "5h"), None)
        ww = next((w for w in p["windows"] if w["kind"] == "weekly"), None)
        main = w5 or ww
        txt = f"{p['short']} {'--' if not main or main['remaining_pct'] is None else format(main['remaining_pct'], '.0f') + '%'}"
        if p.get("stale"):
            txt += "!"
        panel_parts.append(txt)
    print("  ".join(panel_parts) + " | trim=false")
    print("---")
    for p in doc["providers"]:
        mark = " (古い値)" if p.get("stale") else ""
        print(f"{p['label']}{mark} | size=13")
        groups = [("", p["windows"])]
        for g in p.get("extra_groups") or []:
            groups.append((g["label"], g["windows"]))
        for glabel, wins in groups:
            for w in wins:
                sub = f"-- {glabel} " if glabel else "-- "
                pct = w["remaining_pct"]
                pct_txt = "--%" if pct is None else f"残り{pct:.0f}%"
                reset = w.get("reset_text") or ""
                extra = f"（{w['extra_label']}）" if w.get("extra_label") else ""
                print(f"{sub}{w['label']}{extra}: {bar(pct)} {pct_txt}  {reset} | font=monospace size=12 trim=false")
        rc = p.get("reset_credits")
        if isinstance(rc, dict) and rc.get("available") is not None:
            print(f"-- {reset_credits_text(rc)} | font=monospace size=12 trim=false")
        if p.get("error"):
            print(f"-- ⚠ {p['error'][:120]} | size=11 trim=false")
        print(f"-- 取得元: {p['source']} | size=11")
    updated = doc.get("updated_at", "")[:19].replace("T", " ")
    print("---")
    print(f"最終更新 {updated} UTC | size=11")
    me = os.path.abspath(__file__)
    print(f"今すぐ更新 | bash=\"{sys.executable}\" param0=\"{me}\" param1=\"--write-cache\" terminal=false refresh=true")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--write-cache", action="store_true",
                    help="write ~/.cache/ai-usage-panel/usage.json (default action)")
    ap.add_argument("--json", action="store_true", help="print JSON only")
    ap.add_argument("--argos", action="store_true", help="print Argos/SwiftBar format")
    args = ap.parse_args(argv)

    doc = collect()
    if args.argos:
        argos_output(doc)
    if args.json or not args.argos:
        print(json.dumps(doc, ensure_ascii=False, indent=2))
    if args.write_cache or (not args.json and not args.argos):
        os.makedirs(CACHE_DIR, exist_ok=True)
        tmp = CACHE_FILE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(doc, f, ensure_ascii=False, indent=2)
        os.replace(tmp, CACHE_FILE)
    return 0


if __name__ == "__main__":
    sys.exit(main())
