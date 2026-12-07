#!/usr/bin/env bash
# Checks that a libs package refuses to build next to media_kit's stock libs.
#
# Builds a throwaway copy of example/ with media_kit_libs_video (media_kit's
# umbrella, which pulls in media_kit_libs_<platform>_video) added, and expects
# the build to fail with the media_kit_hdr_libs_<platform> guard message.
#
# Usage: .github/scripts/duplicate_libmpv_guard.sh [macos|ios|windows]
#
# With no argument the platform follows the host: macos on macOS, windows on
# Windows (Git Bash). ios needs a macOS host. Set KEEP_GUARD_TMP=1 to keep the
# scratch copy and its build log.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

host_platform() {
  case "$(uname -s)" in
    Darwin) echo macos ;;
    MINGW* | MSYS* | CYGWIN*) echo windows ;;
    *) echo unsupported ;;
  esac
}

platform="${1:-$(host_platform)}"
case "${platform}" in
  macos) build_args=(macos --debug) ;;
  ios) build_args=(ios --simulator --debug --no-codesign) ;;
  windows) build_args=(windows --debug) ;;
  *)
    echo "duplicate_libmpv_guard: run on macOS or Windows, or pass macos|ios|windows (got '${platform}')" >&2
    exit 2
    ;;
esac

ours="media_kit_hdr_libs_${platform}"
stock="media_kit_libs_${platform}_video"
expected="${ours} and ${stock} both ship libmpv; depend on only one (see the media_kit_hdr README)."

scratch="$(mktemp -d)"
cleanup() {
  if [[ "${KEEP_GUARD_TMP:-0}" == 1 ]]; then
    echo "duplicate_libmpv_guard: kept ${scratch}" >&2
  else
    rm -rf "${scratch}" || true
  fi
}
trap cleanup EXIT

# The example resolves media_kit_hdr and the libs packages through the pub
# workspace, so copy the whole checkout (tracked and untracked, not ignored
# files: no build output), not example/ alone.
(
  cd "${repo_root}"
  git ls-files -z --cached --others --exclude-standard |
    tar --null -T - -cf - |
    tar -xf - -C "${scratch}"
)

app="${scratch}/example"
log="${scratch}/build.log"

(
  cd "${app}"
  flutter pub add media_kit_libs_video
)

echo "duplicate_libmpv_guard: flutter build ${build_args[*]} (expected to fail)"
status=0
(
  cd "${app}"
  flutter build "${build_args[@]}"
) >"${log}" 2>&1 || status=$?

fail() {
  echo "duplicate_libmpv_guard: FAIL: $1" >&2
  echo "----- last 80 lines of the build log -----" >&2
  tail -n 80 "${log}" >&2
  exit 1
}

if [[ "${status}" -eq 0 ]]; then
  fail "the build succeeded with both ${ours} and ${stock}"
fi
grep -q "media_kit_hdr_libs_" "${log}" || fail "the output never mentions media_kit_hdr_libs_"
grep -q "media_kit_libs_" "${log}" || fail "the output never mentions media_kit_libs_"
# CMake rewraps long FATAL_ERROR text, so compare with whitespace collapsed.
tr -s '[:space:]' ' ' <"${log}" | grep -qF "${expected}" ||
  fail "the build failed (exit ${status}) without the guard message: ${expected}"

echo "duplicate_libmpv_guard: PASS: ${platform} build stopped (exit ${status}) with the guard message"
