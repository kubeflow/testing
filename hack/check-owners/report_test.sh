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

# Exercise the validator protocol directly, with no action or network.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
export PATH="$root/.tools:$PATH"
tmp=$(mktemp -d "$root/.tools/owners-report.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
mkdir temp
export TMPDIR="$tmp/temp"
cp "$here/testdata/acls.yaml" acl
cp "$here/testdata/block.OWNERS" block
cp "$here/testdata/flow.OWNERS" flow
team=kubeflow-hub-team
strange=$'::warning:: 雪 %25,:"\rkey=value $(false)'
printf 'approvers: [Alice, BOB]\n' > valid
printf 'approvers: [Visitor, visitor, Bob]\n' > "$strange"
printf 'approvers: null\n' > invalid
printf 'orgs: {}\n' > broken

cases=0
check() {
  local label="$1" expected="$2" status=0
  CHECK_OWNERS_REPORT=1 "$here/check-owners.sh" "$3" "$4" "$5" >out 2>err 3>report || status=$?
  shift 5
  printf '%s\0' "$@" > expected
  if [[ "$status" != "$expected" ]] || ! cmp -s expected report || [[ -n "$(ls -A temp)" ]]; then
    echo "FAIL $label (exit $status)" >&2
    exit 1
  fi
  cases=$((cases + 1))
}
check pass 0 valid "$team" acl file valid PASS 2 0 0 end pass 0 1
check repeated 1 $'block\n./block\nflow' "$team" acl \
  file block MISMATCH 3 1 1 Visitor file flow MISMATCH 4 1 3 First Last Visitor end mismatch 1 2
check special 1 "$strange" "$team" acl file "$strange" MISMATCH 2 0 1 Visitor end mismatch 1 1
check mixed 2 $'block\ninvalid\nabsent' "$team" acl file block MISMATCH 3 1 1 Visitor \
  file invalid INVALID '?' '?' '?' file absent INVALID '?' '?' '?' end invalid 2 3
check unknown 2 valid unknown acl file valid BLOCKED 2 0 '?' end invalid 2 1
check blocked 3 $'valid\ninvalid' "$team" broken file valid BLOCKED 2 0 '?' \
  file invalid INVALID '?' '?' '?' end blocked 3 2
check empty 2 '' "$team" acl end invalid 2 0
check config 2 valid '*' acl end invalid 2 0

# The same CLI remains silent on FD 3 unless the caller explicitly opts in.
check human 0 valid "$team" acl file valid PASS 2 0 0 end pass 0 1
unset CHECK_OWNERS_REPORT
"$here/check-owners.sh" valid "$team" acl >normal 2>diagnostics 3>unused
cmp out normal
cmp err diagnostics
[[ ! -s unused ]]
# A missing report destination must never turn a pass into an advisory.
status=0
CHECK_OWNERS_REPORT=1 "$here/check-owners.sh" valid "$team" acl 3>&- >out 2>err || status=$?
[[ "$status" == 2 && -n "$(<err)" && -z "$(ls -A temp)" ]]
cases=$((cases + 1))
printf 'PASS (%d report cases)\n' "$cases"
