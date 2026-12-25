#!/usr/bin/env bash

# Copyright The Kubeflow Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Sourced by run.sh. Encode percent first, matching @actions/core.
escape_message() {
  local text=${1//%/%25}
  text=${text//$'\r'/%0D}
  printf '%s' "${text//$'\n'/%0A}"
}

escape_property() {
  local text
  text=$(escape_message "$1")
  text=${text//:/%3A}
  printf '%s' "${text//,/%2C}"
}

write_outputs() {
  # All scalars are controlled enums or counts. The only arbitrary data is
  # serialized by pinned yq as single-line JSON, never as output-file syntax.
  [[ "$5" != *$'\n'* && "$5" != *$'\r'* ]] || return 1
  printf 'result=%s\nfiles-checked=%s\nfiles-with-mismatches=%s\nmissing-count=%s\nmissing-approvers=%s\nvalidator-exit-code=%s\n' \
    "$@" >> "$GITHUB_OUTPUT"
}

read_field() {
  IFS= read -r -d '' "$1"
}

# Bash on both supported platforms uses signed 64-bit arithmetic. Compare
# canonical decimal strings under LC_ALL=C before using them as integers.
readonly max_count=9223372036854775807
valid_count() {
  [[ "$1" =~ ^(0|[1-9][0-9]{0,18})$ ]] &&
    [[ ${#1} -lt 19 || ! "$1" > "$max_count" ]]
}

# Match the validator's physical deduplication for readable files, including
# symlinks. Invalid unresolved inputs are reported by their original spelling.
report_path_key() {
  local path=$1 status=$2 workspace=$3 physical
  if [[ "$status" == INVALID && ( "$path" == /* || ! -f "$path" || ! -r "$path" ) ]]; then
    printf 'invalid:%s' "$path"
    return
  fi
  physical=$(realpath -m -- "$path") || return 1
  if [[ "$path" == /* || "$physical" != "$workspace/"* ]]; then
    [[ "$status" == INVALID ]] || return 1
    printf 'invalid:%s' "$path"
  else
    printf 'file:%s' "$physical"
  fi
}

# One ACL lookup applies to the entire invocation. Unknown teams (2) and
# ACL errors (3) can both leave valid files BLOCKED alongside INVALID files.
# Setup errors may precede all files, and all files may themselves be invalid.
valid_outcome() {
  local code=$1 result=$2 files=$3 compared=$4 mismatches=$5 invalid=$6 blocked=$7
  (( !blocked || !compared )) || return 1
  case "$code:$result" in
    0:pass)     (( files && !mismatches && !invalid && !blocked )) ;;
    1:mismatch) (( mismatches && !invalid && !blocked )) ;;
    2:invalid)  (( !files || invalid || blocked )) ;;
    3:blocked)  (( !compared )) ;;
    *) return 1 ;;
  esac
}

# Rejection reasons stay in the action's private parse log. Buffer all
# annotations until the complete report agrees with the process status.
consume_report() {
  local code="$1" kind path status active excluded missing name item i key previous workspace display
  local result recorded count extra json='' files=0 mismatches=0 total=0 invalid=0 blocked=0 compared=0
  local -a keys=() names=()
  local -A seen=()
  workspace=$(pwd -P) || return 1
  while read_field kind; do
    [[ "$kind" == end ]] && break
    [[ "$kind" == file ]] && read_field path && [[ -n "$path" ]] &&
      read_field status && read_field active && read_field excluded && read_field missing || return 1
    key=$(report_path_key "$path" "$status" "$workspace") || return 1
    for previous in "${keys[@]}"; do
      [[ "$previous" != "path:$path" && "$previous" != "$key" ]] || { echo 'duplicate file' >&2; return 1; }
    done
    keys+=("path:$path" "$key")
    (( files < max_count )) || return 1
    files=$((files + 1))
    if [[ "$status" == INVALID ]]; then
      [[ "$active" == '?' && "$excluded" == '?' && "$missing" == '?' ]] || return 1
      invalid=1
      printf '::error file=%s::Invalid or unreadable OWNERS file.\n' "$(escape_property "$path")"
      continue
    fi
    valid_count "$active" && valid_count "$excluded" || { echo 'invalid count' >&2; return 1; }
    (( excluded <= active )) || { echo 'impossible counts' >&2; return 1; }
    case "$status" in
      PASS) [[ "$missing" == 0 ]] || return 1; compared=1 ;;
      BLOCKED) [[ "$missing" == '?' ]] || return 1; blocked=1 ;;
      MISMATCH)
        valid_count "$missing" || { echo 'invalid count' >&2; return 1; }
        (( missing > 0 && missing <= active - excluded && missing <= max_count - total )) ||
          { echo 'impossible counts' >&2; return 1; }
        compared=1
        seen=()
        names=()
        for ((i=0; i<missing; i++)); do
          read_field name && [[ "$name" =~ ^[A-Za-z0-9]+(-[A-Za-z0-9]+)*$ ]] ||
            { echo 'invalid missing name' >&2; return 1; }
          [[ ! -v "seen[${name,,}]" ]] || { echo 'duplicate missing name' >&2; return 1; }
          seen["${name,,}"]=1
          names+=("$name")
        done
        # Only validated single-line usernames enter the pipe. Read them as
        # strings, even for names like "001" and "true". No aggregate argv/env.
        item=$(printf '%s\n' "${names[@]}" | FILE_PATH="$path" COUNT="$missing" yq -n -e -o=json -I=0 \
          '{"file":strenv(FILE_PATH),"approvers":(load_str("/dev/stdin") | trim | split("\n"))} |
           select((.approvers | length) == env(COUNT))') || return 1
        [[ "$item" == '{'*'}' ]] || return 1
        json+="${json:+,}$item"
        # Each mismatch is one of the files already counted above.
        mismatches=$((mismatches + 1))
        total=$((total + missing))
        printf -v display '%s, ' "${names[@]}"
        printf '::warning file=%s::Missing from %s: %s\n' "$(escape_property "$path")" \
          "$(escape_message "$OWNERS_TEAM")" "${display%, }" ;;
      *) return 1 ;;
    esac
  done
  [[ "$kind" == end ]] && read_field result && read_field recorded && read_field count || return 1
  [[ "$recorded" == "$code" ]] || { echo 'exit disagreement' >&2; return 1; }
  valid_count "$count" && [[ "$count" == "$files" ]] || { echo 'file count disagreement' >&2; return 1; }
  if read_field extra || [[ -n "$extra" ]]; then return 1; fi
  valid_outcome "$code" "$result" "$files" "$compared" "$mismatches" "$invalid" "$blocked" ||
    { echo 'inconsistent outcome' >&2; return 1; }
  if [[ "$code" == 2 ]] && (( !invalid || blocked )); then
    printf '::error::Invalid check-owners configuration or unknown team.\n'
  elif [[ "$code" == 3 ]]; then
    printf '::error::Could not retrieve or validate Kubeflow internal-acls.\n'
  fi
  write_outputs "$result" "$files" "$mismatches" "$total" "[$json]" "$code"
}
