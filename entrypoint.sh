#!/bin/bash

# Checks if `string` contains `substring`.
contains() {
  case "$1" in
    *$2*) return 0 ;;
    *) return 1 ;;
  esac
}

set -e

# Probe exec with the same environment and argument sizes. Use byte-length
# placeholders for flags so credentials never appear in /bin/true's argv.
paths_fit() {
  local LC_ALL=C flag padding
  local -a sizes=()
  for flag in "${scan_flags[@]}"; do
    printf -v padding '%*s' "${#flag}" ''
    sizes+=( "$padding" )
  done
  # Allow for the scanner executable's resolved path.
  printf -v padding '%4096s' ''
  /bin/true "${scan_command[@]}" "${sizes[@]}" "$padding" 2>/dev/null
}

# Expand filename patterns as data, with word splitting disabled. Bash does not
# execute shell syntax introduced by expanding a variable.
append_paths() {
  local IFS= pattern="$1" path compact=${2:-false}
  local -a matches
  # shellcheck disable=SC2206
  matches=( $1 )
  # Without globstar, Bash reads "**" as "*", and "k8s/**/*.yaml" skips files in
  # deeper directories. Add the matches with globstar to the ones above, because
  # globstar does not follow symlinked directories. Kubescape reads a file that
  # is passed more than once only one time.
  case "$1" in
    *'**/'*)
      # Leave a final "**" as "*": it matches directories, and Kubescape scans
      # them recursively.
      case "${pattern}" in
        *'/**') pattern="${pattern%'*'}" ;;
      esac
      shopt -s globstar
      # shellcheck disable=SC2206
      matches+=( ${pattern} )
      shopt -u globstar
      # Delegate only simple star globs. Bash and Kubescape disagree on
      # bracket expressions and on whether braces denote alternatives.
      # Kubescape also cleans ".." before expanding wildcards, while Bash
      # resolves it relative to each directory matched by the wildcard.
      if [[ "$compact" == true && "/$1" == *'/**/'* &&
            "/$1/" != *'/../'* && "$1" =~ ^[-a-zA-Z0-9_./*]+$ ]]; then
        # Let Kubescape expand the pattern in-process. Its directory walk
        # skips directory symlinks. Both expansions can traverse one,
        # e.g. a named link in manifests/**/linked/*.yaml.
        scan_command+=( "$1" )
        local parent
        for path in "${matches[@]}"; do
          parent=$path
          while [[ "$parent" == */* ]]; do
            parent=${parent%/*}
            if [[ -L "$parent" ]]; then
              scan_command+=( "$path" )
              break
            fi
          done
        done
        return 0
      fi
      ;;
  esac
  pattern="$1"
  for path in "${matches[@]}"; do
    if [ -e "${path}" ] || [ -L "${path}" ]; then
      scan_command+=( "${path}" )
      pattern=
    fi
  done
  # A pattern without a match stays as it is.
  if [ -n "${pattern}" ]; then
    scan_command+=( "${pattern}" )
  fi
}

# Kubescape uses the client name to make a request for checking for updates
export KS_CLIENT="github_actions"

# Mark workspace as safe for git
if [ -d "/github/workspace" ]; then
  git config --global --add safe.directory /github/workspace || true
  cd /github/workspace
fi

if [ -n "${INPUT_FRAMEWORKS}" ] && [ -n "${INPUT_CONTROLS}" ]; then
  echo "Framework and Control are specified. Please specify either one of them"
  exit 1
fi

if [ -z "${INPUT_FRAMEWORKS}" ] && [ -z "${INPUT_CONTROLS}" ] && [ -z "${INPUT_IMAGE}" ]; then
  echo "Scanning scope is not specified. Scanning all frameworks"
  INPUT_FRAMEWORKS="all"
fi

# Build the final options before checking whether expanded paths fit.
scan_flags=()
output_formats="${INPUT_FORMAT:-pretty-printer}"
output_file="${INPUT_OUTPUTFILE:-results}"

if [ -n "${INPUT_ARTIFACTS}" ]; then
  case "${INPUT_ARTIFACTS}" in
    /*)
      echo "Artifacts path must be relative to the GitHub workspace"
      exit 1
      ;;
  esac
  if [ -n "${INPUT_IMAGE}" ]; then
    echo "Artifacts cannot be used with image scans"
    exit 1
  fi
  if [ ! -d "${INPUT_ARTIFACTS}" ]; then
    echo "Artifacts directory '${INPUT_ARTIFACTS}' does not exist"
    exit 1
  fi

  workspace_path=$(pwd -P)
  resolved_artifacts_path=$(cd -- "${INPUT_ARTIFACTS}" && pwd -P)
  case "${resolved_artifacts_path}" in
    "${workspace_path}"|"${workspace_path}"/*) ;;
    *)
      echo "Artifacts directory must resolve inside the GitHub workspace"
      exit 1
      ;;
  esac
  scan_flags+=(--use-artifacts-from "${resolved_artifacts_path}")
fi
should_fix_files="false"
if [ "${INPUT_FIXFILES}" = "true" ]; then
  should_fix_files="true"
  if ! contains ",${output_formats}," ",json,"; then
    output_formats="${output_formats},json"
  fi
fi

if [ -n "${INPUT_SEVERITYTHRESHOLD}" ] && [ "${should_fix_files}" = "false" ]; then
  scan_flags+=(--severity-threshold "${INPUT_SEVERITYTHRESHOLD}")
fi
for option in ACCOUNT ACCESSKEY SERVER FAILEDTHRESHOLD COMPLIANCETHRESHOLD EXCEPTIONS CONTROLSCONFIG; do
  input="INPUT_${option}"
  if [ -n "${!input}" ]; then
    case "$option" in
      ACCOUNT) flag=--account ;;
      ACCESSKEY) flag=--access-key ;;
      SERVER) flag=--server ;;
      FAILEDTHRESHOLD) flag=--fail-threshold ;;
      COMPLIANCETHRESHOLD) flag=--compliance-threshold ;;
      EXCEPTIONS) flag=--exceptions ;;
      CONTROLSCONFIG) flag=--controls-config ;;
    esac
    scan_flags+=("$flag" "${!input}")
  fi
done
scan_flags+=(--format "${output_formats}" --output "${output_file}")
if [ -n "${INPUT_VERBOSE}" ] && [ "${INPUT_VERBOSE}" != "false" ]; then
  scan_flags+=(--verbose)
fi

# Split legacy whitespace-separated scopes without evaluating shell syntax.
scan_command=(kubescape scan)
if [ -n "${INPUT_IMAGE}" ]; then
  scan_command+=(image)
  if [ -n "${INPUT_REGISTRYUSERNAME}" ] && [ -n "${INPUT_REGISTRYPASSWORD}" ]; then
    scan_command+=("--username=${INPUT_REGISTRYUSERNAME}" "--password=${INPUT_REGISTRYPASSWORD}")
  fi
  scan_command+=("${INPUT_IMAGE}")
else
  scope=()
  if [ -n "${INPUT_FRAMEWORKS}" ]; then
    read -r -a scope <<< "${INPUT_FRAMEWORKS//$'\n'/ }"
    scan_command+=(framework "${scope[@]}")
  elif [ -n "${INPUT_CONTROLS}" ]; then
    scan_command+=(control "${INPUT_CONTROLS}")
  fi
  if [ -n "${INPUT_FILES}" ]; then
    if [ -e "${INPUT_FILES}" ]; then
      scan_command+=("${INPUT_FILES}")
    else
      read -r -a scope <<< "${INPUT_FILES//$'\n'/ }"
      start=${#scan_command[@]}
      for path in "${scope[@]}"; do
        append_paths "$path"
      done
      if [[ "$INPUT_FILES" == *'**/'* ]] && ! paths_fit; then
        # Kubescape's dotfile exclusion applies to every operand. Refuse
        # ambiguous selections instead of silently changing their scope.
        for path in "${scan_command[@]:start}"; do
          if [[ -d "$path" || "/$path" == */.[^./]* || "/$path" == */..[^/]* ]]; then
            echo "Scan directories and hidden paths separately from large recursive globs." >&2
            exit 1
          fi
        done
        # Rebuild the whole selection so the limit applies across globs.
        # Keep a single scanner invocation, score, exit status and report.
        scan_command=( "${scan_command[@]:0:start}" )
        for path in "${scope[@]}"; do
          append_paths "$path" true
        done
        # Bash wildcards skip hidden files and directories by default.
        scan_command+=(--exclude-path '.*')
        if ! paths_fit; then
          echo "Scan paths and options exceed the argument limit. Use a narrower selection or shorter options." >&2
          exit 1
        fi
      fi
    fi
  else
    scan_command+=(.)
  fi
fi
scan_command+=( "${scan_flags[@]}" )

# Do not log arguments containing account or registry credentials.
echo "Running Kubescape scan"
scan_status=0
"${scan_command[@]}" || scan_status=$?

# Kubescape appends the format extension unless outputFile already ends with it
# (in any case). Prefer the name that this scan writes, because the other one can
# be another report or left over from an earlier run: with outputFile
# "results.sarif" the JSON report is "results.sarif.json".
report_file() {
  local expected="${output_file}.$1" other="${output_file}"
  # The format comes first, because Kubescape also keeps ".sarif.json" for SARIF.
  case "$1:$(printf '%s' "${output_file}" | tr '[:upper:]' '[:lower:]')" in
    *".$1" | sarif:*.sarif.json) expected="${output_file}" other="${output_file}.$1" ;;
  esac
  if [ -f "${expected}" ]; then
    printf '%s\n' "${expected}"
  else
    printf '%s\n' "${other}"
  fi
}

# Use a subshell so its temporary-file cleanup cannot affect the caller's traps.
normalize_sarif() (
  actual_sarif=$(report_file sarif)
  
  if [ -f "${actual_sarif}" ]; then
    echo "Normalizing paths and filtering invalid results in ${actual_sarif}..."
    # mktemp keeps report contents private regardless of the caller's umask.
    sarif_temp=$(mktemp -- "${actual_sarif}.XXXXXX") || exit 1
    trap 'rm -f -- "${sarif_temp}"' EXIT
    
    # 1. Clean up URIs
    # 2. Filter out results that have an empty URI (which GitHub rejects)
    if ! jq -e '
      walk(if type == "object" and has("uri") and (.uri | type == "string") then 
        .uri |= sub("^file:///github/workspace/"; "") | 
        .uri |= sub("^/github/workspace/"; "") | 
        .uri |= sub("^file://"; "") |
        .uri |= sub("^/"; "") |
        .uri |= sub("^\\./"; "")
      else . end) |
      .runs[].results |= map(select(
        .locations[0].physicalLocation.artifactLocation.uri != "" and 
        .locations[0].physicalLocation.artifactLocation.uri != null
      ))
    ' -- "${actual_sarif}" > "${sarif_temp}"; then
      echo "Failed to normalize SARIF file ${actual_sarif}" >&2
      exit 1
    fi
    mv -f -- "${sarif_temp}" "${actual_sarif}" || exit 1
    
    echo "Processing complete. Final URI list:"
    jq -r '.runs[].results[].locations[0].physicalLocation.artifactLocation.uri' -- "${actual_sarif}" | head -n 20
  else
    echo "SARIF file ${output_file} not found." >&2
    exit 1
  fi
)

# Threshold failures may still produce useful reports. Finalize them before
# returning the scanner's status, without turning a failed scan into success.
finalization_status=0
if contains "${output_formats}" "sarif"; then
  normalize_sarif || finalization_status=$?
fi

if contains ",${output_formats}," ",json,"; then
  json_file=$(report_file json)
  if [ ! -f "${json_file}" ]; then
    echo "JSON file ${output_file} not found." >&2
    finalization_status=1
  fi
fi

if [ "${scan_status}" -ne 0 ]; then
  exit "${scan_status}"
fi
if [ "${finalization_status}" -ne 0 ]; then
  exit "${finalization_status}"
fi
if [ "$should_fix_files" = "true" ]; then
  kubescape fix --no-confirm "${json_file}"
fi
