# T3 Code Setup Changelog

Operational documentation has moved into structured guides:

- [README.md](./README.md) — Overview, ASCII architecture diagram, daily quick start
- [docs/OPERATIONS.md](./docs/OPERATIONS.md) — Deploy workflow, verification, logs, scheduled-task tricks, rollback, troubleshooting
- [docs/ENVIRONMENTS.md](./docs/ENVIRONMENTS.md) — Three-layer model, bidirectional linking (`laptop <-> server`), seed sync matrix, expiry & auth policy

## Changelog

### 2026-11-27 (Usage Limits Quota Bridge & GitHub Tracking)
- **Fixed Usage → Limits for Antigravity & Z.AI GLM:** Added [coolify/quota-bridge.py](./coolify/quota-bridge.py) (stdlib-only localhost HTTP v1 `usageLimitSources` bridge on `127.0.0.1:3774`) supporting Antigravity (Google `fetchAvailableModels` with automatic OAuth refresh on 401) and Z.AI Coding Plan (OpenCode v2 SQLite `opencode.db` `credential` store with `auth.json` fallback).
- **Deployed on both hosts:** Installed `systemd/t3-quota-bridge.service` on `ubuntu` and embedded `quota-bridge.py` + non-destructive `usageLimitSources` merge into `coolify/start.sh` / `coolify/docker-compose.yml` on `t3code`.
- **GitHub tracking & rebuild survival docs:** Initialized Git repository (`thies2005/t3-coolify-setup`), added `.gitignore` and `systemd/t3-quota-bridge.service`, and documented the rebuild/image-pull survival matrix in [docs/OPERATIONS.md](./docs/OPERATIONS.md).

### 2026-11-26 (CLI Upgrade, Secret Extraction & Hardening Pass)
- **Fixed OpenCode downgrade & aligned CLIs:** Pinned `t3@0.1.13`, `@opencode/cli@2.4.2` (purging legacy `opencode-ai` if present), and `@openai/codex@0.172.0` with strict boot-time version verification.
- **Extracted secrets to Coolify env vars:** Migrated `COOLIFY_MCP_TOKEN`, `CLOUDBRIDGE_PLAY_MCP_TOKEN`, and `RUNFLOW_MCP_TOKEN` out of `coolify/start.sh` / `coolify/docker-compose.yml` into Coolify service environment variables (`redact_all_env_values_in_logs: true`) and rendered provider configs cleanly at boot.
- **Cleaned server configs & added MCP parity:** Stripped workstation-only `/home/thies/...` and `/usr/lib/chatgpt/...` paths from server `codex-config.toml`, trusted `/workspace`, synced `opencode.jsonc` v2 `mcp.servers.coolify-mcp`, and added `cloudbridge-play` to both Codex and Antigravity.
- **Container & runtime fixes:** Added stable `hostname: t3code`, restored `mem_limit: 4g`, `cpus: 2.0`, `start_period: 300s`, preserved default Docker seccomp/AppArmor isolation while enabling remote browser tabs/HTML previews via `T3CODE_SERVER_BROWSER_SANDBOX=0` + Chromium Debian libs/fonts, and added a `/usr/local/bin/systemd-inhibit` pass-through shim to eliminate `ENOENT` log spam.
- **Updated docs** to reflect live bidirectional `full-access` links (`laptop <-> server`) and the new secret/CLI setup.

### 2026-11-18 (Documentation & Audit Pass)
- Audited `coolify/start.sh`, `coolify/build-compose.py`, `coolify/docker-compose.yml`, and `skills/coolify-security-patch/` against previous notes.
- Added [README.md](./README.md), [docs/OPERATIONS.md](./docs/OPERATIONS.md), and [docs/ENVIRONMENTS.md](./docs/ENVIRONMENTS.md); replaced scratch notes here with this changelog.
- Corrected stale notes (`sleep 3600` -> `sleep 300`, `laptop -> server` already linked while `server -> laptop` via T3 Connect is pending, and accurate per-CLI MCP sync coverage).

### 2026-11-18 (Initial Setup & Hardening)
- **Fixed `npm` `EEXIST` crash-loop:** `coolify/start.sh` now removes stale `/root/.t3/npm-global/bin/*` symlinks and staging dirs before installing pinned `t3@0.1.10`, `opencode-ai@1.19.6`, and `@openai/codex@0.170.0`.
- **Self-contained Compose & seed sync:** `coolify/build-compose.py` inlines `coolify/start.sh` with `$$`-escaping into `coolify/docker-compose.yml`; 5 seed files (`antigravity-mcp.json`, `codex-config.toml`, `opencode.jsonc`, and both `coolify-security-patch` skill docs) are embedded base64 in `start.sh` and materialized atomically to `/root/.t3/seed/`.
- **Settings merge:** `/root/.t3/userdata/settings.json` uses cold-boot init or non-destructive `jq` merge for `linkedEnvironmentsEnabled = true` so UI changes survive redeploys.
- **Hardening pass:** Added TERM-safe `t3 serve` wrapper with 300s `ERR`/exit keepalive sleep, filter drain on shutdown, UTF-8-tolerant secret-redaction log filter diverting pairing/token lines to `/root/.t3/userdata/last-pairing.txt`, `chmod 600` on sensitive files, `start_period: 300s`, and boot-time pairing token revocation.
- **Verified live (2026-11-18):** Reported `running:healthy` on `coolify2`, `https://t3.schuelken.uk/api/auth/session` HTTP `200`, `laptop -> server` linked (`auto-accept-edits`, server env UUID `09e26efb-6795-4526-b0dc-c13db6068153`, expires `2026-12-18`).
