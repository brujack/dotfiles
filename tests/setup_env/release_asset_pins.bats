#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  export KIND_VER="1.2.3"
  export YQ_VER="1.2.3"
  export SHELLCHECK_VER="1.2.3"
  export GITLEAKS_VER="1.2.3"
}

@test "_release_asset_url kind amd64" {
  run _release_asset_url kind amd64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/kubernetes-sigs/kind/releases/download/v1.2.3/kind-linux-amd64" ]
}

@test "_release_asset_url kind arm64" {
  run _release_asset_url kind arm64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/kubernetes-sigs/kind/releases/download/v1.2.3/kind-linux-arm64" ]
}

@test "_release_asset_url yq amd64" {
  run _release_asset_url yq amd64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/mikefarah/yq/releases/download/v1.2.3/yq_linux_amd64" ]
}

@test "_release_asset_url yq arm64" {
  run _release_asset_url yq arm64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/mikefarah/yq/releases/download/v1.2.3/yq_linux_arm64" ]
}

@test "_release_asset_url shellcheck amd64 maps to x86_64" {
  run _release_asset_url shellcheck amd64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/koalaman/shellcheck/releases/download/v1.2.3/shellcheck-v1.2.3.linux.x86_64.tar.xz" ]
}

@test "_release_asset_url shellcheck arm64 maps to aarch64" {
  run _release_asset_url shellcheck arm64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/koalaman/shellcheck/releases/download/v1.2.3/shellcheck-v1.2.3.linux.aarch64.tar.xz" ]
}

@test "_release_asset_url gitleaks amd64 maps to linux_x64" {
  run _release_asset_url gitleaks amd64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/gitleaks/gitleaks/releases/download/v1.2.3/gitleaks_1.2.3_linux_x64.tar.gz" ]
}

@test "_release_asset_url gitleaks arm64 maps to linux_arm64" {
  run _release_asset_url gitleaks arm64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/gitleaks/gitleaks/releases/download/v1.2.3/gitleaks_1.2.3_linux_arm64.tar.gz" ]
}

@test "_release_asset_url gitleaks darwin-amd64 maps to darwin_x64" {
  run _release_asset_url gitleaks darwin-amd64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/gitleaks/gitleaks/releases/download/v1.2.3/gitleaks_1.2.3_darwin_x64.tar.gz" ]
}

@test "_release_asset_url gitleaks darwin-arm64 maps to darwin_arm64" {
  run _release_asset_url gitleaks darwin-arm64
  [ "$status" -eq 0 ]
  [ "$output" = "https://github.com/gitleaks/gitleaks/releases/download/v1.2.3/gitleaks_1.2.3_darwin_arm64.tar.gz" ]
}

@test "_release_asset_url refuses darwin tokens for kind, yq and shellcheck" {
  local _t _a
  for _t in kind yq shellcheck; do
    for _a in darwin-amd64 darwin-arm64; do
      run _release_asset_url "${_t}" "${_a}"
      [ "$status" -eq 3 ]
      [ -z "$output" ]
    done
  done
}

@test "_release_asset_url unknown tool returns 2 with no output" {
  run _release_asset_url nosuchtool amd64
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "_release_asset_url unknown arch returns 3 with no output" {
  run _release_asset_url kind riscv64
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}

@test "_release_asset_url empty arch returns 3 with no output" {
  run _release_asset_url shellcheck ""
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}

_set_pins() {
  export KIND_SHA256_AMD64="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  export KIND_SHA256_ARM64="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  export YQ_SHA256_AMD64="cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
  export YQ_SHA256_ARM64="dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  export SHELLCHECK_SHA256_AMD64="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
  export SHELLCHECK_SHA256_ARM64="ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  export GITLEAKS_SHA256_AMD64="1111111111111111111111111111111111111111111111111111111111111111"
  export GITLEAKS_SHA256_ARM64="2222222222222222222222222222222222222222222222222222222222222222"
  export GITLEAKS_SHA256_DARWIN_AMD64="3333333333333333333333333333333333333333333333333333333333333333"
  export GITLEAKS_SHA256_DARWIN_ARM64="4444444444444444444444444444444444444444444444444444444444444444"
}

@test "_release_asset_sha prints variable name and value for every tool/arch" {
  _set_pins
  local _t _a _var _want
  for _t in kind yq shellcheck gitleaks; do
    for _a in amd64 arm64; do
      _var="${_t^^}_SHA256_${_a^^}"
      _want="${!_var}"
      run _release_asset_sha "${_t}" "${_a}"
      [ "$status" -eq 0 ]
      [ "$output" = "${_var} ${_want}" ]
    done
  done
}

@test "_release_asset_sha gitleaks darwin tokens print variable name and value" {
  _set_pins
  run _release_asset_sha gitleaks darwin-amd64
  [ "$status" -eq 0 ]
  [ "$output" = "GITLEAKS_SHA256_DARWIN_AMD64 ${GITLEAKS_SHA256_DARWIN_AMD64}" ]
  run _release_asset_sha gitleaks darwin-arm64
  [ "$status" -eq 0 ]
  [ "$output" = "GITLEAKS_SHA256_DARWIN_ARM64 ${GITLEAKS_SHA256_DARWIN_ARM64}" ]
}

@test "_release_asset_sha refuses darwin tokens for kind, yq and shellcheck" {
  _set_pins
  local _t _a
  for _t in kind yq shellcheck; do
    for _a in darwin-amd64 darwin-arm64; do
      run _release_asset_sha "${_t}" "${_a}"
      [ "$status" -eq 3 ]
      [ -z "$output" ]
    done
  done
}

@test "_release_asset_sha unknown tool returns 2" {
  _set_pins
  run _release_asset_sha nosuchtool amd64
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "_release_asset_sha unknown arch returns 3" {
  _set_pins
  run _release_asset_sha kind riscv64
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}

@test "committed constants define eight 64-hex kind/yq/gitleaks pins (six linux, two darwin) and four _FOR_VER lines" {
  run grep -cE '^(KIND|YQ|GITLEAKS)_SHA256_(AMD64|ARM64|DARWIN_AMD64|DARWIN_ARM64)="[[:xdigit:]]{64}"$' "${REPO_ROOT}/lib/constants.sh"
  [ "$output" -eq 8 ]
  run grep -cE '^(KIND|YQ|SHELLCHECK|GITLEAKS)_SHA256_FOR_VER=' "${REPO_ROOT}/lib/constants.sh"
  [ "$output" -eq 4 ]
}

# Reads the real lib/constants.sh in a clean child shell: setup() overrides the
# *_VER variables with fixtures, which would mask the committed values.
_committed() {
  env -i HOME="${BATS_TEST_TMPDIR}" PATH="${PATH}" bash -c '
    source "$1/lib/constants.sh"; source "$1/lib/helpers.sh"
    printf -v v "%s" "${!2}"; printf "%s" "$v"' _ "${REPO_ROOT}" "$1"
}

@test "committed pins: each of the ten is a real 64-hex digest, not zeros" {
  local zeros v
  zeros="$(printf '0%.0s' {1..64})"
  for name in KIND_SHA256_AMD64 KIND_SHA256_ARM64 YQ_SHA256_AMD64 YQ_SHA256_ARM64 \
    SHELLCHECK_SHA256_AMD64 SHELLCHECK_SHA256_ARM64 GITLEAKS_SHA256_AMD64 GITLEAKS_SHA256_ARM64 \
    GITLEAKS_SHA256_DARWIN_AMD64 GITLEAKS_SHA256_DARWIN_ARM64; do
    v="$(_committed "${name}")"
    _sha256_pin_ok "${v}" || { printf '%s=%s\n' "${name}" "${v}" >&2; return 1; }
    [ "${v}" != "${zeros}" ] || { printf '%s is zeros\n' "${name}" >&2; return 1; }
  done
}

@test "committed pins: _FOR_VER equals *_VER and *_VER is non-empty" {
  local a b
  a="$(_committed KIND_VER)"; b="$(_committed KIND_SHA256_FOR_VER)"
  [ -n "${a}" ]; [ "${a}" = "${b}" ]
  a="$(_committed YQ_VER)"; b="$(_committed YQ_SHA256_FOR_VER)"
  [ -n "${a}" ]; [ "${a}" = "${b}" ]
  a="$(_committed SHELLCHECK_VER)"; b="$(_committed SHELLCHECK_SHA256_FOR_VER)"
  [ -n "${a}" ]; [ "${a}" = "${b}" ]
  a="$(_committed GITLEAKS_VER)"; b="$(_committed GITLEAKS_SHA256_FOR_VER)"
  [ -n "${a}" ]; [ "${a}" = "${b}" ]
}
