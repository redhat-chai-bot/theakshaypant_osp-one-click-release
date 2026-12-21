# OpenShift Pipelines Release Scripts

Shell scripts for automating OpenShift Pipelines release lifecycle — from base image updates through production release.

## Quick Start

```bash
# Set the entry point
OCR=scripts/one-click-release.sh

# Verify all non-production stages for a release
"$OCR" verify 1.25.0

# Execute a specific stage
"$OCR" execute 1.25.0 --stage base-image-update

# Execute production release, skipping earlier stages and specific versions
"$OCR" execute 1.24.5 --stage production-release --skip config,build,image-copy,4.1,4.2,4.3,4.4,4.5,4.6,4.7,4.8,4.9,4.10,4.11,4.12

# Automated run through build stage
"$OCR" run 1.25.0 --through build
```

## Directory Structure

```
scripts/
├── one-click-release.sh          # Main entry point
├── merge-all-prs.sh              # Bulk merge PRs with 'automated' label
├── wait-for-konflux-prs.sh       # Check Konflux PipelineRun status
├── lib/                          # Shared shell libraries
│   ├── common.sh                 # Context, credentials, approval helpers
│   ├── release.sh                # Release operations
│   ├── report.sh                 # Reporting helpers
│   └── stage-runner.sh           # Stage execution engine
├── common/                       # Shared data files
│   ├── base-image-map.json       # Konflux base image mapping
│   └── components.json           # Release component definitions
├── config/                       # Stage 1: Release configuration
│   ├── execute.sh                # Steps 1.1–1.12
│   └── verify.sh
├── build/                        # Stage 2: Build & snapshot
│   ├── execute.sh                # Steps 2.1–2.14
│   └── verify.sh
├── image-copy/                   # Stage 3: IIB image copy
│   ├── execute.sh                # Steps 3.1–3.2
│   └── verify.sh
├── production-release/           # Stage 4: Production release
│   ├── execute.sh                # Steps 4.1–4.4
│   └── verify.sh
├── base-image-update/            # Optional: Base image digest updates
│   ├── execute.sh
│   ├── verify.sh
│   ├── lib.sh
│   └── base_image.py
└── tests/                        # Test suite
    ├── test-one-click-release.sh
    └── fixtures/bin/             # Mock binaries for tests
```

## Commands

### `verify` — Check release state (read-only)

```bash
"$OCR" verify VERSION [--stage STAGE] [--step STEP] [--skip STEPS]
```

Checks the current state of a release without making changes. Without `--stage`, verifies config, build, and image-copy in order.

### `execute` — Run a release step (interactive)

```bash
"$OCR" execute VERSION --stage STAGE [--step STEP] [--skip STEPS] [--force]
```

Executes the next blocked step in a stage. Each step requires an interactive approval phrase. Production release requires an additional gate phrase.

### `run` — Automated hands-off loop

```bash
"$OCR" run VERSION --through STAGE [--skip STEPS] [--wait SECS]
```

Verifies and executes steps in order (config → build → image-copy), polling blocked steps until complete. Production release is never allowed via `run` — use `execute` instead.

Steps 2.1 (code freeze), 2.2 (update-sources), and 2.3 (release PRs) are skipped in run mode — handle them manually first.

### `unfreeze` — Lift code freeze

```bash
"$OCR" unfreeze MAJOR_MINOR
```

Lifts code freeze for a minor release (e.g. `1.23`).

## Release Stages

| Stage | Steps | Description |
|-------|-------|-------------|
| `config` | 1.1–1.12 | Release plan, Konflux config, OPC, CLI |
| `build` | 2.1–2.14 | Snapshot verification, stage releases |
| `image-copy` | 3.1–3.2 | Copy IIB index images to quay.io |
| `production-release` | 4.1–4.4 | Core, CDN, bundle, and index production |
| `base-image-update` | — | Compare/update Konflux base image digests (opt-in) |

## Options

| Flag | Description |
|------|-------------|
| `--stage STAGE` | Target a specific stage |
| `--step STEP` | Target a single step within a stage (requires `--stage`) |
| `--skip STEPS` | Comma-separated steps or stage names to skip |
| `--through STAGE` | Run through all stages up to and including STAGE (`run` only) |
| `--wait SECS` | Polling interval in `run` mode (default: 300s) |
| `--force` | Re-execute a step already marked DONE (`execute` only) |

## Standalone Utilities

### `merge-all-prs.sh`

Searches for open PRs with the `automated` label across the `openshift-pipelines` org, checks their merge state, applies required labels (`lgtm`, `approved`, `release-pipeline`), and auto-merges. Retries pending PRs every 60 seconds for up to 60 minutes.

```bash
scripts/merge-all-prs.sh
```

**Requires:** `gh` CLI (authenticated), `jq`

### `wait-for-konflux-prs.sh`

Lists Konflux PipelineRuns on the current cluster and filters for those with `Succeeded` status.

```bash
scripts/wait-for-konflux-prs.sh
```

**Requires:** `oc` CLI (authenticated), `jq`

## Prerequisites

- `gh` CLI — authenticated with appropriate GitHub permissions
- `oc` CLI — authenticated to the Konflux cluster
- `jq`, `skopeo` — for JSON processing and image operations
- A `.env` file at the repo root with credentials (see `.env.example` format):
  - `GITHUB_TOKEN` / `GH_TOKEN`
  - `KONFLUX_SERVER`, `KONFLUX_TOKEN`
  - `GITLAB_URL`, `GITLAB_TOKEN`
  - `JIRA_URL`, `JIRA_EMAIL`, `JIRA_TOKEN`
  - `QUAY_USER`, `QUAY_PASSWORD`
