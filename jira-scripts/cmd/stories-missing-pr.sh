#!/usr/bin/env bash
#
# stories-missing-pr.sh — Stories updated recently that have no Git Pull Request.
#
# Finds Story work items updated in the past N weeks whose status is
# "Release Pending", "Dev Complete", or "Testing", and whose
# "Git Pull Request" field (customfield_10875 by default) has no value.
#
# That field is a Paragraph (Atlassian document). Jira JQL "is EMPTY"
# ignores smart-link cards, so a story whose only content is a PR card
# still matches. The script reads the field and keeps a story only when
# it has no text and no link.
#
# Prints, and writes the same text to a markdown report:
#   1. The matching Jiras
#   2. The same Jiras grouped by assignee
#
# Default report path:
#   reports/stories-missing-pr-<project>-<weeks>w.md
#
# Usage:
#   source .env
#   ./stories-missing-pr.sh -w 4
#   ./stories-missing-pr.sh 4
#   ./stories-missing-pr.sh -w 2 -p SRVKP
#   ./stories-missing-pr.sh -w 4 --all-projects
#   ./stories-missing-pr.sh -w 4 -o reports/stories-missing-pr.md
#
# Environment variables:
#   JIRA_EMAIL      Atlassian account email (required)
#   JIRA_TOKEN      Atlassian Cloud API token (required)
#   JIRA_URL        Jira server URL (default: https://redhat.atlassian.net)
#   JIRA_PROJECT    Project key when -p is omitted (default: SRVKP)
#   JIRA_PR_FIELD   Git Pull Request field id (default: customfield_10875)
#
# Loads ../.env automatically when JIRA_EMAIL or JIRA_TOKEN is unset.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd "$SCRIPT_DIR/.." && pwd)

if [[ -z "${JIRA_EMAIL:-}" || -z "${JIRA_TOKEN:-}" ]]; then
    if [[ -f "$ROOT_DIR/.env" ]]; then
        set +u
        set -a
        # shellcheck disable=SC1091
        source "$ROOT_DIR/.env"
        set +a
        set -u
    fi
fi

JIRA_URL="${JIRA_URL:-https://redhat.atlassian.net}"
JIRA_URL="${JIRA_URL%/}"
JIRA_PROJECT="${JIRA_PROJECT:-SRVKP}"
JIRA_PR_FIELD="${JIRA_PR_FIELD:-customfield_10875}"

WEEKS=""
PROJECT="$JIRA_PROJECT"
ALL_PROJECTS=false
REPORT=""

usage() {
    cat <<'EOF'
Usage: stories-missing-pr.sh -w <weeks> [-p <project>] [--all-projects] [-o <report.md>]
       stories-missing-pr.sh <weeks>

Find Stories updated in the past N weeks with status Release Pending,
Dev Complete, or Testing, and no value in Git Pull Request.

Jira's "is EMPTY" misses smart-link cards in that Paragraph field.
This script reads customfield_10875 and drops stories that contain
text or a link. The printed report is also written to a markdown file.

Options:
  -w, --weeks        How many weeks back to search (required)
  -p, --project      Jira project key (default: SRVKP, or JIRA_PROJECT)
      --all-projects Search every project
  -o, --output       Report markdown path
                     (default: reports/stories-missing-pr-<project>-<weeks>w.md)
  -h, --help         Show this help message

Examples:
  ./stories-missing-pr.sh -w 4
  ./stories-missing-pr.sh 2 -p SRVKP
  ./stories-missing-pr.sh -w 6 --all-projects
  ./stories-missing-pr.sh -w 4 -o reports/stories-missing-pr.md
EOF
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -w|--weeks)
            [[ $# -ge 2 ]] || usage
            WEEKS="$2"
            shift 2
            ;;
        -p|--project)
            [[ $# -ge 2 ]] || usage
            PROJECT="$2"
            shift 2
            ;;
        --all-projects)
            ALL_PROJECTS=true
            shift
            ;;
        -o|--output)
            [[ $# -ge 2 ]] || usage
            REPORT="$2"
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        *)
            if [[ -z "$WEEKS" && "$1" =~ ^[0-9]+$ ]]; then
                WEEKS="$1"
                shift
            else
                echo "Unknown option: $1" >&2
                usage
            fi
            ;;
    esac
done

if [[ -z "$WEEKS" ]]; then
    echo "Error: weeks is required." >&2
    usage
fi
if ! [[ "$WEEKS" =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: weeks must be a positive integer (got '$WEEKS')." >&2
    exit 1
fi
if $ALL_PROJECTS && [[ "$PROJECT" != "$JIRA_PROJECT" ]]; then
    echo "Error: pass either -p or --all-projects, not both." >&2
    exit 1
fi

[[ -n "${JIRA_EMAIL:-}" ]] || { echo "Error: Set JIRA_EMAIL (or add it to .env)." >&2; exit 1; }
[[ -n "${JIRA_TOKEN:-}" ]] || { echo "Error: Set JIRA_TOKEN (or add it to .env)." >&2; exit 1; }

for cmd in jq curl; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Error: '$cmd' is required but not found." >&2; exit 1; }
done

case "$JIRA_PR_FIELD" in
    customfield_[0-9]*)
        PR_CF_ID="${JIRA_PR_FIELD#customfield_}"
        ;;
    [0-9]*)
        PR_CF_ID="$JIRA_PR_FIELD"
        ;;
    *)
        echo "Error: JIRA_PR_FIELD must look like customfield_10875 (got '$JIRA_PR_FIELD')." >&2
        exit 1
        ;;
esac

# Escape a value for use inside a JQL double-quoted string.
jql_quote() {
    local value="$1"
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    printf '"%s"' "$value"
}

clauses=()
if ! $ALL_PROJECTS; then
    clauses+=("project = $(jql_quote "$PROJECT")")
fi
clauses+=("issuetype = Story")
clauses+=("updated >= -${WEEKS}w")
clauses+=('status in ("Release Pending", "Dev Complete", "Testing")')

jql_base="${clauses[0]}"
for clause in "${clauses[@]:1}"; do
    jql_base="${jql_base} AND ${clause}"
done
JQL_API="${jql_base} AND cf[${PR_CF_ID}] is EMPTY ORDER BY key ASC"

jira_curl() {
    local method="$1" url="$2" data="$3" outfile="$4"
    curl -sS -o "$outfile" -w "%{http_code}" \
        -X "$method" \
        -u "${JIRA_EMAIL}:${JIRA_TOKEN}" \
        -H "Content-Type: application/json" \
        -H "Accept: application/json" \
        --data "$data" \
        "$url" || true
}

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
issues_file="$tmpdir/issues.jsonl"
: > "$issues_file"

next=""
seen=""
page=0
while true; do
    page=$((page + 1))
    if [[ "$page" -gt 100 ]]; then
        echo "Error: stopped after 100 pages (10,000 issues)." >&2
        exit 1
    fi

    payload=$(jq -n --arg jql "$JQL_API" --arg token "$next" --arg field "$JIRA_PR_FIELD" '
        {
            jql: $jql,
            fields: ["summary", "status", "assignee", $field],
            maxResults: 100
        }
        + (if $token == "" then {} else {nextPageToken: $token} end)
    ')

    body="$tmpdir/page.json"
    http=$(jira_curl POST "${JIRA_URL}/rest/api/3/search/jql" "$payload" "$body")
    if [[ "$http" != "200" ]]; then
        echo "Jira search failed — HTTP $http" >&2
        tr '\n' ' ' < "$body" >&2
        echo >&2
        echo "JQL: $JQL_API" >&2
        exit 1
    fi

    # A Paragraph field is "empty" in JQL when it has no indexed text.
    # Smart-link cards (blockCard / inlineCard) still show a PR in the UI.
    jq -c --arg base "$JIRA_URL" --arg field "$JIRA_PR_FIELD" '
        def has_pr_value:
            def node:
                if . == null then false
                elif type == "string" then (gsub("[[:space:]]+"; "") | length) > 0
                elif type == "array" then any(.[]; node)
                elif type == "object" then
                    (
                        (.type // "") as $t
                        | $t != "" and $t != "doc" and $t != "paragraph" and $t != "text" and $t != "hardBreak"
                    )
                    or (
                        ((.text // "") | type) == "string"
                        and (((.text // "") | gsub("[[:space:]]+"; "")) | length) > 0
                    )
                    or (
                        ((.attrs.url // .attrs.href // "") | type) == "string"
                        and (((.attrs.url // .attrs.href // "") | gsub("[[:space:]]+"; "")) | length) > 0
                    )
                    or ((.marks // []) | node)
                    or ((.content // []) | node)
                else false end;
            node;
        .issues[]? | {
            key: .key,
            url: ($base + "/browse/" + .key),
            summary: ((.fields.summary // "") | gsub("[\n\r\t]+"; " ")),
            status: (.fields.status.name // ""),
            assignee: (.fields.assignee.displayName // "Unassigned"),
            has_pr: (.fields[$field] | has_pr_value)
        }
    ' "$body" >> "$issues_file"

    page_count=$(jq '.issues | length' "$body")
    next=$(jq -r '.nextPageToken // empty' "$body")
    is_last=$(jq -r 'if .isLast == true then "true" else "false" end' "$body")

    if [[ "$page_count" -eq 0 || -z "$next" || "$is_last" == "true" ]]; then
        break
    fi
    if [[ "$next" == "$seen" ]]; then
        echo "Error: search pagination repeated a page token." >&2
        exit 1
    fi
    seen=$next
done

if [[ -s "$issues_file" ]]; then
    jq -s 'sort_by(.key)' "$issues_file" > "$tmpdir/all.json"
else
    echo '[]' > "$tmpdir/all.json"
fi

matched=$(jq 'length' "$tmpdir/all.json")
jq '[.[] | select(.has_pr | not)]' "$tmpdir/all.json" > "$tmpdir/missing.json"
count=$(jq 'length' "$tmpdir/missing.json")
skipped=$((matched - count))

if [[ -z "$REPORT" ]]; then
    if $ALL_PROJECTS; then
        report_scope="all"
    else
        report_scope=$(printf '%s' "$PROJECT" | tr -c 'A-Za-z0-9._-' '-')
        report_scope="${report_scope#-}"
        report_scope="${report_scope%-}"
    fi
    REPORT="$ROOT_DIR/reports/stories-missing-pr-${report_scope}-${WEEKS}w.md"
fi

report_body="$tmpdir/report.md"
{
    echo "Checked ${matched} stories. Excluded ${skipped} that still have a Git Pull Request value."
    echo
    echo "Jiras (${count}):"
    if [[ "$count" -eq 0 ]]; then
        echo "  (none)"
    else
        jq -r '.[] | "- \(.key) | \(.status) | \(.assignee) | \(.summary)\n  \(.url)"' "$tmpdir/missing.json"
    fi
    echo
    echo "By assignee:"
    if [[ "$count" -eq 0 ]]; then
        echo "  (none)"
    else
        jq -r '
            sort_by(.assignee, .key)
            | group_by(.assignee)
            | .[]
            | "\(.[0].assignee) (\(length)):",
              (.[] | "  - \(.key) | \(.status) | \(.summary)\n    \(.url)"),
              ""
        ' "$tmpdir/missing.json"
    fi
} > "$report_body"

mkdir -p "$(dirname "$REPORT")"
cp "$report_body" "$REPORT"
cat "$report_body"
echo "Report: $REPORT" >&2
