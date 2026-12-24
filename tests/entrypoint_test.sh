#!/bin/bash

set -u

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
test_root=$(mktemp -d)
trap 'rm -rf "${test_root}"' EXIT

passed=0
failed=0

pass() {
  passed=$((passed + 1))
  printf 'ok - %s\n' "$1"
}

fail() {
  failed=$((failed + 1))
  printf 'not ok - %s\n' "$1"
}

new_case() {
  case_root="${test_root}/$1"
  workspace="${case_root}/workspace"
  bin_dir="${case_root}/bin"
  args_file="${case_root}/args"
  output_file="${case_root}/output"

  mkdir -p "${workspace}/manifests" "${bin_dir}"
  cat > "${bin_dir}/kubescape" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "${KUBESCAPE_ARGS_FILE}"
if [ -n "${KUBESCAPE_SARIF_FIXTURE:-}" ]; then
  cp "${KUBESCAPE_SARIF_FIXTURE}" results.sarif
fi
STUB
  chmod +x "${bin_dir}/kubescape"

  unset INPUT_ACCESSKEY INPUT_ACCOUNT INPUT_ARTIFACTS INPUT_CONTROLSCONFIG
  unset INPUT_EXCEPTIONS INPUT_IMAGE INPUT_SERVER INPUT_FILES
  unset INPUT_FRAMEWORKS INPUT_CONTROLS INPUT_REGISTRYUSERNAME INPUT_REGISTRYPASSWORD
  unset INPUT_FORMAT KUBESCAPE_SARIF_FIXTURE
}

run_entrypoint() {
  (
    cd "${workspace}" || exit 1
    PATH="${bin_dir}:${PATH}" \
      KUBESCAPE_ARGS_FILE="${args_file}" \
      KUBESCAPE_SARIF_FIXTURE="${KUBESCAPE_SARIF_FIXTURE:-}" \
      INPUT_ACCESSKEY="${INPUT_ACCESSKEY:-}" \
      INPUT_ACCOUNT="${INPUT_ACCOUNT:-}" \
      INPUT_ARTIFACTS="${INPUT_ARTIFACTS:-}" \
      INPUT_COMPLIANCETHRESHOLD="" \
      INPUT_CONTROLS="${INPUT_CONTROLS:-}" \
      INPUT_CONTROLSCONFIG="${INPUT_CONTROLSCONFIG:-}" \
      INPUT_EXCEPTIONS="${INPUT_EXCEPTIONS:-}" \
      INPUT_FAILEDTHRESHOLD="" \
      INPUT_FILES="${INPUT_FILES:-manifests}" \
      INPUT_FIXFILES="false" \
      INPUT_FORMAT="${INPUT_FORMAT:-pretty-printer}" \
      INPUT_FRAMEWORKS="${INPUT_FRAMEWORKS-nsa}" \
      INPUT_IMAGE="${INPUT_IMAGE:-}" \
      INPUT_OUTPUTFILE="results" \
      INPUT_REGISTRYPASSWORD="${INPUT_REGISTRYPASSWORD:-}" \
      INPUT_REGISTRYUSERNAME="${INPUT_REGISTRYUSERNAME:-}" \
      INPUT_SERVER="${INPUT_SERVER:-}" \
      INPUT_SEVERITYTHRESHOLD="" \
      INPUT_VERBOSE="false" \
      bash "${repo_root}/entrypoint.sh"
  ) > "${output_file}" 2>&1
}

test_default_command_is_unchanged() {
  new_case default

  if run_entrypoint && ! grep -Fq -- '--use-artifacts-from' "${args_file}"; then
    pass "default command does not use local artifacts"
  else
    fail "default command does not use local artifacts"
  fi
}

test_artifacts_are_forwarded_once() {
  new_case artifacts
  mkdir -p "${workspace}/kubescape-artifacts"
  INPUT_ARTIFACTS="kubescape-artifacts"

  if run_entrypoint &&
    [ "$(grep -Fxc -- '--use-artifacts-from' "${args_file}")" -eq 1 ] &&
    grep -Fxq -- "${workspace}/kubescape-artifacts" "${args_file}"; then
    pass "artifact directory is forwarded exactly once"
  else
    fail "artifact directory is forwarded exactly once"
  fi
}

test_artifact_path_with_spaces_is_one_argument() {
  new_case spaces
  mkdir -p "${workspace}/artifacts with spaces"
  INPUT_ARTIFACTS="artifacts with spaces"

  if run_entrypoint &&
    [ "$(grep -Fxc -- '--use-artifacts-from' "${args_file}")" -eq 1 ] &&
    [ "$(grep -Fxc -- "${workspace}/artifacts with spaces" "${args_file}")" -eq 1 ]; then
    pass "artifact path with spaces remains one argument"
  else
    fail "artifact path with spaces remains one argument"
  fi
}

test_missing_artifact_directory_fails() {
  new_case missing
  INPUT_ARTIFACTS="missing-artifacts"

  if ! run_entrypoint &&
    grep -Fq -- "Artifacts directory 'missing-artifacts' does not exist" "${output_file}" &&
    [ ! -e "${args_file}" ]; then
    pass "missing artifact directory fails before Kubescape"
  else
    fail "missing artifact directory fails before Kubescape"
  fi
}

test_absolute_artifact_path_fails() {
  new_case absolute
  mkdir -p "${workspace}/kubescape-artifacts"
  INPUT_ARTIFACTS="${workspace}/kubescape-artifacts"

  if ! run_entrypoint &&
    grep -Fq -- "Artifacts path must be relative to the GitHub workspace" "${output_file}" &&
    [ ! -e "${args_file}" ]; then
    pass "absolute artifact path is rejected"
  else
    fail "absolute artifact path is rejected"
  fi
}

test_artifact_symlink_escape_fails() {
  new_case symlink
  mkdir -p "${case_root}/outside"
  ln -s "${case_root}/outside" "${workspace}/escaped-artifacts"
  INPUT_ARTIFACTS="escaped-artifacts"

  if ! run_entrypoint &&
    grep -Fq -- "Artifacts directory must resolve inside the GitHub workspace" "${output_file}" &&
    [ ! -e "${args_file}" ]; then
    pass "artifact symlink outside the workspace is rejected"
  else
    fail "artifact symlink outside the workspace is rejected"
  fi
}

test_relative_artifact_escape_fails() {
  new_case relative_escape
  mkdir -p "${case_root}/outside"
  INPUT_ARTIFACTS="../outside"

  if ! run_entrypoint &&
    grep -Fq -- "Artifacts directory must resolve inside the GitHub workspace" "${output_file}" &&
    [ ! -e "${args_file}" ]; then
    pass "relative artifact path outside the workspace is rejected"
  else
    fail "relative artifact path outside the workspace is rejected"
  fi
}

test_artifacts_cannot_be_used_for_image_scans() {
  new_case image
  mkdir -p "${workspace}/kubescape-artifacts"
  INPUT_ARTIFACTS="kubescape-artifacts"
  INPUT_IMAGE="nginx:latest"

  if ! run_entrypoint &&
    grep -Fq -- "Artifacts cannot be used with image scans" "${output_file}" &&
    [ ! -e "${args_file}" ]; then
    pass "artifacts are rejected for image scans"
  else
    fail "artifacts are rejected for image scans"
  fi
}

test_exceptions_are_forwarded_with_artifacts() {
  new_case exceptions
  mkdir -p "${workspace}/kubescape-artifacts"
  INPUT_ARTIFACTS="kubescape-artifacts"
  INPUT_EXCEPTIONS="custom-exceptions.json"

  if run_entrypoint &&
    grep -Fxq -- '--exceptions' "${args_file}" &&
    grep -Fxq -- 'custom-exceptions.json' "${args_file}" &&
    grep -Fxq -- '--use-artifacts-from' "${args_file}"; then
    pass "explicit exceptions are forwarded with artifacts"
  else
    fail "explicit exceptions are forwarded with artifacts"
  fi
}

test_controls_config_is_forwarded_with_artifacts() {
  new_case controls_config
  mkdir -p "${workspace}/kubescape-artifacts"
  INPUT_ARTIFACTS="kubescape-artifacts"
  INPUT_CONTROLSCONFIG="custom-controls.json"

  if run_entrypoint &&
    grep -Fxq -- '--controls-config' "${args_file}" &&
    grep -Fxq -- 'custom-controls.json' "${args_file}" &&
    grep -Fxq -- '--use-artifacts-from' "${args_file}"; then
    pass "explicit controls config is forwarded with artifacts"
  else
    fail "explicit controls config is forwarded with artifacts"
  fi
}

test_account_credentials_are_forwarded_with_artifacts() {
  new_case account
  mkdir -p "${workspace}/kubescape-artifacts"
  INPUT_ARTIFACTS="kubescape-artifacts"
  INPUT_ACCOUNT="account-id"
  INPUT_ACCESSKEY="access-key"
  INPUT_SERVER="https://example.invalid"

  if run_entrypoint &&
    grep -Fxq -- '--account' "${args_file}" &&
    grep -Fxq -- 'account-id' "${args_file}" &&
    grep -Fxq -- '--access-key' "${args_file}" &&
    grep -Fxq -- 'access-key' "${args_file}" &&
    grep -Fxq -- '--server' "${args_file}" &&
    grep -Fxq -- 'https://example.invalid' "${args_file}" &&
    grep -Fxq -- '--use-artifacts-from' "${args_file}"; then
    pass "account credentials are forwarded with artifacts"
  else
    fail "account credentials are forwarded with artifacts"
  fi
}

test_artifact_path_cannot_inject_commands() {
  new_case injection
  mkdir -p "${workspace}/artifacts;touch PWNED"
  INPUT_ARTIFACTS="artifacts;touch PWNED"

  if run_entrypoint &&
    grep -Fxq -- "${workspace}/artifacts;touch PWNED" "${args_file}" &&
    [ ! -e "${workspace}/PWNED" ]; then
    pass "artifact path cannot inject a command"
  else
    fail "artifact path cannot inject a command"
  fi
}

# Shell punctuation and substitutions must remain literal arguments.
test_files_cannot_inject_commands() {
  new_case files_injection
  INPUT_FILES='evil\"; touch PWNED; #.yaml $(touch PWNED)'
  if run_entrypoint && [ ! -e "${workspace}/PWNED" ] &&
    grep -Fxq -- 'evil\";' "${args_file}" &&
    grep -Fxq -- '$(touch' "${args_file}"; then
    pass "file input cannot execute shell syntax"
  else
    fail "file input cannot execute shell syntax"
  fi
}

# Preserve ordinary multi-file scopes and comma-separated control names.
test_scan_scopes() {
  new_case scopes
  INPUT_FILES='manifests/one.yaml manifests/two.yaml'
  INPUT_FRAMEWORKS='nsa mitre'
  if run_entrypoint && grep -Fxq -- 'nsa' "${args_file}" &&
    grep -Fxq -- 'mitre' "${args_file}" &&
    grep -Fxq -- 'manifests/one.yaml' "${args_file}" &&
    grep -Fxq -- 'manifests/two.yaml' "${args_file}"; then
    pass "frameworks and file lists retain their arguments"
  else
    fail "frameworks and file lists retain their arguments"
  fi
  INPUT_FRAMEWORKS=''
  INPUT_CONTROLS='Control one,Control two'
  if run_entrypoint && grep -Fxq -- 'control' "${args_file}" &&
    grep -Fxq -- "$INPUT_CONTROLS" "${args_file}"; then
    pass "control names remain one comma-separated argument"
  else
    fail "control names remain one comma-separated argument"
  fi
}

# Credentials must stay literal and must not be printed in the scan log.
test_credentials_cannot_inject_commands() {
  new_case credential_injection
  INPUT_IMAGE='nginx:latest'
  INPUT_REGISTRYUSERNAME='user name'
  INPUT_REGISTRYPASSWORD='$(touch PWNED); secret'
  INPUT_ACCESSKEY='$(touch PWNED); key'
  if run_entrypoint && [ ! -e "${workspace}/PWNED" ] &&
    grep -Fxq -- "--password=$INPUT_REGISTRYPASSWORD" "${args_file}" &&
    grep -Fxq -- "$INPUT_ACCESSKEY" "${args_file}" &&
    ! grep -Fq -- "$INPUT_REGISTRYPASSWORD" "${output_file}" &&
    ! grep -Fq -- "$INPUT_ACCESSKEY" "${output_file}"; then
    pass "image credentials and access keys remain literal and private"
  else
    fail "image credentials and access keys remain literal and private"
  fi
}

# Patterns must match files while treating matched filenames as literal data.
test_globs_and_multiline_scopes() {
  new_case glob
  evil_name='evil"; touch PWNED; #.yaml'
  touch "${workspace}/manifests/${evil_name}" "${workspace}/manifests/normal.yaml"
  INPUT_FILES='manifests/*.yaml'
  INPUT_FRAMEWORKS=$'nsa\nmitre'
  if run_entrypoint && [ ! -e "${workspace}/PWNED" ] &&
    grep -Fxq -- "manifests/${evil_name}" "${args_file}" &&
    grep -Fxq -- 'manifests/normal.yaml' "${args_file}" &&
    grep -Fxq -- 'mitre' "${args_file}"; then
    pass "glob matches and multiline frameworks remain literal arguments"
  else
    fail "glob matches and multiline frameworks remain literal arguments"
  fi
  mkdir -p "${workspace}/manifests with spaces"
  INPUT_FILES='manifests with spaces'
  if run_entrypoint && grep -Fxq -- "$INPUT_FILES" "${args_file}"; then
    pass "a single existing file path can contain spaces"
  else
    fail "a single existing file path can contain spaces"
  fi
}

# "**" matches files directly in the directory and at every depth below it.
test_recursive_glob() {
  new_case recursive_glob
  mkdir -p "${workspace}/manifests/apps/prod"
  touch "${workspace}/manifests/top.yaml" "${workspace}/manifests/apps/web.yaml" \
    "${workspace}/manifests/apps/prod/db.yaml" "${workspace}/manifests/apps/prod/notes.txt"
  INPUT_FILES='manifests/**/*.yaml'
  if run_entrypoint &&
    [ "$(grep '^manifests/' "${args_file}" | LC_ALL=C sort -u)" = \
      $'manifests/apps/prod/db.yaml\nmanifests/apps/web.yaml\nmanifests/top.yaml' ]; then
    pass "a recursive glob matches files at every depth"
  else
    fail "a recursive glob matches files at every depth"
    grep '^manifests/' "${args_file}"
  fi
}

# A recursive expansion larger than Linux's usual 2 MiB argument limit must
# still produce a single scan and a single threshold result.
test_large_recursive_glob() {
  new_case large_recursive_glob
  local dir="${workspace}/manifests" part i
  printf -v part '%0190d' 0
  for ((i = 0; i < 10; i++)); do
    dir+="/${part}"
  done
  mkdir -p "${dir}" "${workspace}/.shared"
  for ((i = 0; i < 1200; i++)); do
    if ((i < 970)); then
      : > "${dir}/${i}.bulk.yaml"
    else
      : > "${dir}/${i}.yaml"
    fi
  done
  touch "${workspace}/extra.json" "${workspace}/.shared/link.yaml"
  ln -s ../.shared "${workspace}/manifests/linked"
  mkdir -p "${workspace}/manifests/a/b"
  ln -s ../../../.shared "${workspace}/manifests/a/b/linked"
  mkdir -p "${workspace}/selected/app"
  touch "${workspace}/selected/app/1.yaml" "${workspace}/selected/app/other.yaml"
  touch "${workspace}/selected/app/"{a,b,config1,config2}.yaml "${workspace}/selected/app/config{1,2}.yaml"
  mkdir -p "${workspace}/parents/a/b"
  touch "${workspace}/parents/a/app.yaml" "${workspace}/parents/a/b/leaf.yaml"
  INPUT_FILES='manifests/**/*.yaml manifests/**/linked/*.yaml selected/**/[[:digit:]]*.yaml'
  INPUT_FILES+=' selected/**/[[=a=]].yaml selected/**/[[.b.]].yaml selected/**/config{1,2}.yaml parents/**/../*.yaml extra.json'
  INPUT_FORMAT=sarif
  cat > "${bin_dir}/kubescape" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" >> "${KUBESCAPE_ARGS_FILE}"
printf '%s\n' '{"runs":[{"results":[{"locations":[{"physicalLocation":{"artifactLocation":{"uri":"./extra.json"}}}]}]}]}' > results.sarif
exit 7
STUB
  local status=0
  (ulimit -S -s 8192 && run_entrypoint) || status=$?
  if [ "${status}" -eq 7 ] && [ "$(grep -c '^scan$' "${args_file}")" -eq 1 ] &&
    grep -Fxq 'manifests/**/*.yaml' "${args_file}" &&
    grep -Fxq 'manifests/linked/link.yaml' "${args_file}" &&
    grep -Fxq 'manifests/a/b/linked/link.yaml' "${args_file}" &&
    grep -Fxq 'selected/app/1.yaml' "${args_file}" &&
    ! grep -Fxq 'selected/app/other.yaml' "${args_file}" &&
    grep -Fxq 'selected/app/a.yaml' "${args_file}" &&
    grep -Fxq 'selected/app/b.yaml' "${args_file}" &&
    grep -Fxq 'selected/app/config{1,2}.yaml' "${args_file}" &&
    ! grep -Fq 'selected/**/' "${args_file}" &&
    grep -Fxq 'parents/a/b/../app.yaml' "${args_file}" &&
    ! grep -Fq 'parents/**/' "${args_file}" &&
    grep -Fxq 'extra.json' "${args_file}" &&
    grep -Fxq -- '--exclude-path' "${args_file}" && grep -Fxq '.*' "${args_file}" &&
    [ "$(wc -c < "${args_file}")" -lt 1024 ] &&
    jq -e '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri == "extra.json"' \
      "${workspace}/results.sarif" > /dev/null; then
    pass "large recursive selection keeps one scan, its exit status and normalized report"
  else
    fail "large recursive selection keeps one scan, its exit status and normalized report"
    cat "${output_file}"
  fi

  # 970 paths fit with a 32 KiB allowance, but the option is also in the
  # environment and its second copy in argv pushes the scan over the limit.
  rm -f "${args_file}"
  INPUT_FILES='manifests/**/*.bulk.yaml'
  printf -v INPUT_ACCESSKEY '%0120000d' 0
  status=0
  (ulimit -S -s 8192 && run_entrypoint) || status=$?
  if [ "${status}" -eq 7 ] && grep -Fxq 'manifests/**/*.bulk.yaml' "${args_file}" &&
    awk 'length == 120000 && /^0+$/ { found = 1 } END { exit !found }' "${args_file}" &&
    ! grep -Fq '0000000000000000' "${output_file}"; then
    pass "large option values count toward the scan argument limit"
  else
    fail "large option values count toward the scan argument limit"
    cat "${output_file}"
  fi
  unset INPUT_ACCESSKEY

  rm -f "${args_file}"
  INPUT_FILES='manifests/**/[[:digit:]]*.yaml'
  if ! (ulimit -S -s 8192 && run_entrypoint) && [ ! -e "${args_file}" ] &&
    grep -Fq "argument limit" "${output_file}"; then
    pass "an oversized POSIX class expansion fails before an incomplete scan"
  else
    fail "an oversized POSIX class expansion fails before an incomplete scan"
  fi

  touch "${workspace}/.explicit.yaml"
  INPUT_FILES='manifests/**/*.yaml .explicit.yaml'
  rm -f "${args_file}"
  if ! (ulimit -S -s 8192 && run_entrypoint) && [ ! -e "${args_file}" ] &&
    grep -Fq "hidden paths" "${output_file}"; then
    pass "a large scan never silently omits an explicit hidden file"
  else
    fail "a large scan never silently omits an explicit hidden file"
  fi
}

# A final "**" matches directories, and Kubescape scans them recursively.
test_final_double_star() {
  new_case final_double_star
  mkdir -p "${workspace}/manifests/apps/prod" "${workspace}/env/prod/manifests/apps"
  touch "${workspace}/manifests/top.yaml" "${workspace}/manifests/apps/prod/db.yaml" \
    "${workspace}/env/prod/manifests/apps/web.yaml"
  INPUT_FILES='manifests/**'
  if run_entrypoint &&
    [ "$(grep '^manifests/' "${args_file}" | LC_ALL=C sort)" = \
      $'manifests/apps\nmanifests/top.yaml' ]; then
    pass "a final double star passes the directories"
  else
    fail "a final double star passes the directories"
    grep '^manifests/' "${args_file}"
  fi

  INPUT_FILES='**/manifests/**'
  if run_entrypoint && grep -qx 'env/prod/manifests/apps' "${args_file}" &&
    ! grep -q 'web.yaml' "${args_file}"; then
    pass "a final double star after another one passes the directories"
  else
    fail "a final double star after another one passes the directories"
    grep 'manifests/' "${args_file}"
  fi
}

# Bash does not follow symlinked directories for "**", but it did match them as "*".
test_recursive_glob_keeps_other_matches() {
  new_case recursive_glob_symlink
  mkdir -p "${workspace}/.shared/manifests" "${workspace}/env/prod/manifests" "${workspace}/a/manifests"
  touch "${workspace}/.shared/manifests/linked.yaml" "${workspace}/env/prod/manifests/db.yaml"
  ln -s .shared "${workspace}/linked"
  ln -s missing "${workspace}/a/manifests/broken.yaml"
  INPUT_FILES='**/manifests/*.yaml'
  if run_entrypoint &&
    [ "$(grep 'manifests/' "${args_file}" | LC_ALL=C sort -u)" = \
      $'a/manifests/broken.yaml\nenv/prod/manifests/db.yaml\nlinked/manifests/linked.yaml' ]; then
    pass "a recursive glob keeps the matches in a symlinked directory"
  else
    fail "a recursive glob keeps the matches in a symlinked directory"
    grep 'manifests/' "${args_file}"
  fi

  INPUT_FILES="${workspace}/env/**/*.yaml"
  if run_entrypoint && grep -qx "${workspace}/env/prod/manifests/db.yaml" "${args_file}"; then
    pass "a recursive glob can be an absolute path"
  else
    fail "a recursive glob can be an absolute path"
    grep 'env/' "${args_file}"
  fi

  INPUT_FILES='**/missing/*.yaml'
  if run_entrypoint && [ "$(grep 'missing' "${args_file}")" = '**/missing/*.yaml' ]; then
    pass "a recursive glob without a match is passed as it is"
  else
    fail "a recursive glob without a match is passed as it is"
    grep 'missing' "${args_file}"
  fi
}

test_sarif_preserves_relative_directories() {
  new_case sarif_paths
  INPUT_FORMAT=sarif
  KUBESCAPE_SARIF_FIXTURE="${case_root}/input.sarif"
  jq -n '
    {runs: [{results: ([
      "k/pod.yaml",
      "manifests/pod.yaml",
      "./k/pod.yaml",
      "/github/workspace/k/pod.yaml",
      "file:///github/workspace/k/pod.yaml",
      ""
    ] | map({locations: [{physicalLocation: {artifactLocation: {uri: .}}}]}))}]}
  ' > "${KUBESCAPE_SARIF_FIXTURE}"

  if run_entrypoint && jq -e '
    [.runs[].results[].locations[0].physicalLocation.artifactLocation.uri] ==
      ["k/pod.yaml", "manifests/pod.yaml", "k/pod.yaml", "k/pod.yaml", "k/pod.yaml"]
  ' "${workspace}/results.sarif" > /dev/null; then
    pass "SARIF normalization preserves directories and removes only literal prefixes"
  else
    fail "SARIF normalization preserves directories and removes only literal prefixes"
  fi
}

test_sarif_preserves_relative_directories
test_globs_and_multiline_scopes
test_recursive_glob
test_large_recursive_glob
test_final_double_star
test_recursive_glob_keeps_other_matches
test_scan_scopes
test_credentials_cannot_inject_commands
test_files_cannot_inject_commands
test_default_command_is_unchanged
test_artifacts_are_forwarded_once
test_artifact_path_with_spaces_is_one_argument
test_missing_artifact_directory_fails
test_absolute_artifact_path_fails
test_artifact_symlink_escape_fails
test_relative_artifact_escape_fails
test_artifacts_cannot_be_used_for_image_scans
test_exceptions_are_forwarded_with_artifacts
test_controls_config_is_forwarded_with_artifacts
test_account_credentials_are_forwarded_with_artifacts
test_artifact_path_cannot_inject_commands

printf '%s passed, %s failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
