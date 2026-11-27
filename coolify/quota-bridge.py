#!/usr/bin/env python3
"""Local HTTP Usage Limit Source (v1) for T3 Code: Antigravity (Google) & Z.AI (GLM).

Listens only on 127.0.0.1:${T3_QUOTA_BRIDGE_PORT:-3774} and serves GET /usage-limits
matching T3 Code's HttpQuotaResponse v1 schema. Zero third-party dependencies.
"""
import datetime
import glob
import http.server
import json
import os
import socketserver
import sqlite3
import subprocess
import time
import urllib.error
import urllib.request

HOST = os.environ.get("T3_QUOTA_BRIDGE_HOST", "127.0.0.1")
PORT = int(os.environ.get("T3_QUOTA_BRIDGE_PORT", "3774"))
CACHE_TTL_SEC = int(os.environ.get("T3_QUOTA_BRIDGE_CACHE_TTL", "30"))
HOME = os.environ.get("HOME", os.path.expanduser("~"))
T3_HOME = os.environ.get("T3CODE_HOME", os.path.join(HOME, ".t3"))

_cache = {"ts": 0.0, "payload": None}
_last_ag_refresh = 0.0


def _iso_from_ms(ms):
    if ms is None:
        return None
    try:
        dt = datetime.datetime.fromtimestamp(float(ms) / 1000.0, tz=datetime.timezone.utc)
        return dt.strftime("%Y-%m-%dT%H:%M:%S.000Z")
    except Exception:
        return None


def _clamp_pct(val):
    try:
        v = round(float(val))
        return max(0, min(100, v))
    except Exception:
        return 0


def _find_zai_key():
    data_dir = os.path.join(
        os.environ.get("XDG_DATA_HOME", os.path.join(HOME, ".local", "share")),
        "opencode",
    )
    # 1. OpenCode v2 SQLite credential store
    db_path = os.path.join(data_dir, "opencode.db")
    if os.path.isfile(db_path):
        try:
            con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=2.0)
            try:
                row = con.execute(
                    "SELECT value FROM credential WHERE integration_id = 'zai-coding-plan' "
                    "ORDER BY COALESCE(active, 1) DESC, time_updated DESC LIMIT 1"
                ).fetchone()
            finally:
                con.close()
            if row and row[0]:
                val = json.loads(row[0])
                key = (val.get("key") or "").strip() if isinstance(val, dict) else ""
                if key:
                    return key
        except Exception:
            pass

    # 2. Fallback: OpenCode v1 auth.json
    auth_path = os.path.join(data_dir, "auth.json")
    if os.path.isfile(auth_path):
        try:
            auth = json.load(open(auth_path, "r", encoding="utf-8"))
            entry = auth.get("zai-coding-plan") or {}
            key = (entry.get("key") or "").strip() if isinstance(entry, dict) else ""
            if key:
                return key
        except Exception:
            pass

    return ""


def _fetch_zai_account():
    key = _find_zai_key()
    if not key:
        return None

    req = urllib.request.Request(
        "https://api.z.ai/api/monitor/usage/quota/limit",
        headers={"Authorization": key, "Accept": "application/json"},
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=8) as resp:
            body = json.loads(resp.read().decode("utf-8", errors="replace"))
    except Exception:
        return None

    data = body.get("data") or {}
    limits = data.get("limits") or []
    level = (data.get("level") or "").strip()
    windows = []

    for item in limits:
        if not isinstance(item, dict):
            continue
        ltype = item.get("type", "")
        pct = _clamp_pct(item.get("percentage", 0))
        resets_at = _iso_from_ms(item.get("nextResetTime"))
        if ltype == "TOKENS_LIMIT":
            num = item.get("number")
            label = f"GLM · {num}h Window" if num else "GLM · Session"
            w = {"id": "zai_tokens", "kind": "session", "label": label, "usedPercent": pct}
        elif ltype == "TIME_LIMIT":
            w = {"id": "zai_mcp", "kind": "monthly", "label": "GLM · Monthly MCP", "usedPercent": pct}
        elif ltype == "CREDIT_LIMIT":
            w = {"id": "zai_credits", "kind": "weekly", "label": "GLM · Credits", "usedPercent": pct}
        else:
            w = {"id": f"zai_{ltype.lower() or len(windows)}", "kind": "other", "label": f"GLM · {ltype}", "usedPercent": pct}
        if resets_at:
            w["resetsAt"] = resets_at
        windows.append(w)

    if not windows:
        return None

    label = f"Z.AI Coding Plan ({level.capitalize()})" if level else "Z.AI Coding Plan"
    return {
        "id": "zai-coding-plan",
        "label": label,
        "providerInstanceId": "opencode",
        "windows": windows,
    }


def _find_antigravity_token():
    pattern = os.path.join(T3_HOME, "userdata", "providers", "antigravity", "*", "antigravity-acp", "antigravity-oauth-token")
    candidates = sorted(glob.glob(pattern), key=lambda p: os.path.getmtime(p), reverse=True)
    for path in candidates:
        try:
            d = json.load(open(path, "r", encoding="utf-8"))
            tok = d.get("token")
            access = tok.get("access_token") if isinstance(tok, dict) else None
            if access:
                gdir = os.path.dirname(os.path.dirname(path))
                return access, (d.get("id_token_email") or "").strip(), gdir
        except Exception:
            continue
    return None, "", ""


def _refresh_antigravity_token(gdir):
    global _last_ag_refresh
    now = time.monotonic()
    if not gdir or (now - _last_ag_refresh) < 60.0:
        return False
    _last_ag_refresh = now

    bins = sorted(
        glob.glob(os.path.join(T3_HOME, "tools", "antigravity-acp", "*", "versions", "*", "antigravity")),
        key=lambda p: os.path.getmtime(p),
        reverse=True,
    )
    if not bins:
        return False

    env = os.environ.copy()
    env["AGY_ACP_FORCE_FILE_STORAGE"] = "1"
    env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "1"
    env["GEMINI_HOME"] = gdir
    init_req = (
        '{"jsonrpc":"2.0","id":1,"method":"initialize",'
        '"params":{"protocolVersion":1,"clientCapabilities":{}}}\n'
        '{"jsonrpc":"2.0","id":2,"method":"authenticate","params":{"methodId":"google"}}\n'
    ).encode("utf-8")
    try:
        subprocess.run(
            [bins[0], "acp", "--gemini-dir", gdir, "--app-data-dir", "antigravity-acp"],
            input=init_req,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env=env,
            timeout=10,
            check=False,
        )
        return True
    except Exception:
        return False


def _call_antigravity_models(access):
    req = urllib.request.Request(
        "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels",
        data=b"{}",
        headers={
            "Authorization": f"Bearer {access}",
            "Content-Type": "application/json",
            "User-Agent": "antigravity/1.5.18",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=8) as resp:
        return json.loads(resp.read().decode("utf-8", errors="replace"))


def _fetch_antigravity_account():
    access, email, gdir = _find_antigravity_token()
    if not access:
        return None

    try:
        body = _call_antigravity_models(access)
    except urllib.error.HTTPError as e:
        if e.code == 401 and _refresh_antigravity_token(gdir):
            access, email, _ = _find_antigravity_token()
            if not access:
                return None
            try:
                body = _call_antigravity_models(access)
            except Exception:
                return None
        else:
            return None
    except Exception:
        return None

    models = body.get("models") or {}
    buckets = {
        "claude": {"label": "Claude", "min_rem": None, "reset": None},
        "gemini_pro": {"label": "Gemini Pro", "min_rem": None, "reset": None},
        "gemini_flash": {"label": "Gemini Flash", "min_rem": None, "reset": None},
    }

    for mid, info in models.items():
        if not isinstance(info, dict):
            continue
        qi = info.get("quotaInfo")
        if not isinstance(qi, dict) or qi.get("remainingFraction") is None:
            continue
        reset = qi.get("resetTime")
        if not reset:
            continue
        mid_l = mid.lower()
        if mid_l.startswith("claude-"):
            bkey = "claude"
        elif mid_l.startswith("gemini-") and "flash" in mid_l:
            bkey = "gemini_flash"
        elif mid_l.startswith("gemini-"):
            bkey = "gemini_pro"
        else:
            continue

        rem = float(qi["remainingFraction"])
        b = buckets[bkey]
        if b["min_rem"] is None or rem < b["min_rem"]:
            b["min_rem"] = rem
            b["reset"] = reset

    windows = []
    for bkey in ("gemini_pro", "gemini_flash", "claude"):
        b = buckets[bkey]
        if b["min_rem"] is None:
            continue
        w = {
            "id": f"ag_{bkey}",
            "kind": "session",
            "label": b["label"],
            "usedPercent": _clamp_pct((1.0 - b["min_rem"]) * 100.0),
        }
        if b["reset"]:
            w["resetsAt"] = b["reset"]
        windows.append(w)

    if not windows:
        return None

    label = f"Antigravity ({email})" if email else "Antigravity"
    return {
        "id": "antigravity-google",
        "label": label,
        "providerInstanceId": "antigravity",
        "windows": windows,
    }


def build_payload():
    now = time.monotonic()
    ttl = CACHE_TTL_SEC if (_cache["payload"] and _cache["payload"].get("accounts")) else 5
    if _cache["payload"] is not None and (now - _cache["ts"]) < ttl:
        return _cache["payload"]

    accounts = []
    ag = _fetch_antigravity_account()
    if ag:
        accounts.append(ag)
    zai = _fetch_zai_account()
    if zai:
        accounts.append(zai)

    payload = {"version": 1, "accounts": accounts}
    _cache["ts"] = now
    _cache["payload"] = payload
    return payload


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?", 1)[0] not in ("/", "/usage-limits", "/health"):
            self.send_response(404)
            self.end_headers()
            return
        if self.path.split("?", 1)[0] == "/health":
            body = b'{"ok":true}\n'
        else:
            body = (json.dumps(build_payload()) + "\n").encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


class ReusableTCPServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    with ReusableTCPServer((HOST, PORT), Handler) as srv:
        srv.serve_forever()
