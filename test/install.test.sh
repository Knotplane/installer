#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly INSTALLER="$ROOT/install.sh"
readonly DIGEST='0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'

unset DOCKER_HOST DOCKER_CONTEXT
KNOTPLANE_INSTALLER_LIBRARY=1 source "$INSTALLER"

fail() { printf 'not ok - %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$1"; }

run_in_pseudoterminal() {
  local output=$1 command=$2 quoted
  if script --version >/dev/null 2>&1; then
    printf -v quoted '%q' "$command"
    script -q -e -c "bash $quoted" "$output" >/dev/null 2>&1
  else
    script -q "$output" bash "$command" >/dev/null 2>&1
  fi
}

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
  printf '%s\n' '#!/usr/bin/env bash' 'case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; *) exit 1 ;; esac' > "$fixture_bin/uname"
  cat > "$fixture_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
output=''
while (($#)); do
  case "$1" in
    --output) output="$2"; shift 2 ;;
    --proto) shift 2 ;;
    --fail|--show-error|--silent|--location|--tlsv1.2) shift ;;
    https://*) url="$1"; shift ;;
    *) printf 'unexpected curl argument: %s\n' "$1" >&2; exit 64 ;;
  esac
done
[[ -z "${KNOTPLANE_EXPECTED_URL:-}" || "$url" == "$KNOTPLANE_EXPECTED_URL" ]] || exit 91
cp "$KNOTPLANE_MANIFEST_FIXTURE" "$output"
EOF
  cat > "$fixture_bin/docker" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *' context inspect '*) printf '%s\n' 'unix:///var/run/docker.sock' ;;
  *) exit 92 ;;
esac
EOF
  chmod 0755 "$fixture_bin/uname" "$fixture_bin/curl" "$fixture_bin/docker"
}

cleanup_fixture_environment() { rm -rf -- "$fixture_root"; }

run_dry() {
  PATH="$fixture_bin:$PATH" KNOTPLANE_OS_RELEASE_FILE="$fixture_os" KNOTPLANE_MANIFEST_FIXTURE="$fixture_manifest" \
    bash "$INSTALLER" --dry-run --skip-resource-check --manifest-url https://example.invalid/images.env "$@" 2>&1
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
  grep -Fq -- '--noproxy' "$INSTALLER" || fail "public TLS verification can be diverted through a proxy"
  grep -Fq -- '--connect-to "${PUBLIC_IP}:443:127.0.0.1:443"' "$INSTALLER" || fail "public TLS verification does not target the local ingress"
  grep -Fq 'sudo bash -s -- --local-only' "$ROOT/.github/workflows/smoke.yml" || fail "CI does not opt out of public ingress"
  pass "installer uses pinned GHCR images without a source build"
}

test_public_ipv4_selection() {
  local value
  for value in 8.8.8.8 1.1.1.1 172.15.0.1 172.32.0.1; do
    is_public_ipv4 "$value" || fail "public IPv4 was rejected: $value"
  done
  for value in 001.1.1.1 10.0.0.1 100.64.0.1 127.0.0.1 169.254.1.1 172.16.0.1 192.168.1.1 192.0.2.1 198.51.100.1 203.0.113.1 224.0.0.1 8.8.8.256; do
    if is_public_ipv4 "$value"; then fail "non-public IPv4 was accepted: $value"; fi
  done
  pass "public IPv4 selection rejects local and special-use addresses"
}

test_network_options() {
  NETWORK_MODE=auto; PUBLIC_IP=''; PUBLIC_IP_SPECIFIED=0; LOCAL_ONLY_SPECIFIED=0
  parse_args --public-ip 8.8.8.8
  [[ $NETWORK_MODE == public && $PUBLIC_IP == 8.8.8.8 ]] || fail "--public-ip did not select public ingress"
  if (NETWORK_MODE=auto; PUBLIC_IP_SPECIFIED=0; LOCAL_ONLY_SPECIFIED=0; parse_args --local-only --public-ip 8.8.8.8) >/dev/null 2>&1; then
    fail "conflicting network options were accepted"
  fi
  if (NETWORK_MODE=auto; PUBLIC_IP_SPECIFIED=0; LOCAL_ONLY_SPECIFIED=0; parse_args --public-ip 8.8.8.8 --local-only) >/dev/null 2>&1; then
    fail "reversed conflicting network options were accepted"
  fi
  if (NETWORK_MODE=auto; PUBLIC_IP_SPECIFIED=0; LOCAL_ONLY_SPECIFIED=0; parse_args --public-ip 10.0.0.1) >/dev/null 2>&1; then
    fail "private explicit public IP was accepted"
  fi
  pass "network options require an unambiguous public IPv4"
}

test_direct_interface_detection() {
  ip() {
    printf '%s\n' '2: eth0    inet 10.0.0.4/24 scope global' '3: eth1    inet 8.8.8.8/32 scope global'
  }
  [[ $(detect_direct_public_ipv4) == 8.8.8.8 ]] || fail "did not select the public address on a local interface"
  unset -f ip
  ip() { printf '%s\n' '2: eth0    inet 10.0.0.4/24 scope global'; }
  if detect_direct_public_ipv4 >/dev/null; then fail "selected a private local interface address"; fi
  unset -f ip
  pass "automatic public mode only selects a local public interface address"
}

test_tty_setup_urls() {
  local script output token noninteractive_output
  make_fixture_environment
  script="$fixture_root/tty-next-steps.sh"
  output="$fixture_root/tty-next-steps.out"
  token='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef'
  cat > "$script" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
KNOTPLANE_INSTALLER_LIBRARY=1 source "$INSTALLER"
KNOTPLANE_VERSION=v0.1.0
NETWORK_MODE=public
PUBLIC_IP=8.8.8.8
read_setup_token() { printf '%s' '$token'; }
verify_public_admin_tls() { return 1; }
print_next_steps
EOF
  chmod 0700 "$script"
  run_in_pseudoterminal "$output" "$script" || fail "interactive pending TLS instructions failed"
  grep -Fq "http://localhost:4310/setup#token=$token" "$output" || fail "interactive local setup URL was omitted"
  if grep -Fq "https://8.8.8.8/setup#token=$token" "$output"; then
    fail "unverified public TLS output exposed the setup token"
  fi
  grep -Fq 'certificate is still pending' "$output" || fail "pending TLS guidance was omitted"

  sed -i.bak 's/verify_public_admin_tls() { return 1; }/verify_public_admin_tls() { return 0; }/' "$script"
  run_in_pseudoterminal "$output" "$script" || fail "interactive verified TLS instructions failed"
  grep -Fq "https://8.8.8.8/setup#token=$token" "$output" || fail "trusted public setup URL was omitted"
  grep -Fq "http://localhost:4310/setup#token=$token" "$output" || fail "trusted local setup URL was omitted"

  NETWORK_MODE=public
  PUBLIC_IP=8.8.8.8
  KNOTPLANE_VERSION=v0.1.0
  read_setup_token() { printf '%s' "$token"; }
  noninteractive_output=$(print_next_steps)
  [[ $noninteractive_output != *"$token"* ]] || fail "non-interactive output exposed a setup token"
  [[ $noninteractive_output == *'interactive terminal'* ]] || fail "non-interactive output did not explain token handling"
  unset -f read_setup_token
  cleanup_fixture_environment
  pass "setup URLs require a terminal and expose public tokens only after TLS verification"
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

test_linux_docker_modes() {
  local output distro version suite row
  make_fixture_environment
  make_manifest "$fixture_manifest" "ghcr.io/knotplane/control@sha256:$DIGEST"
  # Do not inspect the developer or CI runner's real Docker context.
  cat > "$fixture_bin/docker" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *' context inspect '*) printf '%s\n' "${FIXTURE_DOCKER_ENDPOINT:-unix:///var/run/docker.sock}" ;;
  *' compose version '*) [[ ${FIXTURE_COMPOSE_PRESENT:-1} == 1 ]] ;;
  *' info '*) printf '%s\n' "${FIXTURE_DOCKER_OS:-linux}" ;;
  *) exit 92 ;;
esac
EOF
  chmod 0755 "$fixture_bin/docker"
  for row in 'ubuntu:22.04:jammy' 'ubuntu:24.04:noble' 'ubuntu:26.04:resolute' 'debian:12:bookworm' 'debian:13:trixie'; do
    IFS=: read -r distro version suite <<<"$row"
    printf 'ID=%s\nVERSION_ID="%s"\n' "$distro" "$version" > "$fixture_os"
    output="$(run_dry --check)" || fail "$distro $version was rejected: $output"
    [[ "$output" == *"linux/$distro ($suite)"* ]] || fail "incorrect APT repository for $distro $version"
  done

  for row in 'rocky:8.10:rocky:8' 'rocky:9.7:rocky:9' 'rocky:10.1:rocky:10' 'almalinux:8.10:alma:8' 'almalinux:9.7:alma:9' 'almalinux:10.1:alma:10' 'rhel:8.10:rhel:8' 'rhel:9.7:rhel:9' 'rhel:10.1:rhel:10' 'ol:8.10:oracle:8' 'ol:9.7:oracle:9' 'ol:10.1:oracle:10' 'centos:9:centos:9' 'centos:10:centos:10' 'fedora:43:fedora:43' 'fedora:44:fedora:44' 'fedora:45:fedora:45'; do
    local repo release
    IFS=: read -r distro version repo release <<<"$row"
    printf 'ID=%s\nVERSION_ID="%s"\n' "$distro" "$version" > "$fixture_os"
    output="$(run_dry --check)" || fail "$distro $version was rejected: $output"
    [[ "$output" == *"linux/$repo/$release/x86_64/stable"* ]] || fail "incorrect RPM repository for $distro $version"
  done
  printf '%s\n' '#!/usr/bin/env bash' 'case "$1" in -s) echo Linux ;; -m) echo aarch64 ;; *) exit 1 ;; esac' > "$fixture_bin/uname"
  output="$(run_dry --check)" || fail 'Fedora ARM64 dry-run failed'
  [[ "$output" == *'linux/fedora/45/aarch64/stable'* ]] || fail 'ARM64 RPM repository was not selected'
  printf 'ID=amzn\nVERSION_ID="2023"\n' > "$fixture_os"
  if output="$(run_dry)"; then fail 'unsupported automatic Docker installation was accepted'; fi
  [[ "$output" == *'pass --skip-docker-install'* ]] || fail 'missing guidance for unsupported automatic installation'

  output="$(run_dry --skip-docker-install)" || fail "existing-Docker dry-run was rejected: $output"
  [[ "$output" == *'Would reuse Docker'* && "$output" != *'download.docker.com'* ]] || fail 'existing-Docker mode planned package changes'

  if output="$(FIXTURE_COMPOSE_PRESENT=0 run_dry --skip-docker-install)"; then fail 'missing Compose was accepted'; fi
  [[ "$output" == *'Compose plugin is missing'* ]] || fail 'missing Compose guidance was not emitted'

  if output="$(FIXTURE_DOCKER_OS=windows run_dry --skip-docker-install)"; then fail 'non-Linux daemon was accepted'; fi
  [[ "$output" == *'Linux Docker daemon is unavailable'* ]] || fail 'missing daemon guidance was not emitted'

  if output="$(FIXTURE_DOCKER_ENDPOINT=ssh://external.example run_dry --skip-docker-install)"; then fail 'remote Docker context was accepted'; fi
  [[ "$output" == *'local rootful Docker socket'* ]] || fail 'remote context guidance was not emitted'
  if output="$(DOCKER_HOST=tcp://external.example:2376 run_dry)"; then fail 'remote DOCKER_HOST was accepted'; fi

  printf '%s\n' '#!/usr/bin/env bash' 'case "$1" in -s) echo MINGW64_NT ;; -m) echo aarch64 ;; esac' > "$fixture_bin/uname"
  if output="$(run_dry --skip-docker-install)"; then fail 'non-Linux host was accepted'; fi
  [[ "$output" == *'requires a Linux host'* ]] || fail 'missing non-Linux host guidance'
  cleanup_fixture_environment
  pass "Linux Docker modes select signed distro repositories and reject unsupported or remote paths"
}

make_main_fixture() {
  fixture_root=$(mktemp -d)
  fixture_os="$fixture_root/os-release"
  fixture_bin="$fixture_root/bin"
  fixture_install="$fixture_root/opt/knotplane"
  fixture_config="$fixture_root/etc/knotplane"
  fixture_manifest="$fixture_root/images.env"
  fixture_compose="$fixture_root/compose.release.yaml"
  fixture_host_command="$fixture_root/knotplane-host"
  fixture_installer="$fixture_root/install.sh"
  mkdir -p "$fixture_bin"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "$fixture_os"
  printf 'services:\n  control:\n    image: example\n' > "$fixture_compose"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$fixture_host_command"
  chmod 0755 "$fixture_host_command"
  local compose_sha host_sha
  compose_sha=$(sha256sum "$fixture_compose" | awk '{print $1}')
  host_sha=$(sha256sum "$fixture_host_command" | awk '{print $1}')
  cat > "$fixture_manifest" <<EOF
KNOTPLANE_VERSION=v0.1.0
KNOTPLANE_COMPOSE_SHA256=$compose_sha
KNOTPLANE_CONTROL_IMAGE=ghcr.io/knotplane/control@sha256:$DIGEST
KNOTPLANE_AGENT_IMAGE=ghcr.io/knotplane/agent@sha256:$DIGEST
KNOTPLANE_MEDIA_WORKER_IMAGE=ghcr.io/knotplane/media-worker@sha256:$DIGEST
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/$host_sha/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=$host_sha
EOF
  cat > "$fixture_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
output=''
url=''
while (($#)); do
  case $1 in
    --output) output=$2; shift 2 ;;
    --proto|--resolve|--connect-to) shift 2 ;;
    --fail|--show-error|--silent|--location|--tlsv1.2|--noproxy) shift ;;
    https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
case $url in
  */images.env) cp "$KNOTPLANE_TEST_MANIFEST" "$output" ;;
  */compose.release.yaml) cp "$KNOTPLANE_TEST_COMPOSE" "$output" ;;
  */gpg) printf '%s\n' 'fixture signing key' > "$output" ;;
  */knotplane-host) cp "$KNOTPLANE_TEST_HOST_COMMAND" "$output" ;;
  *) printf 'unexpected fixture curl URL: %s\n' "$url" >&2; exit 64 ;;
esac
EOF
  cat > "$fixture_bin/docker" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
case " $* " in
  *' ps -aq '*|*' volume ls '*) exit 0 ;;
  *' context inspect '*) printf '%s\n' 'unix:///var/run/docker.sock'; exit 0 ;;
  *' info '*) printf '%s\n' linux; exit 0 ;;
  *' compose version '*)
    [[ -z "${KNOTPLANE_TEST_DOCKER_READY:-}" || -f "$KNOTPLANE_TEST_DOCKER_READY" ]] || exit 1
    printf '%s\n' 'Docker Compose version v2'; exit 0 ;;

  *' ps --services --status running '*) printf '%s\n' control agent ingress; exit 0 ;;
  *' exec -T control test -s /data/setup-token '*) exit 0 ;;
  *' exec -T control sh -c '*) printf '%s' 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef'; exit 0 ;;
  *) exit 0 ;;
esac
EOF
  cat > "$fixture_bin/id" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' 0
EOF
  cat > "$fixture_bin/uname" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  -s) printf '%s\n' Linux ;;
  -m) printf '%s\n' x86_64 ;;
  *) exit 1 ;;
esac
EOF
  cat > "$fixture_bin/ip" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "2: eth0    inet ${KNOTPLANE_TEST_IP}/32 scope global"
EOF
  cat > "$fixture_bin/ss" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod 0755 "$fixture_bin"/*
  sed \
    -e "s#readonly INSTALL_ROOT=\"/opt/knotplane\"#readonly INSTALL_ROOT=\"$fixture_install\"#" \
    -e "s#readonly CONFIG_ROOT=\"/etc/knotplane\"#readonly CONFIG_ROOT=\"$fixture_config\"#" \
    -e "s#/usr/local/bin/knotplane-host#$fixture_bin/knotplane-host#g" \
    -e "s#/etc/pki/rpm-gpg#$fixture_root/rpm-gpg#g" \
    -e "s#/etc/yum.repos.d#$fixture_root/yum.repos.d#g" \
    -e 's#local os_release="/etc/os-release" distro version#local os_release="${KNOTPLANE_OS_RELEASE_FILE:-/etc/os-release}" distro version#' \
    "$INSTALLER" > "$fixture_installer"
  chmod 0700 "$fixture_installer"
}

run_fresh_main() {
  local test_ip=$1
  shift
  PATH="$fixture_bin:$PATH" \
  KNOTPLANE_OS_RELEASE_FILE="$fixture_os" \
  KNOTPLANE_TEST_MANIFEST="$fixture_manifest" \
  KNOTPLANE_TEST_COMPOSE="$fixture_compose" \
  KNOTPLANE_TEST_HOST_COMMAND="$fixture_host_command" \
  KNOTPLANE_TEST_IP="$test_ip" \
  KNOTPLANE_TEST_DOCKER_READY="${fixture_docker_ready:-}" \
  FIXTURE_RPM_FINGERPRINT="${FIXTURE_RPM_FINGERPRINT:-}" \
  KNOTPLANE_INSTALLER_TEST_MODE=1 \
    bash "$fixture_installer" --skip-resource-check "$@" > "$fixture_root/output" 2>&1
}

test_fresh_main_network_modes() {
  make_main_fixture
  run_fresh_main 8.8.8.8 || fail "fresh automatic public installation failed: $(<"$fixture_root/output")"
  grep -Fqx 'KNOTPLANE_ADMIN_IP=8.8.8.8' "$fixture_config/host.env" || fail "fresh public install did not persist its admin IP"
  grep -Fqx 'KNOTPLANE_HTTP_PORT=80' "$fixture_config/host.env" || fail "fresh public install did not select port 80"
  grep -Fqx 'KNOTPLANE_ROUTE_BIND=0.0.0.0' "$fixture_config/host.env" || fail "fresh public install did not expose ingress"
  [[ $(<"$fixture_root/output") != *'token='* ]] || fail "fresh non-interactive public install leaked a setup token"
  cleanup_fixture_environment

  make_main_fixture
  printf 'ID=rocky\nVERSION_ID="9.7"\n' > "$fixture_os"
  run_fresh_main 8.8.8.8 --local-only --skip-docker-install || fail "fresh local-only installation failed: $(<"$fixture_root/output")"
  if grep -Fq 'KNOTPLANE_ADMIN_IP=' "$fixture_config/host.env"; then fail "local-only install persisted a public admin IP"; fi
  grep -Fqx 'KNOTPLANE_HTTP_PORT=8080' "$fixture_config/host.env" || fail "local-only install did not retain loopback HTTP port"
  grep -Fqx 'KNOTPLANE_ROUTE_BIND=127.0.0.1' "$fixture_config/host.env" || fail "local-only install exposed ingress"
  cleanup_fixture_environment
  pass "fresh main installs complete in automatic public and explicit local modes"
}

test_fresh_rpm_main() {
  local fixture_docker_ready
  make_main_fixture
  fixture_docker_ready="$fixture_root/docker-ready"
  printf 'ID=almalinux\nVERSION_ID="9.7"\n' > "$fixture_os"
  cat > "$fixture_bin/dnf" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${KNOTPLANE_TEST_DOCKER_READY%/*}/dnf.log"
case " $* " in
  *' docker-ce '*) touch "$KNOTPLANE_TEST_DOCKER_READY" ;;
esac
EOF
  cat > "$fixture_bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${KNOTPLANE_TEST_DOCKER_READY%/*}/systemctl.log"
EOF
  cat > "$fixture_bin/gpg" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' 'pub:::::::::' "fpr:::::::::${FIXTURE_RPM_FINGERPRINT:-060A61C51B558A7F742B77AAC52FEB6B621E9F35}:"
EOF
  chmod 0755 "$fixture_bin/dnf" "$fixture_bin/systemctl" "$fixture_bin/gpg"
  if FIXTURE_RPM_FINGERPRINT=BAD run_fresh_main 8.8.8.8 --local-only; then fail 'installer accepted a different signing key'; fi
  grep -Fq 'signing-key fingerprint did not match' "$fixture_root/output" || fail 'invalid key error missing'
  [[ ! -e "$fixture_docker_ready" && ! -e "$fixture_root/yum.repos.d" ]] || fail 'installer used an invalid signing key'

  run_fresh_main 8.8.8.8 --local-only || fail "fresh RPM bootstrap failed: $(<"$fixture_root/output")"
  grep -Fqx 'baseurl=https://download.docker.com/linux/alma/9/x86_64/stable' "$fixture_root/yum.repos.d/knotplane-docker-ce.repo" || fail 'RPM bootstrap configured wrong repo'
  grep -Fqx 'gpgcheck=1' "$fixture_root/yum.repos.d/knotplane-docker-ce.repo" || fail 'RPM package signature checking was disabled'
  grep -Fqx 'enable --now docker' "$fixture_root/systemctl.log" || fail 'RPM install did not start Docker'
  grep -Fqx 'KNOTPLANE_ROUTE_BIND=127.0.0.1' "$fixture_config/host.env" || fail 'RPM install did not complete'
  cleanup_fixture_environment
  pass "fresh RPM main validates the Docker key and bootstraps the pinned family repository"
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

test_existing_linux_bootstrap() {
  local root host_command installer_copy
  root=$(mktemp -d)
  host_command="$root/knotplane-host"
  mkdir -p "$root/opt/knotplane" "$root/etc/knotplane"
  : > "$root/etc/knotplane/host.env"
  printf '%s\n' '#!/usr/bin/env bash' '[[ $1 == update ]]' > "$host_command"
  chmod 0700 "$host_command"
  installer_copy="$root/install.sh"
  sed -e "s#readonly INSTALL_ROOT=\"/opt/knotplane\"#readonly INSTALL_ROOT=\"$root/opt/knotplane\"#" \
    -e "s#readonly CONFIG_ROOT=\"/etc/knotplane\"#readonly CONFIG_ROOT=\"$root/etc/knotplane\"#" \
    "$INSTALLER" > "$installer_copy"
  KNOTPLANE_INSTALLER_LIBRARY=1 KNOTPLANE_INSTALLER_TEST_MODE=1 \
    KNOTPLANE_TEST_HOST_COMMAND="$host_command" INSTALLER_COPY="$installer_copy" FIXTURE_ROOT="$root" bash -c '
      set -Eeuo pipefail
      source "$INSTALLER_COPY"
      safe_root_owned_path() { return 0; }
      install_host_command() { printf "%s\\n" updated > "$FIXTURE_ROOT/host-command-replaced"; }
      bootstrap_existing_host_update
    '
  [[ -f "$root/host-command-replaced" ]] || fail "Linux bootstrap did not replace the verified host command"
  rm -rf -- "$root"
  pass "existing Linux installations bootstrap verified host updates"
}

test_static_safety
test_public_ipv4_selection
test_network_options
test_direct_interface_detection
test_dry_run
test_linux_docker_modes
test_fresh_main_network_modes
test_fresh_rpm_main
test_stdin_invocation
test_rejects_invalid_image
test_manifest_contract
test_rejects_tampered_resume_files
test_release_metadata_permissions
test_requires_all_compose_services
test_existing_linux_bootstrap
test_tty_setup_urls

(
  make_fixture_environment
  trap cleanup_fixture_environment EXIT
  make_manifest "$fixture_manifest" "ghcr.io/knotplane/control@sha256:$DIGEST"
  export PATH="$fixture_bin:$PATH" KNOTPLANE_OS_RELEASE_FILE="$fixture_os" KNOTPLANE_MANIFEST_FIXTURE="$fixture_manifest"
  unset KNOTPLANE_IMAGE_MANIFEST_URL
  export KNOTPLANE_EXPECTED_URL=https://knotplane.tah5882.dev/releases/v0.1.0/images.env
  result="$(bash "$INSTALLER" --check --local-only --skip-resource-check --version v0.1.0)"
  [[ "$result" == *"immutable GHCR release v0.1.0"* ]] || fail "pin failed"
  export KNOTPLANE_EXPECTED_URL=https://knotplane.tah5882.dev/releases/v0.1.1/images.env
  if result="$(bash "$INSTALLER" --check --version v0.1.1 2>&1)"; then fail "accepted the wrong manifest version"; fi
  [[ "$result" == *"manifest version does not match v0.1.1"* ]] || fail "wrong manifest failure"
  if result="$(bash "$INSTALLER" --check --version v0.1.2 2>&1)"; then fail "missing manifest fell back"; fi
  [[ "$result" == *"could not fetch official manifest for v0.1.2"* ]] || fail "wrong missing manifest failure"
  if bash "$INSTALLER" --check --version ../v0.1.0 >/dev/null 2>&1; then fail "accepted invalid version"; fi
  if bash "$INSTALLER" --check --manifest-url https://example.invalid/images.env --version v0.1.0 >/dev/null 2>&1; then fail "accepted competing selectors"; fi
  pass "official release pins validate version and never fall back"
)
