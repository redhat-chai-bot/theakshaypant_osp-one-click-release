# CLAUDE.md

Read [AGENTS.md](AGENTS.md) for repository structure, toolchain, testing, and
scope rules. Everything below supplements that file.

## Dev environment setup

```bash
# 1. Clone and enter the repo
git clone https://github.com/anwesha-palit-redhat/osp-one-click-release.git
cd osp-one-click-release

# 2. Set up credentials
cp .env.example .env
# Edit .env with your Jira, GitHub, GitLab, Konflux, and Quay tokens
source .env

# 3. Install Go dependencies (for jira-scripts)
cd jira-scripts && go mod download && cd ..

# 4. Verify toolchain
command -v gh oc jq skopeo shellcheck python3
```

## Contributing

- Branch from `rc-scripts` (the default development branch).
- Run `shellcheck` on changed shell scripts before committing.
- Run `go vet ./...` and `go test ./...` in `jira-scripts/` for Go changes.
- Use `verify` mode to test release script changes — never run `execute` or
  `production-release` against a live Konflux cluster without explicit approval.
- Keep commits focused: one logical change per commit.
