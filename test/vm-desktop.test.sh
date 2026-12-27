#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
export HOME="$temp/home"
export PATH="$temp/bin:$PATH"
mkdir -p "$HOME/.docker/run" "$temp/bin"
# Socket inode is left behind when Python exits; no real Docker daemon or
# socket listener is used. Keep fixture data under HOME (clean env contract).
python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' \
  "$HOME/.docker/run/docker.sock"

cat > "$temp/bin/uname" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' Darwin
MOCK
cat > "$temp/bin/id" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' 1000
MOCK
cat > "$temp/bin/multipass" <<'MOCK'
#!/usr/bin/env bash
printf 'unexpected Multipass call\n' >&2
exit 90
MOCK
cat > "$temp/bin/launchctl" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$HOME/launchctl.log"
exit 0
MOCK
cat > "$temp/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ -z ${DOCKER_CONTEXT:-} && -z ${DOCKER_HOST:-} && -z ${DOCKER_CONFIG:-} && -z ${COMPOSE_FILE:-} &&
   -z ${COMPOSE_PROJECT_NAME:-} && -z ${KNOTPLANE_ADMIN_BIND:-} ]]
printf '%s\n' "$@" >> "$HOME/docker.log"
endpoint="unix://$HOME/.docker/run/docker.sock"
if [[ "$1" == context ]]; then
  [[ $2 == inspect && $3 == desktop-linux ]]
  cat "$HOME/context"
  exit
fi
[[ "$1" == --host && "$2" == "$endpoint" ]]
shift 2
case "$1" in
  info) cat "$HOME/info" ;;
  ps) [[ ! -f "$HOME/containers" ]] || cat "$HOME/containers" ;;
  volume) [[ ! -f "$HOME/volumes" ]] || cat "$HOME/volumes" ;;
  network) [[ ! -f "$HOME/networks" ]] || cat "$HOME/networks" ;;
  pull) printf '%s\n' "$@" >> "$HOME/mutations" ;;
  compose)
    if [[ $2 == version ]]; then exit 0; fi
    [[ $2 == --project-name && $3 == knotplane && $4 == --project-directory && $5 == "$HOME/.knotplane-docker-desktop" ]]
    [[ $6 == --env-file && $7 == "$5/desktop.env" && $8 == --env-file && $9 == "$5/images.env" ]]
    [[ ${10} == --file && ${11} == "$5/compose.yaml" ]]
    shift 11
    case "$1" in
      pull|up) printf '%s\n' "$@" >> "$HOME/mutations" ;;
      ps) printf '%s\n' agent control ingress ;;
      exec) [[ $5 == -e && $6 == *agent.sock* ]] ;;
      *) exit 99 ;;
    esac ;;
  *) exit 99 ;;
esac
MOCK
cat > "$temp/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" >> "$HOME/curl.log"
case "${@: -1}" in
  http://127.0.0.1:4310/api/v1/session) printf '{"initialized":false}' ;;
  *)
    [[ ${@: -2:1} == --output ]]
    case "${@: -3:1}" in
      https://knotplane.tah5882.dev/releases/v0.1.1/images.env) cp "$HOME/manifest" "${@: -1}" ;;
      https://knotplane.tah5882.dev/releases/*/compose.release.yaml) cp "$HOME/compose" "${@: -1}" ;;
      https://knotplane.tah5882.dev/releases/*/knotplane-host) cp "$HOME/host-command" "${@: -1}" ;;
      *) exit 99 ;;
    esac ;;
esac
MOCK
chmod +x "$temp/bin/"*
printf '%s\n' 'name: knotplane' 'services: {}' > "$HOME/compose"
hash="$(shasum -a 256 "$HOME/compose" | awk '{print $1}')"
cp "$repo/knotplane-host" "$HOME/host-command"
host_digest="$(shasum -a 256 "$HOME/host-command" | awk '{print $1}')"
digest="$(printf '%064d' 1)"
cat > "$HOME/manifest" <<MANIFEST
KNOTPLANE_VERSION=v0.1.1
KNOTPLANE_COMPOSE_SHA256=$hash
KNOTPLANE_CONTROL_IMAGE=ghcr.io/knotplane/control@sha256:$digest
KNOTPLANE_AGENT_IMAGE=ghcr.io/knotplane/agent@sha256:$digest
KNOTPLANE_MEDIA_WORKER_IMAGE=ghcr.io/knotplane/media-worker@sha256:$digest
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/$host_digest/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=$host_digest
MANIFEST
export DOCKER_CONTEXT=remote DOCKER_HOST=tcp://remote:2375 DOCKER_CONFIG=/remote COMPOSE_FILE=/remote.yml
export COMPOSE_PROJECT_NAME=wrong KNOTPLANE_ADMIN_BIND=0.0.0.0
launcher() { cat "$repo/install.sh" | bash -s -- --existing-docker --version v0.1.1 "$@"; }
fail_run() {
  if launcher "$@" > "$HOME/error" 2>&1; then echo 'expected launcher to fail' >&2; exit 1; fi
  [[ ! -e "$HOME/mutations" && ! -e "$HOME/.knotplane-docker-desktop" ]]
}

printf '%s\n' 'tcp://remote:2375' > "$HOME/context"
fail_run
grep -q 'does not point to the local Docker Desktop' "$HOME/error"
printf 'unix://%s\n' "$HOME/.docker/run/docker.sock" > "$HOME/context"
printf '%s\n' 'windows|Docker Desktop|fixture-id|29.0.1|8589934592' > "$HOME/info"
fail_run
grep -q 'expected the local Docker Desktop Linux engine' "$HOME/error"
printf '%s\n' 'linux|Docker Desktop|fixture-id|27.0.1|8589934592' > "$HOME/info"
fail_run
grep -q 'Engine 28 or higher' "$HOME/error"
printf '%s\n' 'linux|Docker Desktop|fixture-id|29.0.1|8589934592' > "$HOME/info"
fail_run --public-ip
grep -q 'local-only' "$HOME/error"
printf 'existing project' > "$HOME/containers"
fail_run
grep -q 'existing Knotplane Compose project' "$HOME/error"
rm "$HOME/containers"
printf 'knotplane_knotplane-data' > "$HOME/volumes"
fail_run
grep -q 'existing Knotplane Docker volumes' "$HOME/error"
rm "$HOME/volumes"
printf 'tampered' >> "$HOME/compose"
fail_run
grep -q 'Compose release checksum does not match' "$HOME/error"
printf '%s\n' 'name: knotplane' 'services: {}' > "$HOME/compose"
launcher --check | grep -q 'no changes made'
[[ ! -e "$HOME/mutations" && ! -e "$HOME/.knotplane-docker-desktop" ]]
auto_launcher() { cat "$repo/install.sh" | bash -s -- --version v0.1.1 "$@"; }
assert_no_mutation() { [[ ! -e "$HOME/mutations" && ! -e "$HOME/.knotplane-docker-desktop" && ! -e "$HOME/.knotplane-vm" ]]; }
if auto_launcher > "$HOME/auto-nontty" 2>&1; then exit 1; fi
grep -q 'non-interactive macOS install' "$HOME/auto-nontty"
assert_no_mutation
auto_launcher --check | grep -q 'Validated local Docker Desktop'
assert_no_mutation
if auto_launcher --existing-docker --vm > "$HOME/conflict" 2>&1; then exit 1; fi
grep -q 'cannot be combined' "$HOME/conflict"
assert_no_mutation

# Exercise the real stdin entry point with a controlling terminal, including
# checking that no state is committed before the affirmative response.
cat > "$temp/interactive.py" <<'PYTHON'
import errno
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import time

answer, script, mode = sys.argv[1:]
home = Path.home()
pid, master = pty.fork()
if pid == 0:
    with open(script, "rb") as source:
        process = subprocess.run(["bash", "-s", "--", "--version", "v0.1.1"], stdin=source)
    os._exit(process.returncode)

response = bytearray()
prompt = b"Type yes to use Docker Desktop"
deadline = time.monotonic() + 12
sent = False
try:
    while time.monotonic() < deadline:
        if not select.select([master], [], [], 0.2)[0]:
            continue
        try:
            block = os.read(master, 65536)
        except OSError as error:
            if error.errno != errno.EIO:
                raise
            break
        if not block:
            break
        response.extend(block)
        if not sent and prompt in response:
            assert not (home / "mutations").exists()
            assert not (home / ".knotplane-docker-desktop").exists()
            if mode == "switch":
                (home / "info").write_text("linux|Docker Desktop|other-engine|29.0.1|8589934592\n")
            os.write(master, answer.encode() + b"\n")
            sent = True
    else:
        raise TimeoutError("installer wait expired")
finally:
    os.close(master)
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(response)
if mode in {"accept", "decline", "switch"}:
    assert sent, "expected confirmation prompt"
else:
    assert not sent, "unexpected confirmation prompt"
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
PYTHON

printf '%s\n' 'tcp://remote:2375' > "$HOME/context"
if python3 "$temp/interactive.py" yes "$repo/install.sh" reject > "$HOME/auto-unsafe"; then exit 1; fi
grep -q 'does not point to the local Docker Desktop' "$HOME/auto-unsafe"
assert_no_mutation
printf 'unix://%s\n' "$HOME/.docker/run/docker.sock" > "$HOME/context"
printf '%s\n' 'existing project' > "$HOME/containers"
if python3 "$temp/interactive.py" yes "$repo/install.sh" reject > "$HOME/auto-collision"; then exit 1; fi
grep -q 'existing Knotplane Compose project' "$HOME/auto-collision"
rm "$HOME/containers"
assert_no_mutation
if python3 "$temp/interactive.py" no "$repo/install.sh" decline > "$HOME/auto-declined"; then exit 1; fi
grep -q 'Agent will have full access' "$HOME/auto-declined"
grep -q 'no changes made' "$HOME/auto-declined"
assert_no_mutation
if python3 "$temp/interactive.py" yes "$repo/install.sh" switch > "$HOME/auto-changed"; then exit 1; fi
grep -q 'engine changed during preflight' "$HOME/auto-changed"
assert_no_mutation
printf '%s\n' 'linux|Docker Desktop|fixture-id|29.0.1|8589934592' > "$HOME/info"
python3 "$temp/interactive.py" yes "$repo/install.sh" accept > "$HOME/auto-accepted"
grep -q 'Agent will have full access' "$HOME/auto-accepted"
grep -q 'Private console: http://localhost:4310' "$HOME/auto-accepted"
[[ -f "$HOME/.knotplane-docker-desktop/engine-id" && ! -e "$HOME/.knotplane-vm" ]]
rm -r "$HOME/.knotplane-docker-desktop"
rm "$HOME/mutations"

launcher > "$HOME/installed"
grep -q 'Private console: http://localhost:4310' "$HOME/installed"
grep -qx KNOTPLANE_ADMIN_BIND=127.0.0.1 "$HOME/.knotplane-docker-desktop/desktop.env"
grep -qx KNOTPLANE_ROUTE_BIND=127.0.0.1 "$HOME/.knotplane-docker-desktop/desktop.env"
grep -Fxq "KNOTPLANE_UPDATE_DIRECTORY=$HOME/.knotplane-docker-desktop/update-control" "$HOME/.knotplane-docker-desktop/desktop.env"
[[ -x "$HOME/.knotplane-docker-desktop/knotplane-desktop-host" ]]
grep -q 'bootstrap' "$HOME/launchctl.log"
grep -Fxq -- --no-build "$HOME/mutations"
grep -Fxq "ghcr.io/knotplane/media-worker@sha256:$digest" "$HOME/mutations"
if grep -q '#token=' "$HOME/installed"; then exit 1; fi
rm "$HOME/mutations"
cat "$repo/install.sh" | bash -s -- --existing-docker --console
cat "$repo/install.sh" | bash -s -- --console | grep -q 'Private console: http://localhost:4310'
mkdir "$HOME/.knotplane-vm"
if cat "$repo/install.sh" | bash -s -- --console > "$HOME/both-consoles" 2>&1; then exit 1; fi
grep -q 'multiple macOS installations' "$HOME/both-consoles"
rmdir "$HOME/.knotplane-vm"
[[ ! -e "$HOME/mutations" ]]
printf '%s\n' 'linux|Docker Desktop|wrong-engine|29.0.1|8589934592' > "$HOME/info"
if cat "$repo/install.sh" | bash -s -- --existing-docker --console; then exit 1; fi
[[ ! -e "$HOME/mutations" ]]
printf 'Docker Desktop fixture tests passed\n'
