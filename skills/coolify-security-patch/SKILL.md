---
name: coolify-security-patch
description: >-
  Audit Coolify vulnerability scans and local service repositories, apply full
  security fixes (Dockerfiles, dependencies, overrides, and safe upstream image
  updates), verify local tests/builds, push fixes to GitHub, redeploy in Coolify,
  and verify cluster health, clean Coolify rescans, and GitHub Actions CI. Use
  whenever asked to check or patch Coolify vulnerabilities, run weekly security
  maintenance, or remediate flagged containers and repos.
---

# Coolify Security Patch & Verification

End-to-end procedure to inspect Coolify vulnerability scans and local repositories, patch security findings, verify everything builds and passes tests locally, push scoped commits to GitHub, redeploy in Coolify, and confirm clean post-deploy health, rescans, and CI runs.

For repo mapping and concrete fix patterns (npm `EOVERRIDE`, nested lockfiles, multi-stage Docker builder jars, Python compatibility, safe upstream tag updates), read [patching-playbook.md](./references/patching-playbook.md).

## Workflow

### 1. Discover Coolify Status & Vulnerabilities

1. Run Coolify MCP checks:
   - `get_infrastructure_overview`
   - `list_unhealthy_resources` (`sample_only: true`)
   - `get_vulnerabilities` (`action: "list"`)
2. For every resource with `actions` non-empty, `images.update > 0`, or non-`ok` `security_status`:
   - Call `get_vulnerabilities` (`action: "resource"`, `resource: "<application|service|database>"`, `uuid: "<uuid>"`).
   - Call `get_application`, `get_service`, or `get_database` to resolve its Git repository URL, tracked branch, Compose/Dockerfile paths, and image tags.
3. Separate findings into:
   - **Actionable local-repo fixes**: flagged OS packages, language runtimes, npm/PyPI/Go packages, or dev/builder-stage artifacts in repositories under `/home/thies/Projects/`.
   - **Actionable upstream image updates**: third-party images where Coolify reports a newer patched minor/patch tag (`images.update > 0`). Guard against unattended major DB upgrades unless migration safety is verified.
   - **Unactionable upstream `no_fix` / `not_scanned` / `versions_unchecked`**: record for the final summary without unnecessary churn.

### 2. Inspect Local Repositories & Run Proactive Audits

1. Read `/home/thies/Projects/AGENTS.md` and the target repo's root `AGENTS.md` before editing.
2. In each mapped Coolify repository under `/home/thies/Projects/`:
   - Check `git status -sb`, `git branch`, `git remote -v`, and recent commits.
   - Ensure you are on the Coolify-tracked default branch (`main` or `master`) and synced with `origin` before patching.
   - **Strictly preserve** unrelated dirty or untracked local files (such as `AGENTS.md` or scratch/artifact files). If an unrelated uncommitted change touches a file that requires a security patch, stop on that repo and report the conflict instead of overwriting user work.
3. Run proactive local audits on active Coolify-deployed repos even when Coolify shows `ok`:
   - Node projects: `npm audit --omit=dev` (and `npm audit` to catch shipped builder/migrator artifacts).
   - Python projects: `pip-audit` (if installed in the project venv or PATH) and base-image review in `Dockerfile`.
   - Dockerfiles: verify base tags stay current and images include non-interactive OS package upgrades (`apk upgrade --no-cache` or `apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*`).

### 3. Apply Security Patches (Full Auto-Fix)

1. Apply targeted fixes in priority order:
   - Dockerfile base image / OS package upgrades and cleanup of unnecessary build-stage artifacts (`@capacitor`, `@trapezedev`, unused JARs) when a Compose target (`target: builder`) is scanned by Coolify.
   - Lockfile updates, direct dependency bumps, and `overrides` / constraints.
   - Major dependency upgrades plus minimal, well-scoped code or import adaptations (for example `zod` v3 imports or v4 API updates) **only** if needed to resolve an actionable vulnerability and verified by tests/builds.
2. Re-check [patching-playbook.md](./references/patching-playbook.md) if you hit `npm` `EOVERRIDE`, stubborn nested `package-lock.json` pins, or multi-stage image findings.
3. For actionable upstream third-party image updates (non-major patch/minor bumps in Coolify services/stacks): update the image tag via Compose/Coolify (`manage_service` / `manage_application`) and redeploy or restart. Do not run automatic major database version upgrades (e.g., `postgres:16` -> `17`) without explicit migration confirmation.

### 4. Verify Locally Before Staging

1. Run the project's actual checks **after the final edit**:
   - Typecheck, linter (if present), unit/integration tests (`npm test`, `npx tsc --noEmit`, `pytest`, etc.).
   - Production build and/or `docker build` (testing every Compose stage/target deployed to Coolify, e.g., both `builder`/`migrator` and `runner`), plus `bash -n` on modified shell scripts.
2. Verify resolved versions directly from `package-lock.json` / `npm ls` / `npm audit` / container inspection.
3. **Hard gate**: If tests, typecheck, or Docker builds fail and cannot be cleanly resolved, **do not commit or push** that repo—leave local work clearly reported for manual review.

### 5. Scoped Commit, Push & Deploy

1. Stage **only** the files you modified for the security patch (`git add <explicit paths>`). Never use `git add -A` or `git add .`.
2. Inspect `git status -sb` and `git diff --cached --stat` to confirm no secrets, signing keys, or unrelated edits are staged.
3. Commit (`fix(security): ...`) and push to `origin <tracked-branch>`.
4. Trigger or monitor the Coolify deployment (`deploy` if auto-deploy did not start immediately, then poll `get_deployment` / `list_deployments`) until a terminal state (`finished` or `failed`). If deployment fails, inspect `get_deployment` and `get_logs` immediately.

### 6. Post-Deploy Verification (Coolify + CI)

1. Confirm all updated Coolify deployments are `finished` and running the newly pushed commit SHA.
2. Call `list_unhealthy_resources` (`sample_only: true`) and confirm cluster unhealthy count is `0` (or inspect and report any unhealthy service immediately).
3. Re-run `get_vulnerabilities` (`action: "list"` and `action: "resource"` on every patched resource) to confirm `actions: []`, `images.update: 0`, and expected `security_status: "ok"`.
4. Check GitHub Actions workflows for every pushed repository (`gh run list --limit 5` / `gh run watch`) until all triggered CI runs complete and pass (note: Android/CI checks must stay green too).

### 7. Final Report

Present a concise, verifiable summary covering:
- **Patched & Deployed**: repo/service name, commit SHA, files changed, and Coolify deployment status.
- **Checks Executed**: exact test/typecheck/build/audit commands and their observed counts/outcomes, plus GitHub Actions CI run status.
- **Coolify Health & Rescan**: `list_unhealthy_resources` summary and updated `get_vulnerabilities` state.
- **Remaining / Blocked Items**: any upstream `no_fix`, `versions_unchecked`/`not_scanned` resources, skipped major DB bumps, or repos halted by test failures or conflicting dirty files.
