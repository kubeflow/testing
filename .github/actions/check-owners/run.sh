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
umask 077

# Only fixed, trusted setup diagnostics reach the runner.
die() {
  printf '::error::%s\n' "$1"
  exit 1
}

(( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )) ||
  die 'Check OWNERS requires Bash 4.4 or newer.'
for tool in bash uname curl sha256sum mktemp chmod realpath stat cat rm date sleep; do
  command -v "$tool" >/dev/null || die "Required command unavailable: $tool"
done
[[ "$(uname -s)" == Linux ]] || die 'Check OWNERS supports Linux only.'
case "$(uname -m)" in
  x86_64)
    arch=amd64
    digest=6e92be74575f4a03255b0aff9f7fcba37071a26c955387d4f62ca21ed4e190e9 ;;
  aarch64)
    arch=arm64
    digest=69d0349df0e6b6bcedc7261d4672c09169505fbbbce277e4a20dcec8ee7580e9 ;;
  *) die 'Unsupported Linux architecture. Expected x86_64 or aarch64.' ;;
esac
[[ "$(realpath -e -- /)" == / && "$(stat -c %F -- /)" == directory &&
   "$(date -u --date=@0 +%s)" == 0 ]] || die 'GNU-compatible realpath, stat and date are required.'

[[ "${GITHUB_ACTION_PATH-}" == /* && "${GITHUB_WORKSPACE-}" == /* &&
   "${RUNNER_TEMP-}" == /* && "$RUNNER_TEMP" != *:* && -n "${GITHUB_OUTPUT-}" ]] ||
  die 'Missing or invalid GitHub Actions runner paths.'
validator="$GITHUB_ACTION_PATH/../../../hack/check-owners/check-owners.sh"
[[ -f "$validator" && -r "$validator" ]] || die 'Testing validator is unavailable.'
source "$GITHUB_ACTION_PATH/report.sh"

private=$(mktemp -d -- "$RUNNER_TEMP/check-owners.XXXXXXXX") ||
  die 'Cannot create private runner directory.'
trap 'rm -rf -- "$private" || die "Cannot clean up private runner directory."' EXIT
trap 'exit 1' HUP INT TERM
export TMPDIR="$private"

# SHA-256 pins from the v4.55.1 checksums and checksums_hashes_order assets.
# Only the release download follows redirects, and only over HTTPS.
url="https://github.com/mikefarah/yq/releases/download/v4.55.1/yq_linux_$arch"
http=$(curl -q --silent --fail --location --max-redirs 5 --proto '=https' \
  --proto-redir '=https' --connect-timeout 5 --max-time 60 --output "$private/yq" \
  --write-out '%{http_code}' "$url" 2>"$private/download.log") ||
  die 'Could not download yq v4.55.1.'
[[ "$http" == 200 ]] || die 'Unexpected HTTP response downloading yq.'
actual=$(sha256sum < "$private/yq") || die 'Could not checksum yq.'
[[ "${actual%% *}" == "$digest" ]] || die 'yq SHA-256 checksum mismatch.'
chmod 700 "$private/yq" || die 'Cannot make verified yq executable.'
version=$("$private/yq" --version 2>"$private/version.log") ||
  die 'Cannot execute verified yq.'
[[ "$version" == 'yq (https://github.com/mikefarah/yq/) version v4.55.1' ]] ||
  die 'Unexpected yq version. Expected v4.55.1.'
unset -f yq
export PATH="$private:$PATH"

cd -- "$GITHUB_WORKSPACE" || die 'Cannot enter the consumer workspace.'
code=0
CHECK_OWNERS_REPORT=1 bash "$validator" "${OWNERS_FILES-}" "${OWNERS_TEAM-}" \
  >"$private/stdout" 2>"$private/stderr" 3>"$private/report" || code=$?

# Buffer trusted annotations until the whole report, including its exit
# record, agrees with the process status. Never replay either raw stream.
if ! consume_report "$code" <"$private/report" >"$private/annotations" 2>"$private/parse.log"; then
  write_outputs invalid 0 0 0 '[]' "$code"
  die 'Unexpected validator failure or incomplete structured report.'
fi
cat -- "$private/annotations"
case "$code" in
  0|1) exit 0 ;;
  2|3) exit "$code" ;;
  *) die 'Unexpected validator exit code.' ;;
esac
