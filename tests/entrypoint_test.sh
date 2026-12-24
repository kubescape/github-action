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
    [ "$(grep '^manifests/' "${args_file}" | LC_ALL=C sort)" = \
      $'manifests/apps/prod/db.yaml\nmanifests/apps/web.yaml\nmanifests/top.yaml' ]; then
    pass "a recursive glob matches files at every depth"
  else
    fail "a recursive glob matches files at every depth"
    grep '^manifests/' "${args_file}"
  fi
}

# Kubescape scans a directory recursively, so its files must not be passed too.
test_final_double_star() {
  new_case final_double_star
  mkdir -p "${workspace}/manifests/apps/prod"
  touch "${workspace}/manifests/top.yaml" "${workspace}/manifests/apps/prod/db.yaml"
  INPUT_FILES='manifests/**'
  if run_entrypoint &&
    [ "$(grep '^manifests/' "${args_file}" | LC_ALL=C sort)" = \
      $'manifests/apps\nmanifests/top.yaml' ]; then
    pass "a final double star passes each file only once"
  else
    fail "a final double star passes each file only once"
    grep '^manifests/' "${args_file}"
  fi
}

# Bash does not follow symlinked directories for "**", but it did match them as "*".
test_recursive_glob_keeps_other_matches() {
  new_case recursive_glob_symlink
  mkdir -p "${workspace}/.shared/manifests" "${workspace}/env/manifests/apps" "${workspace}/env/prod/manifests"
  touch "${workspace}/.shared/manifests/linked.yaml" "${workspace}/env/manifests/local.yaml" \
    "${workspace}/env/manifests/apps/web.yaml" "${workspace}/env/prod/manifests/db.yaml"
  ln -s .shared "${workspace}/linked"
  INPUT_FILES='**/manifests/*.yaml'
  if run_entrypoint &&
    [ "$(grep 'manifests/' "${args_file}" | LC_ALL=C sort)" = \
      $'env/manifests/local.yaml\nenv/prod/manifests/db.yaml\nlinked/manifests/linked.yaml' ]; then
    pass "a recursive glob keeps matches in a symlinked directory"
  else
    fail "a recursive glob keeps matches in a symlinked directory"
    grep 'manifests/' "${args_file}"
  fi

  INPUT_FILES='**/manifests/**'
  if run_entrypoint &&
    [ "$(grep 'manifests/' "${args_file}" | LC_ALL=C sort)" = \
      $'env/manifests/apps\nenv/manifests/local.yaml\nenv/prod/manifests/db.yaml\nlinked/manifests/linked.yaml' ]; then
    pass "a final double star after another one passes each file only once"
  else
    fail "a final double star after another one passes each file only once"
    grep 'manifests/' "${args_file}"
  fi

  mkdir -p "${workspace}/env/manifests/manifests" "${workspace}/a/manifests"
  touch "${workspace}/env/manifests/manifests/nested.yaml" "${workspace}/a/manifests/ok.yaml"
  ln -s missing "${workspace}/a/manifests/aaa.yaml"
  INPUT_FILES='**/manifests/**'
  if run_entrypoint && grep -qx 'env/manifests/manifests' "${args_file}" &&
    ! grep -q 'nested.yaml' "${args_file}"; then
    pass "a file below a passed directory is not passed again"
  else
    fail "a file below a passed directory is not passed again"
    grep 'manifests/' "${args_file}"
  fi

  INPUT_FILES='**/manifests/*.yaml'
  if run_entrypoint && grep -qx 'linked/manifests/linked.yaml' "${args_file}" &&
    grep -qx 'a/manifests/ok.yaml' "${args_file}"; then
    pass "a dangling symlink does not remove the other matches"
  else
    fail "a dangling symlink does not remove the other matches"
    grep 'manifests/' "${args_file}"
  fi

  mkdir -p "${workspace}/manifests/manifests"
  touch "${workspace}/manifests/manifests/nested.yaml"
  INPUT_FILES='**/manifests/**'
  if run_entrypoint && grep -qx 'manifests/manifests' "${args_file}" &&
    ! grep -q 'nested.yaml' "${args_file}"; then
    pass "a directory that is found after its files is passed alone"
  else
    fail "a directory that is found after its files is passed alone"
    grep 'manifests/' "${args_file}"
  fi

  INPUT_FILES='**/manifests/'
  if run_entrypoint && grep -qx 'env/manifests/' "${args_file}" &&
    ! grep -q 'manifests/manifests' "${args_file}"; then
    pass "a pattern with a final slash passes a nested directory once"
  else
    fail "a pattern with a final slash passes a nested directory once"
    grep 'manifests/' "${args_file}"
  fi

  INPUT_FILES="${workspace}/env/prod/**/*.yaml"
  if run_entrypoint && [ "$(grep -c 'db.yaml' "${args_file}")" = 1 ]; then
    pass "a recursive glob can be an absolute path"
  else
    fail "a recursive glob can be an absolute path"
    grep 'db.yaml' "${args_file}"
  fi

  INPUT_FILES='**/missing/*.yaml'
  if run_entrypoint && [ "$(grep 'missing' "${args_file}")" = '**/missing/*.yaml' ]; then
    pass "a recursive glob without a match is passed as it is"
  else
    fail "a recursive glob without a match is passed as it is"
    grep 'missing' "${args_file}"
  fi
}

# The rules for repeated paths apply to the whole input, not to one pattern.
test_recursive_glob_with_other_patterns() {
  new_case recursive_glob_patterns
  mkdir -p "${workspace}/manifests/apps"
  touch "${workspace}/manifests/top.yaml" "${workspace}/manifests/apps/web.yaml"
  INPUT_FILES='manifests/*.yaml manifests/**/*.yaml'
  if run_entrypoint &&
    [ "$(grep '^manifests/' "${args_file}" | LC_ALL=C sort)" = \
      $'manifests/apps/web.yaml\nmanifests/top.yaml' ]; then
    pass "a file that two patterns match is passed once"
  else
    fail "a file that two patterns match is passed once"
    grep '^manifests/' "${args_file}"
  fi

  INPUT_FILES='manifests/**/*.yaml manifests'
  if run_entrypoint && [ "$(grep '^manifests' "${args_file}")" = 'manifests' ]; then
    pass "a file below a directory of another pattern is not passed again"
  else
    fail "a file below a directory of another pattern is not passed again"
    grep '^manifests' "${args_file}"
  fi
}

test_recursive_glob_keeps_symlinks() {
  new_case recursive_glob_links
  mkdir -p "${workspace}/a/b" "${workspace}/a/manifests" "${workspace}/.shared"
  touch "${workspace}/.shared/c.yaml" "${workspace}/a/manifests/ok.yaml"
  ln -s ../../.shared "${workspace}/a/b/link"
  ln -s missing "${workspace}/a/manifests/broken.yaml"
  INPUT_FILES='**/manifests/*.yaml'
  if run_entrypoint && grep -qx 'a/manifests/broken.yaml' "${args_file}"; then
    pass "a recursive glob keeps a dangling symlink"
  else
    fail "a recursive glob keeps a dangling symlink"
  fi

  INPUT_FILES='**/**/**/**'
  if run_entrypoint && grep -qx 'a/b/link/c.yaml' "${args_file}"; then
    pass "a file in a symlinked directory below a passed directory is kept"
  else
    fail "a file in a symlinked directory below a passed directory is kept"
    grep '^a' "${args_file}"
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
test_final_double_star
test_recursive_glob_keeps_other_matches
test_recursive_glob_with_other_patterns
test_recursive_glob_keeps_symlinks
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
