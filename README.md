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

Shell and Go tools for auditing releases, tracking Jira issues, and managing fixVersions.

### Setup

```bash
cd jira-scripts
go build ./...
```

### Workflow: Audit a release

#### 1. Audit snapshot — extract commits and Jira tickets

```bash
cd jira-scripts
bash ./cmd/audit-snapshot.sh <snapshot-name> <version>
```

**Example:**
```bash
bash ./cmd/audit-snapshot.sh openshift-pipelines-core-1-24-20261216-054837-000-rk 1.24.5
```

This connects to Konflux, reads the snapshot, compares component images against the previous release tag, extracts commits, and resolves Jira tickets. Output is written to `config/jiras.json`.

**Requires:** `oc` (authenticated to Konflux), `gh`, `jq`, `KONFLUX_SERVER`, `KONFLUX_TOKEN`

#### 2. Update Jira fields

```bash
cd jira-scripts
./cmd/update-jiraField.sh -f ./config/jiras.json -k <field> -v <value> -o <operation> [--named] [--dry-run]
```

**Examples:**
```bash
# Add fixVersion to all audited issues
./cmd/update-jiraField.sh -f ./config/jiras.json -k fixVersions -v "Pipelines 1.24.5" -o add --named

# Add a label
./cmd/update-jiraField.sh -f ./config/jiras.json -k labels -v "release-blocker" -o add

# Remove a label
./cmd/update-jiraField.sh -f ./config/jiras.json -k labels -v "stale" -o remove

# Set priority (named field)
./cmd/update-jiraField.sh -f ./config/jiras.json -k priority -v "Critical" -o set --named

# Close all issues in a fixVersion
./cmd/update-jiraField.sh --close -v "Pipelines 1.24.5"

# Dry run (preview changes without applying)
./cmd/update-jiraField.sh -f ./config/jiras.json -k fixVersions -v "Pipelines 1.24.5" -o add --named --dry-run
```

**Options:**

| Flag | Description |
|------|-------------|
| `-f, --file` | JSON file of issue keys (e.g., `config/jiras.json`) |
| `-k, --key` | Jira field name (`fixVersions`, `labels`, `priority`, `summary`) |
| `-v, --value` | Field value to add/remove/set |
| `-o, --operation` | `add`, `remove`, or `set` |
| `--named` | Wrap value as `{"name": "value"}` (for fixVersions, components, priority) |
| `--close` | Close issues via workflow transition (use with `-v` or `-f`) |
| `--dry-run` | Preview changes without applying |

### Other utilities

```bash
cd jira-scripts

# Add fixVersion to issues (simpler alternative to update-jiraField.sh)
./cmd/add-fixVersion.sh -f config/jiras.json -v "openshift-pipelines-1.16"

# Extract Jira keys from an audit report
./cmd/extract-jiras.sh -f reports/audit-release-1.22.4.md -o config/jiras.json

# Find stories without linked PRs (past N weeks)
./cmd/stories-missing-pr.sh -w 4

# Go tools: re-fetch Jira data, diff images, diff snapshots
go run cmd/jira-update/main.go reports/release_1.22.4.json
go run cmd/image-diff/main.go <args>
go run cmd/snapshot-diff/main.go <args>
```

## Prerequisites

- **Go 1.22+** — for Jira audit tools
- **GitHub CLI (`gh`)** — authenticated via `gh auth login`
- **`oc` CLI** — authenticated to the Konflux cluster
- **`jq`**, **`skopeo`** — for JSON processing and image operations
- A `.env` file with credentials (see `.env.example`)
