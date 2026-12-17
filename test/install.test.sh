#!/usr/bin/env bash
set -Eeuo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly INSTALLER="$ROOT/install.sh"

fail() { printf 'not ok - %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$1"; }

test_static_safety() {
  ! grep -Eq 'curl[^\n]*\|[^\n]*(sudo[[:space:]]+)?(ba)?sh' "$INSTALLER" || fail "installer pipes curl into a shell"
  grep -Fq -- '--proto '\''=https'\''' "$INSTALLER" || fail "downloads do not restrict the protocol"
  grep -Fq 'sha256sum --check --status' "$INSTALLER" || fail "source checksum verification is absent"
  grep -Fq 'KNOTPLANE_ADMIN_BIND=127.0.0.1' "$INSTALLER" || fail "management UI is not loopback-bound"
  pass "download, checksum, and loopback safeguards exist"
}

test_dry_run() {
  local output fixture mock_dir
  fixture="$(mktemp)"
  mock_dir="$(mktemp -d)"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "$fixture"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "x86_64\\n"' > "$mock_dir/uname"
  chmod 0755 "$mock_dir/uname"
  output="$(PATH="$mock_dir:$PATH" KNOTPLANE_OS_RELEASE_FILE="$fixture" bash "$INSTALLER" --dry-run --skip-resource-check \
    --core-ref 0123456789abcdef0123456789abcdef01234567 \
    --source-url https://codeload.github.com/Knotplane/core/tar.gz/0123456789abcdef0123456789abcdef01234567 \
    --source-sha256 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef 2>&1)" || fail "dry-run rejected a fixed release: $output"
  rm -f "$fixture"
  rm -rf -- "$mock_dir"
  [[ "$output" == *"Validated Ubuntu 24.04"* ]] || fail "dry-run did not report platform validation"
  [[ "$output" == *"Would install Docker if needed"* ]] || fail "dry-run did not report its plan"
  pass "dry-run validates a fixed source release without changing the host"
}

test_stdin_invocation() {
  local output fixture mock_dir
  fixture="$(mktemp)"
  mock_dir="$(mktemp -d)"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "$fixture"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "x86_64\\n"' > "$mock_dir/uname"
  chmod 0755 "$mock_dir/uname"
  output="$(cat "$INSTALLER" | PATH="$mock_dir:$PATH" KNOTPLANE_OS_RELEASE_FILE="$fixture" bash -s -- --dry-run --skip-resource-check \
    --core-ref 0123456789abcdef0123456789abcdef01234567 \
    --source-url https://codeload.github.com/Knotplane/core/tar.gz/0123456789abcdef0123456789abcdef01234567 \
    --source-sha256 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef 2>&1)" || fail "stdin installer invocation failed: $output"
  rm -f "$fixture"
  rm -rf -- "$mock_dir"
  [[ "$output" == *"Validated Ubuntu 24.04"* ]] || fail "stdin installer did not run its dry-run plan"
  pass "installer supports pipe-to-bash invocation without a sibling file"
}

test_rejects_unpinned_source() {
  if bash "$INSTALLER" --dry-run --skip-resource-check --core-ref main --source-url https://codeload.github.com/Knotplane/core/tar.gz/0123456789abcdef0123456789abcdef01234567 --source-sha256 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef >/dev/null 2>&1; then
    fail "installer accepted a mutable source reference"
  fi
  pass "mutable source references are rejected"
}

test_failure_recovery_guards() {
  grep -Fq 'readonly INSTALL_MARKER=' "$INSTALLER" || fail "incomplete-install marker is absent"
  grep -Fq 'START_ATTEMPTED' "$INSTALLER" || fail "startup recovery state is absent"
  grep -Fq 'rm -f -- "${INSTALL_ROOT}/current" "${INSTALL_ROOT}/releases/history"' "$INSTALLER" || fail "failed startup does not clear activation pointers"
  grep -Fq 'temporary="$(mktemp "${WORK_DIR}/knotplane-host.XXXXXX")"' "$INSTALLER" || fail "host command temp file is not isolated in the work directory"
  pass "failure recovery retains only safely resumable startup state"
}

test_static_safety
test_dry_run
test_stdin_invocation
test_rejects_unpinned_source
test_failure_recovery_guards
