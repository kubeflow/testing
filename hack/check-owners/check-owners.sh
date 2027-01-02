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

set -euo pipefail
export LC_ALL=C

diagnostic() {
  printf '%s\n' "$1" >&2 || :
}

# Exit 1 is reserved for membership mismatches.
fail() {
  diagnostic "$2"
  exit "$1"
}

# Optional protocol on a caller-opened FD 3, independent of human output.
# Every field ends in NUL. File records contain path, status, active,
# excluded, missing, then one field per missing name. Unknown counts are
# "?". A final "end" record carries result, exit code and record count.
processed=0
private=''
finish() {
  local code=$? result
  if [[ -n "$private" ]]; then
    rm -r -- "$private" || diagnostic "Cannot remove temporary validation files"
  fi
  if [[ "${CHECK_OWNERS_REPORT-}" == 1 ]]; then
    case "$code" in
      0) result=pass ;;
      1) result=mismatch ;;
      2) result=invalid ;;
      3) result=blocked ;;
      *) result=unexpected ;;
    esac
    printf '%s\0' end "$result" "$code" "$processed" >&3 || exit 2
  fi
}
trap finish EXIT

# Use literal comparisons, even for names containing shell metacharacters.
listed() {
  local target="$1" previous
  shift
  for previous in "$@"; do
    [[ "$previous" != "$target" ]] || return 0
  done
  return 1
}

# Run from the checkout root. The first argument is one newline-delimited
# list. Pass a local ACL as the third argument to run entirely offline.
(( $# == 2 || $# == 3 )) || fail 2 "Usage: $0 OWNERS_PATHS TEAM [LOCAL_ACL]"
workspace=$(pwd -P) || fail 2 "Cannot resolve workspace"
team="$2"
[[ "$team" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail 2 "Invalid team name: $team"
paths=()
while IFS= read -r path; do
  path=${path%$'\r'}
  [[ "$path" =~ ^[[:space:]]*$ ]] && continue
  listed "$path" "${paths[@]}" || paths+=("$path")
done <<< "$1"
(( ${#paths[@]} )) || fail 2 "At least one OWNERS path is required"
shift 2
version=$(yq --version) || fail 2 "Cannot run yq --version"
[[ "$version" =~ ^"yq (https://github.com/mikefarah/yq/) version v4."[0-9]+\.[0-9]+$ ]] ||
  fail 2 "Mike Farah yq v4 is required"

# Compare scalar keys by JSON value so 42 and "42" stay distinct, while
# 42 and 0x2a collide. Reject keys we cannot safely canonicalize, including
# merges, complex keys and floats (yq preserves some float spellings).
mapping='select(kind == "map" and tag == "!!map")'
document='
  [.] | select(length == 1) | .[0] |
  select([.. | select(kind == "map") | keys |
    select(any_c(kind != "scalar" or
      (tag != "!!str" and tag != "!!int" and tag != "!!bool" and tag != "!!null"))
      or length != (unique_by(to_json(0)) | length))
  ] | length == 0)'
usernames='
  select(kind == "seq" and tag == "!!seq") |
  select(all_c(kind == "scalar" and tag == "!!str" and
    test("^[A-Za-z0-9]+(-[A-Za-z0-9]+)*$")))'

# Only fixed expressions reach yq. Read filenames via redirection and pass
# the team as data. With -e, an unmatched select and malformed YAML have
# specific diagnostics. Keep other yq failures distinct from invalid data.
read_yaml() {
  local file="$1" code="$2" description="$3" query="$4" label="$5" output status
  if output=$(TEAM="$team" yq eval-all -e -M -N --header-preprocess=false \
      --expression "$document | $mapping | $query" - < "$file" 2>&1); then
    printf '%s' "$output"
    return
  else
    status=$?
  fi
  if [[ "$status" == 1 && "$output" == 'Error: no matches found' ]]; then
    fail "$code" "$label: invalid $description"
  fi
  if [[ "$status" == 1 && "$output" == "Error: bad file '-': "* ]]; then
    [[ "$file" == "$download" ]] && fail 3 "$label: malformed YAML"
    fail "$code" "$label: malformed YAML: $output"
  fi
  # Parser errors may include fragments of the downloaded document.
  [[ "$file" != "$download" ]] || fail 3 "$label: yq failed (exit $status)"
  fail "$code" "$label: yq failed (exit $status): $output"
}

# Like the SDK and Hub workflows, allow absent or empty approvers. Explicit
# null is malformed. Validate every entry before applying inline exclusions.
owners_query='
  with(select(has("approvers") | not); .approvers = []) |
  .approvers | '"$usernames"' |
  map([line, .,
    (line_comment | contains("noqa(")),
    (line_comment | contains("\n")),
    (line_comment | sub("[[:space:]]+"; " ") | split(" ") |
      any_c(. == ("noqa(" + strenv(TEAM) + ")")))
  ] | @tsv) | join("\n")'

# Filter team keys before lookup because yq can match 42 when asked for "42".
# The unknown-team marker cannot be a username.
acl_query='
  .orgs | '"$mapping"' | .kubeflow | '"$mapping"' | .teams | '"$mapping"' |
  with_entries(select(.key | tag == "!!str")) |
  (
    (select(has(strenv(TEAM)) | not) | . = "!unknown"),
    (select(has(strenv(TEAM))) | .[strenv(TEAM)] | '"$mapping"' |
      .members | '"$usernames"' | join("\n"))
  )'

# Resolve before reading and use the physical path for both deduplication and
# I/O. Check identity too, since command substitution strips trailing newlines.
resolve_file() {
  local path="$1" kind="$2" physical
  if [[ "$kind" == OWNERS && "$path" == /* ]]; then
    diagnostic "OWNERS path must be repository-relative: $path"
    return 2
  fi
  if ! physical=$(realpath -e -- "$path" 2>/dev/null) ||
     [[ ! -f "$physical" || ! -r "$physical" || ! "$physical" -ef "$path" ]]; then
    diagnostic "Cannot read $kind file: $path"
    return 2
  fi
  if [[ "$physical" != "$workspace/"* ]]; then
    diagnostic "$kind path outside workspace: $path"
    return 2
  fi
  printf '%s' "$physical"
}

acl_url=https://raw.githubusercontent.com/kubeflow/internal-acls/master/github-orgs/kubeflow/org.yaml
# Application-level transfer and backoff budget (whole seconds), not a
# hard process deadline. Validation and cleanup run outside this budget.
transfer_budget=30
umask 077
download=''
trap 'exit 3' HUP INT TERM
if ! private=$(mktemp -d); then
  (( $# )) && fail 2 "Cannot create private OWNERS snapshots"
  fail 3 "Cannot create private validation directory"
fi

# A proxy handshake or an interim response can precede the final headers.
# Ignore trailers and fall back on ambiguous, folded or duplicate fields.
retry_after() {
  local line field value='' active=false seen=false invalid=false parsed now target
  # An IMF-fixdate is 29 bytes. Allow generous padding for either format,
  # but bound the raw field before trimming or parsing it (LC_ALL=C).
  local max_value_bytes=1024 prefix=retry-after:
  while IFS= read -r line; do
    line=${line%$'\r'}
    if [[ "$line" == HTTP/* && "$line" =~ ^HTTP/[0-9]+(\.[0-9]+)?[[:blank:]]+[0-9]{3}([[:blank:]]|$) ]]; then
      active=true
      seen=false
      invalid=false
    elif [[ -z "$line" ]]; then
      active=false
    elif [[ "$active" == true ]]; then
      if [[ "$line" == [[:blank:]]* ]]; then
        invalid=true
        continue
      fi
      field=${line:0:${#prefix}}
      [[ "${field,,}" == "$prefix" ]] || continue
      if [[ "$seen" == true ]] || (( ${#line} - ${#field} > max_value_bytes )); then
        invalid=true
        continue
      fi
      seen=true
      IFS=$' \t' read -r value <<< "${line:${#field}}"
    fi
  done < "$1"
  [[ "$seen" == true && "$invalid" == false ]] || return 1

  # Bound untrusted digits before arithmetic. Three significant digits
  # already exceed the entire transfer budget, even with leading zeros.
  if [[ "$value" =~ ^0*([0-9]{1,2})$ ]]; then
    printf '%d' "$((10#${BASH_REMATCH[1]}))"
  elif [[ "$value" =~ ^[0-9]+$ ]]; then
    printf '%d' "$transfer_budget"
  elif [[ "$value" != ???,\ ??\ ???\ ????\ ??:??:??\ GMT ]]; then
    return 1
  else
    # Require an exact IMF-fixdate round trip through GNU date. Never pass
    # the header itself to a shell expression or arithmetic expansion.
    parsed=$(date -u --date="$value" '+%s %a, %d %b %Y %H:%M:%S GMT' 2>/dev/null) || return 1
    [[ "${parsed#* }" == "$value" ]] || return 1
    target=${parsed%% *}
    now=$(date -u +%s) || return 1
    printf '%d' "$((target > now ? target - now : 0))"
  fi
}

# Bound the whole transfer, including backoff. Disable curlrc so a local
# configuration cannot add credentials, redirects, retries or extra URLs.
fetch_acl() {
  local attempt status http reason retry remaining deadline=$((SECONDS + transfer_budget))
  local headers="$private/headers" delay
  for attempt in 1 2 3; do
    remaining=$((deadline - SECONDS))
    if (( remaining <= 0 )); then
      reason="timeout"
      break
    fi
    (( remaining <= 15 )) || remaining=15
    : > "$download" || { diagnostic "Cannot write temporary ACL file"; return 3; }
    : > "$headers" || { diagnostic "Cannot write temporary HTTP headers"; return 3; }
    status=0
    http=$(curl -q --silent --proto '=https' --connect-timeout 5 --max-time "$remaining" \
      --output "$download" --dump-header "$headers" --write-out '%{http_code}' "$acl_url") || status=$?
    retry=false
    case "$status" in
      0|22)
        if [[ ! "$http" =~ ^[0-9]{3}$ ]]; then
          reason="invalid HTTP status"
          break
        fi
        reason="HTTP $http"
        case "$http" in
          200)
            if [[ "$status" == 0 && -s "$download" ]]; then return 0; fi
            reason="empty or failed response" ;;
          408|429|500|502|503|504) retry=true ;;
        esac ;;
      5|6) reason="DNS failure"; retry=true ;;
      28) reason="timeout"; retry=true ;;
      7|52|55|56) reason="network failure (curl $status)"; retry=true ;;
      *) reason="curl failed (exit $status)" ;;
    esac
    [[ "$retry" == true && "$attempt" != 3 ]] || break
    if (( SECONDS >= deadline )); then
      reason="timeout"
      break
    fi
    delay=$attempt
    if [[ "$http" == 429 && ( "$status" == 0 || "$status" == 22 ) ]]; then
      delay=$(retry_after "$headers") || delay=$attempt
    fi
    (( SECONDS + delay < deadline )) || break
    if (( delay > 0 )); then sleep "$delay" || break; fi
  done
  diagnostic "internal-acls: $reason"
  return 3
}

declare -A member_set=()
load_acl() {
  local file label members member
  if (( $# )); then
    label="$1"
    file=$(resolve_file "$1" ACL) || return 3
  else
    label=internal-acls
    download="$private/acl"
    fetch_acl || return 3
    file="$download"
  fi
  members=$(read_yaml "$file" 3 "ACL structure or members for $team" "$acl_query" "$label") || return 3
  if [[ "$members" == '!unknown' ]]; then
    diagnostic "$label: unknown team $team"
    return 2
  fi
  while IFS= read -r member; do
    [[ -n "$member" ]] || continue
    if [[ ! "$member" =~ ^[A-Za-z0-9-]+$ ]]; then
      diagnostic "$label: unexpected yq output"
      return 3
    fi
    member_set["${member,,}"]=1
  done <<< "$members"
}

report() {
  printf '%s: %s active=%s excluded=%s missing=%s\n' "$1" "$2" "$3" "$4" "$5" || :
  if [[ "${CHECK_OWNERS_REPORT-}" == 1 ]]; then
    printf '%s\0' file "$@" >&3 || fail 2 "Cannot write validation report"
  fi
}

# A subshell keeps each file's usernames and validation errors independent.
check_file() (
  local owners="$1" file="$2" snapshot records number name directive multiline excluded
  local before after size metadata='%s %d %i %y %z'
  local -a lines approvers=() missing_names=()
  local -A active=() seen=()
  # Detect common truncations and replacements using size, device, inode,
  # mtime and ctime. This still assumes a stable checkout: the initial
  # path lookup and copy cannot be made atomic with these metadata checks.
  snapshot=$(mktemp "$private/owners.XXXXXXXX") || fail 2 "$owners: cannot create snapshot"
  trap 'rm -- "$snapshot" || diagnostic "Cannot remove OWNERS snapshot"' EXIT
  before=$(stat -c "$metadata" -- "$file") || fail 2 "Cannot inspect OWNERS file: $owners"
  [[ ! -L "$file" && "$file" -ef "$owners" ]] || fail 2 "$owners: source changed before copying"
  cat -- "$file" > "$snapshot" || fail 2 "Cannot read OWNERS file: $owners"
  after=$(stat -c "$metadata" -- "$file") || fail 2 "Cannot inspect OWNERS file: $owners"
  size=$(stat -c %s -- "$snapshot") || fail 2 "$owners: cannot inspect snapshot"
  if [[ "$before" != "$after" || "$size" != "${before%% *}" || ! "$file" -ef "$owners" ]]; then
    fail 2 "$owners: source changed or incomplete snapshot"
  fi
  records=$(read_yaml "$snapshot" 2 "OWNERS structure or approvers" "$owners_query" "$owners") || exit 2

  # A flow comment on a separate comma line can attach to the previous
  # entry. Reject that case and comments yq combined from multiple lines.
  mapfile -t lines < "$snapshot" || fail 2 "Cannot read OWNERS file: $owners"
  while IFS=$'\t' read -r number name directive multiline excluded; do
    [[ -n "$number" ]] || continue
    [[ "$number" =~ ^[1-9][0-9]*$ && "$name" =~ ^[A-Za-z0-9-]+$ &&
       "$directive $multiline $excluded" =~ ^(true|false)' '(true|false)' '(true|false)$ ]] ||
      fail 2 "$owners: unexpected yq output"
    active["${name,,}"]=1
    if [[ "$directive" == true ]]; then
      if [[ "$multiline" == true || "${lines[number-1]-}" != *'#'*'noqa('* ]]; then
        fail 2 "$owners:$number: ambiguous inline exclusion"
      fi
      [[ "$excluded" == true ]] && continue
    fi
    [[ -v "seen[${name,,}]" ]] && continue
    seen["${name,,}"]=1
    approvers+=("$name")
  done <<< "$records"

  # Count a distinct username as excluded only if every occurrence was exempt.
  local total=${#active[@]} exempt=$((${#active[@]} - ${#approvers[@]}))
  if (( acl_status )); then
    report "$owners" BLOCKED "$total" "$exempt" '?'
    exit 0
  fi
  for name in "${approvers[@]}"; do
    if [[ ! -v "member_set[${name,,}]" ]]; then
      diagnostic "$owners: approver $name is not a member of $team"
      missing_names+=("$name")
    fi
  done
  if (( ${#missing_names[@]} )); then
    report "$owners" MISMATCH "$total" "$exempt" "${#missing_names[@]}" "${missing_names[@]}"
    exit 1
  fi
  report "$owners" PASS "$total" "$exempt" 0
)

acl_status=0
load_acl "$@" || acl_status=$?
result=$acl_status
checked=()
for path in "${paths[@]}"; do
  status=0
  if physical=$(resolve_file "$path" OWNERS); then
    listed "$physical" "${checked[@]}" && continue
    checked+=("$physical")
    check_file "$path" "$physical" || status=$?
  else
    status=2
  fi
  processed=$((processed + 1))
  if (( status == 2 )); then report "$path" INVALID '?' '?' '?'; fi
  if (( status > result )); then result=$status; fi
done
exit "$result"
