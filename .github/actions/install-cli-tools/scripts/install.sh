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

mode="${1:-install}"

# Normalize optional leading "v" and validate semver to prevent URL/flag injection.
normalize_version() {
  local tool="$1"
  local raw="$2"
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  if [[ -z "${raw}" ]]; then
    echo "::error::Version for '${tool}' must not be empty." >&2
    exit 1
  fi
  if [[ "${raw}" != v* ]]; then
    raw="v${raw}"
  fi
  if [[ ! "${raw}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
    echo "::error::Invalid version '${raw}' for '${tool}'. Expected semantic version (e.g. v1.2.3)." >&2
    exit 1
  fi
  printf '%s' "${raw}"
}

detect_platform() {
  local raw_os raw_arch
  raw_os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  case "${raw_os}" in
    linux | darwin) HOST_OS="${raw_os}" ;;
    *)
      echo "::error::Unsupported operating system: ${raw_os}." >&2
      exit 1
      ;;
  esac

  raw_arch="$(uname -m)"
  case "${raw_arch}" in
    x86_64 | amd64) HOST_ARCH="amd64" ;;
    aarch64 | arm64) HOST_ARCH="arm64" ;;
    *)
      echo "::error::Unsupported CPU architecture: ${raw_arch}." >&2
      exit 1
      ;;
  esac
}

verify_sha256() {
  local expected="$1"
  local file_path="$2"
  if [[ ! "${expected}" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "::error::Invalid SHA-256 checksum '${expected}' for ${file_path}." >&2
    exit 1
  fi
  local actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "${file_path}" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "${file_path}" | awk '{print $1}')"
  else
    echo "::error::Neither sha256sum nor shasum is available for checksum verification." >&2
    exit 1
  fi
  if [[ "$(printf '%s' "${actual}" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "${expected}" | tr '[:upper:]' '[:lower:]')" ]]; then
    echo "::error::SHA-256 mismatch for ${file_path}: expected ${expected}, got ${actual}." >&2
    exit 1
  fi
}

curl_fetch() {
  curl --fail --show-error --silent --location \
    --retry 5 --retry-delay 2 --retry-all-errors \
    "$@"
}

# Parse comma- or newline-separated tool list into deterministic boolean flags.
parse_tools() {
  WANT_KIND="false"
  WANT_KUBECTL="false"
  WANT_HELM="false"
  WANT_KUSTOMIZE="false"

  local raw_tools="${TOOLS:-}"
  local normalized_lines entry count=0
  normalized_lines="$(printf '%s\n' "${raw_tools}" | tr ',' '\n')"

  while IFS= read -r entry || [[ -n "${entry}" ]]; do
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    if [[ -z "${entry}" || "${entry}" == \#* ]]; then
      continue
    fi
    case "${entry}" in
      kind) WANT_KIND="true" ;;
      kubectl) WANT_KUBECTL="true" ;;
      helm) WANT_HELM="true" ;;
      kustomize) WANT_KUSTOMIZE="true" ;;
      *)
        echo "::error::Unsupported tool '${entry}'. Supported tools: kind, kubectl, helm, kustomize." >&2
        exit 1
        ;;
    esac
    count=$((count + 1))
  done <<< "${normalized_lines}"

  if [[ "${count}" -eq 0 ]]; then
    echo "::error::At least one tool must be specified in 'tools'." >&2
    exit 1
  fi
}

resolve_bin_dir() {
  local requested="${INSTALL_DIR:-}"
  local candidate
  if [[ -n "${requested}" ]]; then
    candidate="${requested}"
  elif [[ -n "${RUNNER_TEMP:-}" ]]; then
    candidate="${RUNNER_TEMP}/kubeflow-cli-tools/bin"
  else
    candidate="${TMPDIR:-/tmp}/kubeflow-cli-tools/bin"
  fi
  mkdir -p -- "${candidate}"
  BIN_DIR="$(cd -- "${candidate}" && pwd -P)"
}

write_output() {
  local key="$1"
  local value="$2"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf '%s=%s\n' "${key}" "${value}" >> "${GITHUB_OUTPUT}"
  fi
}

is_installed_version() {
  local tool="$1"
  local version="$2"
  local bin_path="${BIN_DIR}/${tool}"
  if [[ ! -x "${bin_path}" ]]; then
    return 1
  fi
  case "${tool}" in
    kind)
      "${bin_path}" version 2>/dev/null | grep -Fq "kind ${version} "
      ;;
    kubectl)
      "${bin_path}" version --client 2>/dev/null | grep -Fq "Client Version: ${version}"
      ;;
    helm)
      "${bin_path}" version --short 2>/dev/null | grep -Fq "${version}+" ||
        [[ "$("${bin_path}" version --short 2>/dev/null || true)" == "${version}" ]]
      ;;
    kustomize)
      "${bin_path}" version 2>/dev/null | grep -Fq "${version}"
      ;;
    *)
      return 1
      ;;
  esac
}

install_kind() {
  local version="$1"
  local dest="${BIN_DIR}/kind"
  if is_installed_version "kind" "${version}"; then
    echo "kind ${version} already present at ${dest}"
    return 0
  fi
  local asset="kind-${HOST_OS}-${HOST_ARCH}"
  local base_url="https://github.com/kubernetes-sigs/kind/releases/download/${version}"
  local tmp_bin="${WORK_DIR}/${asset}"
  local checksum
  echo "Installing kind ${version} (${HOST_OS}/${HOST_ARCH})..."
  curl_fetch --output "${tmp_bin}" "${base_url}/${asset}"
  checksum="$(curl_fetch "${base_url}/${asset}.sha256sum" | awk '{print $1}')"
  verify_sha256 "${checksum}" "${tmp_bin}"
  chmod +x "${tmp_bin}"
  mv "${tmp_bin}" "${dest}"
  "${dest}" version
}

install_kubectl() {
  local version="$1"
  local dest="${BIN_DIR}/kubectl"
  if is_installed_version "kubectl" "${version}"; then
    echo "kubectl ${version} already present at ${dest}"
    return 0
  fi
  local url="https://dl.k8s.io/release/${version}/bin/${HOST_OS}/${HOST_ARCH}/kubectl"
  local tmp_bin="${WORK_DIR}/kubectl"
  local checksum
  echo "Installing kubectl ${version} (${HOST_OS}/${HOST_ARCH})..."
  curl_fetch --output "${tmp_bin}" "${url}"
  checksum="$(curl_fetch "${url}.sha256" | awk '{print $1}')"
  verify_sha256 "${checksum}" "${tmp_bin}"
  chmod +x "${tmp_bin}"
  mv "${tmp_bin}" "${dest}"
  "${dest}" version --client
}

install_helm() {
  local version="$1"
  local dest="${BIN_DIR}/helm"
  if is_installed_version "helm" "${version}"; then
    echo "helm ${version} already present at ${dest}"
    return 0
  fi
  local archive="helm-${version}-${HOST_OS}-${HOST_ARCH}.tar.gz"
  local url="https://get.helm.sh/${archive}"
  local tmp_archive="${WORK_DIR}/${archive}"
  local extract_dir="${WORK_DIR}/helm-extract"
  local checksum
  echo "Installing helm ${version} (${HOST_OS}/${HOST_ARCH})..."
  curl_fetch --output "${tmp_archive}" "${url}"
  checksum="$(curl_fetch "${url}.sha256sum" | awk '{print $1}')"
  verify_sha256 "${checksum}" "${tmp_archive}"
  mkdir -p "${extract_dir}"
  tar -xzf "${tmp_archive}" -C "${extract_dir}" "${HOST_OS}-${HOST_ARCH}/helm"
  chmod +x "${extract_dir}/${HOST_OS}-${HOST_ARCH}/helm"
  mv "${extract_dir}/${HOST_OS}-${HOST_ARCH}/helm" "${dest}"
  "${dest}" version --short
}

install_kustomize() {
  local version="$1"
  local dest="${BIN_DIR}/kustomize"
  if is_installed_version "kustomize" "${version}"; then
    echo "kustomize ${version} already present at ${dest}"
    return 0
  fi
  local archive="kustomize_${version}_${HOST_OS}_${HOST_ARCH}.tar.gz"
  local base_url="https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2F${version}"
  local tmp_archive="${WORK_DIR}/${archive}"
  local extract_dir="${WORK_DIR}/kustomize-extract"
  local checksum
  echo "Installing kustomize ${version} (${HOST_OS}/${HOST_ARCH})..."
  curl_fetch --output "${tmp_archive}" "${base_url}/${archive}"
  checksum="$(curl_fetch "${base_url}/checksums.txt" | awk -v f="${archive}" '$2 == f {print $1; exit}')"
  verify_sha256 "${checksum}" "${tmp_archive}"
  mkdir -p "${extract_dir}"
  tar -xzf "${tmp_archive}" -C "${extract_dir}" kustomize
  chmod +x "${extract_dir}/kustomize"
  mv "${extract_dir}/kustomize" "${dest}"
  "${dest}" version
}

detect_platform
parse_tools
resolve_bin_dir

enable_cache="${ENABLE_CACHE:-true}"
if [[ "${enable_cache}" != "true" && "${enable_cache}" != "false" ]]; then
  echo "::error::Invalid enable-cache value '${enable_cache}'. Expected 'true' or 'false'." >&2
  exit 1
fi

NORM_KIND_VERSION=""
NORM_KUBECTL_VERSION=""
NORM_HELM_VERSION=""
NORM_KUSTOMIZE_VERSION=""
cache_parts=()

if [[ "${WANT_KIND}" == "true" ]]; then
  NORM_KIND_VERSION="$(normalize_version "kind" "${KIND_VERSION:-}")"
  cache_parts+=("kind-${NORM_KIND_VERSION}")
fi
if [[ "${WANT_KUBECTL}" == "true" ]]; then
  NORM_KUBECTL_VERSION="$(normalize_version "kubectl" "${KUBECTL_VERSION:-}")"
  cache_parts+=("kubectl-${NORM_KUBECTL_VERSION}")
fi
if [[ "${WANT_HELM}" == "true" ]]; then
  NORM_HELM_VERSION="$(normalize_version "helm" "${HELM_VERSION:-}")"
  cache_parts+=("helm-${NORM_HELM_VERSION}")
fi
if [[ "${WANT_KUSTOMIZE}" == "true" ]]; then
  NORM_KUSTOMIZE_VERSION="$(normalize_version "kustomize" "${KUSTOMIZE_VERSION:-}")"
  cache_parts+=("kustomize-${NORM_KUSTOMIZE_VERSION}")
fi

if [[ "${mode}" == "resolve" ]]; then
  cache_suffix="$(IFS=_; echo "${cache_parts[*]}")"
  write_output "bin-dir" "${BIN_DIR}"
  write_output "cache-key" "kubeflow-cli-tools-${HOST_OS}-${HOST_ARCH}-${cache_suffix}"
  exit 0
fi

if [[ "${mode}" != "install" ]]; then
  echo "::error::Unknown mode '${mode}'. Expected 'resolve' or 'install'." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf -- "${WORK_DIR}"' EXIT

kind_path=""
kubectl_path=""
helm_path=""
kustomize_path=""

if [[ "${WANT_KIND}" == "true" ]]; then
  install_kind "${NORM_KIND_VERSION}"
  kind_path="${BIN_DIR}/kind"
fi
if [[ "${WANT_KUBECTL}" == "true" ]]; then
  install_kubectl "${NORM_KUBECTL_VERSION}"
  kubectl_path="${BIN_DIR}/kubectl"
fi
if [[ "${WANT_HELM}" == "true" ]]; then
  install_helm "${NORM_HELM_VERSION}"
  helm_path="${BIN_DIR}/helm"
fi
if [[ "${WANT_KUSTOMIZE}" == "true" ]]; then
  install_kustomize "${NORM_KUSTOMIZE_VERSION}"
  kustomize_path="${BIN_DIR}/kustomize"
fi

if [[ -n "${GITHUB_PATH:-}" ]]; then
  printf '%s\n' "${BIN_DIR}" >> "${GITHUB_PATH}"
fi

write_output "bin-dir" "${BIN_DIR}"
write_output "kind-path" "${kind_path}"
write_output "kubectl-path" "${kubectl_path}"
write_output "helm-path" "${helm_path}"
write_output "kustomize-path" "${kustomize_path}"
