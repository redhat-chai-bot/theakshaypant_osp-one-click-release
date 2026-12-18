#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034
set -euo pipefail

STAGE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPTS_DIR=$(cd "${STAGE_DIR}/.." && pwd)
source "${SCRIPTS_DIR}/lib/common.sh"
source "${SCRIPTS_DIR}/lib/report.sh"
source "${SCRIPTS_DIR}/lib/release.sh"
source "${SCRIPTS_DIR}/lib/stage-runner.sh"

STAGE_NAME='production-release'
STAGE_STEPS=(4.1 4.2 4.3 4.4 4.5)

ensure_release_author() {
  if [[ -z "${RELEASE_AUTHOR:-}" ]]; then
    printf 'Enter the release author (release.appstudio.openshift.io/author): ' >&2
    read -r RELEASE_AUTHOR
    [[ -n "${RELEASE_AUTHOR}" ]] || {
      printf 'Release author is required.\n' >&2
      return 2
    }
  fi
  export RELEASE_AUTHOR
}

trim_snapshot_name() {
  local value=$1
  value=${value//$'\r'/}
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  printf '%s' "${value}"
}

snapshot_exists() {
  local name=$1
  [[ -n "${name}" ]] || return 1
  ocr_oc_get snapshot "${name}" -o jsonpath='{.metadata.name}' >/dev/null 2>&1
}

core_release_succeeded() {
  local environment=$1 snapshot=$2 data
  data=$(ocr_oc_get releases -o json 2>/dev/null) || return 1
  jq -e --arg mm "${MM_DASHED}" --arg env "${environment}" --arg snapshot "${snapshot}" '
    any(.items[];
      .spec.snapshot==$snapshot and
      (.spec.releasePlan | contains($mm) and contains("core") and contains($env) and (contains("cdn")|not)) and
      any(.status.conditions[]?; .type=="Released" and .status=="True"))
  ' <<<"${data}" >/dev/null
}

# Show the latest snapshot. Use it when it matches the stored snapshot.
# When it does not match, ask for the snapshot to release. Empty input selects latest.
# Sets CHOSEN_SNAPSHOT.
choose_snapshot_for_release() {
  local label=$1 latest=$2 reference=${3:-} answer=''
  CHOSEN_SNAPSHOT=''
  printf 'Latest %s snapshot: %s\n' "${label}" "${latest:-not found}" >&2
  if [[ -z "${reference}" || "${reference}" == "${latest}" ]]; then
    [[ -n "${latest}" ]] || {
      printf 'No %s snapshot found.\n' "${label}" >&2
      return 2
    }
    if [[ -n "${reference}" ]]; then
      printf 'Stored %s snapshot matches latest.\n' "${label}" >&2
    fi
    CHOSEN_SNAPSHOT=${latest}
    return 0
  fi
  printf 'Stored %s snapshot: %s\n' "${label}" "${reference}" >&2
  printf 'Latest does not match the stored snapshot.\n' >&2
  if [[ "${OCR_RUN_THROUGH:-}" == true ]]; then
    printf 'Refusing to choose a %s snapshot without input.\n' "${label}" >&2
    return 2
  fi
  if [[ -n "${latest}" ]]; then
    printf 'Enter the %s snapshot to use [%s]: ' "${label}" "${latest}" >&2
  else
    printf 'Enter the %s snapshot to use: ' "${label}" >&2
  fi
  IFS= read -r answer </dev/tty 2>/dev/null || {
    printf 'No %s snapshot provided.\n' "${label}" >&2
    return 2
  }
  answer=$(trim_snapshot_name "${answer}")
  if [[ -z "${answer}" ]]; then
    [[ -n "${latest}" ]] || {
      printf 'No %s snapshot provided.\n' "${label}" >&2
      return 2
    }
    answer=${latest}
  fi
  snapshot_exists "${answer}" || {
    printf 'Snapshot %s not found in Konflux.\n' "${answer}" >&2
    return 2
  }
  if [[ "${answer}" != "${latest}" ]]; then
    printf 'Using entered %s snapshot %s (latest is %s).\n' "${label}" "${answer}" "${latest}" >&2
  fi
  CHOSEN_SNAPSHOT=${answer}
}

bundle_reference_snapshot() {
  local bundle_app=$1 snapshot=''
  if [[ -s "${REPORT_BASE}/.state/user-prod-bundle-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/user-prod-bundle-snapshot")
  elif [[ -n "${bundle_app}" && -s "${REPORT_BASE}/.state/stage-${bundle_app}-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/stage-${bundle_app}-snapshot")
  elif [[ -s "${REPORT_BASE}/.state/user-bundle-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/user-bundle-snapshot")
  fi
  printf '%s' "${snapshot}"
}

index_reference_snapshot() {
  local app=$1 snapshot=''
  if [[ -s "${REPORT_BASE}/.state/user-prod-index-${app}-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/user-prod-index-${app}-snapshot")
  elif [[ -s "${REPORT_BASE}/.state/stage-${app}-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/stage-${app}-snapshot")
  fi
  printf '%s' "${snapshot}"
}

ocr_describe_action() {
  case "$1" in
    4.1) printf 'Ask for the stage core snapshot, match it with the latest snapshot, and create the core production Release CR. Proceed with the entered snapshot when you confirm.\n' ;;
    4.2) printf 'Create the CDN production Release CR after the core production release has succeeded.\n' ;;
    4.3) printf 'Show the latest bundle snapshot. If it does not match the stored snapshot, ask for the snapshot to use, then create the bundle production Release CR.\n' ;;
    4.4) printf 'Show each latest index snapshot. If one does not match its stored snapshot, ask for the snapshot to use, then create index production Release CRs.\n' ;;
    4.5) printf 'Create lightweight git tags on each component repo release branch HEAD as defined in components.json.\n' ;;
  esac
}

find_app() {
  local kind=$1
  ocr_oc_get applications.appstudio.redhat.com -o json | jq -r --arg mm "${MM_DASHED}" --arg kind "${kind}" \
    '[.items[] | select(.metadata.name | contains($kind) and contains($mm)) | .metadata.name][0] // empty'
}

find_prod_rp() {
  local app=$1 exclude=${2:-}
  ocr_oc_get releaseplans -o json | jq -r --arg app "${app}" --arg exclude "${exclude}" '
    [.items[] | select(.spec.application==$app and (.metadata.name|contains("prod")))
      | select($exclude=="" or (.metadata.name|contains($exclude)|not))][0].metadata.name // empty'
}

successful_snapshot() {
  local kind=$1 env=$2 exclude=${3:-}
  local data
  data=$(ocr_oc_get releases -o json) || return 1
  ocr_latest_successful_release_snapshot "${data}" "${kind}" "${env}" "${exclude}"
}

existing_release_for_snapshot() {
  local rp=$1 snapshot=$2
  ocr_oc_get releases -o json | jq -r --arg rp "${rp}" --arg snapshot "${snapshot}" '
    [.items[] | select(.spec.releasePlan==$rp and .spec.snapshot==$snapshot)
      | {name:.metadata.name,status:([.status.conditions[]? | select(.type=="Released")][0].status // "Unknown"),
         reason:([.status.conditions[]? | select(.type=="Released")][0].reason // "Unknown"),
         created:(.metadata.creationTimestamp // "")}]
      | sort_by(.created) | .[-1]
      | if . == null then empty else "\(.name)|\(.status)|\(.reason)" end'
}

create_prod_release() {
  local kind=$1 snapshot=${2:-} app rp path existing existing_name existing_status existing_reason
  ensure_release_author || return 2
  app=$(find_app "${kind}")
  [[ -n "${app}" ]] || {
    printf '%s app not found.\n' "${kind}" >&2
    return 2
  }
  [[ -n "${snapshot}" ]] || snapshot=$(ocr_latest_snapshot "${app}")
  [[ -n "${snapshot}" ]] || {
    printf 'No snapshot for %s.\n' "${app}" >&2
    return 2
  }
  rp=$(find_prod_rp "${app}" cdn)
  [[ -n "${rp}" ]] || {
    printf 'No production release plan for %s.\n' "${app}" >&2
    return 2
  }
  existing=$(existing_release_for_snapshot "${rp}" "${snapshot}")
  if [[ -z "${existing}" ]]; then
    existing=$(ocr_oc_get releases -o json 2>/dev/null | jq -r --arg mm "${MM_DASHED}" --arg kind "${kind}" --arg snapshot "${snapshot}" '
      [.items[] | select(.spec.snapshot==$snapshot and (.spec.releasePlan | contains($mm) and contains($kind) and contains("prod") and (contains("cdn")|not)))
        | {name:.metadata.name,status:([.status.conditions[]? | select(.type=="Released")][0].status // "Unknown"),
           reason:([.status.conditions[]? | select(.type=="Released")][0].reason // "Unknown"),
           created:(.metadata.creationTimestamp // "")}]
        | sort_by(.created) | .[-1]
        | if . == null then empty else "\(.name)|\(.status)|\(.reason)" end')
  fi
  if [[ -n "${existing}" ]]; then
    existing_name=${existing%%|*}
    existing_status=${existing#*|}
    existing_status=${existing_status%%|*}
    existing_reason=${existing##*|}
    printf 'Release %s already exists for this snapshot (Released=%s, Reason=%s).\n' "${existing_name}" "${existing_status}" "${existing_reason}" >&2
    [[ "${existing_status}" == True ]] && return 0
    if [[ "${existing_status}" == False ]]; then
      if [[ "${existing_reason}" == Failed ]]; then
        printf 'The latest attempt failed; creating the supported retry Release CR.\n' >&2
      else
        printf 'Release %s is still in progress (Reason=%s); skipping duplicate creation.\n' "${existing_name}" "${existing_reason}" >&2
        return 2
      fi
    else
      return 2
    fi
  fi
  path="${REPORT_BASE}/manifest/prod/release-${VERSION}-${kind}-prod.yaml"
  ocr_write_release_manifest "${path}" "${app}" "${rp}" "${snapshot}"
  ocr_create_release_manifest "${path}" || return 2
}

execute_4_1() {
  ocr_require_konflux || return 2
  local latest stored previous user_snapshot answer core_app default_snapshot explicit=false
  core_app=$(find_app core)
  [[ -n "${core_app}" ]] || {
    printf 'Core application not found.\n' >&2
    return 2
  }
  latest=$(ocr_latest_snapshot "${core_app}")
  stored=''
  if [[ -f "${REPORT_BASE}/stage-vars.env" ]]; then
    stored=$(grep -m1 '^STAGE_CORE_SNAPSHOT=' "${REPORT_BASE}/stage-vars.env" | cut -d= -f2-) || stored=''
  fi
  if [[ -z "${stored}" && -f "${REPORT_BASE}/.state/stage-core-snapshot" ]]; then
    stored=$(<"${REPORT_BASE}/.state/stage-core-snapshot")
  fi
  if [[ -z "${stored}" && -f "${REPORT_BASE}/.state/stage-${core_app}-snapshot" ]]; then
    stored=$(<"${REPORT_BASE}/.state/stage-${core_app}-snapshot")
  fi
  previous=''
  if [[ -s "${REPORT_BASE}/.state/user-prod-core-snapshot" ]]; then
    previous=$(<"${REPORT_BASE}/.state/user-prod-core-snapshot")
  fi
  printf 'Latest core snapshot: %s\n' "${latest:-not found}" >&2
  if [[ -n "${stored}" && "${stored}" != "${latest}" ]]; then
    printf 'Stored stage core snapshot: %s\n' "${stored}" >&2
  fi
  if [[ -n "${previous}" && "${previous}" != "${stored}" ]]; then
    printf 'Previously entered core snapshot: %s\n' "${previous}" >&2
  fi
  default_snapshot=${previous:-${stored}}
  if [[ -n "${1:-}" ]]; then
    user_snapshot=$(trim_snapshot_name "$1")
    explicit=true
  elif [[ "${OCR_RUN_THROUGH:-}" == true ]]; then
    if [[ -n "${default_snapshot}" && "${default_snapshot}" == "${latest}" ]]; then
      user_snapshot=${latest}
    else
      printf 'Stage core snapshot does not match latest. Enter the stage-core-snapshot explicitly.\n' >&2
      return 2
    fi
  else
    if [[ -n "${default_snapshot}" ]]; then
      printf 'Enter the stage-core-snapshot to proceed with production release [%s]: ' "${default_snapshot}" >&2
    else
      printf 'Enter the stage-core-snapshot to proceed with production release: ' >&2
    fi
    IFS= read -r user_snapshot </dev/tty 2>/dev/null || {
      printf 'No stage core snapshot provided.\n' >&2
      return 2
    }
    user_snapshot=$(trim_snapshot_name "${user_snapshot}")
    if [[ -z "${user_snapshot}" ]]; then
      user_snapshot=${default_snapshot}
    fi
  fi
  [[ -n "${user_snapshot}" ]] || {
    printf 'Stage core snapshot is required.\n' >&2
    return 2
  }
  snapshot_exists "${user_snapshot}" || {
    printf 'Snapshot %s not found in Konflux.\n' "${user_snapshot}" >&2
    return 2
  }
  if [[ "${user_snapshot}" == "${latest}" ]]; then
    printf 'Stage core snapshot matches latest.\n' >&2
  else
    printf 'Entered stage core snapshot does not match latest.\n' >&2
    printf '  latest: %s\n' "${latest:-none}" >&2
    printf '  entered: %s\n' "${user_snapshot}" >&2
    if [[ "${explicit}" == true ]]; then
      printf 'Proceeding with user-given core snapshot: %s\n' "${user_snapshot}" >&2
    elif [[ "${OCR_RUN_THROUGH:-}" == true ]]; then
      printf 'Refusing to release a core snapshot that is not latest without confirmation.\n' >&2
      return 2
    else
      printf 'Proceed with the user-given core snapshot? (yes/no): ' >&2
      IFS= read -r answer </dev/tty 2>/dev/null || return 2
      case "${answer}" in
        yes | y | YES | Y) printf 'Proceeding with user-given core snapshot: %s\n' "${user_snapshot}" >&2 ;;
        *)
          printf 'Not proceeding.\n' >&2
          return 2
          ;;
      esac
    fi
  fi
  core_release_succeeded stage "${user_snapshot}" || {
    printf 'Snapshot %s has no successful stage core release.\n' "${user_snapshot}" >&2
    return 2
  }
  mkdir -p "${REPORT_BASE}/.state"
  printf '%s\n' "${user_snapshot}" >"${REPORT_BASE}/.state/user-prod-core-snapshot"
  printf '%s\n' "${user_snapshot}" >"${REPORT_BASE}/.state/stage-core-snapshot"
  create_prod_release core "${user_snapshot}"
}

create_cdn_prod_release() {
  local snapshot=${1:-} path rp app release_name existing existing_name existing_status existing_reason
  ensure_release_author || return 2
  [[ -n "${snapshot}" ]] || snapshot=$(successful_snapshot core prod cdn)
  [[ -n "${snapshot}" ]] || {
    printf 'No succeeded core production snapshot found.\n' >&2
    return 2
  }
  app="openshift-pipelines-core-${MM_DASHED}"
  rp="openshift-pipelines-${MM_DASHED}-core-cdn-prod-rp"
  existing=$(existing_release_for_snapshot "${rp}" "${snapshot}")
  if [[ -n "${existing}" ]]; then
    existing_name=${existing%%|*}
    existing_status=${existing#*|}
    existing_status=${existing_status%%|*}
    existing_reason=${existing##*|}
    printf 'CDN release %s already exists for this snapshot (Released=%s, Reason=%s).\n' "${existing_name}" "${existing_status}" "${existing_reason}" >&2
    [[ "${existing_status}" == True ]] && return 0
    if [[ "${existing_status}" == False ]]; then
      if [[ "${existing_reason}" == Failed ]]; then
        printf 'The latest CDN attempt failed; creating a retry Release CR.\n' >&2
      else
        printf 'Release %s is still in progress (Reason=%s); skipping duplicate creation.\n' "${existing_name}" "${existing_reason}" >&2
        return 0
      fi
    else
      return 2
    fi
  fi
  path="${REPORT_BASE}/manifest/prod/release-${VERSION}-cdn-prod.yaml"
  {
    printf 'apiVersion: appstudio.redhat.com/v1alpha1\nkind: Release\nmetadata:\n'
    printf '  labels:\n    appstudio.openshift.io/application: %s\n' "${app}"
    printf '    release.appstudio.openshift.io/author: %s\n' "${RELEASE_AUTHOR}"
    printf '  generateName: %s-release-\n  namespace: %s\n' "${rp}" "${KONFLUX_NS}"
    printf 'spec:\n  data:\n  gracePeriodDays: 10\n  releasePlan: %s\n  snapshot: %s\n' "${rp}" "${snapshot}"
  } >"${path}"
  release_name=$(ocr_oc_create -f "${path}" -o jsonpath='{.metadata.name}')
  printf 'Created release: %s\n' "${release_name}"
  ocr_oc_wait_release "${release_name}" >/dev/null
  ocr_release_condition "${release_name}"
  printf '\nAfter success, update the product version YAML via GitLab MR to set invisible: false.\n'
}

execute_4_2() {
  ocr_require_konflux || return 2
  local snapshot=''
  if [[ -s "${REPORT_BASE}/.state/user-prod-core-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/user-prod-core-snapshot")
  elif [[ -s "${REPORT_BASE}/.state/stage-core-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/stage-core-snapshot")
  fi
  [[ -n "${snapshot}" ]] || snapshot=$(successful_snapshot core prod cdn)
  [[ -n "${snapshot}" ]] || {
    printf 'No core snapshot found. Finish the core production release first.\n' >&2
    return 2
  }
  core_release_succeeded prod "${snapshot}" || {
    printf 'Core production release has not succeeded for %s. CDN release waits until core is done.\n' "${snapshot}" >&2
    return 2
  }
  printf 'Core production release succeeded; creating the CDN production release for %s.\n' "${snapshot}"
  create_cdn_prod_release "${snapshot}"
}

execute_4_3() {
  ocr_require_konflux || return 2
  local bundle_app latest reference
  bundle_app=$(find_app bundle)
  latest=$(ocr_latest_snapshot "${bundle_app}")
  reference=$(bundle_reference_snapshot "${bundle_app}")
  choose_snapshot_for_release 'bundle' "${latest}" "${reference}" || return 2
  mkdir -p "${REPORT_BASE}/.state"
  printf '%s\n' "${CHOSEN_SNAPSHOT}" >"${REPORT_BASE}/.state/user-prod-bundle-snapshot"
  create_prod_release bundle "${CHOSEN_SNAPSHOT}"
}

create_index_prod_release() {
  local app=$1 snapshot=${2:-} rp ocp path existing existing_name existing_status existing_reason
  if [[ -z "${snapshot}" ]]; then
    snapshot=$(ocr_latest_snapshot "${app}")
  fi
  [[ -n "${snapshot}" ]] || { printf 'No snapshot for %s; skipping.\n' "${app}"; return 0; }
  rp=$(find_prod_rp "${app}")
  [[ -n "${rp}" ]] || {
    printf 'No production release plan for %s.\n' "${app}" >&2
    return 2
  }
  existing=$(existing_release_for_snapshot "${rp}" "${snapshot}")
  if [[ -n "${existing}" ]]; then
    existing_name=${existing%%|*}
    existing_status=${existing#*|}
    existing_status=${existing_status%%|*}
    existing_reason=${existing##*|}
    printf 'Release %s already exists for %s (Released=%s, Reason=%s).\n' "${existing_name}" "${app}" "${existing_status}" "${existing_reason}"
    if [[ "${existing_status}" == True ]]; then return 0; fi
    if [[ "${existing_status}" == False ]]; then
      if [[ "${existing_reason}" == Failed ]]; then
        printf 'The latest attempt for %s failed; creating a retry Release CR.\n' "${app}" >&2
      else
        printf 'Release %s for %s is still in progress (Reason=%s); skipping.\n' "${existing_name}" "${app}" "${existing_reason}"
        return 0
      fi
    else
      printf 'Existing release %s is in an unknown state; refusing a duplicate.\n' "${existing_name}" >&2
      return 2
    fi
  fi
  ocp=${app#openshift-pipelines-index-}
  ocp=${ocp%-"${MM_DASHED}"}
  ocp=${ocp/-/.}
  path="${REPORT_BASE}/manifest/prod/release-${VERSION}-index-${ocp}-prod.yaml"
  ocr_write_release_manifest "${path}" "${app}" "${rp}" "${snapshot}"
  ocr_create_release_manifest "${path}" || return 2
}

execute_4_4() {
  ocr_require_konflux || return 2
  local bundle apps app pids=() apps_list=()
  bundle=$(successful_snapshot bundle prod)
  [[ -n "${bundle}" ]] || {
    printf 'Bundle production release has not succeeded.\n' >&2
    return 2
  }
  apps=$(ocr_oc_get applications.appstudio.redhat.com -o json)
  local index_apps
  mapfile -t index_apps < <(jq -r --arg mm "${MM_DASHED}" '.items[] | select(.metadata.name|contains("index") and contains($mm)) | .metadata.name' <<<"${apps}" | sort)
  ((${#index_apps[@]} > 0)) || {
    printf 'No index applications found.\n' >&2
    return 2
  }
  printf '\nLatest index snapshots:\n' >&2
  local selected latest reference idx
  local -a chosen_snapshots=()
  for app in "${index_apps[@]}"; do
    [[ -n "${app}" ]] || continue
    latest=$(ocr_latest_snapshot "${app}")
    printf '  %s  →  latest %s\n' "${app}" "${latest:-MISSING}" >&2
  done
  printf '\n' >&2
  selected=$(ocr_prompt_index_ocp_selection "${index_apps[@]}") || return 2
  mapfile -t index_apps <<<"${selected}"
  mkdir -p "${REPORT_BASE}/.state"
  for app in "${index_apps[@]}"; do
    [[ -n "${app}" ]] || continue
    latest=$(ocr_latest_snapshot "${app}")
    reference=$(index_reference_snapshot "${app}")
    choose_snapshot_for_release "${app}" "${latest}" "${reference}" || return 2
    printf '%s\n' "${CHOSEN_SNAPSHOT}" >"${REPORT_BASE}/.state/user-prod-index-${app}-snapshot"
    apps_list+=("${app}")
    chosen_snapshots+=("${CHOSEN_SNAPSHOT}")
  done
  ensure_release_author || return 2
  for idx in "${!apps_list[@]}"; do
    app=${apps_list[$idx]}
    create_index_prod_release "${app}" "${chosen_snapshots[$idx]}" &
    pids+=($!)
  done
  local i failed=0
  for i in "${!pids[@]}"; do
    if wait "${pids[$i]}"; then
      printf 'Index production release done for %s.\n' "${apps_list[$i]}"
    else
      printf 'Index production release failed for %s.\n' "${apps_list[$i]}" >&2
      failed=1
    fi
  done
  ((failed == 0)) || return 2
}

execute_4_5() {
  local components_file
  components_file="$(ocr_repo_root)/release-scripts/common/components.json"

  local component_names
  component_names=$(jq -r ".\"${MAJOR_MINOR}\" | keys[]" "${components_file}" 2>/dev/null)

  if [[ -z "${component_names}" ]]; then
    printf 'No components found for version %s in components.json.\n' "${MAJOR_MINOR}" >&2
    return 2
  fi

  local failed=0
  local tagged=0
  local skipped=0

  while IFS= read -r component; do
    local upstream branch sha
    upstream=$(jq -r ".\"${MAJOR_MINOR}\".\"${component}\".upstream" "${components_file}")
    branch=$(jq -r ".\"${MAJOR_MINOR}\".\"${component}\".branch" "${components_file}")

    printf '  Tagging %s (branch: %s)...\n' "${upstream}" "${branch}"

    # Get HEAD SHA of the release branch
    sha=$(gh api "repos/${upstream}/git/ref/heads/${branch}" --jq '.object.sha' 2>/dev/null)
    if [[ -z "${sha}" ]]; then
      printf '    ⚠ Could not resolve branch %s on %s — skipping\n' "${branch}" "${upstream}" >&2
      ((failed++))
      continue
    fi

    # Create lightweight tag
    local response
    response=$(gh api "repos/${upstream}/git/refs" \
      --method POST \
      -f ref="refs/tags/${VERSION}" \
      -f sha="${sha}" 2>&1) || {
      if echo "${response}" | grep -q "Reference already exists"; then
        printf '    ✓ Tag %s already exists on %s\n' "${VERSION}" "${upstream}"
        ((skipped++))
      else
        printf '    ✗ Failed to tag %s: %s\n' "${upstream}" "${response}" >&2
        ((failed++))
      fi
      continue
    }

    printf '    ✓ Tagged %s at %s\n' "${upstream}" "${sha:0:12}"
    ((tagged++))
  done <<< "${component_names}"

  printf '\n  Summary: %d tagged, %d already existed, %d failed\n' "${tagged}" "${skipped}" "${failed}"

  if [[ ${failed} -gt 0 ]]; then
    printf '%d repos failed to tag.\n' "${failed}" >&2
    return 2
  fi
}

ocr_execute_step() {
  case "$1" in
    4.1) execute_4_1 ;;
    4.2) execute_4_2 ;;
    4.3) execute_4_3 ;;
    4.4) execute_4_4 ;;
    4.5) execute_4_5 ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  ocr_execute_stage "${1:-}" "${2:-}"
fi
