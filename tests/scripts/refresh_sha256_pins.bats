#!/usr/bin/env bats
#
# Tests for scripts/refresh-sha256-pins.sh. The script runs as its own process
# against a COPY of lib/constants.sh and talks to a one-shot local listener
# standing in for the GitHub releases API, so no test reads the real constants
# file for writing or reaches the network. The listener serves one request per
# start, so every case makes at most one API call.

bats_require_minimum_version 1.5.0

DA="1111111111111111111111111111111111111111111111111111111111111111"
DB="2222222222222222222222222222222222222222222222222222222222222222"
DC="4444444444444444444444444444444444444444444444444444444444444444"
DD="5555555555555555555555555555555555555555555555555555555555555555"
OLD="3333333333333333333333333333333333333333333333333333333333333333"

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  SCRIPT="${REPO_ROOT}/scripts/refresh-sha256-pins.sh"
  source "${REPO_ROOT}/tests/helpers/http_listener.bash"
  C="${BATS_TEST_TMPDIR}/constants.sh"
  # Explicit starting state, independent of the real file's committed pins.
  sed -E -e 's/^(KIND|YQ|SHELLCHECK)_VER=.*/\1_VER="1.2.3"/' \
    -e 's/^(KIND|YQ|SHELLCHECK)_SHA256_FOR_VER=.*/\1_SHA256_FOR_VER=""/' \
    -e 's/^((KIND|YQ)_SHA256_(AMD64|ARM64))=.*/\1="'"$(printf '0%.0s' {1..64})"'"/' \
    "${REPO_ROOT}/lib/constants.sh" >"${C}"
  [ "$(grep -cE '^(KIND|YQ|SHELLCHECK)_SHA256_FOR_VER=""$' "${C}")" -eq 3 ]
  [ "$(grep -cE '^(KIND|YQ)_SHA256_(AMD64|ARM64)="0{64}"$' "${C}")" -eq 4 ]
  export GITHUB_TOKEN=""
  unset _REFRESH_ASSET_URL HTTP_LISTENER_STATUS
  export HTTP_LISTENER_BODY_FILE="${BATS_TEST_TMPDIR}/release.json"
  _release_json kind-linux-amd64 "sha256:${DA}" kind-linux-arm64 "sha256:${DB}"
}

teardown() {
  stop_http_listener
}

# _release_json <name> <digest> [<name> <digest>...] -- "-" omits the digest field.
_release_json() {
  python3 -I - "${HTTP_LISTENER_BODY_FILE}" "$@" <<'PY'
import json, sys
out, rest = sys.argv[1], sys.argv[2:]
assets = []
for name, digest in zip(rest[0::2], rest[1::2]):
    a = {"name": name}
    if digest != "-":
        a["digest"] = digest
    assets.append(a)
json.dump({"assets": assets}, open(out, "w"))
PY
}

_listen() {
  start_http_listener "${BATS_TEST_TMPDIR}"
  export _GITHUB_API="${HTTP_LISTENER_URL}"
}

_val() { # <VAR> -- value of VAR="..." in the constants copy
  sed -n "s/^$1=\"\(.*\)\"\$/\1/p" "${C}"
}

_snapshot() { cp -p "${C}" "${BATS_TEST_TMPDIR}/before"; }
_unchanged() { cmp "${C}" "${BATS_TEST_TMPDIR}/before"; }

@test "stale tool: writes both arch digests and _FOR_VER to the right variables" {
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  [ "$(_val KIND_SHA256_AMD64)" = "${DA}" ]
  [ "$(_val KIND_SHA256_ARM64)" = "${DB}" ]
  [ "$(_val KIND_SHA256_FOR_VER)" = "1.2.3" ]
  [[ "$output" == *"querying https://github.com/kubernetes-sigs/kind/releases/download/v1.2.3/kind-linux-amd64"* ]]
  [[ "$output" == *"querying https://github.com/kubernetes-sigs/kind/releases/download/v1.2.3/kind-linux-arm64"* ]]
  [[ "$output" == *"KIND_SHA256_AMD64 "*" -> ${DA}"* ]]
  [[ "$output" == *"KIND_SHA256_FOR_VER  -> 1.2.3"* ]]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/kubernetes-sigs/kind/releases/tags/v1.2.3" ]
}

@test "write leaves the other lines of the file untouched and keeps the mode" {
  _listen
  chmod 640 "${C}"
  cp -p "${C}" "${BATS_TEST_TMPDIR}/before"
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  [ "$(diff "${BATS_TEST_TMPDIR}/before" "${C}" | grep -c '^>')" -eq 3 ]
  [ "$(stat -c %a "${C}" 2>/dev/null || stat -f %Lp "${C}")" = 640 ]
  run ! compgen -G "${BATS_TEST_TMPDIR}/.refresh-pins.*" >/dev/null
}

@test "a second run is a no-op: pins up to date, no request, file unchanged" {
  sed -i.bak 's/^YQ_SHA256_FOR_VER=.*/YQ_SHA256_FOR_VER="1.2.3"/; s/^SHELLCHECK_SHA256_FOR_VER=.*/SHELLCHECK_SHA256_FOR_VER="1.2.3"/' "${C}"
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  _snapshot
  rm -f "${HTTP_LISTENER_PATHS}"
  run "${SCRIPT}" --constants "${C}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pins up to date"* ]]
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
  _unchanged
}

@test "default selects only the stale tool" {
  sed -i.bak 's/^YQ_SHA256_FOR_VER=.*/YQ_SHA256_FOR_VER="1.2.3"/; s/^SHELLCHECK_SHA256_FOR_VER=.*/SHELLCHECK_SHA256_FOR_VER="1.2.3"/' "${C}"
  _listen
  run "${SCRIPT}" --constants "${C}"
  [ "$status" -eq 0 ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/kubernetes-sigs/kind/releases/tags/v1.2.3" ]
  [[ "$output" != *"mikefarah"* ]]
  [[ "$output" != *"koalaman"* ]]
}

@test "yq and shellcheck URLs and asset names are looked up" {
  _release_json yq_linux_amd64 "sha256:${DA}" yq_linux_arm64 "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" yq
  [ "$status" -eq 0 ]
  [ "$(_val YQ_SHA256_AMD64)" = "${DA}" ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/mikefarah/yq/releases/tags/v1.2.3" ]
}

@test "shellcheck resolves its tar.xz asset names per arch" {
  _release_json shellcheck-v1.2.3.linux.x86_64.tar.xz "sha256:${DA}" shellcheck-v1.2.3.linux.aarch64.tar.xz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" shellcheck
  [ "$status" -eq 0 ]
  [ "$(_val SHELLCHECK_SHA256_AMD64)" = "${DA}" ]
  [ "$(_val SHELLCHECK_SHA256_ARM64)" = "${DB}" ]
}

@test "changed digest at an unchanged version is refused and writes nothing" {
  sed -i.bak "s/^KIND_SHA256_FOR_VER=.*/KIND_SHA256_FOR_VER=\"1.2.3\"/; s/^KIND_SHA256_AMD64=.*/KIND_SHA256_AMD64=\"${OLD}\"/" "${C}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: amd64 asset changed at unchanged version 1.2.3: pin ${OLD}, API ${DA}"* ]]
  _unchanged
}

@test "--accept-changed lets a changed digest at an unchanged version through" {
  sed -i.bak "s/^KIND_SHA256_FOR_VER=.*/KIND_SHA256_FOR_VER=\"1.2.3\"/; s/^KIND_SHA256_AMD64=.*/KIND_SHA256_AMD64=\"${OLD}\"/" "${C}"
  _listen
  run "${SCRIPT}" --constants "${C}" --accept-changed kind
  [ "$status" -eq 0 ]
  [ "$(_val KIND_SHA256_AMD64)" = "${DA}" ]
}

@test "an unchanged digest at an unchanged version is not a refusal" {
  sed -i.bak "s/^KIND_SHA256_FOR_VER=.*/KIND_SHA256_FOR_VER=\"1.2.3\"/; s/^KIND_SHA256_AMD64=.*/KIND_SHA256_AMD64=\"${DA}\"/; s/^KIND_SHA256_ARM64=.*/KIND_SHA256_ARM64=\"${DB}\"/" "${C}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  _unchanged
}

@test "missing pin line: names the variable, never appends, no request" {
  sed -i.bak '/^KIND_SHA256_ARM64=/d' "${C}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: KIND_SHA256_ARM64 line missing in ${C}; add it, then re-run"* ]]
  _unchanged
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
}

@test "empty *_VER is refused before any request" {
  sed -i.bak 's/^KIND_VER=.*/KIND_VER=""/' "${C}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: KIND_VER is empty in ${C}"* ]]
  _unchanged
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
}

@test "a URL that is not a GitHub release asset is refused" {
  _snapshot
  _listen
  _REFRESH_ASSET_URL="https://example.invalid/x" run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: https://example.invalid/x is not a GitHub release asset URL"* ]]
  _unchanged
}

@test "the URL override is ignored outside bats" {
  _listen
  run env -u BATS_TEST_TMPDIR _REFRESH_ASSET_URL="https://example.invalid/x" "${SCRIPT}" --constants "${C}" kind
  [[ "$output" != *"example.invalid"* ]]
  [[ "$output" == *"querying https://github.com/kubernetes-sigs/kind/"* ]]
}

@test "asset with no digest field is refused" {
  _release_json kind-linux-amd64 - kind-linux-arm64 "sha256:${DB}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: amd64: no usable sha256 digest for kind-linux-amd64 (got '')"* ]]
  _unchanged
}

@test "asset missing from the release is refused" {
  _release_json other-asset "sha256:${DA}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"no usable sha256 digest for kind-linux-amd64"* ]]
  _unchanged
}

@test "a non-sha256 digest is refused" {
  _release_json kind-linux-amd64 "md5:${DA}" kind-linux-arm64 "sha256:${DB}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"(got 'md5:${DA}')"* ]]
  _unchanged
}

@test "a sha256 digest that is not 64 hex is refused" {
  _release_json kind-linux-amd64 "sha256:abc" kind-linux-arm64 "sha256:${DB}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"(got 'sha256:abc')"* ]]
  _unchanged
}

@test "a body that is not JSON is refused as no usable digest" {
  printf 'not json' >"${HTTP_LISTENER_BODY_FILE}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"no usable sha256 digest"* ]]
  _unchanged
}

@test "API 403 names the status, the URL and the token hint" {
  export HTTP_LISTENER_STATUS=403
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: GitHub API returned 403 for ${HTTP_LISTENER_URL}/repos/kubernetes-sigs/kind/releases/tags/v1.2.3"* ]]
  [[ "$output" == *"set GITHUB_TOKEN (unauthenticated: 60 requests/hour)"* ]]
  _unchanged
}

@test "API 404 carries no token hint" {
  export HTTP_LISTENER_STATUS=404
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"GitHub API returned 404"* ]]
  [[ "$output" != *"GITHUB_TOKEN"* ]]
  _unchanged
}

@test "GITHUB_TOKEN is sent as a bearer header, not on argv" {
  export GITHUB_TOKEN="tok-abc123"
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  grep -q 'Authorization: Bearer tok-abc123' "${HTTP_LISTENER_HEADERS}"
}

@test "no GITHUB_TOKEN sends no Authorization header" {
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  run ! grep -qi '^Authorization:' "${HTTP_LISTENER_HEADERS}"
}

@test "a token with a line break is refused and nothing is requested" {
  export GITHUB_TOKEN=$'tok\nX-Evil: 1'
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"line break"* ]]
  _unchanged
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
}

@test "read-back failure: names the variable, removes its copy, target unchanged" {
  sed -i.bak "s/^KIND_SHA256_AMD64=.*/KIND_SHA256_AMD64='${OLD}'/" "${C}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: amd64: read-back failed for KIND_SHA256_AMD64"* ]]
  _unchanged
  run ! compgen -G "${BATS_TEST_TMPDIR}/.refresh-pins.*" >/dev/null
}

@test "unknown option and unknown tool exit 2 with usage" {
  run "${SCRIPT}" --constants "${C}" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
  run "${SCRIPT}" --constants "${C}" vagrant
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}

@test "--constants without a value, or a missing file, fails without writing" {
  run "${SCRIPT}" --constants
  [ "$status" -eq 2 ]
  run "${SCRIPT}" --constants "${BATS_TEST_TMPDIR}/nope.sh" kind
  [ "$status" -eq 1 ]
}

@test "a *_VER with characters outside the safe set is refused before any request" {
  sed -i.bak 's/^KIND_VER=.*/KIND_VER="1.2.3\&x"/' "${C}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: KIND_VER has characters outside [A-Za-z0-9.+-] in ${C}"* ]]
  _unchanged
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
}

# _curl_shim -- puts a curl on PATH that logs its argv, then execs the real one.
_curl_shim() {
  local _real shim="${BATS_TEST_TMPDIR}/shim"
  _real="$(command -v curl)"
  mkdir -p "${shim}"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >>"%s"\nexec "%s" "$@"\n' \
    "${BATS_TEST_TMPDIR}/curl-argv" "${_real}" >"${shim}/curl"
  chmod +x "${shim}/curl"
  PATH="${shim}:${PATH}"
}

@test "the token reaches curl on stdin only: absent from argv, present in the header" {
  export GITHUB_TOKEN="tok-secret-777"
  _curl_shim
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  # Positive control: the shim really saw the call.
  grep -q 'releases/tags/v1.2.3' "${BATS_TEST_TMPDIR}/curl-argv"
  run ! grep -q 'tok-secret-777' "${BATS_TEST_TMPDIR}/curl-argv"
  grep -q 'Authorization: Bearer tok-secret-777' "${HTTP_LISTENER_HEADERS}"
}

@test "proxy environment variables do not divert the loopback API call" {
  unset no_proxy NO_PROXY
  export http_proxy=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9
  export https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/kubernetes-sigs/kind/releases/tags/v1.2.3" ]
}

@test "proxy environment variables do not divert the token-bearing API call" {
  unset no_proxy NO_PROXY
  export http_proxy=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9
  export https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9
  export GITHUB_TOKEN="tok-proxy-555"
  _listen
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 0 ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/kubernetes-sigs/kind/releases/tags/v1.2.3" ]
  grep -q 'Authorization: Bearer tok-proxy-555' "${HTTP_LISTENER_HEADERS}"
}

@test "a symlinked --constants target is refused and left alone" {
  local real="${BATS_TEST_TMPDIR}/real.sh" link="${BATS_TEST_TMPDIR}/link.sh"
  mv "${C}" "${real}"
  ln -s "${real}" "${link}"
  cp -p "${real}" "${BATS_TEST_TMPDIR}/before"
  _listen
  run "${SCRIPT}" --constants "${link}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"${link} is a symlink; pass the real file"* ]]
  [ -L "${link}" ]
  cmp "${real}" "${BATS_TEST_TMPDIR}/before"
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
}

@test "missing python3 is reported as such, before any request" {
  local shim="${BATS_TEST_TMPDIR}/nopy" b p
  mkdir -p "${shim}"
  for b in bash env sed grep cp mv rm mktemp dirname basename cut curl cat tr sort uname date head tail awk ls chmod mkdir sleep stat; do
    p="$(command -v "${b}" 2>/dev/null)" || continue
    [[ "${p}" == /* ]] && ln -sf "${p}" "${shim}/${b}"
  done
  [ ! -e "${shim}/python3" ]
  _snapshot
  _listen
  run env PATH="${shim}" "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"python3 not found; it parses the GitHub API response"* ]]
  _unchanged
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
}

@test "a tool named twice is processed once" {
  _listen
  run "${SCRIPT}" --constants "${C}" kind kind
  [ "$status" -eq 0 ]
  [ "$(wc -l <"${HTTP_LISTENER_PATHS}" | tr -d ' ')" -eq 1 ]
}

@test "SIGTERM mid-request: exits 143 and leaves no temp file once curl has finished" {
  local tmpd="${BATS_TEST_TMPDIR}/tmpd" shim="${BATS_TEST_TMPDIR}/slow" real pid rc=0
  mkdir -p "${tmpd}" "${shim}"
  real="$(command -v curl)"
  # The shim signals readiness through a file, then lingers so the signal lands
  # while the request is in flight; its exec'd curl then writes the body file.
  printf '#!/usr/bin/env bash\ntouch "%s/ready"\nsleep 1\nexec "%s" "$@"\n' "${BATS_TEST_TMPDIR}" "${real}" >"${shim}/curl"
  chmod +x "${shim}/curl"
  _listen
  TMPDIR="${tmpd}" PATH="${shim}:${PATH}" "${SCRIPT}" --constants "${C}" kind >/dev/null 2>&1 &
  pid=$!
  for _ in $(seq 200); do
    [[ -e "${BATS_TEST_TMPDIR}/ready" ]] && break
    sleep 0.05
  done
  # Positive controls: the request was in flight and its body file existed.
  [ -e "${BATS_TEST_TMPDIR}/ready" ]
  compgen -G "${tmpd}/refresh-pins-body.*" >/dev/null
  kill -TERM "${pid}"
  wait "${pid}" || rc=$?
  [ "${rc}" -eq 143 ]
  # The orphaned curl may outlive the script; wait for every process of this test.
  for _ in $(seq 200); do
    pgrep -f "${BATS_TEST_TMPDIR}/(tmpd|slow)" >/dev/null || break
    sleep 0.05
  done
  run ! pgrep -f "${BATS_TEST_TMPDIR}/(tmpd|slow)"
  run ! compgen -G "${tmpd}/refresh-pins-body.*"
  run ! compgen -G "${tmpd}/.refresh-pins.*"
}

# _shim_fail <command> [<match>] -- a PATH shim that exits 1 for <command>, only when
# an argument contains <match> if one is given, and otherwise runs the real binary.
# Sets SHIM_PATH for use as `env PATH="${SHIM_PATH}"`; never changes the test's PATH.
_shim_fail() {
  local _cmd="$1" _match="${2:-}" _real _dir="${BATS_TEST_TMPDIR}/failshim"
  _real="$(command -v "${_cmd}")"
  mkdir -p "${_dir}"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'for a in "$@"; do\n'
    printf '  case "$a" in *"%s"*) exit 1 ;; esac\n' "${_match}"
    printf 'done\n'
    printf 'exec "%s" "$@"\n' "${_real}"
  } >"${_dir}/${_cmd}"
  chmod +x "${_dir}/${_cmd}"
  SHIM_PATH="${_dir}:${PATH}"
}

@test "an unreachable API: names the curl exit code and the URL, writes nothing" {
  _snapshot
  export _GITHUB_API="http://127.0.0.1:1"
  run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: GitHub API request failed (curl rc 7) for http://127.0.0.1:1/repos/kubernetes-sigs/kind/releases/tags/v1.2.3"* ]]
  _unchanged
}

@test "an uncreatable body temp file is refused before any request" {
  _listen
  _snapshot
  TMPDIR="${BATS_TEST_TMPDIR}/no-such-tmpdir" run "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: cannot create a temp file"* ]]
  [ ! -e "${HTTP_LISTENER_PATHS}" ]
  _unchanged
}

@test "an uncreatable temp copy beside the target is refused and writes nothing" {
  _listen
  _snapshot
  _shim_fail mktemp ".refresh-pins."
  run env PATH="${SHIM_PATH}" "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot create a temp copy next to ${C}"* ]]
  _unchanged
}

@test "a failing cp is reported, removes its copy and leaves the target unchanged" {
  _listen
  _snapshot
  _shim_fail cp
  run env PATH="${SHIM_PATH}" "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot copy ${C}"* ]]
  _unchanged
  run ! compgen -G "${BATS_TEST_TMPDIR}/.refresh-pins.*"
}

@test "a failing sed is reported, removes its copy and leaves the target unchanged" {
  _listen
  _snapshot
  _shim_fail sed
  run env PATH="${SHIM_PATH}" "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"sed failed on ${C}"* ]]
  _unchanged
  run ! compgen -G "${BATS_TEST_TMPDIR}/.refresh-pins.*"
}

@test "a failing final rename is reported, removes its copy and leaves the target unchanged" {
  _listen
  _snapshot
  _shim_fail mv
  run env PATH="${SHIM_PATH}" "${SCRIPT}" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot replace ${C}"* ]]
  [[ "$output" != *"KIND_SHA256_AMD64"*"->"* ]]
  _unchanged
  run ! compgen -G "${BATS_TEST_TMPDIR}/.refresh-pins.*"
}

@test "gitleaks URLs and asset names are looked up" {
  sed -i.bak 's/^GITLEAKS_VER=.*/GITLEAKS_VER="1.2.3"/' "${C}"
  _release_json gitleaks_1.2.3_linux_x64.tar.gz "sha256:${DA}" gitleaks_1.2.3_linux_arm64.tar.gz "sha256:${DB}" \
    gitleaks_1.2.3_darwin_x64.tar.gz "sha256:${DC}" gitleaks_1.2.3_darwin_arm64.tar.gz "sha256:${DD}"
  _listen
  run "${SCRIPT}" --constants "${C}" gitleaks
  [ "$status" -eq 0 ]
  [ "$(_val GITLEAKS_SHA256_AMD64)" = "${DA}" ]
  [ "$(_val GITLEAKS_SHA256_ARM64)" = "${DB}" ]
  [ "$(_val GITLEAKS_SHA256_DARWIN_AMD64)" = "${DC}" ]
  [ "$(_val GITLEAKS_SHA256_DARWIN_ARM64)" = "${DD}" ]
  [ "$(_val GITLEAKS_SHA256_FOR_VER)" = "1.2.3" ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/gitleaks/gitleaks/releases/tags/v1.2.3" ]
}

@test "default selects a stale gitleaks when the other tools are current" {
  sed -i.bak -E -e 's/^(KIND|YQ|SHELLCHECK)_SHA256_FOR_VER=.*/\1_SHA256_FOR_VER="1.2.3"/' \
    -e 's/^GITLEAKS_VER=.*/GITLEAKS_VER="1.2.3"/' "${C}"
  [ "$(grep -cE '^(KIND|YQ|SHELLCHECK)_SHA256_FOR_VER="1.2.3"$' "${C}")" -eq 3 ]
  _release_json gitleaks_1.2.3_linux_x64.tar.gz "sha256:${DA}" gitleaks_1.2.3_linux_arm64.tar.gz "sha256:${DB}" \
    gitleaks_1.2.3_darwin_x64.tar.gz "sha256:${DC}" gitleaks_1.2.3_darwin_arm64.tar.gz "sha256:${DD}"
  _listen
  run "${SCRIPT}" --constants "${C}"
  [ "$status" -eq 0 ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/gitleaks/gitleaks/releases/tags/v1.2.3" ]
  [ "$(_val GITLEAKS_SHA256_FOR_VER)" = "1.2.3" ]
}

@test "uv: both release-asset digests and _FOR_VER are written to the right variables" {
  sed -i.bak -e 's/^UV_VER=.*/UV_VER="1.2.3"/' -e 's/^UV_SHA256_FOR_VER=.*/UV_SHA256_FOR_VER=""/' "${C}"
  _release_json uv-x86_64-unknown-linux-gnu.tar.gz "sha256:${DA}" uv-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" uv
  [ "$status" -eq 0 ]
  [ "$(_val UV_SHA256_LINUX_AMD64)" = "${DA}" ]
  [ "$(_val UV_SHA256_DARWIN_ARM64)" = "${DB}" ]
  [ "$(_val UV_SHA256_FOR_VER)" = "1.2.3" ]
  [[ "$output" == *"querying https://github.com/astral-sh/uv/releases/download/1.2.3/uv-x86_64-unknown-linux-gnu.tar.gz"* ]]
  [[ "$output" == *"querying https://github.com/astral-sh/uv/releases/download/1.2.3/uv-aarch64-apple-darwin.tar.gz"* ]]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/astral-sh/uv/releases/tags/1.2.3" ]
}

@test "uv: a refresh writes no Linux arm64 pin" {
  sed -i.bak -e 's/^UV_VER=.*/UV_VER="1.2.3"/' -e 's/^UV_SHA256_FOR_VER=.*/UV_SHA256_FOR_VER=""/' "${C}"
  _release_json uv-x86_64-unknown-linux-gnu.tar.gz "sha256:${DA}" uv-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" uv
  [ "$status" -eq 0 ]
  [ "$(grep -c '^querying ' <<<"$output")" -eq 2 ]
  [[ "$output" != *"aarch64-unknown-linux"* ]]
}

@test "a tool whose asset URL cannot be built names the tool and the arch" {
  local _t="${BATS_TEST_TMPDIR}/clone"
  mkdir -p "${_t}/scripts" "${_t}/lib"
  cp "${SCRIPT}" "${_t}/scripts/"
  # Copy only tracked lib files: a glob also matches the untracked
  # lib/__pycache__ that the suite's Python tests create, and cp refuses it.
  local _f
  while IFS= read -r _f; do
    cp "${REPO_ROOT}/${_f}" "${_t}/lib/" || return 1
  done < <(git -C "${REPO_ROOT}" ls-files 'lib/*')
  # Turn the real definition into one that fails; an appended override would sit after the file's sourcing guard.
  sed -i.bak 's/^_release_asset_url() {$/_release_asset_url() { return 1/' "${_t}/lib/linux_ubuntu.sh"
  [ "$(grep -c '^_release_asset_url() { return 1$' "${_t}/lib/linux_ubuntu.sh")" -eq 1 ]
  run "${_t}/scripts/refresh-sha256-pins.sh" --constants "${C}" kind
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: amd64: no release asset URL"* ]]
}

@test "uv: a changed digest at an unchanged version is refused and writes nothing" {
  sed -i.bak -e 's/^UV_VER=.*/UV_VER="1.2.3"/' -e 's/^UV_SHA256_FOR_VER=.*/UV_SHA256_FOR_VER="1.2.3"/' \
    -e "s/^UV_SHA256_DARWIN_ARM64=.*/UV_SHA256_DARWIN_ARM64=\"${OLD}\"/" "${C}"
  _snapshot
  _release_json uv-x86_64-unknown-linux-gnu.tar.gz "sha256:$(_val UV_SHA256_LINUX_AMD64)" uv-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" uv
  [ "$status" -eq 1 ]
  [[ "$output" == *"uv: darwin-arm64 asset changed at unchanged version 1.2.3: pin ${OLD}, API ${DB}"* ]]
  _unchanged
}

@test "default selects a stale uv when the other tools are current" {
  sed -i.bak -E -e 's/^(KIND|YQ|SHELLCHECK|GITLEAKS)_SHA256_FOR_VER=.*/\1_SHA256_FOR_VER="1.2.3"/' \
    -e 's/^(KIND|YQ|SHELLCHECK|GITLEAKS)_VER=.*/\1_VER="1.2.3"/' \
    -e 's/^UV_VER=.*/UV_VER="1.2.3"/' -e 's/^UV_SHA256_FOR_VER=.*/UV_SHA256_FOR_VER=""/' "${C}"
  _release_json uv-x86_64-unknown-linux-gnu.tar.gz "sha256:${DA}" uv-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}"
  [ "$status" -eq 0 ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/astral-sh/uv/releases/tags/1.2.3" ]
  [ "$(_val UV_SHA256_FOR_VER)" = "1.2.3" ]
}

@test "uv is accepted as a tool and named in the usage line" {
  run "${SCRIPT}" --constants "${C}" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"kind|yq|shellcheck|gitleaks|uv"* ]]
}

@test "elan: both release-asset digests and _FOR_VER are written to the right variables" {
  sed -i.bak -e 's/^ELAN_VER=.*/ELAN_VER="1.2.3"/' -e 's/^ELAN_SHA256_FOR_VER=.*/ELAN_SHA256_FOR_VER=""/' "${C}"
  _release_json elan-x86_64-unknown-linux-gnu.tar.gz "sha256:${DA}" elan-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" elan
  [ "$status" -eq 0 ]
  [ "$(_val ELAN_SHA256_LINUX_AMD64)" = "${DA}" ]
  [ "$(_val ELAN_SHA256_DARWIN_ARM64)" = "${DB}" ]
  [ "$(_val ELAN_SHA256_FOR_VER)" = "1.2.3" ]
  [[ "$output" == *"querying https://github.com/leanprover/elan/releases/download/v1.2.3/elan-x86_64-unknown-linux-gnu.tar.gz"* ]]
  [[ "$output" == *"querying https://github.com/leanprover/elan/releases/download/v1.2.3/elan-aarch64-apple-darwin.tar.gz"* ]]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/leanprover/elan/releases/tags/v1.2.3" ]
}

@test "elan: a refresh writes no Linux arm64 pin" {
  sed -i.bak -e 's/^ELAN_VER=.*/ELAN_VER="1.2.3"/' -e 's/^ELAN_SHA256_FOR_VER=.*/ELAN_SHA256_FOR_VER=""/' "${C}"
  _release_json elan-x86_64-unknown-linux-gnu.tar.gz "sha256:${DA}" elan-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" elan
  [ "$status" -eq 0 ]
  [ "$(grep -c '^querying ' <<<"$output")" -eq 2 ]
  [[ "$output" != *"aarch64-unknown-linux"* ]]
}

@test "elan: a changed digest at an unchanged version is refused and writes nothing" {
  sed -i.bak -e 's/^ELAN_VER=.*/ELAN_VER="1.2.3"/' -e 's/^ELAN_SHA256_FOR_VER=.*/ELAN_SHA256_FOR_VER="1.2.3"/' \
    -e "s/^ELAN_SHA256_DARWIN_ARM64=.*/ELAN_SHA256_DARWIN_ARM64=\"${OLD}\"/" "${C}"
  _snapshot
  _release_json elan-x86_64-unknown-linux-gnu.tar.gz "sha256:$(_val ELAN_SHA256_LINUX_AMD64)" elan-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}" elan
  [ "$status" -eq 1 ]
  [[ "$output" == *"elan: darwin-arm64 asset changed at unchanged version 1.2.3: pin ${OLD}, API ${DB}"* ]]
  _unchanged
}

@test "default selects a stale elan when the other tools are current" {
  sed -i.bak -E -e 's/^(KIND|YQ|SHELLCHECK|GITLEAKS|UV)_SHA256_FOR_VER=.*/\1_SHA256_FOR_VER="1.2.3"/' \
    -e 's/^(KIND|YQ|SHELLCHECK|GITLEAKS|UV)_VER=.*/\1_VER="1.2.3"/' \
    -e 's/^ELAN_VER=.*/ELAN_VER="1.2.3"/' -e 's/^ELAN_SHA256_FOR_VER=.*/ELAN_SHA256_FOR_VER=""/' "${C}"
  _release_json elan-x86_64-unknown-linux-gnu.tar.gz "sha256:${DA}" elan-aarch64-apple-darwin.tar.gz "sha256:${DB}"
  _listen
  run "${SCRIPT}" --constants "${C}"
  [ "$status" -eq 0 ]
  [ "$(<"${HTTP_LISTENER_PATHS}")" = "/repos/leanprover/elan/releases/tags/v1.2.3" ]
  [ "$(_val ELAN_SHA256_FOR_VER)" = "1.2.3" ]
}

@test "usage line names elan" {
  run "${SCRIPT}" --constants "${C}" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"kind|yq|shellcheck|gitleaks|uv|elan"* ]]
}

# _slots <tool> -- _pin_slots output. The script is never sourced (it ends in
# `main "$@"`), so drop exactly that line and load its functions in a child shell.
# Fail loudly if the line is absent, so main can never run during the source.
_slots() {
  grep -qx 'main "\$@"' "${SCRIPT}" || {
    printf 'no main "$@" line in %s\n' "${SCRIPT}" >&2
    return 1
  }
  bash -c '
    source <(sed '"'"'/^main "\$@"$/d'"'"' "$1")
    source "$2"
    source "$3/lib/helpers.sh"
    source "$3/lib/linux_ubuntu.sh"
    _pin_slots "$4"
  ' _ "${SCRIPT}" "${C}" "${REPO_ROOT}" "$1"
}

# _gitleaks_json <darwin-x64 digest> <darwin-arm64 digest> -- release JSON whose
# linux digests equal the committed pins, so only the darwin slots can differ.
_gitleaks_json() {
  local _v
  _v="$(_val GITLEAKS_VER)"
  _release_json \
    "gitleaks_${_v}_linux_x64.tar.gz" "sha256:$(_val GITLEAKS_SHA256_AMD64)" \
    "gitleaks_${_v}_linux_arm64.tar.gz" "sha256:$(_val GITLEAKS_SHA256_ARM64)" \
    "gitleaks_${_v}_darwin_x64.tar.gz" "sha256:$1" \
    "gitleaks_${_v}_darwin_arm64.tar.gz" "sha256:$2"
}

@test "_pin_slots gitleaks prints four slots in R5 order" {
  run _slots gitleaks
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
  [ "$(cut -d'|' -f1,2 <<<"${lines[0]}")" = "amd64|GITLEAKS_SHA256_AMD64" ]
  [ "$(cut -d'|' -f1,2 <<<"${lines[1]}")" = "arm64|GITLEAKS_SHA256_ARM64" ]
  [ "$(cut -d'|' -f1,2 <<<"${lines[2]}")" = "darwin-amd64|GITLEAKS_SHA256_DARWIN_AMD64" ]
  [ "$(cut -d'|' -f1,2 <<<"${lines[3]}")" = "darwin-arm64|GITLEAKS_SHA256_DARWIN_ARM64" ]
}

@test "_pin_slots kind, yq, shellcheck, uv and elan each print exactly two slots" {
  local _t
  for _t in kind yq shellcheck uv elan; do
    run _slots "${_t}"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
  done
}

@test "gitleaks: only the darwin arm64 digest differs, --accept-changed rewrites only that pin" {
  _gitleaks_json "$(_val GITLEAKS_SHA256_DARWIN_AMD64)" "${DA}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" --accept-changed gitleaks
  [ "$status" -eq 0 ]
  [ "$(_val GITLEAKS_SHA256_DARWIN_ARM64)" = "${DA}" ]
  [ "$(diff "${BATS_TEST_TMPDIR}/before" "${C}" | grep -c '^>')" -eq 1 ]
}

@test "gitleaks: only the darwin x64 digest differs, --accept-changed rewrites only that pin" {
  _gitleaks_json "${DB}" "$(_val GITLEAKS_SHA256_DARWIN_ARM64)"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" --accept-changed gitleaks
  [ "$status" -eq 0 ]
  [ "$(_val GITLEAKS_SHA256_DARWIN_AMD64)" = "${DB}" ]
  [ "$(diff "${BATS_TEST_TMPDIR}/before" "${C}" | grep -c '^>')" -eq 1 ]
}

@test "gitleaks: a darwin-only change at an unchanged version is refused without --accept-changed" {
  _gitleaks_json "$(_val GITLEAKS_SHA256_DARWIN_AMD64)" "${DA}"
  _snapshot
  _listen
  run "${SCRIPT}" --constants "${C}" gitleaks
  [ "$status" -eq 1 ]
  [[ "$output" == *"gitleaks: darwin-arm64 asset changed at unchanged version"* ]]
  _unchanged
}
