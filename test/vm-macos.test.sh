#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
mkdir "$temp/bin"
export PATH="$temp/bin:$PATH"
export VM_FIXTURE="$temp"
ssh-keygen -q -t ed25519 -N '' -C "' arbitrary comment: # not part of cloud-init" -f "$temp/key"
cat > "$temp/bin/uname" <<'MOCK'
#!/usr/bin/env bash
if [[ ${1:-} == -m ]]; then printf '%s\n' arm64; else printf '%s\n' "${FIXTURE_UNAME:-Darwin}"; fi
MOCK
cat > "$temp/bin/id" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "${FIXTURE_UID:-1000}"
MOCK
cat > "$temp/bin/docker" <<'MOCK'
#!/usr/bin/env bash
[[ "$1" == context && "$2" == inspect && "$3" == desktop-linux ]] || exit 90
# The guest tests start without a Docker Desktop context.
exit 1
MOCK
cat > "$temp/bin/multipass" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  launch)
    printf '%s\n' "$@" >> "$VM_FIXTURE/launch"
    cp "${@: -1}" "$VM_FIXTURE/cloud-init"
    exit "${FIXTURE_LAUNCH_STATUS:-0}" ;;
  exec)
    shift
    if [[ $1 == -n ]]; then shift; fi
    [[ $2 == -- ]]
    shift 2
    if [[ $1 == cat ]]; then
      printf 'ssh-ed25519 AAAAC3NzaGuest fixture\n'
    elif [[ $1 == ip ]]; then
      printf '1.1.1.1 via 192.168.64.1 dev enp0s1 src 192.168.64.2 uid 1000\n'
    else
      "$@"
    fi ;;
  start) printf '%s\n' "$@" > "$VM_FIXTURE/start" ;;
  *) exit 9 ;;
esac
MOCK
cat > "$temp/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$VM_FIXTURE/download"
[[ "${@: -2:1}" == --output ]]
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "$VM_FIXTURE/install"\n' > "${@: -1}"
MOCK
cat > "$temp/bin/sudo" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == bash ]]
"$@"
MOCK
chmod +x "$temp/bin/"*

launcher="$repo/vm/install-macos.sh"
output="$(bash "$launcher" --ssh-public-key "$temp/key.pub" --name kp-fixture --version v0.1.1)"
grep -qx 'kp-fixture' "$temp/launch"
grep -qx '24.04' "$temp/launch"
grep -qx 'ssh_pwauth: false' "$temp/cloud-init"
if grep -q 'arbitrary comment' "$temp/cloud-init"; then exit 1; fi
grep -qx "  - '$(awk '{print $1 " " $2}' "$temp/key.pub")'" "$temp/cloud-init"
grep -qx 'https://knotplane.tah5882.dev/install.sh' "$temp/download"
printf '%s\n' --local-only --version v0.1.1 | diff - "$temp/install"
grep -q 'ssh -N -L 4310:127.0.0.1:4310 ubuntu@GUEST_IP' <<<"$output"

rm "$temp/install"
bash "$launcher" --ssh-public-key "$temp/key.pub" --prepare-only
[[ ! -e "$temp/install" ]]
if FIXTURE_LAUNCH_STATUS=1 bash "$launcher" --ssh-public-key "$temp/key.pub"; then exit 1; fi
[[ ! -e "$temp/install" ]]
if bash "$launcher" --ssh-public-key "$temp/key" ; then exit 1; fi
if bash "$launcher" --ssh-public-key "$temp/key.pub" --name '../no' ; then exit 1; fi
if bash "$launcher" --ssh-public-key "$temp/key.pub" --version 'v1.0.0; exit' ; then exit 1; fi
if bash "$launcher" --ssh-public-key "$temp/key.pub" --version v1.0.0 --prepare-only ; then exit 1; fi
if FIXTURE_UNAME=Linux bash "$launcher" --ssh-public-key "$temp/key.pub"; then exit 1; fi
export HOME="$temp/home"
mkdir "$HOME"
cat > "$temp/bin/ssh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case " $* " in
  *' -O check '*) exit 1 ;;
  *' -fMN '*) printf '%s\n' "$@" > "$VM_FIXTURE/ssh" ;;
  *) exit 9 ;;
esac
MOCK
chmod +x "$temp/bin/ssh"
rm -f "$temp/install" "$temp/launch"
FIXTURE_UNAME=Darwin bash "$repo/install.sh" --check > "$temp/mac-check"
grep -q 'separate Multipass VM path' "$temp/mac-check"
[[ ! -e "$temp/launch" && ! -e "$HOME/.knotplane-vm" ]]
if FIXTURE_UID=0 bash "$repo/install.sh" > "$temp/mac-root" 2>&1; then exit 1; fi
grep -q 'without sudo' "$temp/mac-root"
if bash "$repo/install.sh" --public-ip 8.8.8.8; then exit 1; fi
[[ ! -e "$temp/launch" && ! -e "$HOME/.knotplane-vm" ]]
if cat "$repo/install.sh" | bash -s -- --version v0.1.1 > "$temp/mac-nontty" 2>&1; then exit 1; fi
grep -q 'non-interactive macOS install' "$temp/mac-nontty"
[[ ! -e "$temp/launch" && ! -e "$HOME/.knotplane-vm" ]]
cat "$repo/install.sh" | bash -s -- --vm --version v0.1.1 > "$temp/mac-output"
grep -qx knotplane-vm "$temp/launch"
grep -qx ssh_pwauth:\ false "$temp/cloud-init"
printf '%s\n' --local-only --version v0.1.1 | diff - "$temp/install"
grep -qx 127.0.0.1:4310:127.0.0.1:4310 "$temp/ssh"
grep -qx ubuntu@192.168.64.2 "$temp/ssh"
grep -qx StrictHostKeyChecking=yes "$temp/ssh"
grep -qx 'knotplane-multipass ssh-ed25519 AAAAC3NzaGuest' "$HOME/.knotplane-vm/known_hosts"
[[ -f "$HOME/.knotplane-vm/installed" && ! -f "$HOME/.knotplane-vm/cloud-init.yaml" ]]
grep -q 'Private console: http://localhost:4310' "$temp/mac-output"
if bash "$repo/install.sh"; then exit 1; fi
rm -f "$temp/install" "$temp/launch"
bash "$repo/install.sh" --console
[[ ! -e "$temp/install" && ! -e "$temp/launch" ]]
printf '%s\n' start knotplane-vm | diff - "$temp/start"
printf 'macOS guest launcher fixture tests passed\n'
