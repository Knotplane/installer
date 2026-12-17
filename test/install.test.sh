#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly INSTALLER="$ROOT/install.sh"
readonly DIGEST='0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'

KNOTPLANE_INSTALLER_LIBRARY=1 source "$INSTALLER"

fail() { printf 'not ok - %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$1"; }

make_manifest() {
  local path="$1" control="$2"
  cat > "$path" <<EOF
KNOTPLANE_VERSION=v0.1.0
KNOTPLANE_COMPOSE_SHA256=$DIGEST
KNOTPLANE_CONTROL_IMAGE=$control
KNOTPLANE_AGENT_IMAGE=ghcr.io/knotplane/agent@sha256:$DIGEST
KNOTPLANE_MEDIA_WORKER_IMAGE=ghcr.io/knotplane/media-worker@sha256:$DIGEST
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/$DIGEST/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=$DIGEST
EOF
}

make_fixture_environment() {
  fixture_root=$(mktemp -d)
  fixture_os="$fixture_root/os-release"
  fixture_manifest="$fixture_root/images.env"
  fixture_bin="$fixture_root/bin"
  mkdir -p "$fixture_bin"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "$fixture_os"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "x86_64\\n"' > "$fixture_bin/uname"
  cat > "$fixture_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
output=''
while (($#)); do
  case "$1" in
    --output) output="$2"; shift 2 ;;
    --proto) shift 2 ;;
    --fail|--show-error|--silent|--location|--tlsv1.2) shift ;;
    https://*) shift ;;
    *) printf 'unexpected curl argument: %s\n' "$1" >&2; exit 64 ;;
  esac
done
cp "$KNOTPLANE_MANIFEST_FIXTURE" "$output"
EOF
  chmod 0755 "$fixture_bin/uname" "$fixture_bin/curl"
}

cleanup_fixture_environment() { rm -rf -- "$fixture_root"; }

run_dry() {
  PATH="$fixture_bin:$PATH" KNOTPLANE_OS_RELEASE_FILE="$fixture_os" KNOTPLANE_MANIFEST_FIXTURE="$fixture_manifest" \
    bash "$INSTALLER" --dry-run --skip-resource-check --manifest-url https://example.invalid/images.env 2>&1
}

test_static_safety() {
  ! grep -Eq '(^|[[:space:]])(docker[[:space:]]+compose|docker)[^\n]*[[:space:]]build([[:space:]]|$)' "$INSTALLER" || fail "installer must not build images"
  ! grep -Fq 'CORE_SOURCE_URL' "$INSTALLER" || fail "installer must not fetch source archives"
  grep -Fq 'DEFAULT_MANIFEST_URL="${RELEASE_ORIGIN}/images.env"' "$INSTALLER" || fail "installer does not default to images.env"
  grep -Fq 'docker pull "$KNOTPLANE_MEDIA_WORKER_IMAGE"' "$INSTALLER" || fail "media-worker image is not explicitly pulled"
  grep -Fq 'compose_release pull control agent ingress' "$INSTALLER" || fail "compose images are not pulled"
  grep -Fq 'env -u KNOTPLANE_VERSION -u KNOTPLANE_CONTROL_IMAGE -u KNOTPLANE_AGENT_IMAGE -u KNOTPLANE_MEDIA_WORKER_IMAGE' "$INSTALLER" || fail "inherited image variables can override the manifest"
  grep -Fq 'wait_for_required_services' "$INSTALLER" || fail "activation does not wait for all managed services"
  grep -Fq 'KNOTPLANE_ADMIN_BIND=127.0.0.1' "$INSTALLER" || fail "management UI is not loopback-bound"
  grep -Fq 'chmod 0755 "$RELEASE_DIR"' "$INSTALLER" || fail "release directory is not made non-writable after a permissive umask"
  grep -Fq '(( (8#$mode & 8#22) == 0 ))' "$INSTALLER" || fail "stored release validation accepts group- or world-writable metadata"
  pass "installer uses pinned GHCR images without a source build"
}

test_dry_run() {
  make_fixture_environment
  make_manifest "$fixture_manifest" "ghcr.io/knotplane/control@sha256:$DIGEST"
  local output
  output="$(run_dry)" || fail "dry-run rejected a valid image release: $output"
  [[ "$output" == *'immutable GHCR release v0.1.0'* ]] || fail "dry-run did not identify the image release"
  [[ "$output" == *'pull GHCR images'* ]] || fail "dry-run did not report image pulls"
  cleanup_fixture_environment
  pass "dry-run validates immutable image releases without changing the host"
}

test_stdin_invocation() {
  make_fixture_environment
  make_manifest "$fixture_manifest" "ghcr.io/knotplane/control@sha256:$DIGEST"
  local output
  output="$(cat "$INSTALLER" | PATH="$fixture_bin:$PATH" KNOTPLANE_OS_RELEASE_FILE="$fixture_os" KNOTPLANE_MANIFEST_FIXTURE="$fixture_manifest" bash -s -- --dry-run --skip-resource-check --manifest-url https://example.invalid/images.env 2>&1)" || fail "stdin installer invocation failed: $output"
  [[ "$output" == *'immutable GHCR release v0.1.0'* ]] || fail "stdin installer did not validate image release"
  cleanup_fixture_environment
  pass "installer supports pipe-to-Bash invocation without a sibling file"
}

test_rejects_invalid_image() {
  make_fixture_environment
  make_manifest "$fixture_manifest" "ghcr.io/knotplane/control:v0.1.0"
  if run_dry >/dev/null 2>&1; then fail "installer accepted a mutable image tag"; fi
  cleanup_fixture_environment
  pass "mutable or malformed image names are rejected"
}

test_manifest_contract() {
  make_fixture_environment
  make_manifest "$fixture_manifest" "ghcr.io/knotplane/control@sha256:$DIGEST"
  printf 'UNEXPECTED=value\n' >> "$fixture_manifest"
  if run_dry >/dev/null 2>&1; then fail "installer accepted extra image-manifest data"; fi
  cleanup_fixture_environment
  pass "image manifest accepts exactly the documented fields"
}

test_rejects_tampered_resume_files() {
  make_fixture_environment
  local release_dir="$fixture_root/release" compose_sha
  mkdir -p "$release_dir"
  printf 'services:\n  control:\n    image: example\n' > "$release_dir/compose.yaml"
  compose_sha="$(sha256sum "$release_dir/compose.yaml" | awk '{print $1}')"
  cat > "$fixture_manifest" <<EOF
KNOTPLANE_VERSION=v0.1.0
KNOTPLANE_COMPOSE_SHA256=$compose_sha
KNOTPLANE_CONTROL_IMAGE=ghcr.io/knotplane/control@sha256:$DIGEST
KNOTPLANE_AGENT_IMAGE=ghcr.io/knotplane/agent@sha256:$DIGEST
KNOTPLANE_MEDIA_WORKER_IMAGE=ghcr.io/knotplane/media-worker@sha256:$DIGEST
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/$DIGEST/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=$DIGEST
EOF
  cp "$fixture_manifest" "$release_dir/images.env"
  KNOTPLANE_COMPOSE_SHA256="$compose_sha"
  MANIFEST_FILE="$fixture_manifest"
  KNOTPLANE_INSTALLER_TEST_MODE=1 release_files_valid "$release_dir" || fail "valid retained release was rejected"
  printf '# tampered\n' >> "$release_dir/compose.yaml"
  if KNOTPLANE_INSTALLER_TEST_MODE=1 release_files_valid "$release_dir"; then
    fail "tampered retained Compose file was accepted"
  fi
  cleanup_fixture_environment
  pass "tampered resumed release files are rejected before Docker runs"
}

test_release_metadata_permissions() {
  local permission_root metadata_path observed original_umask
  permission_root=$(mktemp -d)
  metadata_path="$permission_root/metadata"
  original_umask=$(umask)
  umask 0002
  mkdir "$permission_root/release"
  umask "$original_umask"
  chmod 0755 "$permission_root/release"
  observed=$(stat -c '%a' "$permission_root/release" 2>/dev/null || stat -f '%Lp' "$permission_root/release")
  [[ $observed == 755 ]] || fail "release directory remains group-writable after umask 0002"
  : > "$metadata_path"

  # Exercise the installer permission gate with Linux stat output. The local
  # test host is not root, so ownership is deliberately supplied by this
  # narrow shell-function fixture.
  stat() {
    if [[ ${1:-} == -c ]]; then
      printf '0 %s\n' "$KNOTPLANE_FAKE_STAT_MODE"
      return
    fi
    command stat "$@"
  }
  KNOTPLANE_FAKE_STAT_MODE=775
  if safe_root_owned_path "$metadata_path"; then
    fail "group-writable release metadata was accepted"
  fi
  KNOTPLANE_FAKE_STAT_MODE=664
  if safe_root_owned_path "$metadata_path"; then
    fail "group-writable release file was accepted"
  fi
  KNOTPLANE_FAKE_STAT_MODE=2775
  if safe_root_owned_path "$metadata_path"; then
    fail "group-writable setgid release directory was accepted"
  fi
  KNOTPLANE_FAKE_STAT_MODE=1777
  if safe_root_owned_path "$metadata_path"; then
    fail "world-writable sticky release directory was accepted"
  fi
  KNOTPLANE_FAKE_STAT_MODE=2755
  safe_root_owned_path "$metadata_path" || fail "non-writable setgid release directory was rejected"
  KNOTPLANE_FAKE_STAT_MODE=755
  safe_root_owned_path "$metadata_path" || fail "non-writable release metadata was rejected"
  unset -f stat
  rm -rf -- "$permission_root"
  pass "release metadata rejects unsafe modes after a permissive umask"
}

test_requires_all_compose_services() {
  compose_release() { printf 'control\n'; }
  if required_services_running; then
    fail "installer accepted a release with missing agent and ingress"
  fi
  compose_release() { printf 'control\nagent\ningress\n'; }
  required_services_running || fail "installer rejected all required services"
  pass "activation requires control, agent, and ingress"
}

test_static_safety
test_dry_run
test_stdin_invocation
test_rejects_invalid_image
test_manifest_contract
test_rejects_tampered_resume_files
test_release_metadata_permissions
test_requires_all_compose_services
