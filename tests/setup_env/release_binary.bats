#!/usr/bin/env bats
# Tests for _install_pinned_release_binary (lib/linux_ubuntu.sh) and its two
# wrappers, _install_ubuntu_tflint and _install_ubuntu_tfsec.
#
# sha256sum, unzip and install are deliberately NOT mocked here -- only curl
# is, via a per-test shim rather than tests/mocks/ (load_mocks), so the
# checksum and extraction steps run for real (tdd.md pitfall F/E2, mirroring
# the _install_rustup_rs precedent in linux_ubuntu.bats). _RELEASE_BIN_DIR
# always points at a BATS_TEST_TMPDIR subdirectory so nothing touches
# /usr/local/bin and the install step never needs sudo.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
  export _RELEASE_BIN_DIR="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${_RELEASE_BIN_DIR}"

  # curl-only shim: tests/mocks/curl symlinked at higher PATH precedence than
  # everything else, so sha256sum/unzip/install/mktemp all stay real
  # (shell.md: a shim directory holding only the binary you need, rather than
  # a PATH-mocks directory that also shadows unrelated tools).
  _curl_shim="$(mktemp -d -p "${BATS_TEST_TMPDIR}")"
  ln -s "${REPO_ROOT}/tests/mocks/curl" "${_curl_shim}/curl"
  export PATH="${_curl_shim}:${PATH}"
}

teardown() {
  rm -f "${MOCK_CALLS_FILE:-}"
}

# ── _install_pinned_release_binary ───────────────────────────────────────────

@test "_install_pinned_release_binary: sha256 mismatch leaves the target directory empty and returns 1" {
  export MOCK_CURL_STDOUT="not the real payload"
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "0000000000000000000000000000000000000000000000000000000000000000" \
    raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
}

@test "_install_pinned_release_binary: sha256 mismatch names the label, expected, actual and URL" {
  export MOCK_CURL_STDOUT="not the real payload"
  local _actual
  _actual="$(printf '%s' "${MOCK_CURL_STDOUT}" | sha256sum | awk '{print $1}')"
  run --separate-stderr _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "0000000000000000000000000000000000000000000000000000000000000000" \
    raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"footool: sha256 mismatch: pinned sha256 expects 0000000000000000000000000000000000000000000000000000000000000000, download is ${_actual} from https://example.invalid/footool; refusing to install"* ]]
}

@test "_install_pinned_release_binary: verify rc 3 and rc 126 print their own message, not mismatch" {
  local _rc
  for _rc in 3 126; do
    FAKE_VERIFY_RC="${_rc}"
    export MOCK_CURL_STDOUT="payload"
    _verify_sha256() { return "${FAKE_VERIFY_RC}"; }
    run --separate-stderr _install_pinned_release_binary footool 9.9.9 \
      "https://example.invalid/footool" \
      "0000000000000000000000000000000000000000000000000000000000000000" \
      raw '^footool version 9\.9\.9$'
    [ "$status" -eq 1 ]
    [[ "$stderr" != *mismatch* ]]
    if [[ "${_rc}" -eq 3 ]]; then
      [[ "$stderr" == *"footool: could not read the download to verify it"* ]]
    else
      [[ "$stderr" == *"footool: sha256 check could not run (rc 126)"* ]]
    fi
    [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
  done
}

@test "_install_pinned_release_binary: raw kind installs and the binary is executable" {
  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  [ -x "${_RELEASE_BIN_DIR}/footool" ]
}

@test "_install_pinned_release_binary: zip kind installs" {
  local _payload_dir="${BATS_TEST_TMPDIR}/zip-payload"
  local _fixture_zip="${BATS_TEST_TMPDIR}/footool.zip"
  mkdir -p "${_payload_dir}"
  printf '#!/usr/bin/env bash\nprintf "footool version 9.9.9\\n"\n' > "${_payload_dir}/footool"
  chmod +x "${_payload_dir}/footool"
  (cd "${_payload_dir}" && zip -q "${_fixture_zip}" footool)
  local _sha
  _sha="$(sha256sum "${_fixture_zip}" | awk '{print $1}')"

  # A local, test-only curl shim: copies the real fixture zip's bytes to the
  # -o target rather than the shared mock's MOCK_CURL_STDOUT string, which
  # cannot safely carry zip binary content through a shell variable. Does not
  # touch tests/mocks/curl.
  local _zip_curl_shim="${BATS_TEST_TMPDIR}/zip-curl-shim"
  mkdir -p "${_zip_curl_shim}"
  cat > "${_zip_curl_shim}/curl" << EOF
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then
    out="\$2"
    shift 2
    continue
  fi
  shift
done
cp "${_fixture_zip}" "\${out}"
exit 0
EOF
  chmod +x "${_zip_curl_shim}/curl"

  PATH="${_zip_curl_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool.zip" \
    "${_sha}" zip '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  [ -x "${_RELEASE_BIN_DIR}/footool" ]
}

@test "_install_pinned_release_binary: tarxz kind installs from a nested directory" {
  # NOTE: shellcheck and friends ship .tar.xz with the binary one level down
  # (shellcheck-v0.11.0/shellcheck), unlike the zip wrappers above whose
  # member sits at the archive root. Build a real archive with that shape so
  # the extraction runs for real -- tar and xz are not mocked here, same
  # reasoning as the zip test.
  local _payload_dir="${BATS_TEST_TMPDIR}/tarxz-payload/footool-v9.9.9"
  local _fixture_tar="${BATS_TEST_TMPDIR}/footool.tar.xz"
  mkdir -p "${_payload_dir}"
  printf '#!/usr/bin/env bash\nprintf "footool version 9.9.9\\n"\n' > "${_payload_dir}/footool"
  chmod +x "${_payload_dir}/footool"
  printf 'not the binary\n' > "${_payload_dir}/README.txt"
  (cd "${BATS_TEST_TMPDIR}/tarxz-payload" && tar -cJf "${_fixture_tar}" footool-v9.9.9)
  local _sha
  _sha="$(sha256sum "${_fixture_tar}" | awk '{print $1}')"

  local _shim="${BATS_TEST_TMPDIR}/tarxz-curl-shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/curl" << EOF
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then
    out="\$2"
    shift 2
    continue
  fi
  shift
done
cp "${_fixture_tar}" "\${out}"
exit 0
EOF
  chmod +x "${_shim}/curl"

  PATH="${_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool.tar.xz" \
    "${_sha}" tarxz '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  [ -x "${_RELEASE_BIN_DIR}/footool" ]
  # Running it is what discriminates, and the archive's sibling README.txt is
  # why: `install` always names the target footool, so asserting that
  # ${_RELEASE_BIN_DIR}/README.txt is absent is true of every reachable state
  # and pins nothing (E5). Executing the installed file is what catches a find
  # that picked the wrong member -- mutation-confirmed: forcing the find to
  # -name README.txt reddens HERE, not on an absence assertion.
  run "${_RELEASE_BIN_DIR}/footool"
  [[ "$output" == *"footool version 9.9.9"* ]]
}

@test "_install_pinned_release_binary: tarxz kind fails when the archive holds no matching binary" {
  local _payload_dir="${BATS_TEST_TMPDIR}/tarxz-bad/other-v1"
  local _fixture_tar="${BATS_TEST_TMPDIR}/bad.tar.xz"
  mkdir -p "${_payload_dir}"
  printf 'nothing useful\n' > "${_payload_dir}/NOTES.txt"
  (cd "${BATS_TEST_TMPDIR}/tarxz-bad" && tar -cJf "${_fixture_tar}" other-v1)
  local _sha
  _sha="$(sha256sum "${_fixture_tar}" | awk '{print $1}')"

  local _shim="${BATS_TEST_TMPDIR}/tarxz-bad-shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/curl" << EOF
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then out="\$2"; shift 2; continue; fi
  shift
done
cp "${_fixture_tar}" "\${out}"
exit 0
EOF
  chmod +x "${_shim}/curl"

  PATH="${_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/bad.tar.xz" \
    "${_sha}" tarxz '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
  # Name the branch, not just the rc. Deleting the not-found guard ALSO returns
  # 1 -- an empty _extracted makes the install step fail instead -- so
  # `status -eq 1` alone is satisfied by either cause and pins neither.
  # Mutation-confirmed: without this line, removing the guard leaves the test
  # green.
  [[ "$output" == *"not found in the extracted archive"* ]]
  [[ "$output" != *"install into"* ]]
}

# Builds a real uv-shaped .tar.gz (pkg/uv and pkg/uvx) and a curl shim serving
# it; sets _TARGZ_SHA and _TARGZ_SHIM. tar and gzip are not mocked.
_build_targz_fixture() {
  local _payload_dir="${BATS_TEST_TMPDIR}/targz-payload/pkg"
  local _fixture_tar="${BATS_TEST_TMPDIR}/uv.tar.gz"
  mkdir -p "${_payload_dir}"
  printf '#!/usr/bin/env bash\nprintf "uv 9.9.9\\n"\n' > "${_payload_dir}/uv"
  printf '#!/usr/bin/env bash\nprintf "uvx 9.9.9\\n"\n' > "${_payload_dir}/uvx"
  chmod +x "${_payload_dir}/uv" "${_payload_dir}/uvx"
  (cd "${BATS_TEST_TMPDIR}/targz-payload" && tar -czf "${_fixture_tar}" pkg)
  _TARGZ_SHA="$(sha256sum "${_fixture_tar}" | awk '{print $1}')"
  _TARGZ_SHIM="${BATS_TEST_TMPDIR}/targz-curl-shim"
  mkdir -p "${_TARGZ_SHIM}"
  cat > "${_TARGZ_SHIM}/curl" << SHIM
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then out="\$2"; shift 2; continue; fi
  shift
done
cp "${_fixture_tar}" "\${out}"
exit 0
SHIM
  chmod +x "${_TARGZ_SHIM}/curl"
}

@test "_install_pinned_release_binary: targz installs uv and not uvx" {
  _build_targz_fixture
  PATH="${_TARGZ_SHIM}:${PATH}" run _install_pinned_release_binary uv 9.9.9 \
    "https://example.invalid/uv.tar.gz" \
    "${_TARGZ_SHA}" targz '^uv 9\.9\.9$'
  [ "$status" -eq 0 ]
  [ -x "${_RELEASE_BIN_DIR}/uv" ]
  run "${_RELEASE_BIN_DIR}/uv"
  [[ "$output" == "uv 9.9.9" ]]
  [ ! -e "${_RELEASE_BIN_DIR}/uvx" ]
}

@test "_install_pinned_release_binary: a missing target directory is created without sudo" {
  _build_targz_fixture
  export _RELEASE_BIN_DIR="${BATS_TEST_TMPDIR}/fresh/nested/bin"
  local _sudo_shim="${BATS_TEST_TMPDIR}/sudo-shim-mkdir"
  mkdir -p "${_sudo_shim}"
  printf '#!/usr/bin/env bash\nprintf "sudo %%s\\n" "$*" >> "%s"\nexit 0\n' "${MOCK_CALLS_FILE}" > "${_sudo_shim}/sudo"
  chmod +x "${_sudo_shim}/sudo"
  : > "${MOCK_CALLS_FILE}"
  PATH="${_sudo_shim}:${_TARGZ_SHIM}:${PATH}" run _install_pinned_release_binary uv 9.9.9 \
    "https://example.invalid/uv.tar.gz" \
    "${_TARGZ_SHA}" targz '^uv 9\.9\.9$'
  [ "$status" -eq 0 ]
  [ -x "${_RELEASE_BIN_DIR}/uv" ]
  run ! grep -q '^sudo' "${MOCK_CALLS_FILE}"
}

@test "_install_pinned_release_binary: an uncreatable target directory returns 1 naming it and cleans up" {
  _build_targz_fixture
  local _tmp_root="${BATS_TEST_TMPDIR}/release-tmp-root-mkdir"
  mkdir -p "${_tmp_root}"
  export _RELEASE_TMP_ROOT="${_tmp_root}"
  # A regular file in the path makes mkdir -p fail for any user, root included.
  : > "${BATS_TEST_TMPDIR}/not-a-dir"
  export _RELEASE_BIN_DIR="${BATS_TEST_TMPDIR}/not-a-dir/bin"
  PATH="${_TARGZ_SHIM}:${PATH}" run _install_pinned_release_binary uv 9.9.9 \
    "https://example.invalid/uv.tar.gz" \
    "${_TARGZ_SHA}" targz '^uv 9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$output" == *"uv: cannot create ${_RELEASE_BIN_DIR}"* ]]
  [ -z "$(ls -A "${_tmp_root}")" ]
}

@test "_install_pinned_release_binary: skips when the installed binary already prints the pinned version line" {
  printf '#!/usr/bin/env bash\nprintf "footool version 9.9.9\\n"\n' > "${_RELEASE_BIN_DIR}/footool"
  chmod +x "${_RELEASE_BIN_DIR}/footool"
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "0000000000000000000000000000000000000000000000000000000000000000" \
    raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_pinned_release_binary: no skip when only an out-of-date notice line contains the version (whole-line anchor)" {
  # Installed binary is an OLDER version whose second line happens to mention
  # the pinned target as a substring -- e.g. tflint's real "Your version is
  # out of date! The latest version is X" notice. A substring match would
  # wrongly treat this as already-installed-at-pin; the anchored regex must not.
  cat > "${_RELEASE_BIN_DIR}/footool" << 'EOF'
#!/usr/bin/env bash
printf "footool version 8.8.8\n"
printf "Your version is out of date! The latest version is footool version 9.9.9 (upgrade recommended)\n"
EOF
  chmod +x "${_RELEASE_BIN_DIR}/footool"
  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  grep -q 'curl' "${MOCK_CALLS_FILE}"
  [ -x "${_RELEASE_BIN_DIR}/footool" ]
}

@test "_install_pinned_release_binary: no skip when a PATH stub prints the pinned line but _RELEASE_BIN_DIR is empty" {
  # A stub on PATH (not in _RELEASE_BIN_DIR) prints the exact pinned version
  # line. The skip check must read _RELEASE_BIN_DIR/<name>, never the PATH
  # copy -- shell.md's absolute-path-default rule, applied to the read side.
  local _path_stub_dir="${BATS_TEST_TMPDIR}/path-stub"
  mkdir -p "${_path_stub_dir}"
  printf '#!/usr/bin/env bash\nprintf "footool version 9.9.9\\n"\n' > "${_path_stub_dir}/footool"
  chmod +x "${_path_stub_dir}/footool"

  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"

  PATH="${_path_stub_dir}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  grep -q 'curl' "${MOCK_CALLS_FILE}"
  [ -x "${_RELEASE_BIN_DIR}/footool" ]
}

@test "_install_pinned_release_binary: download failure returns 1 and installs nothing" {
  export MOCK_CURL_EXIT=1
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "0000000000000000000000000000000000000000000000000000000000000000" \
    raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
}

@test "_install_pinned_release_binary: an HTTP failure is reported as a download failure, not a checksum mismatch" {
  # MOCK_CURL_EXIT above fails regardless of whether -f is on the command
  # line, so it cannot prove the invocation actually asked curl to fail on
  # HTTP error. MOCK_CURL_HTTP_STATUS only fails for an f-bearing form
  # (tests/setup_env/mocks_curl.bats) -- dropping -fsSL's f would silently
  # turn this into a "successful" empty download that fails at the checksum
  # step instead, with the wrong diagnostic.
  export MOCK_CURL_HTTP_STATUS=404
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "0000000000000000000000000000000000000000000000000000000000000000" \
    raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
  [[ "$output" == *"download failed"* ]]
  [[ "$output" != *"sha256 mismatch"* ]]
}

@test "_install_pinned_release_binary: a malformed pinned sha256 fails closed before any download" {
  # Boundary: the pin itself must be a plausible 64-hex-char digest before
  # anything is trusted to verify against it. macOS /sbin/sha256sum exits 0
  # on a malformed checksum LINE (only warns on stderr, discarded by the
  # redirect), so without this guard an empty or typo'd pin would sail
  # through sha256sum -c on this platform specifically.
  export MOCK_CURL_STDOUT="whatever"
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "not-a-valid-sha256" \
    raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
  [[ "$output" == *"pinned sha256"* ]]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_pinned_release_binary: failure path leaves no residue under _RELEASE_TMP_ROOT" {
  # _RELEASE_TMP_ROOT is the seam that makes this assertable at all: BSD
  # mktemp -d with no template ignores TMPDIR, so a TMPDIR-based version of
  # this test would be inert on the Studio, where this suite runs.
  local _tmp_root="${BATS_TEST_TMPDIR}/release-tmp-root"
  mkdir -p "${_tmp_root}"
  export _RELEASE_TMP_ROOT="${_tmp_root}"
  export MOCK_CURL_STDOUT="not the real payload"
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "0000000000000000000000000000000000000000000000000000000000000000" \
    raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "${_tmp_root}")" ]
}

@test "_install_pinned_release_binary: defaults to /usr/local/bin when _RELEASE_BIN_DIR is unset" {
  unset _RELEASE_BIN_DIR
  # Recording (non-executing) install/sudo stubs: the point is only to
  # observe the destination path the helper resolves, never to touch the
  # real /usr/local/bin regardless of whether it happens to be writable on
  # this machine.
  local _shim="${BATS_TEST_TMPDIR}/default-dir-shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/install" << EOF
#!/usr/bin/env bash
printf "install %s\n" "\$*" >> "${MOCK_CALLS_FILE}"
exit 0
EOF
  cp "${_shim}/install" "${_shim}/sudo"
  cp "${_shim}/install" "${_shim}/mv"
  chmod +x "${_shim}/install" "${_shim}/sudo" "${_shim}/mv"

  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"

  PATH="${_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  grep -qF '/usr/local/bin/footool' "${MOCK_CALLS_FILE}"
}

@test "_install_pinned_release_binary: a non-writable destination routes install through sudo" {
  local _dest="${BATS_TEST_TMPDIR}/readonly-bin"
  mkdir -p "${_dest}"
  chmod 0555 "${_dest}"
  export _RELEASE_BIN_DIR="${_dest}"

  # A recording sudo stub, deliberately NOT tests/mocks/sudo -- that mock
  # execs the real command when it resolves on PATH, which would be a
  # genuine write here (tdd.md E2, the test's failing/passing path must be
  # inert regardless).
  local _sudo_shim="${BATS_TEST_TMPDIR}/sudo-shim"
  mkdir -p "${_sudo_shim}"
  cat > "${_sudo_shim}/sudo" << EOF
#!/usr/bin/env bash
printf "sudo %s\n" "\$*" >> "${MOCK_CALLS_FILE}"
exit 0
EOF
  chmod +x "${_sudo_shim}/sudo"

  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"

  PATH="${_sudo_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  grep -qF "sudo install -m 0755" "${MOCK_CALLS_FILE}"
  grep -qF "${_dest}/footool" "${MOCK_CALLS_FILE}"
}

@test "_install_pinned_release_binary: a failing sudo install returns 1 and installs nothing" {
  local _dest="${BATS_TEST_TMPDIR}/readonly-bin"
  mkdir -p "${_dest}"
  chmod 0555 "${_dest}"
  export _RELEASE_BIN_DIR="${_dest}"

  local _sudo_shim="${BATS_TEST_TMPDIR}/sudo-shim"
  mkdir -p "${_sudo_shim}"
  cat > "${_sudo_shim}/sudo" << EOF
#!/usr/bin/env bash
printf "sudo %s\n" "\$*" >> "${MOCK_CALLS_FILE}"
exit 1
EOF
  chmod +x "${_sudo_shim}/sudo"

  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"

  PATH="${_sudo_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ ! -e "${_dest}/footool" ]
}

@test "_install_pinned_release_binary: a failing non-sudo install returns 1 and installs nothing" {
  # Sibling of the sudo-failure test above, but for the writable-destination
  # branch (line 812's `[[ -w "${_dir}" ]]` true arm). This is the damaging
  # half: on a box where the operator owns _RELEASE_BIN_DIR (both claude and
  # workstation have /usr/local/bin as root:root, so this branch is
  # unreachable there today, but is kept deliberately -- see the comment at
  # the -w guard), a swallowed failure here reports success with nothing on
  # disk, and _install_ubuntu_misc's `|| log_warn` never fires.
  local _dest="${BATS_TEST_TMPDIR}/writable-bin"
  mkdir -p "${_dest}"
  export _RELEASE_BIN_DIR="${_dest}"

  # A recording install stub, deliberately not tests/mocks -- it must fail
  # every time rather than exec a real install (tdd.md E2).
  local _install_shim="${BATS_TEST_TMPDIR}/install-shim"
  mkdir -p "${_install_shim}"
  cat > "${_install_shim}/install" << EOF
#!/usr/bin/env bash
printf "install %s\n" "\$*" >> "${MOCK_CALLS_FILE}"
exit 1
EOF
  chmod +x "${_install_shim}/install"

  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"

  PATH="${_install_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$output" == *"install into"* ]]
  [ ! -e "${_dest}/footool" ]
}

# install(1) unlinks its destination before copying, so a copy that fails
# straight onto the target leaves the tool missing. These shims model that:
# a failing install removes whatever path it was given last, then exits 1.

_release_old_footool() {
  printf '#!/usr/bin/env bash\nprintf "footool version 1.0.0\\n"\n' > "${_RELEASE_BIN_DIR}/footool"
  chmod +x "${_RELEASE_BIN_DIR}/footool"
}

_release_raw_payload() {
  _payload="raw-payload-9.9.9"
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"
}

@test "_install_pinned_release_binary: a failing copy leaves the previous binary in place" {
  _release_old_footool
  local _payload _sha
  _release_raw_payload
  local _shim="${BATS_TEST_TMPDIR}/unlinking-install-shim"
  mkdir -p "${_shim}"
  printf '#!/usr/bin/env bash\nrm -f "${!#}"\nexit 1\n' > "${_shim}/install"
  chmod +x "${_shim}/install"
  PATH="${_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ "$("${_RELEASE_BIN_DIR}/footool")" = "footool version 1.0.0" ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool.new" ]
}

@test "_install_pinned_release_binary: a failing rename leaves the previous binary and no .new" {
  _release_old_footool
  local _payload _sha
  _release_raw_payload
  local _shim="${BATS_TEST_TMPDIR}/failing-mv-shim"
  mkdir -p "${_shim}"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${_shim}/mv"
  chmod +x "${_shim}/mv"
  PATH="${_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$output" == *"footool install into ${_RELEASE_BIN_DIR} failed"* ]]
  [ "$("${_RELEASE_BIN_DIR}/footool")" = "footool version 1.0.0" ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool.new" ]
}

@test "_install_pinned_release_binary: an upgrade replaces the previous binary and leaves no .new" {
  _release_old_footool
  local _payload _sha
  _release_raw_payload
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  [ "$(cat "${_RELEASE_BIN_DIR}/footool")" = "${_payload}" ]
  [ -x "${_RELEASE_BIN_DIR}/footool" ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool.new" ]
}

@test "_install_pinned_release_binary: the sudo path stages to .new and renames it over the target" {
  local _dest="${BATS_TEST_TMPDIR}/readonly-bin"
  mkdir -p "${_dest}"
  chmod 0555 "${_dest}"
  export _RELEASE_BIN_DIR="${_dest}"
  local _sudo_shim="${BATS_TEST_TMPDIR}/sudo-shim"
  mkdir -p "${_sudo_shim}"
  printf '#!/usr/bin/env bash\nprintf "sudo %%s\\n" "$*" >> "%s"\nexit 0\n' "${MOCK_CALLS_FILE}" > "${_sudo_shim}/sudo"
  chmod +x "${_sudo_shim}/sudo"
  local _payload _sha
  _release_raw_payload
  PATH="${_sudo_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" raw '^footool version 9\.9\.9$'
  [ "$status" -eq 0 ]
  command grep -qE "^sudo install -m 0755 .* ${_dest}/footool\.new$" "${MOCK_CALLS_FILE}"
  command grep -qxF "sudo mv -f ${_dest}/footool.new ${_dest}/footool" "${MOCK_CALLS_FILE}"
}

@test "_install_pinned_release_binary: unzip failure returns 1 before reaching install" {
  # The archive genuinely lacks the expected member -- unzip -o -q "${_artifact}"
  # "${_name}" -d "${_tmp}" has nothing to extract. The "!= *install into*"
  # half is what discriminates this arm from the install-failure test above:
  # without it, the install guard failing later on an empty _extracted would
  # satisfy the same bare "status -eq 1" assertion.
  local _payload_dir="${BATS_TEST_TMPDIR}/zip-payload-bad"
  local _fixture_zip="${BATS_TEST_TMPDIR}/footool-bad.zip"
  mkdir -p "${_payload_dir}"
  printf '#!/usr/bin/env bash\nprintf "footool version 9.9.9\\n"\n' > "${_payload_dir}/wrongname"
  chmod +x "${_payload_dir}/wrongname"
  (cd "${_payload_dir}" && zip -q "${_fixture_zip}" wrongname)
  local _sha
  _sha="$(sha256sum "${_fixture_zip}" | awk '{print $1}')"

  local _zip_curl_shim="${BATS_TEST_TMPDIR}/zip-curl-shim-bad"
  mkdir -p "${_zip_curl_shim}"
  cat > "${_zip_curl_shim}/curl" << EOF
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then
    out="\$2"
    shift 2
    continue
  fi
  shift
done
cp "${_fixture_zip}" "\${out}"
exit 0
EOF
  chmod +x "${_zip_curl_shim}/curl"

  PATH="${_zip_curl_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool.zip" \
    "${_sha}" zip '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$output" == *"unzip failed"* ]]
  [[ "$output" != *"install into"* ]]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
}

# Builds a real .deb shaped like AWS's (binary at usr/local/<pkg>/bin/, beside a unit file named
# after it) and a curl shim serving it; sets _DEB_SHA and _DEB_SHIM.
_build_deb_fixture() {
  local _root="${BATS_TEST_TMPDIR}/deb-root" _deb="${BATS_TEST_TMPDIR}/footool.deb" _member="${1:-footool}"
  mkdir -p "${_root}/DEBIAN" "${_root}/usr/local/footoolpkg/bin" "${_root}/lib/systemd/system"
  printf 'Package: footool\nVersion: 9.9.9\nArchitecture: all\nMaintainer: t <t@example.invalid>\nDescription: t\n' > "${_root}/DEBIAN/control"
  printf '#!/bin/sh\ntouch "%s/postinst-ran"\n' "${BATS_TEST_TMPDIR}" > "${_root}/DEBIAN/postinst"
  chmod 0755 "${_root}/DEBIAN/postinst"
  printf '#!/usr/bin/env bash\nprintf "9.9.9\\n"\n' > "${_root}/usr/local/footoolpkg/bin/${_member}"
  printf '[Unit]\n' > "${_root}/lib/systemd/system/footool.service"
  dpkg-deb --root-owner-group -b "${_root}" "${_deb}" > /dev/null
  _serve_deb "${_deb}"
}

_serve_deb() {
  _DEB_SHA="$(sha256sum "$1" | awk '{print $1}')"
  _DEB_SHIM="${BATS_TEST_TMPDIR}/deb-curl-shim"
  mkdir -p "${_DEB_SHIM}"
  cat > "${_DEB_SHIM}/curl" << SHIM
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then out="\$2"; shift 2; continue; fi
  shift
done
cp "$1" "\${out}"
SHIM
  chmod +x "${_DEB_SHIM}/curl"
}

@test "_install_pinned_release_binary: deb kind installs only the binary and runs no package script" {
  command -v dpkg-deb > /dev/null || skip "dpkg-deb is not installed"
  _build_deb_fixture
  export _RELEASE_TMP_ROOT="${BATS_TEST_TMPDIR}/release-tmp"
  mkdir -p "${_RELEASE_TMP_ROOT}"
  PATH="${_DEB_SHIM}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool.deb" "${_DEB_SHA}" deb '^9\.9\.9$'
  [ "$status" -eq 0 ]
  [ "$("${_RELEASE_BIN_DIR}/footool")" = "9.9.9" ]
  [ "$(ls -A "${_RELEASE_BIN_DIR}")" = "footool" ]
  [ ! -e "${BATS_TEST_TMPDIR}/postinst-ran" ]
  [ -z "$(ls -A "${_RELEASE_TMP_ROOT}")" ]
}

@test "_install_pinned_release_binary: deb kind fails when the package holds no matching binary" {
  command -v dpkg-deb > /dev/null || skip "dpkg-deb is not installed"
  _build_deb_fixture othertool
  export _RELEASE_TMP_ROOT="${BATS_TEST_TMPDIR}/release-tmp"
  mkdir -p "${_RELEASE_TMP_ROOT}"
  PATH="${_DEB_SHIM}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool.deb" "${_DEB_SHA}" deb '^9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$output" == *"footool not found in the extracted package"* ]]
  [ -z "$(ls -A "${_RELEASE_BIN_DIR}")" ]
  [ -z "$(ls -A "${_RELEASE_TMP_ROOT}")" ]
}

@test "_install_pinned_release_binary: deb kind fails closed when the download is not a package" {
  printf 'plain text, not a package\n' > "${BATS_TEST_TMPDIR}/not.deb"
  _serve_deb "${BATS_TEST_TMPDIR}/not.deb"
  export _RELEASE_TMP_ROOT="${BATS_TEST_TMPDIR}/release-tmp"
  mkdir -p "${_RELEASE_TMP_ROOT}"
  PATH="${_DEB_SHIM}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/not.deb" "${_DEB_SHA}" deb '^9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$output" == *"footool deb extraction failed"* ]]
  [ -z "$(ls -A "${_RELEASE_BIN_DIR}")" ]
  [ -z "$(ls -A "${_RELEASE_TMP_ROOT}")" ]
}

@test "_install_pinned_release_binary: unknown kind returns 1" {
  local _payload="raw-payload-9.9.9"
  local _sha
  _sha="$(printf '%s' "${_payload}" | sha256sum | awk '{print $1}')"
  export MOCK_CURL_STDOUT="${_payload}"
  run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/footool" \
    "${_sha}" tarball '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
}

# ── _install_ubuntu_tflint / _install_ubuntu_tfsec: HAS_DEVTOOLS gate ───────

@test "_install_ubuntu_tflint: no-op and no network reached when HAS_DEVTOOLS is unset" {
  unset HAS_DEVTOOLS
  run _install_ubuntu_tflint
  [ "$status" -eq 0 ]
  [ ! -e "${_RELEASE_BIN_DIR}/tflint" ]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tflint: HAS_DEVTOOLS set reaches the download path" {
  export HAS_DEVTOOLS=1
  run _install_ubuntu_tflint
  # No matching real artifact behind the mock curl, so this fails the
  # checksum and returns 1 -- the point is that it TRIED, proving the gate
  # let it through rather than staying a no-op.
  grep -q 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tfsec: no-op and no network reached when HAS_DEVTOOLS is unset" {
  unset HAS_DEVTOOLS
  run _install_ubuntu_tfsec
  [ "$status" -eq 0 ]
  [ ! -e "${_RELEASE_BIN_DIR}/tfsec" ]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tfsec: HAS_DEVTOOLS set reaches the download path" {
  export HAS_DEVTOOLS=1
  run _install_ubuntu_tfsec
  grep -q 'curl' "${MOCK_CALLS_FILE}"
}

# ── _install_ubuntu_tflint / _install_ubuntu_tfsec: wiring to the helper ────

@test "_install_ubuntu_tflint: passes the pinned amd64 URL, sha, kind and version regex" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=amd64
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_tflint
  [ "$status" -eq 0 ]
  grep -qF 'tflint 0.64.0 https://github.com/terraform-linters/tflint/releases/download/v0.64.0/tflint_linux_amd64.zip cca9d13e2e1d7a2c627af60ff899a3c9b74212899416aeb96ec764d2ef954537 zip ^TFLint version 0\.64\.0$' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tflint: passes the pinned arm64 sha and URL" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=arm64
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_tflint
  [ "$status" -eq 0 ]
  grep -qF "tflint_linux_arm64.zip 560da89aacf59389d4eb029730dd5b109b7288096c32f2726a0d9e783a5ea8eb" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tfsec: passes the pinned amd64 raw URL, sha, kind and version regex" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=amd64
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_tfsec
  [ "$status" -eq 0 ]
  grep -qF 'tfsec 1.28.14 https://github.com/aquasecurity/tfsec/releases/download/v1.28.14/tfsec-linux-amd64 a32d0799bbefababaa4fcd814da9f4d251cd932789590b99d1d5fcb89ace6f68 raw ^v1\.28\.14$' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_shellcheck: no-op and no network reached when HAS_DEVTOOLS is unset" {
  unset HAS_DEVTOOLS
  run _install_ubuntu_shellcheck
  [ "$status" -eq 0 ]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_shellcheck: passes the pinned amd64 URL, sha, kind and version regex" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=amd64
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_shellcheck
  [ "$status" -eq 0 ]
  # The whole argv, not a substring: the arch SPELLING is the part most likely
  # to be wrong, since shellcheck publishes x86_64 while _LINUX_ARCH says amd64.
  grep -qF 'shellcheck 0.11.0 https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.x86_64.tar.xz 8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198 tarxz ^version: 0\.11\.0$' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_shellcheck: passes the pinned arm64 sha and the aarch64 URL" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=arm64
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_shellcheck
  [ "$status" -eq 0 ]
  grep -qF "shellcheck-v0.11.0.linux.aarch64.tar.xz 12b331c1d2db6b9eb13cfca64306b1b157a86eb69db83023e261eaa7e7c14588" "${MOCK_CALLS_FILE}"
  # arm64 must NOT reuse the amd64 spelling or digest
  refute_grep 'x86_64' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_shellcheck: unknown arch skips without attempting a download" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=riscv64
  run _install_ubuntu_shellcheck
  [ "$status" -eq 0 ]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_shellcheck: the version regex matches shellcheck's real --version output" {
  # NOTE: shellcheck prints a multi-line banner whose version line is `version: X.Y.Z`,
  # unlike tflint's `TFLint version X.Y.Z`. A regex copied from the tflint
  # wrapper would never match, so the skip-check would reinstall on every run.
  # Assert against the real binary's real output rather than a remembered shape.
  local _real
  _real="$(command -v shellcheck || true)"
  [ -n "${_real}" ] || skip "shellcheck not installed on this machine"
  local _ver_line
  _ver_line="$("${_real}" --version | grep '^version:')"
  [[ "${_ver_line}" =~ ^version:\ [0-9]+\.[0-9]+\.[0-9]+$ ]]
}

@test "_install_ubuntu_tflint: unknown arch skips without attempting a download" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=riscv64
  run _install_ubuntu_tflint
  [ "$status" -eq 0 ]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tflint: honours _TFLINT_URL and _TFLINT_SHA256 overrides" {
  export HAS_DEVTOOLS=1
  export _TFLINT_URL="https://example.invalid/tflint-override.zip"
  export _TFLINT_SHA256="override-sha-tflint"
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_tflint
  [ "$status" -eq 0 ]
  grep -qF "https://example.invalid/tflint-override.zip override-sha-tflint" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tfsec: honours _TFSEC_URL and _TFSEC_SHA256 overrides" {
  export HAS_DEVTOOLS=1
  export _TFSEC_URL="https://example.invalid/tfsec-override"
  export _TFSEC_SHA256="override-sha-tfsec"
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_tfsec
  [ "$status" -eq 0 ]
  grep -qF "https://example.invalid/tfsec-override override-sha-tfsec" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tflint: _TFLINT_SHA256 is ignored outside bats, the pinned digest is passed" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=amd64
  export _TFLINT_SHA256="override-sha-tflint"
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  BATS_TEST_TMPDIR='' run _install_ubuntu_tflint
  [ "$status" -eq 0 ]
  grep -qF " ${TFLINT_SHA256_AMD64} zip " "${MOCK_CALLS_FILE}"
  refute_grep "override-sha-tflint" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tfsec: _TFSEC_SHA256 is ignored outside bats, the pinned digest is passed" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=amd64
  export _TFSEC_SHA256="override-sha-tfsec"
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  BATS_TEST_TMPDIR='' run _install_ubuntu_tfsec
  [ "$status" -eq 0 ]
  grep -qF " ${TFSEC_SHA256_AMD64} raw " "${MOCK_CALLS_FILE}"
  refute_grep "override-sha-tfsec" "${MOCK_CALLS_FILE}"
}

# ── _install_ubuntu_misc call sites are advisory ────────────────────────────

@test "linux_ubuntu.sh: every pinned-release wrapper's call site is followed by || log_warn" {
  # Statically pin the call site against the source, not via a mocked run --
  # both wrappers are stubbed in linux_ubuntu.bats's own _install_ubuntu_misc
  # dispatcher tests, so a run-based assertion there would never see a
  # swapped `|| return 1`. Line numbers are derived with grep -n at test
  # time, never hardcoded (Task 4's precedent, tests/setup_env/developer.bats
  # "install_pyenv_rehash_hook is the line immediately before pyenv rehash").
  local _src="${BATS_TEST_DIRNAME}/../../lib/linux_ubuntu.sh"
  # Derive the wrapper set from the source rather than listing it. A hardcoded
  # list silently stops covering the repo the moment a wrapper is added, and the
  # omission is invisible in this test's own output -- the same
  # hand-maintained-denominator defect the coverage tracer's INCLUDE_FILES array
  # and make lint's literal file list both had. Measured: _install_ubuntu_shellcheck
  # was added and this list was not extended, so its call site was unpinned.
  local _name _wrappers=()
  while IFS= read -r _name; do
    [ -n "${_name}" ] && _wrappers+=("${_name}")
  # Reset on ANY function header, not just _install_ubuntu_* ones: otherwise fn
  # survives past a wrapper that does not call the helper and gets attributed
  # the next match -- including _install_pinned_release_binary's own definition
  # line. Requiring an INDENTED call excludes that definition, which sits at
  # column 0. Consequence: a one-line wrapper (`name() { helper ...; }`) is
  # never derived, because its call shares the header line that resets fn, so
  # keep every wrapper multi-line or this guard silently stops pinning it.
  done < <(awk '/^[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{/ { fn=$1; sub(/\(\).*/, "", fn); next }
                /^[[:space:]]+([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]+[[:space:]]+)*(_install_pinned_release_binary|_install_uv_pinned_for)[[:space:]]/ {
                  if (fn ~ /^_install_ubuntu_/) { print fn; fn="" } }' "${_src}")
  # Refuse to report a pass having checked nothing -- the same guard make lint
  # puts on its own derived file list.
  if [ "${#_wrappers[@]}" -lt 3 ]; then
    printf "derived only %d pinned-release wrappers from %s; expected at least 3\n" \
      "${#_wrappers[@]}" "${_src}" >&2
    return 1
  fi
  for _name in "${_wrappers[@]}"; do
    local _line _content
    _line="$(grep -n "^[[:space:]]\+${_name} || " "${_src}" | cut -d: -f1)"
    if [[ "${_line}" == *$'\n'* ]]; then
      printf "more than one '%s || ...' call site in %s: %s\n" "${_name}" "${_src}" "${_line//$'\n'/ }" >&2
      return 1
    fi
    if [ -z "${_line}" ]; then
      printf "no '%s || ...' call site found in %s\n" "${_name}" "${_src}" >&2
      return 1
    fi
    _content="$(sed -n "${_line}p" "${_src}")"
    if [[ "${_content}" != *"|| log_warn"* ]]; then
      printf "call site at line %s: %q does not contain || log_warn\n" "${_line}" "${_content}" >&2
      return 1
    fi
  done
}

@test "_install_pinned_release_binary: tarxz kind fails closed when the archive is not an xz tarball" {
  # A download that matches its pin but is not extractable: the verify stage
  # passes, so the extraction branch is the only thing that can refuse it.
  local _fixture="${BATS_TEST_TMPDIR}/not-xz.tar.xz"
  printf 'this is plain text, not an xz stream\n' > "${_fixture}"
  local _sha
  _sha="$(sha256sum "${_fixture}" | awk '{print $1}')"

  local _shim="${BATS_TEST_TMPDIR}/notxz-curl-shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/curl" << EOF2
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then out="\$2"; shift 2; continue; fi
  shift
done
cp "${_fixture}" "\${out}"
exit 0
EOF2
  chmod +x "${_shim}/curl"

  export _RELEASE_TMP_ROOT="${BATS_TEST_TMPDIR}/release-tmp"
  mkdir -p "${_RELEASE_TMP_ROOT}"
  PATH="${_shim}:${PATH}" run _install_pinned_release_binary footool 9.9.9 \
    "https://example.invalid/not-xz.tar.xz" \
    "${_sha}" tarxz '^footool version 9\.9\.9$'
  [ "$status" -eq 1 ]
  [[ "$output" == *"footool tar extraction failed"* ]]
  # The checksum passed, so this is the extraction branch and not the verify one.
  [[ "$output" != *"mismatch"* ]]
  [ ! -e "${_RELEASE_BIN_DIR}/footool" ]
  [ -z "$(ls -A "${_RELEASE_BIN_DIR}")" ]
  [ -z "$(ls -A "${_RELEASE_TMP_ROOT}")" ]
}

@test "_install_ubuntu_tfsec: passes the pinned arm64 sha and URL" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=arm64
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_tfsec
  [ "$status" -eq 0 ]
  grep -qF "tfsec-linux-arm64 ${TFSEC_SHA256_ARM64} raw" "${MOCK_CALLS_FILE}"
  run ! grep -qF "${TFSEC_SHA256_AMD64}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_tfsec: unknown arch warns and skips without attempting a download" {
  export HAS_DEVTOOLS=1
  _LINUX_ARCH=riscv64
  : > "${MOCK_CALLS_FILE}"
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  run _install_ubuntu_tfsec
  [ "$status" -eq 0 ]
  [[ "$output" == *"no pinned tfsec sha256 for riscv64; skipping"* ]]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

# ── _install_ubuntu_session_manager_plugin ──────────────────────────────────

@test "_install_ubuntu_session_manager_plugin: no-op without HAS_AWS, reaches the download with it" {
  : > "${MOCK_CALLS_FILE}"
  unset HAS_AWS
  run _install_ubuntu_session_manager_plugin
  [ "$status" -eq 0 ]
  refute_grep 'curl' "${MOCK_CALLS_FILE}"
  export HAS_AWS=1
  _LINUX_ARCH=amd64
  run _install_ubuntu_session_manager_plugin
  [ "$status" -eq 1 ]
  grep -q 'curl' "${MOCK_CALLS_FILE}"
  [ ! -e "${_RELEASE_BIN_DIR}/session-manager-plugin" ]
}

@test "_install_ubuntu_session_manager_plugin: passes the fixed-version URL, sha, kind and version regex per arch" {
  export HAS_AWS=1
  _install_pinned_release_binary() { printf '%s\n' "$*" >> "${MOCK_CALLS_FILE}"; }
  _LINUX_ARCH=amd64
  run _install_ubuntu_session_manager_plugin
  [ "$status" -eq 0 ]
  grep -qxF 'session-manager-plugin 1.2.936.0 https://s3.amazonaws.com/session-manager-downloads/plugin/1.2.936.0/ubuntu_64bit/session-manager-plugin.deb f042771a760edf8397c05bcd163179b60016ef2c374cab8df3d9da91e5da6200 deb ^1\.2\.936\.0$' "${MOCK_CALLS_FILE}"
  _LINUX_ARCH=arm64
  run _install_ubuntu_session_manager_plugin
  [ "$status" -eq 0 ]
  grep -qxF 'session-manager-plugin 1.2.936.0 https://s3.amazonaws.com/session-manager-downloads/plugin/1.2.936.0/ubuntu_arm64/session-manager-plugin.deb 487b4480f4f15855f2fe92c83688e727adabd8eba13b89b7e919318cb3c6ca35 deb ^1\.2\.936\.0$' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_session_manager_plugin: unknown arch warns and skips without a download" {
  export HAS_AWS=1
  _LINUX_ARCH=riscv64
  : > "${MOCK_CALLS_FILE}"
  run _install_ubuntu_session_manager_plugin
  [ "$status" -eq 0 ]
  [[ "$output" == *"no pinned session-manager-plugin sha256 for riscv64; skipping"* ]]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}
