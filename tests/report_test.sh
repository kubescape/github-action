#!/bin/bash

set -uo pipefail

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
entrypoint=${ENTRYPOINT_UNDER_TEST:-${repo_root}/entrypoint.sh}
test_root=$(mktemp -d)
trap 'rm -rf "${test_root}"' EXIT
passed=0
failed=0

check() {
  local description=$1
  shift
  if "$@" > /dev/null; then
    printf 'ok - %s\n' "$description"
    passed=$((passed + 1))
  else
    printf 'not ok - %s\n' "$description"
    failed=$((failed + 1))
  fi
}

mkdir -p "${test_root}/bin"
# The CLI is an external boundary. Model its private report modes and status;
# all report processing below executes the real action entrypoint and jq.
cat > "${test_root}/bin/kubescape" <<'STUB'
#!/bin/bash
set -e
if [ "$1" = fix ]; then
  printf '%s\n' "$@" > fix-args
  exit "${FIX_EXIT:-0}"
fi
output=results
formats=sarif
while [ "$#" -gt 0 ]; do
  case "$1" in
    --output) output=$2; shift ;;
    --format) formats=$2; shift ;;
  esac
  shift
done
# v4.0.23 compares extensions case-insensitively and keeps the original name.
# v3.0.47 checks the literal suffix and has no special .sarif.json case.
sarif=$output.sarif
json=$output.json
if [ "${LEGACY_SUFFIXES:-false}" = true ]; then
  sarif=${output%.sarif}.sarif
  json=${output%.json}.json
else
  lower=$(printf "%s" "$output" | tr "[:upper:]" "[:lower:]")
  case "$lower" in
    *.sarif|*.sarif.json) sarif=$output ;;
  esac
  case "$lower" in
    *.json) json=$output ;;
  esac
fi
if [ "${REPORT_BEHAVIOR:-valid}" != missing ]; then
  mkdir -p -m 750 -- "$(dirname -- "$output")"
  if [[ "$formats" == *sarif* ]]; then
    printf '%s\n' '{"runs":[{"results":[{"locations":[{"physicalLocation":{"artifactLocation":{"uri":"/github/workspace/manifests/pod.yaml"}}}]}]}]}' > "$sarif"
    chmod 600 -- "$sarif"
    if [ "${REPORT_BEHAVIOR:-valid}" = invalid ]; then
      printf '%s\n' 'not JSON' > "$sarif"
    elif [ "${REPORT_BEHAVIOR:-valid}" = empty ]; then
      : > "$sarif"
    fi
  fi
  if [[ ",$formats," == *,json,* ]]; then
    printf '%s\n' '{}' > "$json"
    chmod 600 -- "$json"
  fi
  if [[ ",$formats," == *,cyclonedx-json,* ]]; then
    printf '%s\n' '{}' > "${output}.cdx.json"
    chmod 600 -- "${output}.cdx.json"
  fi
  if [[ ",$formats," == *,spdx-json,* ]]; then
    printf '%s\n' '{}' > "${output}.spdx.json"
    chmod 600 -- "${output}.spdx.json"
  fi
fi
exit "${SCANNER_EXIT:-0}"
STUB
chmod +x "${test_root}/bin/kubescape"

run_case() {
  local name=$1 scanner_exit=$2 behavior=${3:-valid} format=${4:-sarif}
  local output=${5:-results} mask=${6:-0022} fix=${7:-false} fix_exit=${8:-0}
  workspace="${test_root}/${name}"
  mkdir -p "$workspace"
  status=0
  (
    cd "$workspace" || exit 1
    umask "$mask"
    export PATH="${test_root}/bin:${PATH}" SCANNER_EXIT=$scanner_exit
    export REPORT_BEHAVIOR=$behavior FIX_EXIT=$fix_exit
    export INPUT_ACCOUNT='' INPUT_ACCESSKEY='' INPUT_SERVER='' INPUT_FAILEDTHRESHOLD=''
    export INPUT_COMPLIANCETHRESHOLD='' INPUT_EXCEPTIONS='' INPUT_CONTROLSCONFIG=''
    export INPUT_ARTIFACTS='' INPUT_FRAMEWORKS=nsa INPUT_CONTROLS='' INPUT_FILES=.
    export INPUT_IMAGE='' INPUT_REGISTRYUSERNAME='' INPUT_REGISTRYPASSWORD=''
    export INPUT_SEVERITYTHRESHOLD=high INPUT_VERBOSE=false
    export INPUT_FORMAT=$format INPUT_OUTPUTFILE=$output INPUT_FIXFILES=$fix
    bash "$entrypoint"
  ) > "${workspace}/log" 2>&1 || status=$?
}

run_case threshold 1
check "threshold failure keeps the scanner status" test "$status" -eq 1
check "threshold failure still normalizes the produced SARIF" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/results.sarif"

run_case success 0
check "successful scan stays successful" test "$status" -eq 0
check "normalization preserves owner-only SARIF access" test \
  "$(stat -c %a "${workspace}/results.sarif")" = 600

run_case malformed 0 invalid
check "malformed SARIF fails an otherwise successful scan" test "$status" -ne 0
check "failed normalization leaves the original report intact" grep -Fxq 'not JSON' "${workspace}/results.sarif"
check "failed normalization cleans up temporary files" test \
  "$(find "$workspace" -name 'results.sarif.*' | wc -l)" -eq 0

run_case scanner_and_normalizer_fail 9 invalid
check "scanner status takes precedence over a normalization error" test "$status" -eq 9

run_case missing 0 missing
check "missing requested SARIF fails an otherwise successful scan" test "$status" -ne 0
run_case missing_scanner_failure 7 missing
check "failure without a report preserves the scanner status" test "$status" -eq 7

run_case json_only 0 valid json
check "JSON-only scan stays successful and private" test \
  "$status:$(stat -c %a "${workspace}/results.json")" = 0:600
run_case cyclonedx_json_only 0 valid cyclonedx-json
check "cyclonedx-json scan does not require standalone results.json" test \
  "$status:$(stat -c %a "${workspace}/results.cdx.json")" = 0:600
run_case spdx_json_only 0 valid spdx-json
check "spdx-json scan does not require standalone results.json" test \
  "$status:$(stat -c %a "${workspace}/results.spdx.json")" = 0:600
run_case missing_json 0 missing json
check "missing requested JSON fails an otherwise successful scan" test "$status" -ne 0

for mask in 0022 0077; do
  run_case "nested_${mask}" 0 valid sarif,json 'reports with spaces/nested/results' "$mask"
  report="${workspace}/reports with spaces/nested/results"
  check "nested reports succeed under umask ${mask}" test "$status" -eq 0
  for extension in sarif json; do
    check "nested ${extension} stays private under umask ${mask}" test \
      "$(stat -c %a "${report}.${extension}")" = 600
    check "nested ${extension} is valid JSON under umask ${mask}" jq -e . "${report}.${extension}"
  done
done

run_case autofix 0 valid sarif results 0022 true
check "autofix still succeeds and requests JSON automatically" test "$status" -eq 0
check "autofix receives the generated report" grep -Fxq 'results.json' "${workspace}/fix-args"
check "autofix JSON stays private" test "$(stat -c %a "${workspace}/results.json")" = 600
run_case autofix_sarif_name 0 valid sarif results.sarif 0022 true
check "autofix succeeds when outputFile ends with .sarif" test "$status" -eq 0
check "autofix receives the JSON report, not the SARIF report" grep -Fxq 'results.sarif.json' "${workspace}/fix-args"
run_case json_name 0 valid json,sarif results.json
check "an outputFile that ends with .json works with SARIF" test "$status" -eq 0
check "the SARIF report is normalized, not the JSON report" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/results.json.sarif"
check "the JSON report stays unchanged" grep -Fxq '{}' "${workspace}/results.json"
mkdir -p "${test_root}/leftover"
printf '%s\n' '{"runs":[{"results":[]}]}' > "${test_root}/leftover/results.sarif.sarif"
run_case leftover 0 valid sarif results.sarif
check "a leftover results.sarif.sarif does not replace the fresh SARIF report" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/results.sarif"
mkdir -p "${test_root}/leftover_sarif_json"
printf '%s\n' '{"runs":[{"results":[]}]}' > "${test_root}/leftover_sarif_json/results.sarif.json.sarif"
run_case leftover_sarif_json 0 valid sarif results.sarif.json
check "a leftover does not replace a fresh SARIF report named .sarif.json" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/results.sarif.json"
mkdir -p "${test_root}/leftover_upper_sarif_json"
printf '%s\n' '{"runs":[{"results":[]}]}' > "${test_root}/leftover_upper_sarif_json/results.SARIF.JSON.sarif"
run_case leftover_upper_sarif_json 0 valid sarif results.SARIF.JSON
check "the case of .SARIF.JSON does not matter" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/results.SARIF.JSON"
mkdir -p "${test_root}/leftover_json"
printf '%s\n' '{}' > "${test_root}/leftover_json/results.json.json"
run_case leftover_json 0 valid json results.json 0022 true
check "a leftover results.json.json does not reach autofix" grep -Fxq 'results.json' "${workspace}/fix-args"
mkdir -p "${test_root}/upper_sarif" "${test_root}/upper_json"
printf '%s\n' 'stale' > "${test_root}/upper_sarif/results.SARIF.sarif"
run_case upper_sarif 0 valid sarif results.SARIF
check "uppercase SARIF succeeds with a stale suffixed file" test "$status" -eq 0
check "the uppercase SARIF report is normalized" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/results.SARIF"
check "the stale .SARIF.sarif stays untouched" grep -Fxq stale "${workspace}/results.SARIF.sarif"

printf '%s\n' 'stale' > "${test_root}/upper_json/results.JSON.json"
run_case upper_json 0 valid json results.JSON 0022 true
check "uppercase JSON succeeds with a stale suffixed file" test "$status" -eq 0
check "autofix receives the fresh .JSON report" grep -Fxq 'results.JSON' "${workspace}/fix-args"
check "the stale .JSON.json stays untouched" grep -Fxq stale "${workspace}/results.JSON.json"

# The entrypoint also accepts the suffixed reports from older releases.
LEGACY_SUFFIXES=true run_case legacy_sarif 0 valid sarif results.SARIF
check "legacy SARIF succeeds" test "$status" -eq 0
check "legacy .SARIF.sarif is normalized" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/results.SARIF.sarif"
LEGACY_SUFFIXES=true run_case legacy_json 0 valid json results.JSON 0022 true
check "legacy JSON succeeds" test "$status" -eq 0
check "autofix receives legacy .JSON.json" grep -Fxq 'results.JSON.json' "${workspace}/fix-args"

run_case autofix_cyclonedx 0 valid cyclonedx-json results 0022 true
check "autofix with cyclonedx-json also requests standalone JSON" test "$status" -eq 0
check "autofix with cyclonedx-json receives results.json" grep -Fxq 'results.json' "${workspace}/fix-args"
run_case failed_autofix 0 valid sarif results 0022 true 6
check "autofix errors are not swallowed" test "$status" -eq 6
run_case failed_scan_with_autofix 3 valid sarif results 0022 true
check "failed scan with autofix preserves its status" test "$status" -eq 3
check "failed scan does not run autofix" test ! -e "${workspace}/fix-args"

run_case leading_dash 0 valid sarif -report
check "leading-dash report names normalize successfully" test "$status" -eq 0
check "leading-dash report paths are actually normalized" jq -e \
  '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "manifests/pod.yaml"' \
  "${workspace}/-report.sarif"

run_case empty_report 0 empty
check "empty SARIF fails an otherwise successful scan" test "$status" -ne 0
run_case empty_report_failed_scan 7 empty
check "empty SARIF does not mask the scanner failure" test "$status" -eq 7
check "empty SARIF is reported as a normalization failure" grep -Fq \
  'Failed to normalize SARIF' "${workspace}/log"

printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
