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
STAGE_REPORT_TITLE='Production Release Stage Report'
STAGE_REPORT_DIR=release
STAGE_STEPS=(4.1 4.2 4.3 4.4 4.5)

ocr_step_title() {
  case "$1" in
    4.1) printf '%s' 'Core production release' ;;
    4.2) printf '%s' 'CDN production release' ;;
    4.3) printf '%s' 'Bundle production release' ;;
    4.4) printf '%s' 'Index production releases' ;;
    4.5) printf '%s' 'Tag component repos' ;;
  esac
}

releases_json() { ocr_oc_get releases -o json 2>/dev/null; }

read_prod_core_snapshot() {
  local snapshot='' core_app
  if [[ -s "${REPORT_BASE}/.state/user-prod-core-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/user-prod-core-snapshot")
    printf '%s' "${snapshot}"
    return 0
  fi
  if [[ -s "${REPORT_BASE}/.state/stage-core-snapshot" ]]; then
    snapshot=$(<"${REPORT_BASE}/.state/stage-core-snapshot")
    printf '%s' "${snapshot}"
    return 0
  fi
  if [[ -f "${REPORT_BASE}/stage-vars.env" ]]; then
    snapshot=$(grep -m1 '^STAGE_CORE_SNAPSHOT=' "${REPORT_BASE}/stage-vars.env" | cut -d= -f2-) || snapshot=''
  fi
  if [[ -z "${snapshot}" ]]; then
    core_app=$(ocr_oc_get applications.appstudio.redhat.com -o json 2>/dev/null | jq -r --arg mm "${MM_DASHED}" '[.items[] | select(.metadata.name|contains("core") and contains($mm)) | .metadata.name][0] // empty')
    if [[ -n "${core_app}" && -s "${REPORT_BASE}/.state/stage-${core_app}-snapshot" ]]; then
      snapshot=$(<"${REPORT_BASE}/.state/stage-${core_app}-snapshot")
    fi
  fi
  printf '%s' "${snapshot}"
}

latest_core_snapshot() {
  local core_app
  core_app=$(ocr_oc_get applications.appstudio.redhat.com -o json 2>/dev/null | jq -r --arg mm "${MM_DASHED}" '[.items[] | select(.metadata.name|contains("core") and contains($mm)) | .metadata.name][0] // empty')
  [[ -n "${core_app}" ]] || return 0
  ocr_latest_snapshot "${core_app}"
}

verify_release() {
  local kind=$1 exclude=${2:-} expected_snapshot=${3:-} data count name
  data=$(releases_json) || return "${OCR_RC_BLOCKED}"
  count=$(jq --arg mm "${MM_DASHED}" --arg kind "${kind}" --arg exclude "${exclude}" --arg snapshot "${expected_snapshot}" '
    [.items[] | select(.spec.releasePlan | contains($mm) and contains($kind) and contains("prod"))
      | select($exclude=="" or (.spec.releasePlan | contains($exclude) | not))
      | select($snapshot=="" or .spec.snapshot==$snapshot)
      | select(any(.status.conditions[]?; .type=="Released" and .status=="True"))] | length' <<<"${data}")
  name=$(jq -er --arg mm "${MM_DASHED}" --arg kind "${kind}" --arg exclude "${exclude}" --arg snapshot "${expected_snapshot}" '
    [.items[] | select(.spec.releasePlan | contains($mm) and contains($kind) and contains("prod"))
      | select($exclude=="" or (.spec.releasePlan | contains($exclude) | not))
      | select($snapshot=="" or .spec.snapshot==$snapshot)]
      | sort_by(.metadata.creationTimestamp // "") | .[-1].metadata.name // ""' <<<"${data}") || {
    STEP_DETAILS="unable to select exact ${kind} production release evidence"
    return "${OCR_RC_BLOCKED}"
  }
  STEP_DETAILS="${kind} production release: ${name:-not found}; expected snapshot=${expected_snapshot:-any}; succeeded=${count}"
  ((count > 0)) || return "${OCR_RC_BLOCKED}"
}

core_prod_succeeded() {
  local snapshot=$1 data
  data=$(releases_json) || return 1
  jq -e --arg mm "${MM_DASHED}" --arg snapshot "${snapshot}" '
    any(.items[];
      .spec.snapshot==$snapshot and
      (.spec.releasePlan | contains($mm) and contains("core") and contains("prod") and (contains("cdn")|not)) and
      any(.status.conditions[]?; .type=="Released" and .status=="True"))
  ' <<<"${data}" >/dev/null
}

verify_4_1() {
  ocr_require_konflux || return $?
  local stage_snapshot latest core_note='' rc=0
  stage_snapshot=$(read_prod_core_snapshot)
  latest=$(latest_core_snapshot)
  [[ -n "${stage_snapshot}" ]] || {
    STEP_DETAILS="stage core snapshot not found; latest=${latest:-unknown}"
    return "${OCR_RC_BLOCKED}"
  }
  if [[ ! -s "${REPORT_BASE}/.state/user-prod-core-snapshot" && -n "${latest}" && "${stage_snapshot}" != "${latest}" ]]; then
    STEP_DETAILS="stored stage core snapshot ${stage_snapshot} does not match latest ${latest}; run execute 4.1 and enter the stage-core-snapshot"
    return "${OCR_RC_BLOCKED}"
  fi
  if [[ -s "${REPORT_BASE}/.state/user-prod-core-snapshot" && "${stage_snapshot}" != "${latest}" ]]; then
    core_note='; using user-given core snapshot'
  elif [[ "${stage_snapshot}" == "${latest}" ]]; then
    core_note='; matches latest'
  else
    core_note='; differs from latest'
  fi
  verify_release core cdn "${stage_snapshot}" || rc=$?
  STEP_DETAILS="stage core snapshot: ${stage_snapshot}; latest=${latest:-unknown}${core_note}; ${STEP_DETAILS}"
  return "${rc}"
}

verify_4_2() {
  ocr_require_konflux || return $?
  local snapshot rc=0
  snapshot=$(read_prod_core_snapshot)
  [[ -n "${snapshot}" ]] || {
    STEP_DETAILS='core snapshot not found; core production release has not succeeded'
    return "${OCR_RC_BLOCKED}"
  }
  core_prod_succeeded "${snapshot}" || {
    STEP_DETAILS="core production release has not succeeded for ${snapshot}; CDN release waits until core is done"
    return "${OCR_RC_BLOCKED}"
  }
  verify_release cdn '' "${snapshot}" || rc=$?
  STEP_DETAILS="core production release succeeded for ${snapshot}; ${STEP_DETAILS}"
  return "${rc}"
}

resolve_bundle_snapshot() {
  local bundle_app=$1 latest=$2 user_bundle='' reference=''
  RESOLVED_BUNDLE=''
  if [[ -s "${REPORT_BASE}/.state/user-prod-bundle-snapshot" ]]; then
    user_bundle=$(<"${REPORT_BASE}/.state/user-prod-bundle-snapshot")
  fi
  if [[ -s "${REPORT_BASE}/.state/stage-${bundle_app}-snapshot" ]]; then
    reference=$(<"${REPORT_BASE}/.state/stage-${bundle_app}-snapshot")
  elif [[ -s "${REPORT_BASE}/.state/user-bundle-snapshot" ]]; then
    reference=$(<"${REPORT_BASE}/.state/user-bundle-snapshot")
  fi
  if [[ -n "${user_bundle}" ]]; then
    RESOLVED_BUNDLE=${user_bundle}
    return 0
  fi
  if [[ -z "${reference}" || "${reference}" == "${latest}" ]]; then
    RESOLVED_BUNDLE=${latest}
    return 0
  fi
  STEP_DETAILS="latest bundle snapshot ${latest} does not match stored ${reference}; run execute 4.3 and enter the bundle snapshot"
  return "${OCR_RC_BLOCKED}"
}

verify_4_3() {
  ocr_require_konflux || return $?
  local bundle_app latest snapshot core_snap compare_out rc=0
  bundle_app=$(ocr_oc_get applications.appstudio.redhat.com -o json | jq -r --arg mm "${MM_DASHED}" '[.items[] | select(.metadata.name|contains("bundle") and contains($mm)) | .metadata.name][0] // empty')
  latest=$(ocr_latest_snapshot "${bundle_app}")
  [[ -n "${latest}" ]] || {
    STEP_DETAILS='bundle snapshot not found'
    return "${OCR_RC_BLOCKED}"
  }
  resolve_bundle_snapshot "${bundle_app}" "${latest}" || return $?
  snapshot=${RESOLVED_BUNDLE}
  [[ -n "${snapshot}" ]] || {
    STEP_DETAILS='bundle snapshot not found'
    return "${OCR_RC_BLOCKED}"
  }
  core_snap=$(read_prod_core_snapshot)
  if [[ -n "${core_snap}" ]]; then
    compare_out=$(compare_bundle_core_digests "${snapshot}" "${core_snap}" 2>&1) || {
      STEP_DETAILS="bundle snapshot ${snapshot}; latest=${latest}; prod bundle-core digest mismatch; ${compare_out}"
      return "${OCR_RC_BLOCKED}"
    }
  fi
  verify_release bundle '' "${snapshot}" || rc=$?
  STEP_DETAILS="bundle snapshot ${snapshot}; latest=${latest}; ${STEP_DETAILS}"
  if [[ "${rc}" -ne 0 ]]; then
    return "${rc}"
  fi
  if [[ "${snapshot}" != "${latest}" ]]; then
    STEP_DETAILS+="; using entered bundle snapshot"
  fi
}

verify_4_4() {
  ocr_require_konflux || return $?
  local apps releases app snapshot total=0 succeeded=0 status latest='' user_snap='' stage_snap='' mismatch_apps='' bundle_ok
  releases=$(releases_json) || return "${OCR_RC_BLOCKED}"
  bundle_ok=$(jq -r --arg mm "${MM_DASHED}" '
    if any(.items[]; (.spec.releasePlan | contains($mm) and contains("bundle") and contains("prod")) and
      any(.status.conditions[]?; .type=="Released" and .status=="True")) then "yes" else "no" end' <<<"${releases}")
  [[ "${bundle_ok}" == yes ]] || {
    STEP_DETAILS='bundle production release has not succeeded'
    return "${OCR_RC_BLOCKED}"
  }
  apps=$(ocr_oc_get applications.appstudio.redhat.com -o json)
  : >"${REPORT_BASE}/.state/production-index-snapshots.tsv"
  while IFS= read -r app; do
    ocr_index_app_selected "${app}" || continue
    latest=$(ocr_latest_snapshot "${app}")
    user_snap=''
    stage_snap=''
    if [[ -s "${REPORT_BASE}/.state/user-prod-index-${app}-snapshot" ]]; then
      user_snap=$(<"${REPORT_BASE}/.state/user-prod-index-${app}-snapshot")
    fi
    if [[ -s "${REPORT_BASE}/.state/stage-${app}-snapshot" ]]; then
      stage_snap=$(<"${REPORT_BASE}/.state/stage-${app}-snapshot")
    fi
    if [[ -n "${user_snap}" ]]; then
      snapshot=${user_snap}
    elif [[ -z "${stage_snap}" || "${stage_snap}" == "${latest}" ]]; then
      snapshot=${latest}
    else
      mismatch_apps+="${app} latest=${latest:-missing} stored=${stage_snap}; "
      printf '%s\t%s\t%s\t%s\n' "${app}" "${latest:-missing}" "${stage_snap}" 'MISMATCH' >>"${REPORT_BASE}/.state/production-index-snapshots.tsv"
      continue
    fi
    [[ -n "${snapshot}" ]] || continue
    ((total += 1))
    status=$(jq -r --arg snap "${snapshot}" 'if any(.items[]; .spec.snapshot==$snap and (.spec.releasePlan|contains("prod")) and
      ((.spec.releasePlan|contains("fbc")) or (.spec.releasePlan|contains("index"))) and
      any(.status.conditions[]?; .type=="Released" and .status=="True")) then "True" else "missing" end' <<<"${releases}")
    [[ "${status}" == True ]] && ((succeeded += 1))
    printf '%s\t%s\t%s\t%s\n' "${app}" "${latest:-missing}" "${snapshot}" "${status}" >>"${REPORT_BASE}/.state/production-index-snapshots.tsv"
  done < <(jq -r --arg mm "${MM_DASHED}" '.items[] | select(.metadata.name | contains("index") and contains($mm)) | .metadata.name' <<<"${apps}" | sort)
  if [[ -n "${mismatch_apps}" ]]; then
    STEP_DETAILS="latest index snapshot does not match stored snapshot: ${mismatch_apps}run execute 4.4 and enter the snapshot"
    return "${OCR_RC_BLOCKED}"
  fi
  STEP_DETAILS="${succeeded}/${total} index production releases succeeded"
  ((total > 0 && succeeded == total)) || return "${OCR_RC_BLOCKED}"
}

verify_4_5() {
  local components_file
  components_file="$(ocr_repo_root)/release-scripts/common/components.json"

  local component_names
  component_names=$(jq -r ".\"${MAJOR_MINOR}\" | keys[]" "${components_file}" 2>/dev/null)

  if [[ -z "${component_names}" ]]; then
    STEP_DETAILS="no components found for ${MAJOR_MINOR}"
    return "${OCR_RC_BLOCKED}"
  fi

  local total=0 found=0

  while IFS= read -r component; do
    local upstream
    upstream=$(jq -r ".\"${MAJOR_MINOR}\".\"${component}\".upstream" "${components_file}")

    ((total++))
    if gh api "repos/${upstream}/git/ref/tags/${VERSION}" &>/dev/null; then
      ((found++))
    fi
  done <<< "${component_names}"

  STEP_DETAILS="${found}/${total} component repos tagged with ${VERSION}"
  ((total > 0 && found == total)) || return "${OCR_RC_BLOCKED}"
}

ocr_verify_step() {
  case "$1" in
    4.1) verify_4_1 ;;
    4.2) verify_4_2 ;;
    4.3) verify_4_3 ;;
    4.4) verify_4_4 ;;
    4.5) verify_4_5 ;;
  esac
}

ocr_report_stage_details() {
  local file
  file="${REPORT_BASE}/.state/production-index-snapshots.tsv"
  if [[ -s "${file}" ]]; then
    printf '\n## Production Index Snapshots\n\n| Application | Latest | Chosen | Status |\n|-------------|--------|--------|--------|\n'
    while IFS=$'\t' read -r app latest chosen status; do
      printf '| %s | %s | %s | %s |\n' "${app}" "${latest}" "${chosen}" "${status}"
    done <"${file}"
  fi
}

ocr_verify_stage "${1:-}"
