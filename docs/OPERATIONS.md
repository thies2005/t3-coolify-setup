# Operations Runbook

Operational procedures for maintaining, deploying, verifying, and troubleshooting the Coolify-hosted T3 Code service (`t3code`).

> **Note on verification:** Details derived from `coolify/start.sh`, `coolify/build-compose.py`, `coolify/docker-compose.yml`, `skills/coolify-security-patch/`, and live Coolify service state were verified on 2026-11-26.

## Service Profile

- **Coolify Service UUID:** `5oiiim3hqxuahfgppm2me4c3` (`t3code`)
- **Host / Arch:** `coolify2` (`arm64`), exposed behind Traefik at `https://t3.schuelken.uk` (internal port `3773`)
- **Base Image Policy:** `node:22-bookworm` (moving tag kept deliberately so Coolify redeploys pick up Node 22.x and Debian Bookworm security updates; pin a multi-arch manifest digest in `coolify/build-compose.py` only if bit-for-bit reproducibility is required)
- **Resources & Lifecycle (`coolify/docker-compose.yml`):**
  - `hostname: t3code`, `mem_limit: 4g`, `cpus: 2.0`, `shm_size: 1gb`
  - Default Docker seccomp + AppArmor isolation preserved; `T3CODE_SERVER_BROWSER_SANDBOX=0` + Chromium Debian runtime libs/fonts installed in `start.sh` so remote browser tabs and HTML previews work without host changes or weakening container security
  - `restart: unless-stopped`, `stop_grace_period: 45s`
  - `working_dir: /workspace`
- **CLIs (persisted in `/root/.t3/npm-global`, verified on boot):**
  - `t3` via `T3_VERSION`
  - `@opencode/cli` via `OPENCODE_VERSION` (replaces the legacy `opencode-ai` package)
  - `@openai/codex` via `CODEX_VERSION`
- **Coolify Service Environment Variables (secrets injected at runtime, never stored in repo files):**
  - `COOLIFY_MCP_TOKEN` — Bearer token for `https://coolify.schuelken.uk/mcp` (Antigravity & Codex)
  - `CLOUDBRIDGE_PLAY_MCP_TOKEN` — Bearer token for `https://play-mcp.schuelken.uk/mcp` (Antigravity & Codex)
  - `RUNFLOW_MCP_TOKEN` — Query token for `https://runflow.schuelken.uk/mcp/public` (Antigravity)
- **Persistent Volumes:**
  - `t3-home` -> `/root/.t3` (T3 userdata, secrets, SSH keys, gitconfig, seed dir, npm-global)
  - `codex-home` -> `/root/.codex`
  - `opencode-share` -> `/root/.local/share/opencode`
  - `opencode-config` -> `/root/.config/opencode`
  - `workspace` -> `/workspace`

---

## Deploy Workflow

`coolify/docker-compose.yml` is generated from `coolify/start.sh`; **never edit `docker-compose.yml` by hand**.

1. **Edit `coolify/start.sh`** (or update the base64 skill payloads inside `coolify/start.sh` if modifying `skills/coolify-security-patch/`).
   - Keep all secrets out of `coolify/start.sh`, `coolify/docker-compose.yml`, and docs; manage `COOLIFY_MCP_TOKEN`, `CLOUDBRIDGE_PLAY_MCP_TOKEN`, and `RUNFLOW_MCP_TOKEN` exclusively as Coolify service environment variables (`manage_env`).
2. **Validate shell syntax:**
   ```bash
   bash -n /home/thies/Projects/t3/coolify/start.sh
   ```
3. **Regenerate the Compose file and base64 payload:**
   ```bash
   python3 /home/thies/Projects/t3/coolify/build-compose.py
   ```
   - Outputs `/home/thies/Projects/t3/coolify/docker-compose.yml` (with `$` escaped as `$$` inside `command`) and `/tmp/opencode/compose.b64` (auto-creating `/tmp/opencode`).
4. **Push updated Compose to Coolify and deploy:**
   - Pass the contents of `/tmp/opencode/compose.b64` as `docker_compose_raw` (base64-encoded Compose) via the Coolify MCP `manage_service` tool (or Coolify UI) for service `5oiiim3hqxuahfgppm2me4c3`.
   - Trigger an instant deploy / restart (`deploy` or `control` in Coolify MCP) and monitor the deployment until `finished`.

### Upgrade the CLIs

By default, each boot resolves the npm `latest` tag for T3, OpenCode, and Codex. The script reuses a matching install and installs a different version only when needed. If npm cannot resolve the tag, the script uses a working installed version when one is available.

To pin or roll back one CLI, set its version variable in the Coolify service environment to an exact npm version without the `v` prefix. Redeploy with the existing `t3-home` volume and check the `versions:` line in the boot log. An empty value or `latest` resumes tracking the tag.

---

## Verification Checklist

After any deploy or restart:

1. **Coolify health & status:**
   - Confirm service `5oiiim3hqxuahfgppm2me4c3` reports `running:healthy` (e.g., via Coolify `get_service` and `list_unhealthy_resources`).
   - Docker healthcheck (`coolify/docker-compose.yml`):
     - Command: `curl -fsS http://127.0.0.1:3773/api/auth/session`
     - Interval `15s`, timeout `5s`, retries `5`, `start_period: 300s`.
2. **External HTTPS check:**
   ```bash
   curl -fsS -o /dev/null -w '%{http_code}\n' https://t3.schuelken.uk/api/auth/session
   ```
   - Expected: `200` (reported verified on 2026-11-18).
3. **Expected boot-log lines (`get_logs`):**
   - CLI version check, with example versions:
     ```text
     versions: t3=t3 v0.1.13 (/root/.t3/npm-global/bin/t3) opencode=opencode v2.4.2 (/root/.t3/npm-global/bin/opencode) codex=codex-cli 0.172.0 (/root/.t3/npm-global/bin/codex)
     ```
   - Config & skill sync:
     ```text
     synced codex-config.toml
     synced opencode.jsonc
     synced antigravity mcp_config.json
     synced skill coolify-security-patch
     ```
     (On a brand-new volume with optional auth seeds present in `/root/.t3/seed/`, `seeded <file>` lines also appear.)
   - Settings merge & local quota bridge:
     - Existing volume: `merged linkedEnvironmentsEnabled and usageLimitSources into settings.json`
     - Cold boot (no prior `settings.json`): `initialized settings.json with linkedEnvironmentsEnabled and usageLimitSources`
     - Quota bridge (`coolify/quota-bridge.py`): `started local quota bridge on 127.0.0.1:3774 (pid=...)` (serves Antigravity & Z.AI GLM usage windows to T3's **Usage → Limits** panel)
   - Pairing redaction notice (when `t3 serve` emits `App link:`):
     ```text
     Pairing info written privately to /root/.t3/userdata/last-pairing.txt (hidden from logs).
     ```

---

## Logs & Scheduled-Task Inspection Tricks

### Secret-Redaction Log Filter

`coolify/start.sh` redirects `t3 serve` stdout and stderr through a Python filter (`exec 3> >(...)`):

- Any line matching `token`, `secret`, `pairing`, `password`, `passphrase`, `api_key`/`api-key`, `connection string`, `app link`, `t3code://`, `pair?url=`, `%23token=`, `#token=`, `bearer <8+ chars>`, or QR block glyphs (`█`, `▀`, `▄`) is **diverted out of container stdout** and appended to `/root/.t3/userdata/last-pairing.txt` (`chmod 600`).
- Local `http://<ip|localhost|[::]>:3773` URLs in diverted lines are rewritten to `https://t3.schuelken.uk`.
- Only `App link:` prints a public placeholder line to container logs.
- **Gotcha:** Benign operational or error log lines from `t3 serve` that happen to contain words like `token` or `pairing` will also be diverted into `last-pairing.txt` rather than appearing in Coolify `get_logs`. Check `last-pairing.txt` inside the container if a pairing/auth error seems missing from stdout.

### Coolify Scheduled-Task Command Workaround

When you need to run a quick diagnostic command inside the service via Coolify without interactive terminal access:

- **Command length limit:** Keep Coolify scheduled-task commands **under 500 characters** (operational Coolify constraint).
- **Workflow:** Create or update a scheduled task targeting the service (`manage_scheduled_task`), trigger it immediately (`execute` / run now), and read its stdout/stderr via `list_scheduled_task_executions`. Clean up or disable the temporary scheduled task afterward. *(Check the active Coolify MCP tool schema for exact parameter names before invoking.)*

---

## Rollback

This repository is tracked in Git (`thies2005/t3-coolify-setup`).

- **Primary rollback path:** Either `git checkout <commit> -- coolify/start.sh coolify/quota-bridge.py coolify/build-compose.py`, re-run `python3 coolify/build-compose.py`, and push to Coolify — **or** restore the previous `docker_compose_raw` directly from Coolify's deployment history for service `5oiiim3hqxuahfgppm2me4c3` and redeploy.

---

## Rebuild & Image-Pull Survival Matrix

Every component of the Coolify deployment is engineered to survive `docker compose pull`, Coolify **Redeploy / Force Rebuild**, and upstream `node:22-bookworm` base image updates without manual intervention:

| Component | How It Survives Rebuilds & Image Pulls |
| --- | --- |
| **Container entrypoint (`start.sh`) & quota bridge (`quota-bridge.py`)** | Gzip+base64 embedded directly in `coolify/docker-compose.yml` `command:` (pushed to Coolify `docker_compose_raw`). No external host bind-mounts required. |
| **T3, OpenCode, and Codex CLIs** | Installed under `/root/.t3/npm-global` on the `t3-home` volume. Boot checks the installed versions against npm's `latest` tags or the configured exact versions. |
| **OS packages, Chromium libs/fonts & `systemd-inhibit` shim** | Installed automatically by `start.sh` on every fresh container boot before `t3 serve` starts (`ripgrep`, `jq`, `gh`, `libnss3`, `libgbm1`, `fonts-liberation`, etc. + `/usr/local/bin/systemd-inhibit`). |
| **Remote browser tabs & HTML previews** | `T3CODE_SERVER_BROWSER_SANDBOX=0` is set in Compose env while preserving default Docker seccomp + AppArmor; `chrome-headless-shell` lives on `t3-home:/root/.t3/tools/`. |
| **Provider MCP configs & secrets** | Rendered fresh on every boot from Coolify service env vars (`COOLIFY_MCP_TOKEN`, `CLOUDBRIDGE_PLAY_MCP_TOKEN`, `RUNFLOW_MCP_TOKEN`, stored in Coolify DB with `redact_all_env_values_in_logs: true`). |
| **T3 settings & Usage → Limits (`Antigravity` + `Z.AI GLM`)** | `start.sh` non-destructively `jq`-merges `linkedEnvironmentsEnabled: true` and `usageLimitSources["local-quota"]` into `/root/.t3/userdata/settings.json` on every boot while preserving all UI settings, and starts `quota-bridge.py` on `127.0.0.1:3774`. |
| **Provider auth, threads, linked envs & workspaces** | Persisted across 5 Docker named volumes: `t3-home` (`/root/.t3`), `codex-home` (`/root/.codex`), `opencode-share` (`/root/.local/share/opencode`, including `opencode.db`), `opencode-config` (`/root/.config/opencode`), and `workspace` (`/workspace`). |
| **Local workstation (`ubuntu`) quota bridge** | Runs as an enabled `systemd --user` service (`systemd/t3-quota-bridge.service`), surviving reboots and T3 AppImage updates. |

---

## Troubleshooting

### 1. `npm install -g` `EEXIST` Crash-Loop (Historical)
- **Symptom:** Container failed during boot with `npm ERR! code EEXIST` on `/root/.t3/npm-global/bin/opencode` (or `.opencode-ai-*` temp directories) left over on the persistent `t3-home` volume.
- **Mitigation in `start.sh`:** Before installing any pinned CLI (`t3`, `opencode-ai`, `@openai/codex`), `start.sh` removes the binary symlink in `/root/.t3/npm-global/bin/` and any leftover staging directories (`lib/node_modules/.t3-*`, `.opencode-ai-*`, `@openai/.codex-*`) whenever the installed version does not match the pin.
- **If it ever recurs:** Open Coolify Terminal (available during the 300s `ERR` sleep) and inspect `/root/.t3/npm-global/bin` and `/root/.t3/npm-global/lib/node_modules`.

### 2. "Unhealthy-but-Up" & Keepalive Sleep Semantics
`coolify/start.sh` intentionally avoids instant crash-loops so you can read logs and open a shell:

- **Pre-serve boot error (`ERR` trap):** Prints `STARTUP FAILED (exit $rc) at line $LINENO` and sleeps **300s** (interruptible by `SIGTERM`/`SIGINT`) before exiting.
- **`t3 serve` unexpected exit:** Prints `T3 SERVE EXITED rc=$rc - retrying in 300s (container kept alive for log inspection)` and sleeps **300s** before exiting, after which Docker's `restart: unless-stopped` restarts the container.
- **Cold-boot `start_period: 300s`:** On a fresh container, `apt-get install` (`ripgrep`, `jq`, etc.) and any missing npm global installs can take a minute or two. Docker ignores failing healthchecks during the 300s `start_period`, though Coolify may temporarily display `starting` / `unhealthy` if it exceeds that window or while stuck in a 300s error sleep.
- **TERM-safe wrapper:** `SIGTERM`/`SIGINT` sets `stopping=1`, forwards `TERM` to both `serve_pid` and `sleep_pid`, and waits up to ~1s (`20 * 0.05s`) for the Python log filter (`filter_pid`) to drain before exiting cleanly within `stop_grace_period: 45s`.

### 3. Pairing Token Gotchas
- **`last-pairing.txt` lifecycle:** Every container boot revokes all existing pairing tokens (`t3 auth pairing list` -> `revoke`), truncates `/root/.t3/userdata/last-pairing.txt` (`chmod 600`), and captures `t3 serve`'s initial pairing output there.
- **Short code vs. long token:** `t3 environment link --pairing-code <CODE>` requires the **short 12-character code** from the `App link:` line (`...#token=XXXX`) — **not** the long `Token:` value.
- **Single-attempt burn:** One failed pairing attempt consumes the token. If a link attempt fails, rotate/generate a new token in Coolify Terminal:
  ```bash
  t3 pair --base-dir /root/.t3
  ```
  (Note: interactive `t3 pair` prints directly to your terminal rather than `last-pairing.txt`.)

### 4. Expired Environment Link Renewal
- Environment links carry an expiration date (for example, `laptop -> server` expires `2026-12-18`).
- To renew an expired link:
  1. Generate a fresh pairing code on the target host (`t3 pair --base-dir /root/.t3` on the server, or `t3 pair` on the laptop).
  2. Grab the **12-char code** from the `App link:` line.
  3. Re-link from the source host via `t3 environment link <target-url> --pairing-code <12-CHAR-CODE>` (or via `t3_environment_link` / Settings -> Labs -> Linked environments).
