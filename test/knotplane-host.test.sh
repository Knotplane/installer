#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

test_root=$(mktemp -d)
trap 'rm -rf -- "$test_root"' EXIT

run_in_pseudoterminal() {
  local output=$1 command=$2 quoted
  if script --version >/dev/null 2>&1; then
    printf -v quoted '%q' "$command"
    script -q -e -c "bash $quoted" "$output" >/dev/null 2>&1
  else
    script -q "$output" bash "$command" >/dev/null 2>&1
  fi
}

mock_bin="$test_root/bin"
host_env="$test_root/etc/host.env"
install_dir="$test_root/opt/knotplane"
mkdir -p "$mock_bin" "$test_root/etc" "$install_dir/releases/first"
ln -s "$install_dir/releases/first" "$install_dir/current"
touch "$install_dir/releases/first/compose.yaml" "$install_dir/releases/first/Dockerfile" "$install_dir/releases/first/package.json"
cat > "$host_env" <<EOF
KNOTPLANE_INSTALL_DIR=$install_dir
KNOTPLANE_COMPOSE_PROJECT=knotplane-test
KNOTPLANE_ADMIN_PORT=4310
KNOTPLANE_BACKUP_DIR=$install_dir/backups
EOF
chmod 0600 "$host_env"
cat > "$mock_bin/curl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$mock_bin/docker" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${KNOTPLANE_TEST_LOG:?}"
if [[ $1 == info ]]; then exit 0; fi
if [[ $1 == image && $2 == inspect ]]; then
  # Simulate an old mutable tag that must not satisfy a digest-pinned release.
  [[ ${3:-} == traefik:v3.8 ]] && exit 0
  [[ -f ${KNOTPLANE_TEST_CACHE_READY:?} ]] && exit 0
  exit 1
fi
if [[ $1 == compose && $* == *' version'* ]]; then echo 'Docker Compose version v2'; exit 0; fi
if [[ $1 == compose && $* == *' config --images ingress'* ]]; then
  printf '%s\n' 'traefik:v3.8@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  exit 0
fi
if [[ $1 == compose && $* == *' --services --status running'* ]]; then printf '%s\n' control agent ingress; exit 0; fi
if [[ $1 == compose && $* == *' ps -q control'* ]]; then echo control-id; exit 0; fi
if [[ $1 == cp ]]; then touch "${@: -1}"; exit 0; fi
exit 0
EOF
cat > "$mock_bin/mv" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == -Tf ]]; then
  rm -f -- "$3"
  exec /bin/mv "$2" "$3"
fi
exec /bin/mv "$@"
EOF
chmod +x "$mock_bin/docker" "$mock_bin/curl" "$mock_bin/mv"

cat > "$mock_bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${KNOTPLANE_TEST_LOG:?}"
EOF
chmod +x "$mock_bin/systemctl"

cat > "$mock_bin/flock" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$mock_bin/flock"

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export PATH="$mock_bin:$PATH"
export KNOTPLANE_HOST_ENV="$host_env"
export KNOTPLANE_HOST_TEST_MODE=1
export KNOTPLANE_TEST_LOG="$test_root/docker.log"
export KNOTPLANE_TEST_CACHE_READY="$test_root/images-cached"

"$script_dir/knotplane-host" doctor
grep -Fq 'config --quiet' "$KNOTPLANE_TEST_LOG"
grep -Fq 'ps --services --status running' "$KNOTPLANE_TEST_LOG"

printf 'KNOTPLANE_INSTALL_DIR=$(touch %s/parser-was-sourced)\n' "$test_root" > "$host_env"
chmod 0600 "$host_env"
if "$script_dir/knotplane-host" status >/dev/null 2>&1; then
  echo 'host configuration must never be evaluated as shell code' >&2
  exit 1
fi
if [[ -e "$test_root/parser-was-sourced" ]]; then
  echo 'host configuration was evaluated as shell code' >&2
  exit 1
fi

cat > "$host_env" <<EOF
KNOTPLANE_INSTALL_DIR=$install_dir
KNOTPLANE_COMPOSE_PROJECT=knotplane-test
KNOTPLANE_ADMIN_PORT=4310
KNOTPLANE_BACKUP_DIR=$install_dir/backups
EOF
chmod 0600 "$host_env"

if "$script_dir/knotplane-host" uninstall >/dev/null 2>&1; then
  echo 'uninstall should require --yes' >&2
  exit 1
fi
if grep -Fq -- '--remove-orphans' "$script_dir/knotplane-host"; then
  echo 'host management must not remove Compose orphans' >&2
  exit 1
fi
if ! grep -Fq 'compose down' "$script_dir/knotplane-host"; then
  echo 'ordinary uninstall must stop only the managed project' >&2
  exit 1
fi
grep -Fq 'failed during Compose startup; restoring' "$script_dir/knotplane-host"
grep -Fq 'did not become ready; restoring' "$script_dir/knotplane-host"

archive_root="$test_root/core-0123456789abcdef0123456789abcdef01234567"
mkdir -p "$archive_root/src/bundled/templates/starters/demo"
ln -s src/bundled/templates/starters/demo "$archive_root/demo"
valid_archive="$test_root/valid-core.tar.gz"
tar -czf "$valid_archive" -C "$test_root" "$(basename "$archive_root")"
KNOTPLANE_HOST_LIBRARY=1 source "$script_dir/knotplane-host"
load_config
validate_release_archive "$valid_archive"

update_directory="$install_dir/update-control"
mkdir -p "$update_directory" "$test_root/systemd" "$test_root/systemd-runtime"
printf 'KNOTPLANE_UPDATE_DIRECTORY=%s\n' "$update_directory" >> "$host_env"
load_config
KNOTPLANE_SYSTEMD_UNIT_DIRECTORY="$test_root/systemd"
KNOTPLANE_SYSTEMD_RUNTIME_DIRECTORY="$test_root/systemd-runtime"
install_ui_update_units
grep -Fq 'update-from-ui' "$test_root/systemd/knotplane-update.service"
grep -Fq "PathChanged=$KNOTPLANE_UPDATE_DIRECTORY/request" "$test_root/systemd/knotplane-update.path"
grep -Fq 'enable --now knotplane-update.path' "$KNOTPLANE_TEST_LOG"

cat > "$update_directory/request" <<'EOF'
version=1
operation=update
request_id=11111111-1111-4111-8111-111111111111
requested_at=2026-12-27T00:00:00.000Z
requested_by=owner-1
EOF
command_update() { :; }
active_release_id() { printf '%s' v0.0.1; }
verified_latest_release() {
  UI_UPDATE_CURRENT_RELEASE=v0.0.1
  UI_UPDATE_LATEST_RELEASE=v0.1.0
  UI_UPDATE_AVAILABLE=true
}
require_root() { :; }
command_update_from_ui
grep -Fq '"state":"succeeded"' "$update_directory/status.json"
grep -Fq '"requestId":"11111111-1111-4111-8111-111111111111"' "$update_directory/status.json"
[[ ! -e "$update_directory/request" ]]

desktop_test_home="$test_root/home"
desktop_test_state="$desktop_test_home/.knotplane-docker-desktop"
mkdir -p "$desktop_test_state/update-control"
cat > "$desktop_test_state/desktop.env" <<'EOF'
KNOTPLANE_ADMIN_BIND=127.0.0.1
KNOTPLANE_UPDATE_DIRECTORY=/stale/path
KNOTPLANE_HTTPS_PORT=8443
EOF
HOME="$desktop_test_home"
desktop_set_update_directory "$desktop_test_state"
grep -Fxq "KNOTPLANE_UPDATE_DIRECTORY=$desktop_test_state/update-control" "$desktop_test_state/desktop.env"
if grep -Fq '/stale/path' "$desktop_test_state/desktop.env"; then
  echo 'Docker Desktop migration retained a stale update directory' >&2
  exit 1
fi

desktop_manifest="$test_root/desktop-images.env"
desktop_compose="$test_root/desktop-compose.yaml"
printf 'name: knotplane\nservices: {}\n' > "$desktop_compose"
desktop_compose_sha=$(sha256_file "$desktop_compose")
cat > "$desktop_manifest" <<EOF
KNOTPLANE_VERSION=v0.1.3
KNOTPLANE_COMPOSE_SHA256=$desktop_compose_sha
KNOTPLANE_CONTROL_IMAGE=ghcr.io/knotplane/control@sha256:1111111111111111111111111111111111111111111111111111111111111111
KNOTPLANE_AGENT_IMAGE=ghcr.io/knotplane/agent@sha256:2222222222222222222222222222222222222222222222222222222222222222
KNOTPLANE_MEDIA_WORKER_IMAGE=ghcr.io/knotplane/media-worker@sha256:3333333333333333333333333333333333333333333333333333333333333333
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/4444444444444444444444444444444444444444444444444444444444444444/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=4444444444444444444444444444444444444444444444444444444444444444
EOF
printf 'KNOTPLANE_VERSION=v0.1.2\n' > "$desktop_test_state/images.env"
printf 'name: old\n' > "$desktop_test_state/compose.yaml"
desktop_curl() {
  local output=''
  while (($#)); do
    case $1 in --output) output=$2; shift 2 ;; *) shift ;; esac
  done
  if [[ $output == *images.env ]]; then cp "$desktop_manifest" "$output"; else cp "$desktop_compose" "$output"; fi
}
curl() { desktop_curl "$@"; }
desktop_compose() { :; }
desktop_socket_available() { :; }
desktop_release_ready() { return 0; }
install_verified_host_command() { :; }
desktop_verified_update "$desktop_test_state"
grep -Fxq 'KNOTPLANE_VERSION=v0.1.3' "$desktop_test_state/images.env"
cmp -s "$desktop_compose" "$desktop_test_state/compose.yaml"
unset -f curl desktop_curl desktop_compose desktop_socket_available desktop_release_ready install_verified_host_command

prebuilt_dir="$RELEASES_DIR/v0.1.0"
mkdir -p "$prebuilt_dir"
printf 'name: knotplane\n' > "$prebuilt_dir/compose.yaml"
compose_sha=$(sha256sum "$prebuilt_dir/compose.yaml" | awk '{print $1}')
control_sha=1111111111111111111111111111111111111111111111111111111111111111
agent_sha=2222222222222222222222222222222222222222222222222222222222222222
media_sha=3333333333333333333333333333333333333333333333333333333333333333
host_sha=4444444444444444444444444444444444444444444444444444444444444444
cat > "$prebuilt_dir/images.env" <<EOF
KNOTPLANE_VERSION=v0.1.0
KNOTPLANE_COMPOSE_SHA256=$compose_sha
KNOTPLANE_CONTROL_IMAGE=ghcr.io/knotplane/control@sha256:$control_sha
KNOTPLANE_AGENT_IMAGE=ghcr.io/knotplane/agent@sha256:$agent_sha
KNOTPLANE_MEDIA_WORKER_IMAGE=ghcr.io/knotplane/media-worker@sha256:$media_sha
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/$host_sha/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=$host_sha
EOF
validate_release_directory "$prebuilt_dir"
activate_release v0.1.0
grep -Fq "pull ghcr.io/knotplane/control@sha256:$control_sha" "$KNOTPLANE_TEST_LOG"
grep -Fq "pull ghcr.io/knotplane/agent@sha256:$agent_sha" "$KNOTPLANE_TEST_LOG"
grep -Fq "pull ghcr.io/knotplane/media-worker@sha256:$media_sha" "$KNOTPLANE_TEST_LOG"
grep -Fq 'pull traefik:v3.8@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$KNOTPLANE_TEST_LOG"
if grep -Fq ' build ' "$KNOTPLANE_TEST_LOG"; then
  echo 'prebuilt releases must not build images on the host' >&2
  exit 1
fi

log_before=$(wc -l < "$KNOTPLANE_TEST_LOG")
touch "$KNOTPLANE_TEST_CACHE_READY"
require_root() { :; }
command_rollback --release-id first
rollback_log="$test_root/rollback.log"
sed -n "$((log_before + 1)),\$p" "$KNOTPLANE_TEST_LOG" > "$rollback_log"
grep -Fq 'compose' "$rollback_log"
grep -Fq 'up --detach --no-build' "$rollback_log"
if grep -Eq '(^| )pull |(^| )build ' "$rollback_log"; then
  echo 'rollback should use cached source and ingress images without network or build' >&2
  exit 1
fi

log_before=$(wc -l < "$KNOTPLANE_TEST_LOG")
command_rollback --release-id v0.1.0
prebuilt_rollback_log="$test_root/prebuilt-rollback.log"
sed -n "$((log_before + 1)),\$p" "$KNOTPLANE_TEST_LOG" > "$prebuilt_rollback_log"
grep -Fq 'up --detach --no-build' "$prebuilt_rollback_log"
if grep -Eq '(^| )pull |(^| )build ' "$prebuilt_rollback_log"; then
  echo 'rollback should use cached GHCR images without network or build' >&2
  exit 1
fi

sed -i.bak 's#KNOTPLANE_VERSION=v0.1.0#KNOTPLANE_VERSION=v0.1.0-preview#' "$prebuilt_dir/images.env"
if (validate_release_directory "$prebuilt_dir") >/dev/null 2>&1; then
  echo 'prebuilt release versions must use the publisher stable-version syntax' >&2
  exit 1
fi
mv "$prebuilt_dir/images.env.bak" "$prebuilt_dir/images.env"

sed -i.bak 's#KNOTPLANE_VERSION=v0.1.0#KNOTPLANE_VERSION=v9.9.9#' "$prebuilt_dir/images.env"
if (validate_release_directory "$prebuilt_dir") >/dev/null 2>&1; then
  echo 'prebuilt release directory must match its immutable manifest version' >&2
  exit 1
fi
mv "$prebuilt_dir/images.env.bak" "$prebuilt_dir/images.env"

rm "$archive_root/demo"
ln -s ../../etc "$archive_root/demo"
invalid_archive="$test_root/invalid-core.tar.gz"
tar -czf "$invalid_archive" -C "$test_root" "$(basename "$archive_root")"
if (validate_release_archive "$invalid_archive") >/dev/null 2>&1; then
  echo 'release archive with a non-standard symlink must be rejected' >&2
  exit 1
fi

# A public setup URL is only emitted after the host has a trusted TLS path.
# The pseudo-terminal keeps the one-time secret out of the test's CI output.
cat > "$host_env" <<EOF
KNOTPLANE_INSTALL_DIR=$install_dir
KNOTPLANE_COMPOSE_PROJECT=knotplane-test
KNOTPLANE_ADMIN_PORT=4310
KNOTPLANE_ADMIN_IP=8.8.8.8
KNOTPLANE_HTTP_PORT=80
KNOTPLANE_HTTPS_PORT=443
KNOTPLANE_ROUTE_BIND=0.0.0.0
KNOTPLANE_ACME_RESOLVER=letsencrypt
KNOTPLANE_BACKUP_DIR=$install_dir/backups
EOF
chmod 0600 "$host_env"
setup_url_script="$test_root/setup-url.sh"
setup_url_output="$test_root/setup-url.out"
cat > "$setup_url_script" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
KNOTPLANE_HOST_LIBRARY=1 source "$script_dir/knotplane-host"
require_root() { :; }
require_docker() { :; }
read_setup_token() { printf '%s' 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef'; }
public_setup_tls_ready() { return 1; }
command_setup_url
EOF
chmod 0700 "$setup_url_script"
run_in_pseudoterminal "$setup_url_output" "$setup_url_script"
grep -Fq 'http://localhost:4310/setup#token=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef' "$setup_url_output"
if grep -Fq 'https://8.8.8.8/setup#token=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef' "$setup_url_output"; then
  echo 'unverified public TLS must not receive a setup token URL' >&2
  exit 1
fi
grep -Fq 'certificate is still pending' "$setup_url_output"
sed -i.bak 's/public_setup_tls_ready() { return 1; }/public_setup_tls_ready() { return 0; }/' "$setup_url_script"
run_in_pseudoterminal "$setup_url_output" "$setup_url_script"
grep -Fq 'https://8.8.8.8/setup#token=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef' "$setup_url_output"
grep -Fq 'http://localhost:4310/setup#token=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef' "$setup_url_output"

echo 'knotplane-host tests passed'
