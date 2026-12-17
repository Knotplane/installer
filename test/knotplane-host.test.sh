#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

test_root=$(mktemp -d)
trap 'rm -rf -- "$test_root"' EXIT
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
if [[ $1 == compose && $* == *' version'* ]]; then echo 'Docker Compose version v2'; exit 0; fi
if [[ $1 == compose && $* == *' --services --status running'* ]]; then printf '%s\n' control agent ingress; exit 0; fi
if [[ $1 == compose && $* == *' ps -q control'* ]]; then echo control-id; exit 0; fi
if [[ $1 == cp ]]; then touch "${@: -1}"; exit 0; fi
exit 0
EOF
chmod +x "$mock_bin/docker" "$mock_bin/curl"

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export PATH="$mock_bin:$PATH"
export KNOTPLANE_HOST_ENV="$host_env"
export KNOTPLANE_HOST_TEST_MODE=1
export KNOTPLANE_TEST_LOG="$test_root/docker.log"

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
validate_release_archive "$valid_archive"

rm "$archive_root/demo"
ln -s ../../etc "$archive_root/demo"
invalid_archive="$test_root/invalid-core.tar.gz"
tar -czf "$invalid_archive" -C "$test_root" "$(basename "$archive_root")"
if (validate_release_archive "$invalid_archive") >/dev/null 2>&1; then
  echo 'release archive with a non-standard symlink must be rejected' >&2
  exit 1
fi

echo 'knotplane-host tests passed'
