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

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
data="$here/testdata"
team=kubeflow-hub-team
owners='-local OWNERS [1]'
acl='-local ACL.yaml'
valid_acl=$(<"$data/acls.yaml")
block=$(<"$data/block.OWNERS")
flow=$(<"$data/flow.OWNERS")
guest='approvers: [Guest]'
bad_owners="$owners: invalid OWNERS structure or approvers"
bad_acl="$acl: invalid ACL structure or members for $team"

# Register complete inputs before choosing the order. Each case rewrites both
# files, including intentionally empty inputs. No fixture text is evaluated.
labels=() codes=() inputs=() wants=() sources=() groups=() modes=()
add_case() {
  labels+=("$1")
  codes+=("$2")
  inputs+=("$3")
  wants+=("${4-}")
  sources+=("${5-$valid_acl}")
  groups+=("${6-$team}")
  modes+=("${7-normal}")
}

add_case 'all members' 0 'approvers: [Alice, bob]'
add_case 'case insensitive' 0 'approvers: [aLiCe, BOB]'
add_case 'one missing' 1 'approvers: [Alice, Guest]' Guest
add_case 'deduplicate per file' 1 'approvers: [Zed, Zed, bob, Amy, zED]' 'Zed Amy'
add_case 'block exclusion' 1 "$block" Visitor
add_case 'other team' 1 "$block" Guest "$valid_acl" other-team
add_case 'flow exclusion' 1 "$flow" 'First Last Visitor'
add_case 'all excluded' 0 'approvers:
  - Guest # noqa(kubeflow-hub-team)
  - Visitor # noqa(kubeflow-hub-team) with explanation'
add_case 'exclude before deduplication' 1 'approvers:
  - Guest # noqa(kubeflow-hub-team)
  - GUEST' GUEST
add_case 'no list-wide exclusion' 1 'approvers: [One, Two] # noqa(kubeflow-hub-team)' 'One Two'
add_case 'ignore key and head comments' 1 'approvers: # noqa(kubeflow-hub-team)
  - One
  # noqa(kubeflow-hub-team)
  - Two' 'One Two'
add_case 'ignore inactive and nested approvers' 0 'reviewers: [One]
emeritus_approvers: [Two]
filters:
  subdir: {approvers: [Three]}'
add_case 'reviewers only' 0 'reviewers: [One]'
add_case 'empty approvers' 0 'approvers: []'
add_case 'missing OWNERS' 2 '' 'Cannot read OWNERS file: absent' "$valid_acl" "$team" missing-owners

add_case 'malformed OWNERS' 2 'bad: [' "$owners: malformed YAML:"
for input in '' '[]' 'approvers: null' 'approvers: Alice' \
  'approvers: {Alice: bob}' 'approvers: [Alice, null]' 'approvers: [false]' \
  'approvers: [42]' 'approvers: [""]' 'approvers: ["a b"]' 'approvers: ["a\nb"]' \
  'approvers: [[Alice]]' 'approvers: [{name: Alice}]' \
  'approvers: ["$(touch unexpected)"]' \
  $'approvers:\n  - 123 # noqa(kubeflow-hub-team)' \
  $'approvers: []\napprovers: [Alice]' $'approvers: []\n---\napprovers: []'; do
  add_case "bad OWNERS: $input" 2 "$input" "$bad_owners"
done

add_case 'empty team' 1 "$guest" Guest "$valid_acl" empty-team
add_case 'unknown team' 2 "$guest" "$acl: unknown team missing" "$valid_acl" missing
add_case 'invalid team' 2 "$guest" 'Invalid team name: *' "$valid_acl" '*'
add_case 'missing ACL' 3 "$guest" 'Cannot read ACL file: absent' '' "$team" missing-acl
add_case 'malformed ACL' 3 "$guest" "$acl: malformed YAML:" 'orgs: ['
for input in '' 'orgs: {}' 'orgs: {kubeflow: {teams: []}}' $'orgs: {}\n---\norgs: {}'; do
  add_case "bad ACL: $input" 3 "$guest" "$bad_acl" "$input"
done
for entry in 'null' '{}' '[]' '{members: null}' '{members: Alice}' \
  '{members: {name: Alice}}' '{members: [Alice, 42]}' '{members: [""]}' \
  '{members: [null]}' '{members: [[Alice]]}' '{members: [{name: Alice}]}' \
  '{members: [Guest], members: []}'; do
  add_case "bad team: $entry" 3 "$guest" "$bad_acl" \
    "orgs: {kubeflow: {teams: {$team: $entry}}}"
done
add_case 'still validate ACL without approvers' 3 'approvers: []' "$bad_acl" \
  "orgs: {kubeflow: {teams: {$team: {members: null}}}}"

add_case 'unrelated scalar keys' 0 'approvers: [Alice]
filters: {42: a, "42": b, true: c, null: d}'
add_case 'unrelated ACL keys' 1 "$guest" Guest "$valid_acl"$'\nmetadata: {42: a, false: b}'
add_case 'typed team key' 1 "$guest" Guest \
  'orgs: {kubeflow: {teams: {"42": {members: []}, 42: {members: [Guest]}}}}' 42
for keys in '42: a, 42: b' '42: a, 0x2a: b' 'true: a, True: b' 'null: a, ~: b' 'x: a, "x": b'; do
  add_case "duplicate keys: $keys" 2 "filters: {$keys}" "$bad_owners"
done
add_case 'duplicate ACL metadata' 3 "$guest" "$bad_acl" "$valid_acl"$'\nmetadata: {1: a, 01: b}'
add_case 'two valid ACL documents' 3 "$guest" "$bad_acl" "$valid_acl"$'\n---\n'"$valid_acl"
add_case 'reject merges' 2 '<<: {approvers: [Guest]}' "$bad_owners"
add_case 'reject noncanonical float keys' 2 'filters: {1.20: a, 1.2: b}' "$bad_owners"
add_case 'unknown fields remain compatible' 0 'approver: [Guest]'
add_case 'multiple tokens on one entry' 0 'approvers:
  - Guest # noqa(other-team) noqa(kubeflow-hub-team) reason'
add_case 'first token still applies' 0 'approvers:
  - Guest # noqa(other-team) noqa(kubeflow-hub-team)' '' "$valid_acl" other-team
add_case 'multiple unrelated tokens' 1 'approvers:
  - Guest # noqa(other-team) noqa(empty-team)' Guest
add_case 'literal team name' 1 'approvers:
  - Guest # noqa(aXb)' Guest 'orgs: {kubeflow: {teams: {a.b: {members: []}}}}' a.b
add_case 'reject partial token matches' 1 'approvers:
  - First # noqa(kubeflow-hub-team-extra)
  - Second # noqa(kubeflow-hub-team)more
  - Third # xnoqa(kubeflow-hub-team)' 'First Second Third'
add_case 'multiple flow tokens' 1 'approvers: [First, Guest, # noqa(other-team) noqa(kubeflow-hub-team)
  Last]' 'First Last'
add_case 'standalone flow comment' 1 'approvers: [First,
  # noqa(kubeflow-hub-team)
  Last]' 'First Last'
add_case 'comment before comma' 1 'approvers: [First # noqa(kubeflow-hub-team)
  , Last]' Last
add_case 'comma on separate line' 2 'approvers: [First
  , # noqa(kubeflow-hub-team)
  Last]' "$owners:1: ambiguous inline exclusion"
add_case 'combined flow comments' 2 'approvers: [First # note
  , # noqa(kubeflow-hub-team)
  Last]' "$owners:1: ambiguous inline exclusion"

# Only export the fake in a fault case. The local ACL is read directly,
# while the OWNERS parser must receive a private copy on stdin.
fake_yq() {
  if [[ "$1" == --version ]]; then
    case "$fault" in
      version) command yq --version; return 41 ;;
      wrong-version) echo 'yq (https://github.com/mikefarah/yq/) version v4.invalid'; return ;;
    esac
  elif [[ /dev/stdin -ef "$acl" ]]; then
    if [[ "$fault" == acl ]]; then echo 'injected failure' >&2; return 41; fi
  else
    case "$fault" in
      parser-status-one) echo 'unexpected failure' >&2; return 1 ;;
      owners) echo 'injected failure' >&2; return 41 ;;
      snapshot|snapshot-term)
        [[ ! /dev/stdin -ef "$owners" && "$(stat -Lc %a /dev/stdin)" == 600 ]] || return 42
        command yq "$@" || return
        # Parsing has completed, but the validator hasn't checked line comments yet.
        printf 'approvers: [Replacement]\n' > "$owners" || return 43
        if [[ "$fault" == snapshot-term ]]; then kill -TERM "$$"; fi
        return 0 ;;
    esac
  fi
  command yq "$@"
}
add_case 'version fails with valid output' 2 "$guest" 'Cannot run yq --version' "$valid_acl" "$team" version
add_case 'wrong version' 2 "$guest" 'Mike Farah yq v4 is required' "$valid_acl" "$team" wrong-version
add_case 'OWNERS parser fails' 2 'approvers: [42]' "$owners: yq failed (exit 41): injected failure" \
  "$valid_acl" "$team" owners
add_case 'ACL parser fails' 3 "$guest" "$acl: yq failed (exit 41): injected failure" 'orgs: {}' "$team" acl
add_case 'unexpected failure with parser status' 2 'bad: [' "$owners: yq failed (exit 1): unexpected failure" \
  "$valid_acl" "$team" parser-status-one
# Multi-file cases compare stdout and stderr separately, in input order.
other='second OWNERS'
both="$owners"$'\n'"$other"
valid='approvers: [Alice]'
pass='PASS active=1 excluded=0 missing=0'
mismatch='MISMATCH active=1 excluded=0 missing=1'
invalid='INVALID active=? excluded=? missing=?'
blocked='BLOCKED active=1 excluded=0 missing=?'
absent="approver Guest is not a member of $team"
two_pass="$owners: $pass"$'\n'"$other: $pass"
two_blocked="$owners: $blocked"$'\n'"$other: $blocked"
special='$(touch unexpected) [*]; $HOME'
path_lists=() second_inputs=() reports=() events=()

# With stderr closed, record the actual parser result separately. Only yq's
# specific no-match error proves schema rejection of these well-formed inputs.
closed_yq() {
  local stage output status=0 result=real
  if [[ "$1" == --version ]]; then
    stage=version
  elif [[ /dev/stdin -ef "$acl" ]]; then
    stage=ACL
  elif [[ "$(readlink -f /dev/stdin)" == "$TMPDIR/"*/owners.* ]]; then
    stage=OWNERS
  else
    return 42
  fi
  if [[ "$stage" == "$inject" ]]; then
    echo "$stage:injected:41" >> stages
    return 41
  fi
  if [[ "$stage" == version ]]; then command yq "$@"; return; fi
  output=$(command yq "$@" 2>&1) || status=$?
  if [[ "$status" == 1 && "$output" == 'Error: no matches found' ]]; then
    result=schema
  fi
  echo "$stage:$result:$status" >> stages
  printf '%s\n' "$output"
  return "$status"
}

parser_results=()
add_closed() {
  reports[${#labels[@]}]="$owners: $5"
  parser_results[${#labels[@]}]="${6-ACL:real:0 OWNERS:real:0}"
  add_case "closed stderr $1" "$2" "$3" '' "$4" "$team" closed
}
add_closed success 0 "$valid" "$valid_acl" "$pass"
add_closed mismatch 1 "$guest" "$valid_acl" "$mismatch"
closed_owners_index=${#labels[@]}
add_closed 'OWNERS error' 2 'approvers: null' "$valid_acl" "$invalid" 'ACL:real:0 OWNERS:schema:1'
closed_acl_index=${#labels[@]}
add_closed 'ACL error' 3 "$guest" 'orgs: {}' "$blocked" 'ACL:schema:1 OWNERS:real:0'

# label, status, first YAML, second YAML, path list, report, diagnostic, [ACL]
add_files() {
  local i=${#labels[@]}
  add_case "$1" "$2" "$3" "${7-}" "${8-$valid_acl}" "$team" files
  second_inputs[i]="$4"
  path_lists[i]="$5"
  reports[i]="$6"
}

add_files 'one file summary' 0 "$valid" '' "$owners" "$owners: $pass"
add_files 'two different member lists' 0 "$valid" 'approvers: [bob]' "$both" "$two_pass"
add_files 'same missing user in two files' 1 "$guest" "$guest" "$both" \
  "$owners: $mismatch"$'\n'"$other: $mismatch" "$owners: $absent"$'\n'"$other: $absent"
add_files 'pass then mismatch' 1 "$valid" "$guest" "$both" \
  "$owners: $pass"$'\n'"$other: $mismatch" "$other: $absent"
add_files 'invalid then pass' 2 'approvers: null' "$valid" "$both" \
  "$owners: $invalid"$'\n'"$other: $pass" "$bad_owners"
add_files 'pass then malformed YAML' 2 "$valid" 'approvers: [' "$both" \
  "$owners: $pass"$'\n'"$other: $invalid" "$other: malformed YAML:"
add_files 'multiple invalid files' 2 'approvers: null' 'approvers: [false]' "$both" \
  "$owners: $invalid"$'\n'"$other: $invalid" "$bad_owners"$'\n'"$other: invalid OWNERS structure or approvers"
add_files 'invalid outranks mismatch' 2 'approvers: null' "$guest" "$both" \
  "$owners: $invalid"$'\n'"$other: $mismatch" "$bad_owners"$'\n'"$other: $absent"
add_files 'ACL failure outranks invalid file' 3 'approvers: null' "$guest" "$both" \
  "$owners: $invalid"$'\n'"$other: $blocked" "$bad_acl"$'\n'"$bad_owners" 'orgs: {}'
add_files 'normalized duplicates and internal symlink' 1 "$guest" '' \
  "$owners"$'\n'"./$owners"$'\n'"$owners"$'\ninside' "$owners: $mismatch" "$owners: $absent"
add_files 'blank lines and CRLF' 0 "$valid" "$valid" \
  $'\n  \n'"$owners"$'\r\n\t\n'"$other"$'\n' "$two_pass"
add_files 'literal special characters' 1 "$guest" '' "$special" "$special: $mismatch" "$special: $absent"
add_files 'path traversal' 2 "$valid" '' '../outside' "../outside: $invalid" \
  'OWNERS path outside workspace: ../outside'
add_files 'absolute path' 2 "$valid" '' '/OWNERS' "/OWNERS: $invalid" \
  'OWNERS path must be repository-relative: /OWNERS'
add_files 'escaping symlink' 2 "$valid" '' 'escape' "escape: $invalid" \
  'OWNERS path outside workspace: escape'
add_files 'escaping directory symlink' 2 "$valid" '' 'parent/outside' "parent/outside: $invalid" \
  'OWNERS path outside workspace: parent/outside'
add_files 'repeated missing file then valid' 2 "$valid" '' $'absent\nabsent\n'"$owners" \
  "absent: $invalid"$'\n'"$owners: $pass" 'Cannot read OWNERS file: absent'
add_case 'reject escaping local ACL' 3 "$valid" 'ACL path outside workspace: escape' \
  "$valid_acl" "$team" escape-acl
add_files 'unreadable file' 2 "$valid" '' unreadable "unreadable: $invalid" \
  'Cannot read OWNERS file: unreadable'
add_files 'empty path list' 2 "$valid" '' $' \n\t\n' '' 'At least one OWNERS path is required'
add_files 'file-specific exclusions' 1 'approvers:
  - Guest # noqa(kubeflow-hub-team)' "$guest" "$both" \
  "$owners: PASS active=1 excluded=1 missing=0"$'\n'"$other: $mismatch" "$other: $absent"
add_files 'deduplicate counts and keep first applicable spelling' 1 'approvers:
  - guest # noqa(kubeflow-hub-team)
  - Guest
  - GUEST' '' "$owners" "$owners: $mismatch" "$owners: $absent"
add_files 'block and flow summaries' 1 "$block" "$flow" "$both" \
  "$owners: MISMATCH active=3 excluded=1 missing=1"$'\n'"$other: MISMATCH active=4 excluded=1 missing=3" \
  "$owners: approver Visitor is not a member of $team
$other: approver First is not a member of $team
$other: approver Last is not a member of $team
$other: approver Visitor is not a member of $team"

reports[${#labels[@]}]="$owners: PASS active=2 excluded=1 missing=0"
add_case 'source replaced after parsing' 0 'approvers:
  - Alice
  - Guest # noqa(kubeflow-hub-team)' '' "$valid_acl" "$team" snapshot
add_case 'termination during snapshot validation' 3 "$valid" '' "$valid_acl" "$team" snapshot-term
add_case 'reject unrelated closed-stderr failure' 1 '' '' "$valid_acl" "$team" control:version
for failure in OWNERS ACL copy; do
  add_case "reject closed-stderr $failure failure" 1 '' '' "$valid_acl" "$team" "control:$failure"
done
for change in truncate replace short; do
  add_case "snapshot copy: $change" 2 $'approvers:\n  - Alice\n  - Guest' \
    "$owners: source changed or incomplete snapshot" "$valid_acl" "$team" "copy:$change"
done

# The exported stub also guards local cases against accidental network use.
curl() {
  local -a log
  printf 'GET\n' >> calls
  mapfile -t log < calls
  [[ -n "${response-}" && "$#" == 15 && "$1" == -q && "$2" == --silent && "$3" == --proto && "$4" == '=https' &&
     "$5" == --connect-timeout && "$6" == 5 && "$7" == --max-time && "$8" =~ ^[0-9]+$ &&
     "$8" -gt 0 && "$8" -le 15 && "$9" == --output && "${10}" == "$TMPDIR/"* && -f "${10}" && ! -s "${10}" &&
     "${11}" == --dump-header && "${12}" == "$TMPDIR/"* && -f "${12}" && ! -s "${12}" &&
     "${13}" == --write-out && "${14}" == '%{http_code}' &&
     "${15}" == https://raw.githubusercontent.com/kubeflow/internal-acls/master/github-orgs/kubeflow/org.yaml ]] || return 99
  local dest="${10}" headers="${12}" value trailer=''
  [[ "$dest" != "$headers" && "$(stat -c %a "$dest" "$headers")" == $'600\n600' ]] || return 99
  if [[ "$response" == 429 || "$response" == retry-* && ${#log[@]} == 1 ]]; then
    printf 'HTTP/1.1 200 Connection established\r\nRetry-After: 19\r\n\r\n' > "$headers"
    if [[ "$response" == retry-interim ]]; then
      printf 'HTTP/1.1 103 Early Hints\r\nRetry-After: 17\r\n\r\n' >> "$headers"
    fi
    printf 'HTTP/2 429\r\n' >> "$headers"
    case "$response" in
      429|retry-absent) ;;
      retry-interim) value=7 ;;
      retry-trailer-only) trailer=$'Retry-After: 9\r\n' ;;
      retry-trailer) value=8; trailer=$'Retry-After: 9\r\n' ;;
      retry-folded) value=$'8\r\n 9' ;;
      retry-continuation) value=$'8\r\n\tRetry-After: 9' ;;
      # The field below adds one tab and two spaces. Verify both sides of
      # the 1024-byte boundary, then exercise the review's 90 KB padding.
      retry-at-cap) printf -v value '%1021s' 8 ;;
      retry-over-cap) printf -v value '%1022s' 8 ;;
      retry-padded) printf -v value '%90001s' 8 ;;
      retry-seconds) value=0008 ;;
      retry-remaining) value=20 ;;
      retry-zero) value=0 ;;
      retry-date) value='Thu, 01 Jan 2026 00:00:06 GMT' ;;
      retry-past) value='Wed, 31 Dec 2025 23:59:59 GMT' ;;
      retry-bad-date) value='Thu, 31 Feb 2026 00:00:06 GMT' ;;
      retry-duplicate) value=$'8\r\nRetry-After: 9' ;;
      retry-invalid) value='$(touch unexpected)' ;;
      retry-limit) value=30 ;;
      retry-huge) value=9999999999999999999999999999999 ;;
      retry-future) value='Thu, 01 Jan 2026 00:01:00 GMT' ;;
      *) return 99 ;;
    esac
    if [[ -v value ]]; then
      printf 'rEtRy-AfTeR:\t%s  \r\n' "$value" >> "$headers"
    fi
    printf '\r\n%s' "$trailer" >> "$headers"
    echo 'private-marker' > "$dest"
    echo 429
    return
  fi
  case "$response" in
    timeout) return 28 ;;
    dns) return 6 ;;
    network) return 7 ;;
    partial) cat -- "$acl" > "$dest"; echo 200; return 28 ;;
    interrupt) kill -TERM "$$"; return 28 ;;
    malformed) echo 'orgs: [private-marker' > "$dest" ;;
    empty) ;;
    invalid) echo 'orgs: {}' > "$dest" ;;
    403|404|503) echo 'private-marker' > "$dest"; echo "$response"; return ;;
    deadline) echo 503; return ;;
    retry-remaining)
      # Only ten seconds or less remain. Another twelve seconds cannot fit.
      (( $8 <= 10 )) || return 99
      printf 'HTTP/2 429\r\nRetry-After: 12\r\n\r\n' > "$headers"
      echo 429; return ;;
    retry-seconds)
      # The second 429 has no Retry-After and must use the second fallback delay.
      if (( ${#log[@]} == 3 )); then echo 429; return; fi
      cat -- "$acl" > "$dest" ;;
    recover)
      if (( ${#log[@]} == 1 )); then echo 'private-marker' > "$dest"; echo 500; return; fi
      cat -- "$acl" > "$dest" ;;
    success|mismatch|bad-owners|retry-*) cat -- "$acl" > "$dest" ;;
    *) return 99 ;;
  esac
  echo 200
}
export -f curl

add_download() {
  local i=${#labels[@]}
  add_case "download $1" "$2" "${6-$valid}" "${4-}" "$valid_acl" "$team" "curl:$1"
  path_lists[i]="$both"
  second_inputs[i]='approvers: [bob]'
  reports[i]="${5-$two_blocked}"
  events[i]="$3"
}
backoff='GET sleep:1 GET sleep:2 GET'
add_download success 0 GET '' "$two_pass"
add_download mismatch 1 GET "$owners: $absent" "$owners: $mismatch"$'\n'"$other: $pass" "$guest"
add_download bad-owners 2 GET "$bad_owners" "$owners: $invalid"$'\n'"$other: $pass" 'approvers: false'
add_download 404 3 GET 'internal-acls: HTTP 404'
add_download 403 3 GET 'internal-acls: HTTP 403'
add_download 429 3 "$backoff" 'internal-acls: HTTP 429'
add_download recover 0 'GET sleep:1 GET' '' "$two_pass"
add_download 503 3 "$backoff" 'internal-acls: HTTP 503'
add_download timeout 3 "$backoff" 'internal-acls: timeout'
add_download partial 3 "$backoff" 'internal-acls: timeout'
add_download dns 3 "$backoff" 'internal-acls: DNS failure'
add_download network 3 "$backoff" 'internal-acls: network failure (curl 7)'
add_download malformed 3 GET 'internal-acls: malformed YAML'
add_download invalid 3 GET "internal-acls: invalid ACL structure or members for $team"
add_download empty 3 GET 'internal-acls: empty or failed response'
add_download interrupt 3 GET '' ''
add_download retry-seconds 0 'GET sleep:8 GET sleep:2 GET' '' "$two_pass"
add_download retry-remaining 3 'GET sleep:20 GET' 'internal-acls: HTTP 429'
add_download retry-date 0 'GET sleep:6 GET' '' "$two_pass"
add_download retry-interim 0 'GET sleep:7 GET' '' "$two_pass"
add_download retry-trailer 0 'GET sleep:8 GET' '' "$two_pass"
add_download retry-at-cap 0 'GET sleep:8 GET' '' "$two_pass"
for scenario in retry-zero retry-past; do
  add_download "$scenario" 0 'GET GET' '' "$two_pass"
done
for scenario in retry-invalid retry-bad-date retry-duplicate retry-absent \
    retry-trailer-only retry-folded retry-continuation retry-over-cap retry-padded; do
  add_download "$scenario" 0 'GET sleep:1 GET' '' "$two_pass"
done
for scenario in retry-limit retry-huge retry-future; do
  add_download "$scenario" 3 GET 'internal-acls: HTTP 429'
done
add_download deadline 3 'GET sleep:1' 'internal-acls: timeout'

invoke() (
  local fault="$1" file="$owners" source="$acl" i="$3"
  case "$fault" in
    files) file="${path_lists[i]}" ;;
    curl:*)
      export response="${fault#curl:}" acl
      # Fix the wall clock for HTTP dates, and simulate expiration between
      # attempts by advancing Bash's elapsed-time clock without waiting.
      date() {
        if [[ "$*" == '-u +%s' ]]; then echo 1767225600; else command date "$@"; fi
      }
      sleep() {
        printf 'sleep:%s\n' "$*" >> calls
        if [[ "$response" == deadline ]]; then
          SECONDS=1000
        elif [[ "$response" == retry-remaining ]]; then
          SECONDS=$((SECONDS + 20))
        fi
      }
      export -f sleep date
      "$here/check-owners.sh" "${path_lists[i]}" "$2"
      exit $? ;;
    missing-owners) file=absent ;;
    missing-acl) source=absent ;;
    escape-acl) source=escape ;;
    closed)
      yq() { closed_yq "$@"; }
      export -f yq closed_yq
      export acl inject
      if [[ "$inject" == copy ]]; then
        cat() { echo 'copy:injected:41' >> stages; return 41; }
        export -f cat
      fi
      exec 2>&- ;;
    copy:*)
      cat() {
        # Simulate a successful copy of a valid prefix, or a same-size
        # replacement during the copy. Each file is a disposable fixture.
        case "$fault" in
          copy:truncate) printf 'approvers:\n  - Alice\n' > "$2"; command cat "$@" ;;
          copy:replace) command cat "$@"; cp -- "$2" replacement; mv replacement "$2" ;;
          copy:short) head -n 2 -- "$2" ;;
        esac
      }
      export -f cat
      export fault ;;
    version|wrong-version|owners|acl|parser-status-one|snapshot|snapshot-term)
      yq() { fake_yq "$@"; }
      export -f yq fake_yq
      export fault owners acl ;;
  esac
  "$here/check-owners.sh" "$file" "$2" "$source"
)

check() {
  local i="$1" code=0 output name inject="${2-}" target
  local expected="${codes[i]}" want="${wants[i]}" group="${groups[i]}"
  local -a names log leftovers
  if [[ "${modes[i]}" == control:* ]]; then
    # Run the actual assertion. Parser/copy failures must get past the
    # matching exit and summary, then fail specifically on parser evidence.
    inject=${modes[i]#control:}
    target=$closed_owners_index
    if [[ "$inject" == ACL ]]; then target=$closed_acl_index; fi
    output=$(check "$target" "$inject" 2>&1) || code=$?
    want="FAIL ${labels[target]}: parser stages"
    if [[ "$inject" == version ]]; then
      want="FAIL ${labels[target]}"$'\nExpected report:'
    fi
    if [[ "$code" != 1 || "$output" != "$want"* || ( "$inject" == version && -s report ) ]] ||
       ! grep -Fxq "$inject:injected:41" stages; then
      printf 'FAIL %s: %s\n' "${labels[i]}" "$output" >&2
      exit 1
    fi
    return
  fi
  printf '%s\n' "${inputs[i]}" > "$owners"
  printf '%s\n' "${sources[i]}" > "$acl"
  printf '%s\n' "${second_inputs[i]-}" > "$other"
  : > calls
  : > stages
  output=$(invoke "${modes[i]}" "$group" "$i" 2>&1 > report) || code=$?
  mapfile -t log < calls
  leftovers=("$TMPDIR"/*)
  if [[ "${log[*]}" != "${events[i]-}" ]] || (( ${#leftovers[@]} )); then
    printf 'FAIL %s: expected [%s], received [%s], %d temporary files left\n' \
      "${labels[i]}" "${events[i]-}" "${log[*]}" "${#leftovers[@]}" >&2
    exit 1
  fi
  if [[ "${modes[i]}" == snapshot* && "$(<"$owners")" != 'approvers: [Replacement]' ]]; then
    printf 'FAIL %s: source was not replaced\n' "${labels[i]}" >&2
    exit 1
  fi
  if [[ -v "reports[i]" ]]; then
    if [[ "$(<report)" != "${reports[i]}" ]]; then
      printf 'FAIL %s\nExpected report: %s\nReceived: %s\n' "${labels[i]}" "${reports[i]}" "$(<report)" >&2
      exit 1
    fi
  elif [[ "$expected" == 1 && "${modes[i]}" != closed ]]; then
    read -ra names <<< "$want"
    want=""
    for name in "${names[@]}"; do
      want+="${want:+$'\n'}$owners: approver $name is not a member of $group"
    done
  fi
  # Only the YAML parser's location details vary across releases.
  if [[ "$want" == *': malformed YAML:' && "$output" == "$want "* ]]; then
    output="$want"
  fi
  if [[ "$code" != "$expected" || "$output" != "$want" || -e unexpected ]]; then
    printf 'FAIL %s\nExpected (%s) %s\nReceived (%s) %s\n' \
      "${labels[i]}" "$expected" "$want" "$code" "$output" >&2
    exit 1
  fi
  if [[ "${modes[i]}" == closed ]]; then
    mapfile -t log < stages
    if [[ "${log[*]}" != "${parser_results[i]}" ]]; then
      printf 'FAIL %s: parser stages expected [%s], received [%s]\n' \
        "${labels[i]}" "${parser_results[i]}" "${log[*]}" >&2
      exit 1
    fi
  fi
}

order=("${!labels[@]}")
case "${1-}" in
  --shuffle)
    for ((i=${#order[@]}-1; i>0; i--)); do
      j=$((RANDOM % (i + 1)))
      swap=${order[i]}
      order[i]=${order[j]}
      order[j]=$swap
    done ;;
  '') ;;
  *) echo "Usage: $0 [--shuffle]" >&2; exit 2 ;;
esac

tmp=$(mktemp -d)
tmp=$(realpath -- "$tmp")
mkdir "$tmp/workspace" "$tmp/downloads"
export TMPDIR="$tmp/downloads"
shopt -s nullglob dotglob
trap 'rm -- "$tmp"/workspace/* "$tmp"/outside "$TMPDIR"/*; rmdir -- "$tmp/workspace" "$TMPDIR" "$tmp"' EXIT
cd "$tmp/workspace"
printf '%s\n' "$valid" > ../outside
printf '%s\n' "$valid" > unreadable
chmod 000 unreadable
ln -s -- "$owners" inside
ln -s -- "$owners" "$special"
ln -s ../outside escape
ln -s .. parent
for index in "${order[@]}"; do
  check "$index"
done
printf 'PASS (%d cases)\n' "${#order[@]}"
