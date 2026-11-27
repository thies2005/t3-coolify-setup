# Environments & Cross-Machine Linking

Architecture, config synchronization, pairing commands, and access policy across the Coolify server and local workstation.

> **Note on verification:** Seed/boot sync behavior, CLI versions, and live bidirectional environment links were verified on 2026-11-26.

## The Three-Layer Model

### Layer 1: Server (`coolify2`) — Single Source of Truth
- **Endpoint:** `https://t3.schuelken.uk` (Coolify service `5oiiim3hqxuahfgppm2me4c3`, `arm64`)
- **Role:** Always-on primary T3 Code server. Clients (desktop app, browser, mobile) connect here so threads, background tasks, projects under `/workspace`, and scheduled tasks remain available 24/7.
- **Settings persistence:** `coolify/start.sh` enforces `linkedEnvironmentsEnabled = true` and defaults `providerInstances.claudeAgent` (`enabled: false`) via non-destructive `jq` merge on `/root/.t3/userdata/settings.json`, preserving UI changes made on the server across redeploys.

### Layer 2: Laptop (`ubuntu`) — Devices & Local Checkouts
- **Binary:** `/home/thies/Appimages/T3-Code-x86_64.AppImage`
- **Role:** Local workstation for tasks that require physical/local hardware or workstation-only trees:
  - Android emulator QA (e.g., `CloudBridge`)
  - Local repositories under `/home/thies/Projects/*`
- **Requirement:** `~/.t3/userdata/settings.json` must have `"linkedEnvironmentsEnabled": true` (restart the desktop app after changing it).

### Layer 3: Bidirectional Linked Environments
Linking both directions lets an agent running on the server delegate device QA or local-repo work to the laptop, and vice versa (`t3_environment_links`, `delegate_task` with `target.environmentId`).

| Direction | Status (verified 2026-11-26) | Transport | Access Level | Details |
| --- | --- | --- | --- | --- |
| `laptop -> server` | **Linked & reachable** | Direct HTTPS (`https://t3.schuelken.uk`) | `full-access` | Server env UUID: `09e26efb-6795-4526-b0dc-c13db6068153`; expires `2026-12-18` |
| `server -> laptop` | **Linked & reachable** | T3 Connect relay (`t3coderelay.com`) | `full-access` | Laptop env UUID: `78b717ba-765f-48e1-be38-dffa392a94a8`; expires `2026-12-26` |

---

## Completing the Pending `server -> laptop` Link

Because the laptop sits behind NAT/home network, the server reaches it over **T3 Connect** (`relay.t3.codes`) rather than a direct LAN URL.

1. **Ensure Linked Environments is enabled on the laptop:**
   - Verify `"linkedEnvironmentsEnabled": true` in `~/.t3/userdata/settings.json` and restart the local T3 Code app if you edited it.
2. **Generate a pairing code on the laptop:**
   ```bash
   t3 pair
   ```
   - Read the **short 12-character code** from the `App link:` line (`...#token=XXXX`).
   - **Important:** Do **not** use the long `Token:` string. One failed attempt consumes the pairing token, requiring a fresh `t3 pair`.
3. **Link from the server to the laptop:**
   - Either use the server UI (**Settings -> Labs -> Linked environments** / `t3_environment_link` tool) with the laptop's T3 Connect address (`relay.t3.codes`) and the 12-char pairing code, **or** run from the server container (Coolify Terminal):
     ```bash
     t3 environment link <LAPTOP_T3_CONNECT_URL> --pairing-code <12-CHAR-CODE> --base-dir /root/.t3
     ```
     *(Exact CLI flag support for T3 Connect URLs vs. UI pairing card should be confirmed against `t3 environment link --help` in `t3@0.1.10` when running the step.)*

### Reference: `laptop -> server` Link Command
If you ever need to re-establish `laptop -> server` from the workstation:

1. Obtain the server's **12-char** code from the `App link:` line of `/root/.t3/userdata/last-pairing.txt` (in Coolify Terminal), or rotate with `t3 pair --base-dir /root/.t3`.
2. On the laptop:
   ```bash
   t3 environment link https://t3.schuelken.uk --pairing-code <12-CHAR-CODE>
   ```

---

## Config & Skill Sync (`coolify/start.sh`)

On every container boot, `coolify/start.sh` renders 3 provider config files from Coolify service environment variables (`COOLIFY_MCP_TOKEN`, `CLOUDBRIDGE_PLAY_MCP_TOKEN`, `RUNFLOW_MCP_TOKEN`) and materializes 2 embedded skill docs atomically (`mktemp` + `chmod 600` + `mv`) into `/root/.t3/seed/`, then applies them as follows:

| Seed File | Target Path in Container | Mode | Actual Contents (verified in `start.sh`) |
| --- | --- | --- | --- |
| `antigravity-mcp.json` | `/root/.t3/userdata/providers/antigravity/.../config/mcp_config.json` | Overwrite each boot | `coolify`, `coolify-mcp`, `context7`, `anki mcp`, `runflow-public`, `strava`, `cloudbridge-play` (tokens injected from env) |
| `codex-config.toml` | `/root/.codex/config.toml` | Overwrite each boot | Server-clean config (`model = "gpt-6.2-sol"`, trusted `/workspace`, `coolify`, `coolify-mcp`, `cloudbridge_play`; no workstation paths) |
| `opencode.jsonc` | `/root/.config/opencode/opencode.jsonc` | Overwrite each boot | OpenCode v2 schema (`mcp.servers.coolify-mcp`) |
| `skill-coolify-security-patch.md` | `.../config/skills/coolify-security-patch/SKILL.md` | Overwrite each boot | Mirrors [SKILL.md](../skills/coolify-security-patch/SKILL.md) |
| `skill-coolify-patching-playbook.md` | `.../config/skills/coolify-security-patch/references/patching-playbook.md` | Overwrite each boot | Mirrors [patching-playbook.md](../skills/coolify-security-patch/references/patching-playbook.md) |

- **Optional seed-once files (not embedded in `start.sh`):** If `provider-auth-*.bin`, `codex-auth.json`, `opencode-auth.json`, or `t3-settings.json` are placed in `/root/.t3/seed/`, `start.sh` copies them only when the target file is missing or empty (`! -s`).
- **Note on `coolify-security-patch`:** The playbook lists local checkouts under `/home/thies/Projects/...`; when running that skill from the server, either use cloned repos under `/workspace` or delegate local-repo edits to the linked laptop environment (`78b717ba-765f-48e1-be38-dffa392a94a8`).

---

## Link Expiry & Renewal

- Linked-environment grants expire on a schedule (the active `laptop -> server` grant expires **2026-12-18**).
- Before or upon expiry:
  1. Generate a new pairing token on the target host (`t3 pair --base-dir /root/.t3` on server, or `t3 pair` on laptop).
  2. Use the fresh **12-char** code from `App link:` to re-link from the client host (`t3 environment link` or the UI pairing flow).

---

## Per-Host Auth & Access Policy

- **Least-privilege link access:** Both directions currently run with `full-access` (`laptop -> server` expires `2026-12-18`, `server -> laptop` expires `2026-12-26`); narrow to `auto-accept-edits` or `approval-required` when unattended full access is not needed.
- **Boot-time pairing hygiene (server):** `start.sh` revokes all existing pairing tokens (`t3 auth pairing list` -> `revoke`) on every startup, truncates `/root/.t3/userdata/last-pairing.txt` (`chmod 600`), and diverts secret/token/QR lines from `t3 serve` logs into `last-pairing.txt`.
- **File permissions:** `start.sh` enforces `chmod 600` on `/root/.t3/seed/*`, `/root/.codex/auth.json`, `/root/.codex/config.toml`, `/root/.local/share/opencode/auth.json`, `/root/.t3/userdata/secrets/provider-auth-*.bin`, `/root/.t3/userdata/settings.json`, Antigravity `mcp_config.json`, and `last-pairing.txt`, plus `chmod 700` on `/root/.t3/userdata/ssh`.
- **Secret handling:** Coolify, CloudBridge Play, and RunFlow tokens are injected at runtime via Coolify service environment variables (`COOLIFY_MCP_TOKEN`, `CLOUDBRIDGE_PLAY_MCP_TOKEN`, `RUNFLOW_MCP_TOKEN`) with `redact_all_env_values_in_logs: true`. Zero plaintext tokens are stored in `coolify/start.sh`, `coolify/docker-compose.yml`, or docs.
