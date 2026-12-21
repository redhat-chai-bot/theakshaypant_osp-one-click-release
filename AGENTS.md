# AGENTS.md — osp-one-click-release

## What this repo is

OpenShift Pipelines RC release automation tools that interact with Konflux.
Shell scripts drive a multi-stage release pipeline (config, build, image-copy,
production-release, base-image-update). Go and shell tools under `jira-scripts/`
audit snapshots, track Jira issues, and manage fixVersions.

## Non-negotiables

- Shell scripts must be POSIX-compatible where possible; use `bash` only when
  bash-specific features (`[[ ]]`, arrays, `set -o pipefail`) are required.
- Go code must compile with **Go 1.22+**.
- A `.env` file (copied from `.env.example`) is required for credentials.
  **Never commit secrets** — `.env` is in `.gitignore`.
- All shell scripts must pass `shellcheck`.
- Preserve the existing stage/step structure in `release-scripts/`.

## Toolchain

| Tool | Purpose |
|------|---------|
| **Go 1.22+** | Jira audit tools (`jira-scripts/cmd/`) |
| **bash** | Release automation scripts |
| **gh** (GitHub CLI) | PR creation, merge, search |
| **oc** | Konflux cluster access (requires auth) |
| **jq** | JSON processing in shell scripts |
| **skopeo** | Container image inspection and copy |
| **python3** | Base-image digest resolution (`base_image.py`) |
| **shellcheck** | Shell script linting |

## Repository map

```
release-scripts/
  one-click-release.sh        Main entry point — verify / execute / run / unfreeze
  merge-all-prs.sh            Bulk merge PRs with 'automated' label
  wait-for-konflux-prs.sh     Poll Konflux PipelineRun status
  lib/
    common.sh                 Context, credentials, approval helpers
    release.sh                Release operations (snapshot, release CR)
    report.sh                 Reporting / formatting helpers
    stage-runner.sh            Stage execution engine
  common/
    base-image-map.json       Konflux base image → digest mapping
    components.json           Release component definitions
  config/                     Stage 1: Release configuration steps
  build/                      Stage 2: Build & snapshot verification
  image-copy/                 Stage 3: IIB index image copy
  production-release/         Stage 4: Production release
  base-image-update/          Optional: Base image digest updates (shell + python)
  tests/                      Test suite with mock fixtures

jira-scripts/
  cmd/
    audit/main.go             Audit commits per release
    jira-update/main.go       Re-fetch Jira data on existing audit
    image-diff/main.go        Compare image manifests
    snapshot-diff/main.go     Compare Konflux snapshots
    add-fixVersion.sh         Bulk add fixVersion to Jira issues
    audit-snapshot.sh         Audit a Konflux snapshot
    extract-jiras.sh          Extract Jira keys from release data
    stories-missing-pr.sh     Find stories without linked PRs
    update-jiraField.sh       Update Jira custom fields
  internal/
    github/                   GitHub API client and audit logic
    jira/                     Jira API client
  config/
    components.json           Component definitions
    jiras.json                Jira field mappings
  scripts/                    One-off utility scripts (image copy, tagging)

.env.example                  Credential template (copy to .env)
README.md                     Full usage documentation
```

## Testing

| What | Command | Notes |
|------|---------|-------|
| Shell lint | `shellcheck release-scripts/**/*.sh` | Fix all warnings |
| Shell tests | `bash release-scripts/tests/test-one-click-release.sh` | Uses mock fixtures in `tests/fixtures/bin/` |
| Go vet | `cd jira-scripts && go vet ./...` | Must pass cleanly |
| Go test | `cd jira-scripts && go test ./...` | Run after any Go changes |
| Go build | `cd jira-scripts && go build ./...` | Verify compilation |
| Dry-run | Use `verify` mode: `release-scripts/one-click-release.sh verify <VERSION>` | Read-only; safe to run |

## Scope

### Agents should

- Fix bugs and add features in existing shell and Go scripts.
- Update `components.json` and `base-image-map.json` when component lists change.
- Add or improve tests in `release-scripts/tests/`.
- Improve documentation in `README.md`.

### Agents should not

- Modify `.env.example` to add real credentials.
- Change the stage/step execution model without explicit approval.
- Add new external tool dependencies without discussion.
- Run `execute` or `production-release` commands — these make real changes in
  Konflux and Quay. Use `verify` for validation.

## Konflux documentation

Relevant Konflux docs for understanding the systems these scripts interact with:

### Public docs (konflux-ci.dev)

- <https://konflux-ci.dev/docs/> — Main Konflux public documentation hub
- <https://konflux-ci.dev/docs/advanced-how-tos/releasing/> — Advanced releasing workflows and configuration
- <https://konflux-ci.dev/docs/advanced-how-tos/building/> — Advanced build pipelines and customization

### Internal docs (konflux.pages.redhat.com)

- <https://konflux.pages.redhat.com/docs/users/getting-started.html> — Onboarding guide for new Konflux users
- <https://konflux.pages.redhat.com/docs/users/creating.html> — Creating applications and components in Konflux
- <https://konflux.pages.redhat.com/docs/users/releasing/> — Release service overview and workflows
- <https://konflux.pages.redhat.com/docs/users/releasing/preparing-for-release.html> — Pre-release checklist and preparation steps
- <https://konflux.pages.redhat.com/docs/users/adding.html> — Adding components to an existing application
- <https://konflux.pages.redhat.com/docs/users/editing.html> — Editing application and component configuration
- <https://konflux.pages.redhat.com/docs/users/running.html> — Running and monitoring pipelines
- <https://konflux.pages.redhat.com/docs/users/passing-ec.html> — Passing Enterprise Contract policy checks
- <https://konflux.pages.redhat.com/docs/users/enabling-builds.html> — Enabling and configuring builds for components
- <https://konflux.pages.redhat.com/docs/users/components-applications.html> — Components and applications model reference
