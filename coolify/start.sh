#!/usr/bin/env bash
set -Eeuo pipefail
# On any startup failure: print why and stay alive (interruptible by TERM/INT) so logs/terminal remain reachable.
_err_sleep=""
trap 'rc=$?; echo "STARTUP FAILED (exit $rc) at line $LINENO"; trap "kill \$_err_sleep 2>/dev/null || true; exit 0" TERM INT; sleep 300 & _err_sleep=$!; wait "$_err_sleep" 2>/dev/null || true; exit "$rc"' ERR
export PATH="/root/.t3/npm-global/bin:/root/.t3/bin:/root/.opencode/bin:/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX:-/root/.t3/npm-global}"
export T3CODE_HOME="${T3CODE_HOME:-/root/.t3}"
mkdir -p /root/.t3/userdata/secrets /root/.t3/userdata/ssh /root/.t3/userdata/gh /root/.t3/npm-global /root/.config /root/.codex /root/.local/share/opencode /root/.config/opencode /workspace /root/.local/bin
touch /root/.t3/userdata/gitconfig
if [ -d /root/.ssh ] && [ ! -L /root/.ssh ]; then
  cp -a /root/.ssh/. /root/.t3/userdata/ssh/ 2>/dev/null || true
  rm -rf /root/.ssh
fi
ln -sfn /root/.t3/userdata/ssh /root/.ssh
ln -sfn /root/.t3/userdata/gitconfig /root/.gitconfig
ln -sfn /root/.t3/userdata/gh /root/.config/gh
chmod 700 /root/.t3/userdata/ssh
if ! command -v rg >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1 || ! command -v ssh >/dev/null 2>&1 || ! command -v gh >/dev/null 2>&1 || ! command -v fc-match >/dev/null 2>&1 || ! dpkg -s libnss3 libgbm1 libasound2 fonts-liberation >/dev/null 2>&1; then
  apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git curl ca-certificates ripgrep jq xz-utils python3 openssh-client gh libnss3 libglib2.0-0 libatk1.0-0 libatk-bridge2.0-0 libatspi2.0-0 libdbus-1-3 libx11-6 libxcb1 libxcomposite1 libxdamage1 libxext6 libxfixes3 libxrandr2 libxkbcommon0 libgbm1 libasound2 libexpat1 fontconfig fonts-liberation && rm -rf /var/lib/apt/lists/*
fi
if ! command -v systemd-inhibit >/dev/null 2>&1; then
  cat <<'SHIM' > /usr/local/bin/systemd-inhibit
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    --*=*) shift ;;
    --*) shift; [ $# -gt 0 ] && shift ;;
    *) break ;;
  esac
done
if [ $# -gt 0 ]; then
  exec "$@"
fi
SHIM
  chmod 755 /usr/local/bin/systemd-inhibit
fi
if gh auth status >/dev/null 2>&1; then
  gh auth setup-git >/dev/null 2>&1 || true
fi
version_pattern='^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.+-]+)?$'

installed_cli_version() {
  local version
  version=$("$NPM_CONFIG_PREFIX/bin/$1" --version 2>/dev/null) || return 1
  case "$1" in
    t3) version="${version#t3 v}" ;;
    opencode) version="${version#opencode v}" ;;
    codex) version="${version#codex-cli }" ;;
  esac
  [[ "$version" =~ $version_pattern ]] || return 1
  printf '%s\n' "$version"
}

ensure_cli() {
  local cli="$1" package="$2" requested="$3"
  local target="$requested" installed module_path
  module_path="$NPM_CONFIG_PREFIX/lib/node_modules/$package"
  installed=$(installed_cli_version "$cli" || true)

  if [[ "$requested" == latest ]]; then
    if ! target=$(npm view --prefer-online --fetch-retries=0 --fetch-timeout=10000 "$package@latest" version) ||
       [[ ! "$target" =~ $version_pattern ]]; then
      if [[ -n "$installed" ]]; then
        echo "Could not resolve $package@latest. Using installed $installed." >&2
        return 0
      fi
      echo "Could not resolve $package@latest and no working $cli is installed." >&2
      return 1
    fi
  elif [[ ! "$target" =~ $version_pattern ]]; then
    echo "Invalid version for $package. Specify latest or an exact npm version." >&2
    return 1
  fi

  # Remove the legacy package that shares OpenCode's executable names.
  if [[ "$cli" == opencode && -d "$NPM_CONFIG_PREFIX/lib/node_modules/opencode-ai" ]]; then
    rm -f "$NPM_CONFIG_PREFIX/bin/opencode" "$NPM_CONFIG_PREFIX/bin/opencode2"
    rm -rf "$NPM_CONFIG_PREFIX/lib/node_modules/opencode-ai" "$NPM_CONFIG_PREFIX/lib/node_modules/".opencode-ai-*
    installed=""
  fi
  [[ "$installed" != "$target" ]] || return 0

  if [[ -z "$installed" ]]; then
    rm -f "$NPM_CONFIG_PREFIX/bin/$cli"
  fi
  rm -rf "${module_path%/*}/.${module_path##*/}-"*
  echo "Installing $package@$target"
  if npm install -g --no-audit --no-fund "$package@$target" &&
     [[ "$(installed_cli_version "$cli" || true)" == "$target" ]]; then
    return 0
  fi
  if [[ "$requested" == latest && -n "$installed" && "$(installed_cli_version "$cli" || true)" == "$installed" ]]; then
    echo "Could not upgrade $package to $target. Using installed $installed." >&2
    return 0
  fi
  echo "Could not install and verify $package@$target." >&2
  return 1
}

ensure_cli t3 t3 "${T3_VERSION:-latest}"
ensure_cli opencode @opencode/cli "${OPENCODE_VERSION:-latest}"
ensure_cli codex @openai/codex "${CODEX_VERSION:-latest}"
hash -r
t3_now=$(t3 --version)
opencode_now=$(opencode --version)
codex_now=$(codex --version)
echo "versions: t3=${t3_now} ($(command -v t3 || echo missing)) opencode=${opencode_now} ($(command -v opencode || echo missing)) codex=${codex_now} ($(command -v codex || echo missing))"
# ---- Seed / sync (non-fatal: every step is guarded) ----
SEED_DIR=/root/.t3/seed
# ---- EMBEDDED SEED (source of truth: this repo; rewritten each boot; tokens injected from env) ----
mkdir -p "$SEED_DIR" 2>/dev/null || true
if [ -d "$SEED_DIR" ] && [ -w "$SEED_DIR" ]; then
_seed_write() {
  local name=$1 b64=$2 tmp
  tmp=$(mktemp "$SEED_DIR/.${name}.tmp.XXXXXX") || { echo "seed write failed: $name (non-fatal)"; return 0; }
  if printf '%s' "$b64" | base64 -d > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$SEED_DIR/$name"; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  echo "seed write failed: $name (non-fatal)"
  return 0
}
python3 - <<'PY_RENDER_SEEDS' || echo "provider seed render failed (non-fatal)"
import json, os, tempfile

seed_dir = "/root/.t3/seed"
coolify_tok = os.environ.get("COOLIFY_MCP_TOKEN", "").strip()
cb_tok = os.environ.get("CLOUDBRIDGE_PLAY_MCP_TOKEN", "").strip()
rf_tok = os.environ.get("RUNFLOW_MCP_TOKEN", "").strip()

def atomic_write(name, content):
    fd, tmp = tempfile.mkstemp(prefix=f".{name}.tmp.", dir=seed_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(content)
        os.chmod(tmp, 0o600)
        os.replace(tmp, os.path.join(seed_dir, name))
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise

# 1. Antigravity MCP config
ag_servers = {}
if coolify_tok:
    ag_servers["coolify"] = {
        "url": "https://coolify.schuelken.uk/mcp",
        "headers": {"Authorization": f"Bearer {coolify_tok}"},
    }
ag_servers["coolify-mcp"] = {"url": "https://coolify-mcp.schuelken.uk/"}
ag_servers["context7"] = {"command": "npx", "args": ["-y", "@upstash/context7-mcp"]}
ag_servers["anki mcp"] = {"url": "https://anki-mcp.schuelken.uk/mcp"}
if rf_tok:
    ag_servers["runflow-public"] = {
        "url": f"https://runflow.schuelken.uk/mcp/public?token={rf_tok}"
    }
ag_servers["strava"] = {"url": "https://mcp.strava.com/mcp"}
if cb_tok:
    ag_servers["cloudbridge-play"] = {
        "url": "https://play-mcp.schuelken.uk/mcp",
        "headers": {"Authorization": f"Bearer {cb_tok}"},
    }
atomic_write("antigravity-mcp.json", json.dumps({"mcpServers": ag_servers}, indent=2) + "\n")

# 2. Codex config (server-clean, no workstation paths)
codex_lines = [
    'model = "gpt-6.2-sol"',
    'model_reasoning_effort = "medium"',
    '',
    '[projects."/workspace"]',
    'trust_level = "trusted"',
    '',
    '[tui]',
    'screen_reader_detection_done = true',
    '',
]
if coolify_tok:
    codex_lines += [
        '[mcp_servers.coolify]',
        'url = "https://coolify.schuelken.uk/mcp"',
        f'http_headers = {{ Authorization = {json.dumps("Bearer " + coolify_tok)} }}',
        '',
    ]
codex_lines += [
    '[mcp_servers.coolify-mcp]',
    'url = "https://coolify-mcp.schuelken.uk/"',
    '',
]
if cb_tok:
    codex_lines += [
        '[mcp_servers.cloudbridge_play]',
        'url = "https://play-mcp.schuelken.uk/mcp"',
        f'http_headers = {{ Authorization = {json.dumps("Bearer " + cb_tok)} }}',
        '',
    ]
atomic_write("codex-config.toml", "\n".join(codex_lines))

# 3. OpenCode v2 config
oc_cfg = {
    "$schema": "https://opencode.ai/config.json",
    "mcp": {
        "servers": {
            "coolify-mcp": {
                "type": "remote",
                "url": "https://coolify-mcp.schuelken.uk/",
            }
        }
    },
}
atomic_write("opencode.jsonc", json.dumps(oc_cfg, indent=2) + "\n")
PY_RENDER_SEEDS
_seed_write skill-coolify-security-patch.md 'LS0tCm5hbWU6IGNvb2xpZnktc2VjdXJpdHktcGF0Y2gKZGVzY3JpcHRpb246ID4tCiAgQXVkaXQgQ29vbGlmeSB2dWxuZXJhYmlsaXR5IHNjYW5zIGFuZCBsb2NhbCBzZXJ2aWNlIHJlcG9zaXRvcmllcywgYXBwbHkgZnVsbAogIHNlY3VyaXR5IGZpeGVzIChEb2NrZXJmaWxlcywgZGVwZW5kZW5jaWVzLCBvdmVycmlkZXMsIGFuZCBzYWZlIHVwc3RyZWFtIGltYWdlCiAgdXBkYXRlcyksIHZlcmlmeSBsb2NhbCB0ZXN0cy9idWlsZHMsIHB1c2ggZml4ZXMgdG8gR2l0SHViLCByZWRlcGxveSBpbiBDb29saWZ5LAogIGFuZCB2ZXJpZnkgY2x1c3RlciBoZWFsdGgsIGNsZWFuIENvb2xpZnkgcmVzY2FucywgYW5kIEdpdEh1YiBBY3Rpb25zIENJLiBVc2UKICB3aGVuZXZlciBhc2tlZCB0byBjaGVjayBvciBwYXRjaCBDb29saWZ5IHZ1bG5lcmFiaWxpdGllcywgcnVuIHdlZWtseSBzZWN1cml0eQogIG1haW50ZW5hbmNlLCBvciByZW1lZGlhdGUgZmxhZ2dlZCBjb250YWluZXJzIGFuZCByZXBvcy4KLS0tCgojIENvb2xpZnkgU2VjdXJpdHkgUGF0Y2ggJiBWZXJpZmljYXRpb24KCkVuZC10by1lbmQgcHJvY2VkdXJlIHRvIGluc3BlY3QgQ29vbGlmeSB2dWxuZXJhYmlsaXR5IHNjYW5zIGFuZCBsb2NhbCByZXBvc2l0b3JpZXMsIHBhdGNoIHNlY3VyaXR5IGZpbmRpbmdzLCB2ZXJpZnkgZXZlcnl0aGluZyBidWlsZHMgYW5kIHBhc3NlcyB0ZXN0cyBsb2NhbGx5LCBwdXNoIHNjb3BlZCBjb21taXRzIHRvIEdpdEh1YiwgcmVkZXBsb3kgaW4gQ29vbGlmeSwgYW5kIGNvbmZpcm0gY2xlYW4gcG9zdC1kZXBsb3kgaGVhbHRoLCByZXNjYW5zLCBhbmQgQ0kgcnVucy4KCkZvciByZXBvIG1hcHBpbmcgYW5kIGNvbmNyZXRlIGZpeCBwYXR0ZXJucyAobnBtIGBFT1ZFUlJJREVgLCBuZXN0ZWQgbG9ja2ZpbGVzLCBtdWx0aS1zdGFnZSBEb2NrZXIgYnVpbGRlciBqYXJzLCBQeXRob24gY29tcGF0aWJpbGl0eSwgc2FmZSB1cHN0cmVhbSB0YWcgdXBkYXRlcyksIHJlYWQgW3BhdGNoaW5nLXBsYXlib29rLm1kXSguL3JlZmVyZW5jZXMvcGF0Y2hpbmctcGxheWJvb2subWQpLgoKIyMgV29ya2Zsb3cKCiMjIyAxLiBEaXNjb3ZlciBDb29saWZ5IFN0YXR1cyAmIFZ1bG5lcmFiaWxpdGllcwoKMS4gUnVuIENvb2xpZnkgTUNQIGNoZWNrczoKICAgLSBgZ2V0X2luZnJhc3RydWN0dXJlX292ZXJ2aWV3YAogICAtIGBsaXN0X3VuaGVhbHRoeV9yZXNvdXJjZXNgIChgc2FtcGxlX29ubHk6IHRydWVgKQogICAtIGBnZXRfdnVsbmVyYWJpbGl0aWVzYCAoYGFjdGlvbjogImxpc3QiYCkKMi4gRm9yIGV2ZXJ5IHJlc291cmNlIHdpdGggYGFjdGlvbnNgIG5vbi1lbXB0eSwgYGltYWdlcy51cGRhdGUgPiAwYCwgb3Igbm9uLWBva2AgYHNlY3VyaXR5X3N0YXR1c2A6CiAgIC0gQ2FsbCBgZ2V0X3Z1bG5lcmFiaWxpdGllc2AgKGBhY3Rpb246ICJyZXNvdXJjZSJgLCBgcmVzb3VyY2U6ICI8YXBwbGljYXRpb258c2VydmljZXxkYXRhYmFzZT4iYCwgYHV1aWQ6ICI8dXVpZD4iYCkuCiAgIC0gQ2FsbCBgZ2V0X2FwcGxpY2F0aW9uYCwgYGdldF9zZXJ2aWNlYCwgb3IgYGdldF9kYXRhYmFzZWAgdG8gcmVzb2x2ZSBpdHMgR2l0IHJlcG9zaXRvcnkgVVJMLCB0cmFja2VkIGJyYW5jaCwgQ29tcG9zZS9Eb2NrZXJmaWxlIHBhdGhzLCBhbmQgaW1hZ2UgdGFncy4KMy4gU2VwYXJhdGUgZmluZGluZ3MgaW50bzoKICAgLSAqKkFjdGlvbmFibGUgbG9jYWwtcmVwbyBmaXhlcyoqOiBmbGFnZ2VkIE9TIHBhY2thZ2VzLCBsYW5ndWFnZSBydW50aW1lcywgbnBtL1B5UEkvR28gcGFja2FnZXMsIG9yIGRldi9idWlsZGVyLXN0YWdlIGFydGlmYWN0cyBpbiByZXBvc2l0b3JpZXMgdW5kZXIgYC9ob21lL3RoaWVzL1Byb2plY3RzL2AuCiAgIC0gKipBY3Rpb25hYmxlIHVwc3RyZWFtIGltYWdlIHVwZGF0ZXMqKjogdGhpcmQtcGFydHkgaW1hZ2VzIHdoZXJlIENvb2xpZnkgcmVwb3J0cyBhIG5ld2VyIHBhdGNoZWQgbWlub3IvcGF0Y2ggdGFnIChgaW1hZ2VzLnVwZGF0ZSA+IDBgKS4gR3VhcmQgYWdhaW5zdCB1bmF0dGVuZGVkIG1ham9yIERCIHVwZ3JhZGVzIHVubGVzcyBtaWdyYXRpb24gc2FmZXR5IGlzIHZlcmlmaWVkLgogICAtICoqVW5hY3Rpb25hYmxlIHVwc3RyZWFtIGBub19maXhgIC8gYG5vdF9zY2FubmVkYCAvIGB2ZXJzaW9uc191bmNoZWNrZWRgKio6IHJlY29yZCBmb3IgdGhlIGZpbmFsIHN1bW1hcnkgd2l0aG91dCB1bm5lY2Vzc2FyeSBjaHVybi4KCiMjIyAyLiBJbnNwZWN0IExvY2FsIFJlcG9zaXRvcmllcyAmIFJ1biBQcm9hY3RpdmUgQXVkaXRzCgoxLiBSZWFkIGAvaG9tZS90aGllcy9Qcm9qZWN0cy9BR0VOVFMubWRgIGFuZCB0aGUgdGFyZ2V0IHJlcG8ncyByb290IGBBR0VOVFMubWRgIGJlZm9yZSBlZGl0aW5nLgoyLiBJbiBlYWNoIG1hcHBlZCBDb29saWZ5IHJlcG9zaXRvcnkgdW5kZXIgYC9ob21lL3RoaWVzL1Byb2plY3RzL2A6CiAgIC0gQ2hlY2sgYGdpdCBzdGF0dXMgLXNiYCwgYGdpdCBicmFuY2hgLCBgZ2l0IHJlbW90ZSAtdmAsIGFuZCByZWNlbnQgY29tbWl0cy4KICAgLSBFbnN1cmUgeW91IGFyZSBvbiB0aGUgQ29vbGlmeS10cmFja2VkIGRlZmF1bHQgYnJhbmNoIChgbWFpbmAgb3IgYG1hc3RlcmApIGFuZCBzeW5jZWQgd2l0aCBgb3JpZ2luYCBiZWZvcmUgcGF0Y2hpbmcuCiAgIC0gKipTdHJpY3RseSBwcmVzZXJ2ZSoqIHVucmVsYXRlZCBkaXJ0eSBvciB1bnRyYWNrZWQgbG9jYWwgZmlsZXMgKHN1Y2ggYXMgYEFHRU5UUy5tZGAgb3Igc2NyYXRjaC9hcnRpZmFjdCBmaWxlcykuIElmIGFuIHVucmVsYXRlZCB1bmNvbW1pdHRlZCBjaGFuZ2UgdG91Y2hlcyBhIGZpbGUgdGhhdCByZXF1aXJlcyBhIHNlY3VyaXR5IHBhdGNoLCBzdG9wIG9uIHRoYXQgcmVwbyBhbmQgcmVwb3J0IHRoZSBjb25mbGljdCBpbnN0ZWFkIG9mIG92ZXJ3cml0aW5nIHVzZXIgd29yay4KMy4gUnVuIHByb2FjdGl2ZSBsb2NhbCBhdWRpdHMgb24gYWN0aXZlIENvb2xpZnktZGVwbG95ZWQgcmVwb3MgZXZlbiB3aGVuIENvb2xpZnkgc2hvd3MgYG9rYDoKICAgLSBOb2RlIHByb2plY3RzOiBgbnBtIGF1ZGl0IC0tb21pdD1kZXZgIChhbmQgYG5wbSBhdWRpdGAgdG8gY2F0Y2ggc2hpcHBlZCBidWlsZGVyL21pZ3JhdG9yIGFydGlmYWN0cykuCiAgIC0gUHl0aG9uIHByb2plY3RzOiBgcGlwLWF1ZGl0YCAoaWYgaW5zdGFsbGVkIGluIHRoZSBwcm9qZWN0IHZlbnYgb3IgUEFUSCkgYW5kIGJhc2UtaW1hZ2UgcmV2aWV3IGluIGBEb2NrZXJmaWxlYC4KICAgLSBEb2NrZXJmaWxlczogdmVyaWZ5IGJhc2UgdGFncyBzdGF5IGN1cnJlbnQgYW5kIGltYWdlcyBpbmNsdWRlIG5vbi1pbnRlcmFjdGl2ZSBPUyBwYWNrYWdlIHVwZ3JhZGVzIChgYXBrIHVwZ3JhZGUgLS1uby1jYWNoZWAgb3IgYGFwdC1nZXQgdXBkYXRlICYmIGFwdC1nZXQgdXBncmFkZSAteSAmJiBybSAtcmYgL3Zhci9saWIvYXB0L2xpc3RzLypgKS4KCiMjIyAzLiBBcHBseSBTZWN1cml0eSBQYXRjaGVzIChGdWxsIEF1dG8tRml4KQoKMS4gQXBwbHkgdGFyZ2V0ZWQgZml4ZXMgaW4gcHJpb3JpdHkgb3JkZXI6CiAgIC0gRG9ja2VyZmlsZSBiYXNlIGltYWdlIC8gT1MgcGFja2FnZSB1cGdyYWRlcyBhbmQgY2xlYW51cCBvZiB1bm5lY2Vzc2FyeSBidWlsZC1zdGFnZSBhcnRpZmFjdHMgKGBAY2FwYWNpdG9yYCwgYEB0cmFwZXplZGV2YCwgdW51c2VkIEpBUnMpIHdoZW4gYSBDb21wb3NlIHRhcmdldCAoYHRhcmdldDogYnVpbGRlcmApIGlzIHNjYW5uZWQgYnkgQ29vbGlmeS4KICAgLSBMb2NrZmlsZSB1cGRhdGVzLCBkaXJlY3QgZGVwZW5kZW5jeSBidW1wcywgYW5kIGBvdmVycmlkZXNgIC8gY29uc3RyYWludHMuCiAgIC0gTWFqb3IgZGVwZW5kZW5jeSB1cGdyYWRlcyBwbHVzIG1pbmltYWwsIHdlbGwtc2NvcGVkIGNvZGUgb3IgaW1wb3J0IGFkYXB0YXRpb25zIChmb3IgZXhhbXBsZSBgem9kYCB2MyBpbXBvcnRzIG9yIHY0IEFQSSB1cGRhdGVzKSAqKm9ubHkqKiBpZiBuZWVkZWQgdG8gcmVzb2x2ZSBhbiBhY3Rpb25hYmxlIHZ1bG5lcmFiaWxpdHkgYW5kIHZlcmlmaWVkIGJ5IHRlc3RzL2J1aWxkcy4KMi4gUmUtY2hlY2sgW3BhdGNoaW5nLXBsYXlib29rLm1kXSguL3JlZmVyZW5jZXMvcGF0Y2hpbmctcGxheWJvb2subWQpIGlmIHlvdSBoaXQgYG5wbWAgYEVPVkVSUklERWAsIHN0dWJib3JuIG5lc3RlZCBgcGFja2FnZS1sb2NrLmpzb25gIHBpbnMsIG9yIG11bHRpLXN0YWdlIGltYWdlIGZpbmRpbmdzLgozLiBGb3IgYWN0aW9uYWJsZSB1cHN0cmVhbSB0aGlyZC1wYXJ0eSBpbWFnZSB1cGRhdGVzIChub24tbWFqb3IgcGF0Y2gvbWlub3IgYnVtcHMgaW4gQ29vbGlmeSBzZXJ2aWNlcy9zdGFja3MpOiB1cGRhdGUgdGhlIGltYWdlIHRhZyB2aWEgQ29tcG9zZS9Db29saWZ5IChgbWFuYWdlX3NlcnZpY2VgIC8gYG1hbmFnZV9hcHBsaWNhdGlvbmApIGFuZCByZWRlcGxveSBvciByZXN0YXJ0LiBEbyBub3QgcnVuIGF1dG9tYXRpYyBtYWpvciBkYXRhYmFzZSB2ZXJzaW9uIHVwZ3JhZGVzIChlLmcuLCBgcG9zdGdyZXM6MTZgIC0+IGAxN2ApIHdpdGhvdXQgZXhwbGljaXQgbWlncmF0aW9uIGNvbmZpcm1hdGlvbi4KCiMjIyA0LiBWZXJpZnkgTG9jYWxseSBCZWZvcmUgU3RhZ2luZwoKMS4gUnVuIHRoZSBwcm9qZWN0J3MgYWN0dWFsIGNoZWNrcyAqKmFmdGVyIHRoZSBmaW5hbCBlZGl0Kio6CiAgIC0gVHlwZWNoZWNrLCBsaW50ZXIgKGlmIHByZXNlbnQpLCB1bml0L2ludGVncmF0aW9uIHRlc3RzIChgbnBtIHRlc3RgLCBgbnB4IHRzYyAtLW5vRW1pdGAsIGBweXRlc3RgLCBldGMuKS4KICAgLSBQcm9kdWN0aW9uIGJ1aWxkIGFuZC9vciBgZG9ja2VyIGJ1aWxkYCAodGVzdGluZyBldmVyeSBDb21wb3NlIHN0YWdlL3RhcmdldCBkZXBsb3llZCB0byBDb29saWZ5LCBlLmcuLCBib3RoIGBidWlsZGVyYC9gbWlncmF0b3JgIGFuZCBgcnVubmVyYCksIHBsdXMgYGJhc2ggLW5gIG9uIG1vZGlmaWVkIHNoZWxsIHNjcmlwdHMuCjIuIFZlcmlmeSByZXNvbHZlZCB2ZXJzaW9ucyBkaXJlY3RseSBmcm9tIGBwYWNrYWdlLWxvY2suanNvbmAgLyBgbnBtIGxzYCAvIGBucG0gYXVkaXRgIC8gY29udGFpbmVyIGluc3BlY3Rpb24uCjMuICoqSGFyZCBnYXRlKio6IElmIHRlc3RzLCB0eXBlY2hlY2ssIG9yIERvY2tlciBidWlsZHMgZmFpbCBhbmQgY2Fubm90IGJlIGNsZWFubHkgcmVzb2x2ZWQsICoqZG8gbm90IGNvbW1pdCBvciBwdXNoKiogdGhhdCByZXBv4oCUbGVhdmUgbG9jYWwgd29yayBjbGVhcmx5IHJlcG9ydGVkIGZvciBtYW51YWwgcmV2aWV3LgoKIyMjIDUuIFNjb3BlZCBDb21taXQsIFB1c2ggJiBEZXBsb3kKCjEuIFN0YWdlICoqb25seSoqIHRoZSBmaWxlcyB5b3UgbW9kaWZpZWQgZm9yIHRoZSBzZWN1cml0eSBwYXRjaCAoYGdpdCBhZGQgPGV4cGxpY2l0IHBhdGhzPmApLiBOZXZlciB1c2UgYGdpdCBhZGQgLUFgIG9yIGBnaXQgYWRkIC5gLgoyLiBJbnNwZWN0IGBnaXQgc3RhdHVzIC1zYmAgYW5kIGBnaXQgZGlmZiAtLWNhY2hlZCAtLXN0YXRgIHRvIGNvbmZpcm0gbm8gc2VjcmV0cywgc2lnbmluZyBrZXlzLCBvciB1bnJlbGF0ZWQgZWRpdHMgYXJlIHN0YWdlZC4KMy4gQ29tbWl0IChgZml4KHNlY3VyaXR5KTogLi4uYCkgYW5kIHB1c2ggdG8gYG9yaWdpbiA8dHJhY2tlZC1icmFuY2g+YC4KNC4gVHJpZ2dlciBvciBtb25pdG9yIHRoZSBDb29saWZ5IGRlcGxveW1lbnQgKGBkZXBsb3lgIGlmIGF1dG8tZGVwbG95IGRpZCBub3Qgc3RhcnQgaW1tZWRpYXRlbHksIHRoZW4gcG9sbCBgZ2V0X2RlcGxveW1lbnRgIC8gYGxpc3RfZGVwbG95bWVudHNgKSB1bnRpbCBhIHRlcm1pbmFsIHN0YXRlIChgZmluaXNoZWRgIG9yIGBmYWlsZWRgKS4gSWYgZGVwbG95bWVudCBmYWlscywgaW5zcGVjdCBgZ2V0X2RlcGxveW1lbnRgIGFuZCBgZ2V0X2xvZ3NgIGltbWVkaWF0ZWx5LgoKIyMjIDYuIFBvc3QtRGVwbG95IFZlcmlmaWNhdGlvbiAoQ29vbGlmeSArIENJKQoKMS4gQ29uZmlybSBhbGwgdXBkYXRlZCBDb29saWZ5IGRlcGxveW1lbnRzIGFyZSBgZmluaXNoZWRgIGFuZCBydW5uaW5nIHRoZSBuZXdseSBwdXNoZWQgY29tbWl0IFNIQS4KMi4gQ2FsbCBgbGlzdF91bmhlYWx0aHlfcmVzb3VyY2VzYCAoYHNhbXBsZV9vbmx5OiB0cnVlYCkgYW5kIGNvbmZpcm0gY2x1c3RlciB1bmhlYWx0aHkgY291bnQgaXMgYDBgIChvciBpbnNwZWN0IGFuZCByZXBvcnQgYW55IHVuaGVhbHRoeSBzZXJ2aWNlIGltbWVkaWF0ZWx5KS4KMy4gUmUtcnVuIGBnZXRfdnVsbmVyYWJpbGl0aWVzYCAoYGFjdGlvbjogImxpc3QiYCBhbmQgYGFjdGlvbjogInJlc291cmNlImAgb24gZXZlcnkgcGF0Y2hlZCByZXNvdXJjZSkgdG8gY29uZmlybSBgYWN0aW9uczogW11gLCBgaW1hZ2VzLnVwZGF0ZTogMGAsIGFuZCBleHBlY3RlZCBgc2VjdXJpdHlfc3RhdHVzOiAib2siYC4KNC4gQ2hlY2sgR2l0SHViIEFjdGlvbnMgd29ya2Zsb3dzIGZvciBldmVyeSBwdXNoZWQgcmVwb3NpdG9yeSAoYGdoIHJ1biBsaXN0IC0tbGltaXQgNWAgLyBgZ2ggcnVuIHdhdGNoYCkgdW50aWwgYWxsIHRyaWdnZXJlZCBDSSBydW5zIGNvbXBsZXRlIGFuZCBwYXNzIChub3RlOiBBbmRyb2lkL0NJIGNoZWNrcyBtdXN0IHN0YXkgZ3JlZW4gdG9vKS4KCiMjIyA3LiBGaW5hbCBSZXBvcnQKClByZXNlbnQgYSBjb25jaXNlLCB2ZXJpZmlhYmxlIHN1bW1hcnkgY292ZXJpbmc6Ci0gKipQYXRjaGVkICYgRGVwbG95ZWQqKjogcmVwby9zZXJ2aWNlIG5hbWUsIGNvbW1pdCBTSEEsIGZpbGVzIGNoYW5nZWQsIGFuZCBDb29saWZ5IGRlcGxveW1lbnQgc3RhdHVzLgotICoqQ2hlY2tzIEV4ZWN1dGVkKio6IGV4YWN0IHRlc3QvdHlwZWNoZWNrL2J1aWxkL2F1ZGl0IGNvbW1hbmRzIGFuZCB0aGVpciBvYnNlcnZlZCBjb3VudHMvb3V0Y29tZXMsIHBsdXMgR2l0SHViIEFjdGlvbnMgQ0kgcnVuIHN0YXR1cy4KLSAqKkNvb2xpZnkgSGVhbHRoICYgUmVzY2FuKio6IGBsaXN0X3VuaGVhbHRoeV9yZXNvdXJjZXNgIHN1bW1hcnkgYW5kIHVwZGF0ZWQgYGdldF92dWxuZXJhYmlsaXRpZXNgIHN0YXRlLgotICoqUmVtYWluaW5nIC8gQmxvY2tlZCBJdGVtcyoqOiBhbnkgdXBzdHJlYW0gYG5vX2ZpeGAsIGB2ZXJzaW9uc191bmNoZWNrZWRgL2Bub3Rfc2Nhbm5lZGAgcmVzb3VyY2VzLCBza2lwcGVkIG1ham9yIERCIGJ1bXBzLCBvciByZXBvcyBoYWx0ZWQgYnkgdGVzdCBmYWlsdXJlcyBvciBjb25mbGljdGluZyBkaXJ0eSBmaWxlcy4K'
_seed_write skill-coolify-patching-playbook.md 'IyBDb29saWZ5IFNlY3VyaXR5IFBhdGNoaW5nIFBsYXlib29rCgojIyBLbm93biBDb29saWZ5IEFwcGxpY2F0aW9uLXRvLVJlcG8gTWFwCgpBbHdheXMgcXVlcnkgQ29vbGlmeSBkeW5hbWljYWxseSBmaXJzdCAoYGdldF92dWxuZXJhYmlsaXRpZXNgLCBgZ2V0X2FwcGxpY2F0aW9uYCwgYGdldF9zZXJ2aWNlYCkgdG8gY2F0Y2ggbmV3bHkgYWRkZWQgcmVzb3VyY2VzLiBLbm93biBsb2NhbCBjaGVja291dHMgdW5kZXIgYC9ob21lL3RoaWVzL1Byb2plY3RzL2A6Cgp8IENvb2xpZnkgVVVJRCB8IFJlcG8gUGF0aCB8IERlZmF1bHQgQnJhbmNoIHwgS2V5IEJ1aWxkIC8gVGVzdCBDaGVja3MgfAp8IC0tLSB8IC0tLSB8IC0tLSB8IC0tLSB8CnwgYHVhaDkwb3U2bnAxNjZ0MDNzZ3AydmRuaGAgfCBgL2hvbWUvdGhpZXMvUHJvamVjdHMvaW1taWNoLXJjbG9uZS1jb29saWZ5YCB8IGBtYXN0ZXJgIHwgYGJhc2ggLW4gaW5zdGFsbC5zaCB1cGRhdGUtcmNsb25lLnNoIGltbWljaC1tbC1iYWxhbmNlci9yZW5kZXItbmdpbnguc2hgLCBgZG9ja2VyIGJ1aWxkYCB8CnwgYGJ4end1amJuZmJlemN3Nm90Mndwd3VxOGAgfCBgL2hvbWUvdGhpZXMvUHJvamVjdHMvQW5raS1XZWJNQ1BgIHwgYG1haW5gIHwgYGVudiAtdSBTRVNTSU9OX1NFQ1JFVCAudmVudi9iaW4vcHl0aG9uIC1tIHB5dGVzdCB0ZXN0cy8gLXFgLCBgZG9ja2VyIGJ1aWxkYCB8CnwgYHhtbzRpaXc4cDV4djl2MHZnbGhocHYxb2AgfCBgL2hvbWUvdGhpZXMvUHJvamVjdHMvT3BlbkNvZGUtV2ViYCB8IGBtYWluYCB8IGBiYXNoIC1uIGVudHJ5cG9pbnQuc2hgLCBgZG9ja2VyIGJ1aWxkYCB8CnwgYGIyNXo3YnMzNDV1dGUxZTF2a3J2dXp6Z2AgfCBgL2hvbWUvdGhpZXMvUHJvamVjdHMvc3R1ZHloYWJpdGAgfCBgbWFzdGVyYCB8IEJhY2tlbmQgJiBXZWIgdHlwZWNoZWNrL3Rlc3RzL2J1aWxkIHBlciBgc3R1ZHloYWJpdC9BR0VOVFMubWRgIHwKfCBga2RvdnVvb2xsaTI4ejc0aWV1bWg1ZGhmYCB8IGAvaG9tZS90aGllcy9Qcm9qZWN0cy9SdW5GbG93YCB8IGBtYXN0ZXJgIHwgYGNkIFdlYiAmJiBucG0gdGVzdGAgKEplc3QsIG5vdCBWaXRlc3QpLCBgbnB4IHRzYyAtLW5vRW1pdCAmJiBucG0gcnVuIGJ1aWxkYCwgYGRvY2tlciBidWlsZGAgKGBidWlsZGVyYCArIGBydW5uZXJgKSB8Cgo+IE5vdGU6IEtlZXAgdW5yZWxhdGVkIHVudHJhY2tlZC9kaXJ0eSBmaWxlcyB1bnRvdWNoZWQgaW4gYWxsIGNoZWNrb3V0cyAoZm9yIGV4YW1wbGUgYEFHRU5UUy5tZGAgb3IgbG9jYWwgd29ya3NwYWNlIGFydGlmYWN0cykuCgojIyBDb21tb24gVnVsbmVyYWJpbGl0eSBGaXggUGF0dGVybnMKCiMjIyAxLiBNdWx0aS1TdGFnZSBEb2NrZXJmaWxlcyAoYGJ1aWxkZXJgIC8gYG1pZ3JhdG9yYCBUYXJnZXRzKQotIENvb2xpZnkgc2NhbnMgKiphbGwqKiBkZXBsb3llZCBDb21wb3NlIHNlcnZpY2UgaW1hZ2VzLCBpbmNsdWRpbmcgc2VydmljZXMgdGFyZ2V0aW5nIGBidWlsZGVyYCAoZS5nLiwgUnVuRmxvdydzIGBtaWdyYXRvcmApLgotIFVwZGF0aW5nIGBydW5uZXJgIGFsb25lIGxlYXZlcyBDVkVzIGV4cG9zZWQgaW4gYG1pZ3JhdG9yYC4KLSBBZnRlciBgbnBtIHJ1biBidWlsZGAgaW4gYGJ1aWxkZXJgLCByZW1vdmUgdW51c2VkIG5hdGl2ZS9tb2JpbGUgYnVpbGQgYXJ0aWZhY3RzIGlmIG5vdCBuZWVkZWQgYXQgcnVudGltZS9taWdyYXRpb24gdGltZSAoZm9yIGV4YW1wbGUgYHJtIC1yZiAvYXBwL25vZGVfbW9kdWxlcy9AY2FwYWNpdG9yIC9hcHAvbm9kZV9tb2R1bGVzL0B0cmFwZXplZGV2YCwgd2hpY2ggZWxpbWluYXRlcyBidW5kbGVkIEpBUnMgbGlrZSBganNvbi0qLmphcmApLiBPbmx5IHN0cmlwIGRpcmVjdG9yaWVzIGFmdGVyIHZlcmlmeWluZyBtaWdyYXRpb24gY29tbWFuZHMgZG8gbm90IGltcG9ydCB0aGVtLgoKIyMjIDIuIGBucG1gIGBFT1ZFUlJJREVgICYgU3R1YmJvcm4gTmVzdGVkIExvY2tmaWxlIFBpbnMKLSBgbnBtID49IDEwYCByZWplY3RzIGBFT1ZFUlJJREVgIGlmIGBvdmVycmlkZXMuPHBrZz5gIGNvbmZsaWN0cyB3aXRoIGEgdmVyc2lvbiByYW5nZSBsaXN0ZWQgZGlyZWN0bHkgaW4gYHBhY2thZ2UuanNvbmAgYGRlcGVuZGVuY2llc2Agb3IgYGRldkRlcGVuZGVuY2llc2AuIEFsd2F5cyB1cGRhdGUgdGhlIGRpcmVjdCBkZXBlbmRlbmN5IHJhbmdlIGluIGBwYWNrYWdlLmpzb25gIGFsb25nc2lkZSBhZGRpbmcgYG92ZXJyaWRlc2AuCi0gU2NvcGVkIG5lc3RlZCBvdmVycmlkZXMgKGUuZy4sIGAicmVwbGFjZSI6IHsgIm1pbmltYXRjaCI6ICJeMy4xLjUiIH1gKSBtYXkgKipub3QqKiByZXdyaXRlIGFuIGFscmVhZHktcGlubmVkIG5lc3RlZCBlbnRyeSBpbnNpZGUgYHBhY2thZ2UtbG9jay5qc29uYCBkdXJpbmcgaW5jcmVtZW50YWwgYG5wbSBpbnN0YWxsYC4gUmVtb3ZlIHRoZSBzdGFsZSBuZXN0ZWQgYG5vZGVfbW9kdWxlcy88cGFyZW50Pi9ub2RlX21vZHVsZXMvPHBrZz5gIGVudHJ5IGluIGBwYWNrYWdlLWxvY2suanNvbmAgKG9yIHJlZ2VuZXJhdGUgYWZmZWN0ZWQgbG9ja2ZpbGUgc3VidHJlZXMpIGFuZCBydW4gYG5wbSBpbnN0YWxsYCArIGBucG0gbHMgPHBrZz5gIHRvIGNvbmZpcm0gZGVkdXBsaWNhdGlvbi4KCiMjIyAzLiBQeXRob24gQmFzZSBJbWFnZSBVcGdyYWRlcyAmIE5hdGl2ZSBXaGVlbHMKLSBXaGVuIGJ1bXBpbmcgYHB5dGhvbjozLngtc2xpbWAgKGUuZy4sIGAzLjE1LXNsaW1gKSwgZW5zdXJlIGRlcGVuZGVuY2llcyB3aXRob3V0IHByZWJ1aWx0IHdoZWVscyBvciBkcm9wcGVkIFB5dGhvbiA8My4xNCBzdGRsaWIvZXh0ZW5zaW9uIGNvbnN0cmFpbnRzIGFyZSBnYXRlZCBjbGVhbmx5IHdpdGggZW52aXJvbm1lbnQgbWFya2VycyAoZS5nLiwgYHpzdGFuZGFyZD49MC4yMzsgcHl0aG9uX3ZlcnNpb24gPCAiMy4xNCJgIHdoZW4gc3RkbGliIGBjb21wcmVzc2lvbi56c3RkYCBhcHBsaWVzKSwgYW5kIHJ1biBmdWxsIGBweXRlc3RgIGxvY2FsbHkgYmVmb3JlIHB1c2hpbmcuCi0gQWx3YXlzIGZvbGxvdyBPUy1wYWNrYWdlIHVwZGF0ZXMgaW4gRG9ja2VyZmlsZXMgd2l0aCBjYWNoZSBjbGVhbnVwIChgYXB0LWdldCB1cGRhdGUgJiYgYXB0LWdldCB1cGdyYWRlIC15ICYmIHJtIC1yZiAvdmFyL2xpYi9hcHQvbGlzdHMvKmAgb3IgYGFwayB1cGdyYWRlIC0tbm8tY2FjaGVgKS4KCiMjIyA0LiBQcm9hY3RpdmUgTG9jYWwgQXVkaXRzCi0gUnVuIGBucG0gYXVkaXRgIChhbmQgYG5wbSBhdWRpdCAtLW9taXQ9ZGV2YCkgaW5zaWRlIE5vZGUgd2ViL2JhY2tlbmQgcGFja2FnZXMuCi0gSWYgYG5wbSBhdWRpdCBmaXhgIHByb3Bvc2VzIGJyZWFraW5nIG1ham9yIGJ1bXBzLCBpbnNwZWN0IHJlbGVhc2Ugbm90ZXMvY2hhbmdlbG9ncywgY2hlY2sgYWZmZWN0ZWQgaW1wb3J0cyBhY3Jvc3MgdGhlIHJlcG8sIGFwcGx5IG1pbmltYWwgY29kZSBmaXhlcyBpZiBjbGVhbiwgYW5kIHJlcXVpcmUgMTAwJSBwYXNzaW5nIHVuaXQgdGVzdHMgKyBgdHNjIC0tbm9FbWl0YCArIHByb2R1Y3Rpb24gYnVpbGQgYmVmb3JlIGNvbW1pdHRpbmcuCi0gSWYgYHBpcC1hdWRpdGAgaXMgaW5zdGFsbGVkIChgd2hpY2ggcGlwLWF1ZGl0YCBvciBpbnNpZGUgYC52ZW52L2Jpbi9waXAtYXVkaXRgKSwgcnVuIGl0IGFnYWluc3QgYHJlcXVpcmVtZW50cy50eHRgIC8gYWN0aXZlIGVudmlyb25tZW50OyBpZiBub3QgaW5zdGFsbGVkLCBub3RlIHRoYXQgcHJvYWN0aXZlbHkgaW4gdGhlIHJlcG9ydCByYXRoZXIgdGhhbiBmYWlsaW5nIHNpbGVudGx5LgoKIyMjIDUuIFVwc3RyZWFtIFRoaXJkLVBhcnR5IEltYWdlcyAoYGltYWdlcy51cGRhdGUgPiAwYCkKLSBTYWZlIHRvIGF1dG9tYXRlOiBzYW1lLW1ham9yIHNlY3VyaXR5L3BhdGNoIHRhZyB1cGRhdGVzIG9uIHN0YXRlbGVzcyB0b29scyBvciBzaWRlY2FycyB3aGVuIENvb2xpZnkgcmVjb21tZW5kcyBgaW1hZ2VzLnVwZGF0ZSA+IDBgIGFuZCBoZWFsdGggY2hlY2tzIGNvbmZpcm0gY2xlYW4gcmVzdGFydC4KLSBSZXF1aXJlcyBtYW51YWwgcmV2aWV3IChyZXBvcnQsIGRvIG5vdCBhdXRvLWJ1bXApOiBtYWpvciBkYXRhYmFzZS9zdGF0ZWZ1bCBlbmdpbmUgdXBncmFkZXMgKGBwb3N0Z3Jlc2AsIGBtYXJpYWRiYCwgYHJlZGlzYCBtYWpvciBqdW1wcykgb3IgYG5vX2ZpeGAgdXBzdHJlYW0gaW1hZ2VzLgo='
_seed_write quota-bridge.py '__QUOTA_BRIDGE_B64__'
fi
ag_dir="/root/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config"
if [ -d "$SEED_DIR" ]; then
  for f in "$SEED_DIR"/provider-auth-*.bin; do
    [ -f "$f" ] || continue
    base=$(basename "$f")
    if [ ! -s "/root/.t3/userdata/secrets/$base" ]; then
      cp "$f" "/root/.t3/userdata/secrets/$base" && echo "seeded $base" || echo "seed failed: $base"
    fi
  done
  if [ -f "$SEED_DIR/codex-auth.json" ] && [ ! -s /root/.codex/auth.json ]; then
    cp "$SEED_DIR/codex-auth.json" /root/.codex/auth.json && echo "seeded codex-auth.json" || echo "seed failed: codex-auth.json"
  fi
  if [ -f "$SEED_DIR/codex-config.toml" ]; then
    cp "$SEED_DIR/codex-config.toml" /root/.codex/config.toml && echo "synced codex-config.toml" || echo "sync failed: codex-config.toml"
  fi
  if [ -f "$SEED_DIR/opencode-auth.json" ] && [ ! -s /root/.local/share/opencode/auth.json ]; then
    cp "$SEED_DIR/opencode-auth.json" /root/.local/share/opencode/auth.json && echo "seeded opencode-auth.json" || echo "seed failed: opencode-auth.json"
  fi
  if [ -f "$SEED_DIR/opencode.jsonc" ]; then
    cp "$SEED_DIR/opencode.jsonc" /root/.config/opencode/opencode.jsonc && echo "synced opencode.jsonc" || echo "sync failed: opencode.jsonc"
  fi
  if [ -f "$SEED_DIR/t3-settings.json" ] && [ ! -s /root/.t3/userdata/settings.json ]; then
    cp "$SEED_DIR/t3-settings.json" /root/.t3/userdata/settings.json && echo "seeded t3-settings.json" || echo "seed failed: t3-settings.json"
  fi
  mkdir -p "$ag_dir/skills/coolify-security-patch/references" || true
  if [ -f "$SEED_DIR/antigravity-mcp.json" ]; then
    cp "$SEED_DIR/antigravity-mcp.json" "$ag_dir/mcp_config.json" && echo "synced antigravity mcp_config.json" || echo "sync failed: antigravity mcp_config.json"
  fi
  if [ -f "$SEED_DIR/skill-coolify-security-patch.md" ]; then
    cp "$SEED_DIR/skill-coolify-security-patch.md" "$ag_dir/skills/coolify-security-patch/SKILL.md" && echo "synced skill coolify-security-patch" || echo "sync failed: skill"
  fi
  if [ -f "$SEED_DIR/skill-coolify-patching-playbook.md" ]; then
    cp "$SEED_DIR/skill-coolify-patching-playbook.md" "$ag_dir/skills/coolify-security-patch/references/patching-playbook.md" || echo "sync failed: playbook"
  fi
fi
if [ -s /root/.t3/userdata/settings.json ]; then
  jq '.linkedEnvironmentsEnabled = true | .providerInstances.claudeAgent //= {"driver":"claudeAgent","enabled":false} | .usageLimitSources["local-quota"] = {"kind":"http","label":"Antigravity & Z.AI","url":"http://127.0.0.1:3774/usage-limits","managementKey":"","enabled":true}' /root/.t3/userdata/settings.json > /root/.t3/userdata/settings.json.tmp \
    && mv /root/.t3/userdata/settings.json.tmp /root/.t3/userdata/settings.json \
    && echo "merged linkedEnvironmentsEnabled and usageLimitSources into settings.json" \
    || { rm -f /root/.t3/userdata/settings.json.tmp; echo "settings merge skipped (non-fatal)"; }
else
  jq -n '.linkedEnvironmentsEnabled = true | .providerInstances.claudeAgent = {"driver":"claudeAgent","enabled":false} | .usageLimitSources["local-quota"] = {"kind":"http","label":"Antigravity & Z.AI","url":"http://127.0.0.1:3774/usage-limits","managementKey":"","enabled":true}' > /root/.t3/userdata/settings.json.tmp \
    && mv /root/.t3/userdata/settings.json.tmp /root/.t3/userdata/settings.json \
    && echo "initialized settings.json with linkedEnvironmentsEnabled and usageLimitSources" \
    || { rm -f /root/.t3/userdata/settings.json.tmp; echo "settings init skipped (non-fatal)"; }
fi
chmod 600 /root/.codex/auth.json /root/.codex/config.toml /root/.local/share/opencode/auth.json /root/.t3/userdata/secrets/provider-auth-*.bin /root/.t3/userdata/settings.json "$ag_dir/mcp_config.json" 2>/dev/null || true
# ---- Revoke stale pairing tokens (non-fatal) ----
python3 - <<'PY_REVOKE' || echo "pairing cleanup failed (non-fatal)"
import json, subprocess
try:
  out = subprocess.check_output(["t3", "auth", "pairing", "list", "--json", "--base-dir", "/root/.t3"], text=True, timeout=15)
  data = json.loads(out) if out.strip() else []
  items = data if isinstance(data, list) else (data.get("tokens") or data.get("pairings") or data.get("items") or []) if isinstance(data, dict) else []
  for item in items:
    if not isinstance(item, dict):
      continue
    pid = item.get("id") or item.get("credentialId")
    if pid:
      subprocess.run(["t3", "auth", "pairing", "revoke", "--base-dir", "/root/.t3", str(pid)], check=False, timeout=15)
except Exception as e:
  print("pairing cleanup skipped:", e)
PY_REVOKE
: > /root/.t3/userdata/last-pairing.txt
chmod 600 /root/.t3/userdata/last-pairing.txt
trap - ERR
set +e
exec 3> >(python3 -u -c '
import re, sys
sys.stdin.reconfigure(encoding="utf-8", errors="replace")
sys.stdout.reconfigure(encoding="utf-8", errors="replace")
_plain_url = re.compile(r"http://(?:[0-9.]+|localhost|\[::\]):3773", re.I)
_enc_url = re.compile(r"http%3A%2F%2F(?:[0-9.]+|localhost|\[::\])%3A3773", re.I)
_secret = re.compile(r"(?i)(token|secret|pairing|password|passphrase|api[_-]?key|connection string|app link|t3code://|pair\?url=|%23token%3D|#token=|bearer\s+[a-z0-9._~+/-]{8,})")
with open("/root/.t3/userdata/last-pairing.txt", "a", encoding="utf-8", errors="replace") as pf:
  for line in sys.stdin:
    if _secret.search(line) or any(c in line for c in "█▀▄"):
      clean = _plain_url.sub("https://t3.schuelken.uk", line)
      clean = _enc_url.sub("https%3A%2F%2Ft3.schuelken.uk", clean)
      pf.write(clean)
      pf.flush()
      if line.lstrip().startswith("App link:"):
        print("Pairing info written privately to /root/.t3/userdata/last-pairing.txt (hidden from logs).", flush=True)
    else:
      sys.stdout.write(line)
      sys.stdout.flush()
')
filter_pid=$!
quota_pid=""
if [ -f "$SEED_DIR/quota-bridge.py" ]; then
  python3 "$SEED_DIR/quota-bridge.py" >/dev/null 2>&1 &
  quota_pid=$!
  echo "started local quota bridge on 127.0.0.1:3774 (pid=$quota_pid)"
fi
t3 serve --host 0.0.0.0 --port 3773 --no-browser --mode web --lan >&3 2>&1 &
serve_pid=$!
exec 3>&-
stopping=0
sleep_pid=""
on_term() {
  stopping=1
  [ -n "${serve_pid:-}" ] && kill -TERM "$serve_pid" 2>/dev/null || true
  [ -n "${quota_pid:-}" ] && kill -TERM "$quota_pid" 2>/dev/null || true
  [ -n "${sleep_pid:-}" ] && kill -TERM "$sleep_pid" 2>/dev/null || true
}
trap on_term TERM INT
rc=0
while :; do
  wait "$serve_pid"
  rc=$?
  if [ "$stopping" -eq 1 ] && kill -0 "$serve_pid" 2>/dev/null; then
    continue
  fi
  break
done
filter_alive=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  kill -0 "$filter_pid" 2>/dev/null || { filter_alive=0; break; }
  case "$(cat "/proc/$filter_pid/stat" 2>/dev/null || true)" in
    *") Z "*) filter_alive=0; break ;;
    *) filter_alive=1 ;;
  esac
  sleep 0.05
done
[ "$filter_alive" -eq 0 ] && wait "$filter_pid" 2>/dev/null || true
if [ "$stopping" -eq 1 ]; then
  exit "$rc"
fi
echo "T3 SERVE EXITED rc=$rc - retrying in 300s (container kept alive for log inspection)"
sleep 300 &
sleep_pid=$!
wait "$sleep_pid" 2>/dev/null || true
if [ "$stopping" -eq 1 ]; then
  exit 0
fi
exit "$rc"
