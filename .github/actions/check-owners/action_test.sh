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

# Exercise the actual composite step offline, with a separate consumer tree.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../../.." && pwd)
export fixture="$root/.tools/yq"
export LC_ALL=C
[[ "$("$fixture" --version)" == 'yq (https://github.com/mikefarah/yq/) version v4.55.1' ]]
tmp=$(mktemp -d "$root/.tools/owners-action.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
export work="$tmp" GITHUB_WORKSPACE="$tmp/consumer repo" RUNNER_TEMP="$tmp/runner temp"
export GITHUB_ACTION_PATH="$tmp/testing repo/.github/actions/check-owners"
export GITHUB_OUTPUT="$tmp/outputs" TMPDIR="$tmp"
helper="$tmp/testing repo/hack/check-owners/check-owners.sh"
mkdir -p "$GITHUB_ACTION_PATH" "$GITHUB_WORKSPACE/.tools" "$RUNNER_TEMP" \
  "$(dirname "$helper")" "$tmp/bin" "$tmp/unrelated"
cp "$here"/{run.sh,report.sh,action.yml} "$GITHUB_ACTION_PATH/"
cp "$root/hack/check-owners/check-owners.sh" "$helper"
cp "$root/hack/check-owners/testdata/acls.yaml" "$tmp/acl"
cd "$tmp/unrelated"
echo 'approvers: [WrongCheckout]' > OWNERS
echo 'approvers: [Alice]' > "$GITHUB_WORKSPACE/OWNERS"
echo 'approvers: [Guest, guest, Alice]' > "$GITHUB_WORKSPACE/second file"
echo 'approvers: [Guest, Other]' > "$GITHUB_WORKSPACE/third"
echo 'approvers: null' > "$GITHUB_WORKSPACE/bad"
echo 'approvers: [Bob]' > "$GITHUB_WORKSPACE/bob"
danger=$'::warning::雪%,: "q"\\\r::error::$(touch surprise)'
echo 'approvers: [Guest]' > "$GITHUB_WORKSPACE/$danger"
cat > "$GITHUB_WORKSPACE/.tools/yq" <<'EOF'
#!/bin/bash
touch "$work/untrusted"
echo 'yq (https://github.com/mikefarah/yq/) version v4.0.0'
EOF
chmod +x "$GITHUB_WORKSPACE/.tools/yq"

# A minimal tool path deliberately contains no installed yq or real curl.
for tool in bash mktemp sha256sum cat stat chmod realpath date rm cp touch; do
  ln -s "$(type -P "$tool")" "$tmp/bin/$tool"
done
printf '#!/bin/bash\nexit 88\n' > "$tmp/bin/sleep"
cat > "$tmp/bin/uname" <<'EOF'
#!/bin/bash
case "$1" in
  -s) echo "$os" ;;
  -m) echo "$machine" ;;
  *) exit 90 ;;
esac
EOF
cat > "$tmp/bin/curl" <<'EOF'
#!/bin/bash
set -eu
if [[ "$4" == --location ]]; then
  [[ $# == 19 && "${*:1:15}" == '-q --silent --fail --location --max-redirs 5 --proto =https --proto-redir =https --connect-timeout 5 --max-time 60 --output' ]]
  [[ "${17}" == --write-out && "${18}" == '%{http_code}' ]]
  [[ "${19}" == "https://github.com/mikefarah/yq/releases/download/v4.55.1/yq_linux_$asset" ]]
  [[ "${16}" == "$TMPDIR/yq" && "$TMPDIR" == "$RUNNER_TEMP"/check-owners.* && "$(stat -c %a "$TMPDIR")" == 700 ]]
  echo release >> "$work/events"
  case "$scenario" in
    download) echo '::error::private-download' >&2; exit 28 ;;
    corrupt|version) cp "$work/wrong" "$TMPDIR/yq" ;;
    *) cp "$fixture" "$TMPDIR/yq" ;;
  esac
  echo 200
else
  [[ $# == 15 && "$PWD" == "$GITHUB_WORKSPACE" && "$4" == '=https' ]]
  [[ "${15}" == 'https://raw.githubusercontent.com/kubeflow/internal-acls/master/github-orgs/kubeflow/org.yaml' ]]
  [[ "$(command -v yq)" == "$TMPDIR/yq" && "$(stat -c %a "$TMPDIR/yq")" == 700 ]]
  [[ "${10}" == "$TMPDIR/"*/acl && "${12}" == "$TMPDIR/"*/headers ]]
  echo acl >> "$work/events"
  if [[ "$scenario" == blocked ]]; then
    echo '::warning::private-acl' > "${10}"
    echo 403
  else
    cp "$work/acl" "${10}"
    echo 200
  fi
fi
EOF
chmod +x "$tmp/bin"/{uname,curl,sleep}
cat > "$tmp/wrong" <<'EOF'
#!/bin/bash
touch "$work/executed"
echo 'yq (https://github.com/mikefarah/yq/) version v4.55.10'
EOF

metadata="$GITHUB_ACTION_PATH/action.yml"
"$fixture" -e '.runs.using == "composite" and (.runs.steps | length == 1) and
  .runs.steps[0].shell == "bash" and .runs.steps[0].id == "validate" and
  .inputs.owners-file.required and .inputs.team.required and
  (.inputs | length == 2) and (.outputs | length == 6) and
  (.runs.steps[0] | has("continue-on-error") | not)' "$metadata" >/dev/null
[[ "$("$fixture" '.runs.steps[0].env.OWNERS_FILES' "$metadata")" == '${{ inputs.owners-file }}' ]]
[[ "$("$fixture" '.runs.steps[0].env.OWNERS_TEAM' "$metadata")" == '${{ inputs.team }}' ]]
for key in result files-checked files-with-mismatches missing-count missing-approvers validator-exit-code; do
  [[ "$(KEY="$key" "$fixture" '.outputs[strenv(KEY)].value' "$metadata")" == '${{ steps.validate.outputs.'"$key"' }}' ]]
done
step=$("$fixture" '.runs.steps[0].run' "$metadata")
[[ "$step" == 'bash "$GITHUB_ACTION_PATH/run.sh"' ]]

export machine os=Linux asset scenario=normal OWNERS_TEAM=kubeflow-hub-team
machine=$(uname -m)
case "$machine" in
  x86_64) asset=amd64 ;;
  aarch64) asset=arm64 ;;
  *) echo 'Requires a native Linux yq release fixture.' >&2; exit 1 ;;
esac

cases=0
set -E
trap 'echo "FAIL: ${label-metadata} at line $LINENO" >&2' ERR
run_case() {
  label="$1"
  local expected="$2" calls="$4" status=0
  : > "$GITHUB_OUTPUT"
  : > "$tmp/events"
  PATH="$tmp/bin" OWNERS_FILES="$3" bash -e -o pipefail -c "$step" \
    >"$tmp/log" 2>"$tmp/errors" || status=$?
  [[ "$status" == "$expected" && "$(<"$tmp/events")" == "$calls" ]]
  [[ ! -s "$tmp/errors" && ! -e "$tmp/untrusted" && ! -e "$GITHUB_WORKSPACE/surprise" ]]
  [[ -z "$(ls -A "$RUNNER_TEMP")" ]]
  ! grep -Eq 'private-|active=|^::(warning|error)::synthetic' "$tmp/log" || return 1
  cases=$((cases + 1))
}

outputs() {
  printf 'result=%s\nfiles-checked=%s\nfiles-with-mismatches=%s\nmissing-count=%s\nmissing-approvers=%s\nvalidator-exit-code=%s\n' \
    "$@" > "$tmp/expected"
  cmp "$tmp/expected" "$GITHUB_OUTPUT"
}
error_contains() {
  grep -Fq "::error::$1" "$tmp/log"
}
both=$'release\nacl'
run_case 'no preinstalled yq and wrong inherited directory' 0 OWNERS "$both"
outputs pass 1 0 0 '[]' 0
[[ ! -s "$tmp/log" ]]
ln -s "$GITHUB_WORKSPACE/.tools/yq" "$tmp/bin/yq"
run_case 'ignore wrong preinstalled yq and deduplicate' 0 $'OWNERS\r\n./OWNERS\nbob' "$both"
outputs pass 2 0 0 '[]' 0
run_case 'advisory, spaces and repeated usernames across files' 0 $'OWNERS\nsecond file\nthird' "$both"
outputs mismatch 3 2 3 '[{"file":"second file","approvers":["Guest"]},{"file":"third","approvers":["Guest","Other"]}]' 1
printf '::warning file=second file::Missing from kubeflow-hub-team: Guest\n::warning file=third::Missing from kubeflow-hub-team: Guest, Other\n' > "$tmp/expected"
cmp "$tmp/expected" "$tmp/log"
OWNERS_TEAM=other-team run_case 'explicit different team' 0 bob "$both"
outputs mismatch 1 1 1 '[{"file":"bob","approvers":["Bob"]}]' 1
run_case 'invalid file outranks advisory' 2 $'bad\nsecond file' "$both"
outputs invalid 2 1 1 '[{"file":"second file","approvers":["Guest"]}]' 2
grep -Fxq '::error file=bad::Invalid or unreadable OWNERS file.' "$tmp/log"
scenario=blocked run_case 'ACL failure' 3 OWNERS "$both"
outputs blocked 1 0 0 '[]' 3
error_contains 'Could not retrieve'
for value in '' $'\n\t\n'; do
  run_case 'empty paths' 2 "$value" release
  outputs invalid 0 0 0 '[]' 2
  error_contains 'Invalid check-owners'
done
unset OWNERS_TEAM
run_case 'missing team' 2 OWNERS release
outputs invalid 0 0 0 '[]' 2
export OWNERS_TEAM=kubeflow-hub-team
OWNERS_TEAM=unknown run_case 'unknown team' 2 OWNERS "$both"
outputs invalid 1 0 0 '[]' 2
error_contains 'Invalid check-owners'
OWNERS_TEAM=$'bad\n::error::synthetic' run_case 'team injection' 2 OWNERS release
outputs invalid 0 0 0 '[]' 2
run_case 'untrusted filename' 0 "$danger" "$both"
[[ "$(<"$tmp/log")" == '::warning file=%3A%3Awarning%3A%3A雪%25%2C%3A "q"\%0D%3A%3Aerror%3A%3A$(touch surprise)::Missing from kubeflow-hub-team: Guest' ]]
[[ "$(wc -l < "$GITHUB_OUTPUT")" == 6 ]]
sed -n 's/^missing-approvers=//p' "$GITHUB_OUTPUT" |
  EXPECTED="$danger" "$fixture" -p=json -e '.[0].file == strenv(EXPECTED) and .[0].approvers[0] == "Guest"' >/dev/null

# Keep values that resemble YAML scalars as strings. The same user may
# appear in distinct files and must retain each file's original spelling.
printf 'approvers: ["001", "true", "Null", gUeSt]\n' > "$GITHUB_WORKSPACE/scalars"
run_case 'string names across files' 0 $'scalars\nsecond file' "$both"
outputs mismatch 2 2 5 '[{"file":"scalars","approvers":["001","true","Null","gUeSt"]},{"file":"second file","approvers":["Guest"]}]' 1
scenario=blocked run_case 'invalid file combined with ACL failure' 3 $'bad\nOWNERS' "$both"
outputs blocked 2 0 0 '[]' 3
grep -Fxq '::error file=bad::Invalid or unreadable OWNERS file.' "$tmp/log"
error_contains 'Could not retrieve'
run_case 'invalid file alone' 2 bad "$both"
outputs invalid 1 0 0 '[]' 2
grep -Fxq '::error file=bad::Invalid or unreadable OWNERS file.' "$tmp/log"
OWNERS_TEAM=unknown run_case 'unknown team with invalid file' 2 $'bad\nOWNERS' "$both"
outputs invalid 2 0 0 '[]' 2
error_contains 'Invalid check-owners'
scenario=blocked run_case 'all files invalid during ACL failure' 3 bad "$both"
outputs blocked 1 0 0 '[]' 3
error_contains 'Could not retrieve'

# Catch a return to aggregate environment transfer even on systems with
# a higher per-string limit. Keep the real, pinned JSON serializer.
source "$here/report.sh"
label='streamed usernames'
(
  cd "$GITHUB_WORKSPACE"
  yq() {
    [[ ! -v MISSING_NAMES ]] || { echo 'aggregate MISSING_NAMES' >&2; return 1; }
    "$fixture" "$@"
  }
  : > "$GITHUB_OUTPUT"
  printf '%s\0' file third MISMATCH 2 0 2 Guest Other end mismatch 1 1 > "$tmp/record"
  consume_report 1 < "$tmp/record" > "$tmp/buffer"
  outputs mismatch 1 1 2 '[{"file":"third","approvers":["Guest","Other"]}]' 1
)

# 3,300 names of 39 bytes plus delimiters exceed the Linux per-string
# exec limit on 4 KiB pages. Compare every name in order, including case.
printf 'User%035d\n' {1..3300} > "$tmp/names"
label='3300 missing approvers'
{ echo 'approvers:'; sed 's/^/  - /' "$tmp/names"; } > "$GITHUB_WORKSPACE/large"
cp "$tmp/acl" "$GITHUB_WORKSPACE/local-acl"
(
  cd "$GITHUB_WORKSPACE"
  status=0
  PATH="$root/.tools:$PATH" bash "$helper" large "$OWNERS_TEAM" local-acl >summary 2>diagnostics || status=$?
  [[ "$status" == 1 && "$(<summary)" == 'large: MISMATCH active=3300 excluded=0 missing=3300' ]]
)
run_case '3300 missing approvers' 0 large "$both"
[[ "$(wc -l < "$GITHUB_OUTPUT")" == 6 && "$(wc -l < "$tmp/log")" == 1 ]]
grep -q '^::warning file=large::Missing from kubeflow-hub-team: User' "$tmp/log"
sed 's/^missing-approvers=.*/missing-approvers=/' "$GITHUB_OUTPUT" > "$tmp/scalars"
GITHUB_OUTPUT="$tmp/scalars" outputs mismatch 1 1 3300 '' 1
sed -n 's/^missing-approvers=//p' "$GITHUB_OUTPUT" |
  "$fixture" -p=json -e 'select(length == 1 and .[0].file == "large") | .[0].approvers |
    select(kind == "seq" and length == 3300 and all_c(tag == "!!str")) | .[]' \
    > "$tmp/parsed"
cmp "$tmp/names" "$tmp/parsed"

os=Darwin run_case 'unsupported OS' 1 OWNERS ''
error_contains 'Check OWNERS supports Linux only'
machine=riscv64 run_case 'unsupported CPU' 1 OWNERS ''
error_contains 'Unsupported Linux architecture'
scenario=download run_case 'release transfer failed' 1 OWNERS release
error_contains 'Could not download'
scenario=corrupt run_case 'incorrect checksum' 1 OWNERS release
error_contains 'yq SHA-256 checksum mismatch'
[[ ! -e "$tmp/executed" ]]
# Cross-check the other asset selection. The native binary must fail its pin.
if [[ "$machine" == x86_64 ]]; then
  machine=aarch64 asset=arm64 run_case 'cross-architecture digest' 1 OWNERS release
else
  machine=x86_64 asset=amd64 run_case 'cross-architecture digest' 1 OWNERS release
fi
error_contains 'yq SHA-256 checksum mismatch'
# Change only the disposable checkout to exercise the post-hash version check.
pin=$(sha256sum < "$tmp/wrong")
sed -E "s/digest=[0-9a-f]{64}/digest=${pin%% *}/" "$here/run.sh" > "$GITHUB_ACTION_PATH/run.sh"
scenario=version run_case 'exact version required' 1 OWNERS release
error_contains 'Unexpected yq version'
[[ -e "$tmp/executed" ]]
cp "$here/run.sh" "$GITHUB_ACTION_PATH/run.sh"

# A single path cannot contain LF in the CLI. Inject it directly into a
# synthetic record to test serialization independently of list splitting.
cat > "$helper" <<'EOF'
#!/bin/bash
echo '::warning::synthetic private-stdout'
echo '::error::synthetic private-stderr' >&2
case "$scenario" in
  fixture) cat "$work/record" >&3; exit "$record_code" ;;
  multiline)
    printf '%s\0' file $'a\nextra=1\r::error::%0A' MISMATCH 1 0 1 Guest end mismatch 1 1 >&3
    exit 1 ;;
  truncated) printf '%s\0' file bad MISMATCH 1 0 1 Guest >&3; exit 1 ;;
  contradictory) printf '%s\0' end pass 0 0 >&3; exit 1 ;;
  no-mismatch) printf '%s\0' file valid PASS 1 0 0 end mismatch 1 1 >&3; exit 1 ;;
  bad-name) printf '%s\0' file bad MISMATCH 1 0 1 $'Guest\nextra=1' end mismatch 1 1 >&3; exit 1 ;;
  unexpected) exit 41 ;;
  signal) kill -TERM "$PPID" ;;
esac
EOF
scenario=multiline run_case 'multiline records and raw stream isolation' 0 OWNERS release
outputs mismatch 1 1 1 '[{"file":"a\nextra=1\r::error::%0A","approvers":["Guest"]}]' 1
[[ "$(<"$tmp/log")" == '::warning file=a%0Aextra=1%0D%3A%3Aerror%3A%3A%250A::Missing from kubeflow-hub-team: Guest' ]]
for scenario in truncated contradictory no-mismatch bad-name unexpected; do
  run_case "$scenario" 1 OWNERS release
  code=1
  if [[ "$scenario" == unexpected ]]; then code=41; fi
  outputs invalid 0 0 0 '[]' "$code"
  [[ "$(<"$tmp/log")" == '::error::Unexpected validator failure or incomplete structured report.' ]]
done
scenario=signal run_case 'handled termination' 1 OWNERS release

# Exercise the private parser first to prove the exact rejection stage.
# Then check the whole action discards buffered annotations and outputs.
reject_record() {
  label=$1
  local reason=$2 code=$3
  shift 3
  printf '%s\0' "$@" > "$tmp/record"
  : > "$GITHUB_OUTPUT"
  if (cd "$GITHUB_WORKSPACE" && PATH="$root/.tools:$PATH" consume_report "$code") \
      < "$tmp/record" > "$tmp/buffer" 2> "$tmp/reason"; then
    echo "FAIL: $label accepted" >&2
    exit 1
  fi
  [[ "$(<"$tmp/reason")" == "$reason" && ! -s "$GITHUB_OUTPUT" ]]
  record_code=$code scenario=fixture run_case "$label" 1 OWNERS release
  outputs invalid 0 0 0 '[]' "$code"
  [[ "$(<"$tmp/log")" == '::error::Unexpected validator failure or incomplete structured report.' ]]
}
pass=(file OWNERS PASS 1 0 0)
blocked=(file bob BLOCKED 1 0 '?')
invalid=(file bad INVALID '?' '?' '?')
ln -s OWNERS "$GITHUB_WORKSPACE/link"
for alias in OWNERS ./OWNERS .tools/../OWNERS link; do
  reject_record "duplicate $alias" 'duplicate file' 1 \
    "${pass[@]}" file "$alias" MISMATCH 1 0 1 Guest end mismatch 1 2
done
reject_record 'case duplicate' 'duplicate missing name' 1 file a MISMATCH 2 0 2 Guest guest end mismatch 1 1
reject_record 'reverse case duplicate' 'duplicate missing name' 1 file a MISMATCH 2 0 2 guest Guest end mismatch 1 1
reject_record 'wraparound' 'invalid count' 1 file a MISMATCH 1 0 18446744073709551617 Guest end mismatch 1 1
reject_record 'above max' 'invalid count' 0 file a PASS 9223372036854775808 0 0 end pass 0 1
reject_record 'excluded overflow' 'invalid count' 0 file a PASS 1 18446744073709551616 0 end pass 0 1
for value in 01 -1 +1 1+1; do
  reject_record "noncanonical $value" 'invalid count' 0 file a PASS "$value" 0 0 end pass 0 1
done
reject_record 'excluded exceeds active' 'impossible counts' 0 file a PASS 1 2 0 end pass 0 1
reject_record 'missing exceeds applicable' 'impossible counts' 1 file a MISMATCH 1 1 1 Guest end mismatch 1 1
reject_record 'missing name truncated' 'invalid missing name' 1 file a MISMATCH 2 0 2 Guest
reject_record 'total overflow' 'impossible counts' 1 file a MISMATCH 1 0 1 Guest \
  file b MISMATCH 9223372036854775807 0 9223372036854775807 end mismatch 1 2
reject_record 'wrong number of files' 'file count disagreement' 0 "${pass[@]}" end pass 0 2
reject_record 'footer overflow' 'file count disagreement' 0 "${pass[@]}" end pass 0 18446744073709551617
reject_record 'wrong process code' 'exit disagreement' 1 "${pass[@]}" end pass 0 1
reject_record 'no discrepancy' 'inconsistent outcome' 1 "${pass[@]}" end mismatch 1 1
reject_record 'pass as blocked' 'inconsistent outcome' 3 "${pass[@]}" end blocked 3 1
reject_record 'pass as invalid' 'inconsistent outcome' 2 "${pass[@]}" end invalid 2 1
reject_record 'blocked as pass' 'inconsistent outcome' 0 "${blocked[@]}" end pass 0 1
reject_record 'invalid as pass' 'inconsistent outcome' 0 "${invalid[@]}" end pass 0 1
reject_record 'inconsistent ACL' 'inconsistent outcome' 2 "${pass[@]}" "${blocked[@]}" end invalid 2 2
reject_record 'wrong classification' 'inconsistent outcome' 1 file a MISMATCH 1 0 1 Guest end pass 1 1

printf '%s\0' file OWNERS MISMATCH 9223372036854775807 9223372036854775806 1 Guest end mismatch 1 1 > "$tmp/record"
record_code=1 scenario=fixture run_case 'maximum count' 0 OWNERS release
outputs mismatch 1 1 1 '[{"file":"OWNERS","approvers":["Guest"]}]' 1
printf '%s\0' end blocked 3 0 > "$tmp/record"
record_code=3 scenario=fixture run_case 'early ACL setup failure' 3 OWNERS release
outputs blocked 0 0 0 '[]' 3
error_contains 'Could not retrieve'

[[ "$(escape_message $'%,:\r\n::warning::')" == '%25,:%0D%0A::warning::' ]]
[[ "$(escape_property $'%,:\r\n::error::')" == '%25%2C%3A%0D%0A%3A%3Aerror%3A%3A' ]]
: > "$GITHUB_OUTPUT"
if write_outputs pass 0 0 0 $'[]\nextra=1' 0; then exit 1; fi
[[ ! -s "$GITHUB_OUTPUT" ]]
printf 'PASS (%d composite step cases, metadata and escaping checks)\n' "$cases"
