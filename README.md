# OpenShift Pipelines RC Tools

Scripts and tools for automating OpenShift Pipelines release lifecycle — from base image updates through production release, plus Jira audit and release tracking.

## Quick Start

```bash
# 1. Set up credentials
cp .env.example .env
# Edit .env with your tokens
source .env

# 2. Run release scripts
OCR=release-scripts/one-click-release.sh
"$OCR" execute 1.25.0 --stage base-image-update

# 3. Run Jira audit
cd jira-scripts
go run cmd/audit/main.go 1.25.0
```

## Repository Structure

```
release-scripts/              # Release automation (shell)
├── one-click-release.sh      # Main entry point
├── merge-all-prs.sh          # Bulk merge PRs with 'automated' label
├── wait-for-konflux-prs.sh   # Check Konflux PipelineRun status
├── lib/                      # Shared shell libraries
│   ├── common.sh             # Context, credentials, approval helpers
│   ├── release.sh            # Release operations
│   ├── report.sh             # Reporting helpers
│   └── stage-runner.sh       # Stage execution engine
├── common/                   # Shared data files
│   ├── base-image-map.json   # Konflux base image mapping
│   └── components.json       # Release component definitions
├── config/                   # Stage 1: Release configuration
├── build/                    # Stage 2: Build & snapshot
├── image-copy/               # Stage 3: IIB image copy
├── production-release/       # Stage 4: Production release
├── base-image-update/        # Optional: Base image digest updates
└── tests/                    # Test suite with mock fixtures

jira-scripts/                 # Jira audit & tracking (Go + shell)
├── cmd/                      # CLI entry points
│   ├── audit/main.go         # Audit commits per release
│   ├── jira-update/main.go   # Re-fetch Jira data on existing audit
│   ├── image-diff/main.go    # Compare image manifests
│   ├── snapshot-diff/main.go # Compare Konflux snapshots
│   ├── add-fixVersion.sh     # Bulk add fixVersion to Jira issues
│   ├── audit-snapshot.sh     # Audit a Konflux snapshot
│   ├── extract-jiras.sh      # Extract Jira keys from release data
│   ├── stories-missing-pr.sh # Find stories without linked PRs
│   └── update-jiraField.sh   # Update Jira custom fields
├── internal/                 # Go library packages
│   ├── github/               # GitHub API client and audit logic
│   └── jira/                 # Jira API client
├── config/                   # Configuration data
│   ├── components.json       # Component definitions
│   └── jiras.json            # Jira field mappings
├── scripts/                  # One-off utility scripts
├── go.mod
└── go.sum

.env.example                  # Credential template
README.md
.gitignore
```

## Release Scripts

### Commands

```bash
OCR=release-scripts/one-click-release.sh

# Verify all non-production stages (read-only)
"$OCR" verify 1.25.0

# Execute a specific stage
"$OCR" execute 1.25.0 --stage base-image-update

# Execute production release, skipping earlier stages and specific versions
"$OCR" execute 1.24.5 --stage production-release \
  --skip config,build,image-copy,4.1,4.2,4.3,4.4,4.5,4.6,4.7,4.8,4.9,4.10,4.11,4.12

# Automated run through build stage
"$OCR" run 1.25.0 --through build

# Lift code freeze for a minor release
"$OCR" unfreeze 1.23
```

### Release Stages

| Stage | Steps | Description |
|-------|-------|-------------|
| `config` | 1.1–1.12 | Release plan, Konflux config, OPC, CLI |
| `build` | 2.1–2.14 | Snapshot verification, stage releases |
| `image-copy` | 3.1–3.2 | Copy IIB index images to quay.io |
| `production-release` | 4.1–4.4 | Core, CDN, bundle, and index production |
| `base-image-update` | — | Compare/update Konflux base image digests |

### Options

| Flag | Description |
|------|-------------|
| `--stage STAGE` | Target a specific stage |
| `--step STEP` | Target a single step (requires `--stage`) |
| `--skip STEPS` | Comma-separated steps or stage names to skip |
| `--through STAGE` | Run stages up to and including STAGE (`run` only) |
| `--wait SECS` | Polling interval in `run` mode (default: 300s) |
| `--force` | Re-execute a step already marked DONE |

### Standalone Utilities

**`merge-all-prs.sh`** — Searches for open PRs with the `automated` label across the `openshift-pipelines` org, checks merge state, adds required labels, and auto-merges. Retries pending PRs every 60s for up to 60 minutes.

```bash
release-scripts/merge-all-prs.sh
```

**`wait-for-konflux-prs.sh`** — Lists Konflux PipelineRuns and filters for Succeeded status.

```bash
release-scripts/wait-for-konflux-prs.sh
```

## Jira Scripts

Go CLI tools for auditing releases and managing Jira issues.

### Setup

```bash
cd jira-scripts
go build ./...
```

### Audit a release

```bash
# Audit a patch release (compares commits between 1.22.3 → 1.22.4)
go run cmd/audit/main.go 1.22.4

# Audit a minor release (full range from previous minor)
go run cmd/audit/main.go 1.23.0
```

Output: `reports/release_{version}.json` — per-component commit lists with PR links, Jira tickets, and release notes.

### Re-fetch Jira data

```bash
go run cmd/jira-update/main.go reports/release_1.22.4.json
```

### Shell helpers

```bash
# Add fixVersion to Jira issues
cmd/add-fixVersion.sh

# Extract Jira keys from release data
cmd/extract-jiras.sh

# Find stories without linked PRs
cmd/stories-missing-pr.sh
```

## Prerequisites

- **Go 1.22+** — for Jira audit tools
- **GitHub CLI (`gh`)** — authenticated via `gh auth login`
- **`oc` CLI** — authenticated to the Konflux cluster
- **`jq`**, **`skopeo`** — for JSON processing and image operations
- A `.env` file with credentials (see `.env.example`)
