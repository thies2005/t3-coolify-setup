# Coolify Security Patching Playbook

## Known Coolify Application-to-Repo Map

Always query Coolify dynamically first (`get_vulnerabilities`, `get_application`, `get_service`) to catch newly added resources. Known local checkouts under `/home/thies/Projects/`:

| Coolify UUID | Repo Path | Default Branch | Key Build / Test Checks |
| --- | --- | --- | --- |
| `uah90ou6np166t03sgp2vdnh` | `/home/thies/Projects/immich-rclone-coolify` | `master` | `bash -n install.sh update-rclone.sh immich-ml-balancer/render-nginx.sh`, `docker build` |
| `bxzwujbnfbezcw6ot2wpwuq8` | `/home/thies/Projects/Anki-WebMCP` | `main` | `env -u SESSION_SECRET .venv/bin/python -m pytest tests/ -q`, `docker build` |
| `xmo4iiw8p5xv9v0vglhhpv1o` | `/home/thies/Projects/OpenCode-Web` | `main` | `bash -n entrypoint.sh`, `docker build` |
| `b25z7bs345ute1e1vkrvuzzg` | `/home/thies/Projects/studyhabit` | `master` | Backend & Web typecheck/tests/build per `studyhabit/AGENTS.md` |
| `kdovuoolli28z74ieumh5dhf` | `/home/thies/Projects/RunFlow` | `master` | `cd Web && npm test` (Jest, not Vitest), `npx tsc --noEmit && npm run build`, `docker build` (`builder` + `runner`) |

> Note: Keep unrelated untracked/dirty files untouched in all checkouts (for example `AGENTS.md` or local workspace artifacts).

## Common Vulnerability Fix Patterns

### 1. Multi-Stage Dockerfiles (`builder` / `migrator` Targets)
- Coolify scans **all** deployed Compose service images, including services targeting `builder` (e.g., RunFlow's `migrator`).
- Updating `runner` alone leaves CVEs exposed in `migrator`.
- After `npm run build` in `builder`, remove unused native/mobile build artifacts if not needed at runtime/migration time (for example `rm -rf /app/node_modules/@capacitor /app/node_modules/@trapezedev`, which eliminates bundled JARs like `json-*.jar`). Only strip directories after verifying migration commands do not import them.

### 2. `npm` `EOVERRIDE` & Stubborn Nested Lockfile Pins
- `npm >= 10` rejects `EOVERRIDE` if `overrides.<pkg>` conflicts with a version range listed directly in `package.json` `dependencies` or `devDependencies`. Always update the direct dependency range in `package.json` alongside adding `overrides`.
- Scoped nested overrides (e.g., `"replace": { "minimatch": "^3.1.5" }`) may **not** rewrite an already-pinned nested entry inside `package-lock.json` during incremental `npm install`. Remove the stale nested `node_modules/<parent>/node_modules/<pkg>` entry in `package-lock.json` (or regenerate affected lockfile subtrees) and run `npm install` + `npm ls <pkg>` to confirm deduplication.

### 3. Python Base Image Upgrades & Native Wheels
- When bumping `python:3.x-slim` (e.g., `3.15-slim`), ensure dependencies without prebuilt wheels or dropped Python <3.14 stdlib/extension constraints are gated cleanly with environment markers (e.g., `zstandard>=0.23; python_version < "3.14"` when stdlib `compression.zstd` applies), and run full `pytest` locally before pushing.
- Always follow OS-package updates in Dockerfiles with cache cleanup (`apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*` or `apk upgrade --no-cache`).

### 4. Proactive Local Audits
- Run `npm audit` (and `npm audit --omit=dev`) inside Node web/backend packages.
- If `npm audit fix` proposes breaking major bumps, inspect release notes/changelogs, check affected imports across the repo, apply minimal code fixes if clean, and require 100% passing unit tests + `tsc --noEmit` + production build before committing.
- If `pip-audit` is installed (`which pip-audit` or inside `.venv/bin/pip-audit`), run it against `requirements.txt` / active environment; if not installed, note that proactively in the report rather than failing silently.

### 5. Upstream Third-Party Images (`images.update > 0`)
- Safe to automate: same-major security/patch tag updates on stateless tools or sidecars when Coolify recommends `images.update > 0` and health checks confirm clean restart.
- Requires manual review (report, do not auto-bump): major database/stateful engine upgrades (`postgres`, `mariadb`, `redis` major jumps) or `no_fix` upstream images.
