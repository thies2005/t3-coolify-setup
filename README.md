# T3 Code Infrastructure & Setup

Centralized configuration, Coolify deployment tooling, synced skills, and operational documentation for running T3 Code across the 24/7 server (`coolify2`) and local workstation (`ubuntu`).

> **Note on verification:** File contents under `coolify/` and `skills/`, live Coolify service state, CLI versions, and bidirectional linked environments were verified on 2026-11-26.

## Architecture Overview

T3 Code uses a **single primary 24/7 server** as the source of truth for threads, projects, and scheduled tasks, paired with **bidirectional Linked Environments** to the local laptop for Android emulator QA and local checkouts.

```text
+-----------------------------------------------------------------------+
| Clients (Desktop App / Browser / Mobile)                              |
| Connect directly to: https://t3.schuelken.uk (or T3 Connect)          |
+-----------------------------------+-----------------------------------+
                                    |
                                    v HTTPS (Traefik)
+-----------------------------------------------------------------------+
| Primary 24/7 Server: coolify2 (arm64)                                 |
| Coolify Service: t3code (5oiiim3hqxuahfgppm2me4c3)                    |
| Image: node:22-bookworm | Port: 3773 | Limits: 4 GiB RAM / 2.0 vCPU   |
| Hostname: t3code | Default Docker seccomp/AppArmor | Browser: SANDBOX=0|
|                                                                       |
| Volumes:                                                              |
|   t3-home:/root/.t3   codex-home:/root/.codex   workspace:/workspace  |
|   opencode-share:/root/.local/share/opencode                          |
|   opencode-config:/root/.config/opencode                              |
|                                                                       |
| Boot (coolify/start.sh):                                              |
|   - CLIs: t3, @opencode/cli, @openai/codex track npm latest by default |
|   - Renders provider configs from Coolify env vars -> /root/.t3/seed/ |
|   - Non-destructively merges linkedEnvironmentsEnabled=true           |
|   - Revokes stale pairing tokens; diverts secrets -> last-pairing.txt |
+-------------------+-------------------------------^-------------------+
                    |                               |
   Linked:          | server -> laptop (LINKED)     | laptop -> server (LINKED)
   T3 Connect       | full-access, via T3 Connect   | full-access
   (bidirectional)  v expires 2026-12-26            | expires 2026-12-18
+---------------------------------------------------+-------------------+
| Local Machine: ubuntu                                                 |
| App: /home/thies/Appimages/T3-Code-x86_64.AppImage                    |
| Purpose: Android emulator QA (CloudBridge), local /home/thies/Projects|
+-----------------------------------------------------------------------+
```

## Quick Start for Daily Use

1. **Daily coding, threads, and scheduled tasks (all devices):**
   - Connect your desktop app, browser, or mobile client to `https://t3.schuelken.uk` (or via T3 Connect).
   - Because the server runs 24/7 on `coolify2`, threads, background runs, and scheduled jobs persist regardless of whether your laptop is online.
2. **Android emulator & local-only QA (`ubuntu` laptop):**
   - Use the local desktop instance (`/home/thies/Appimages/T3-Code-x86_64.AppImage`) when you need local Android emulators (`CloudBridge` QA) or access to `/home/thies/Projects/*` checkouts not cloned into the server `/workspace` volume.
3. **Cross-environment delegation:**
   - Once both directions of the environment link are active, agents in one environment can list linked machines (`t3_environment_links`) and delegate tasks across hosts (`delegate_task` with `target.environmentId`), or link another machine (`t3_environment_link`).
   - Both directions are linked and reachable (`laptop -> server` `09e26efb-6795-4526-b0dc-c13db6068153`, `full-access`, expires `2026-12-18`; `server -> laptop` `78b717ba-765f-48e1-be38-dffa392a94a8`, `full-access`, expires `2026-12-26`). See [docs/ENVIRONMENTS.md](./docs/ENVIRONMENTS.md) for renewal steps.

## Repository Layout

| Path | Purpose |
| --- | --- |
| [coolify/start.sh](./coolify/start.sh) | Container entrypoint script: CLI pinning, seed sync, settings merge, local quota bridge startup, pairing cleanup, secret-redacting log filter, TERM-safe `t3 serve` wrapper |
| [coolify/quota-bridge.py](./coolify/quota-bridge.py) | Localhost (`127.0.0.1:3774`) HTTP `usageLimitSources` v1 bridge for Antigravity (Google) & Z.AI GLM Coding Plan (also run via systemd user unit on `ubuntu`) |
| [systemd/t3-quota-bridge.service](./systemd/t3-quota-bridge.service) | `systemd --user` unit template for running `quota-bridge.py` on local Linux workstations |
| [coolify/build-compose.py](./coolify/build-compose.py) | Generates `coolify/docker-compose.yml` by embedding `quota-bridge.py` and `start.sh` |
| [coolify/docker-compose.yml](./coolify/docker-compose.yml) | Generated Docker Compose stack deployed to Coolify |
| [skills/coolify-security-patch/](./skills/coolify-security-patch/SKILL.md) | Security patching skill + [patching-playbook.md](./skills/coolify-security-patch/references/patching-playbook.md) mirrored into the container seed |
| [docs/OPERATIONS.md](./docs/OPERATIONS.md) | Day-2 runbook: deploy workflow, verification, logs, scheduled-task tricks, rollback, troubleshooting |
| [docs/ENVIRONMENTS.md](./docs/ENVIRONMENTS.md) | Three-layer architecture, bidirectional linking, seed sync matrix, expiry/renewal, auth policy |
| [NOTES.md](./NOTES.md) | Short changelog pointing to the docs above |
