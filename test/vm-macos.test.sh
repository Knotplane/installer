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
printf '%s\n' "${FIXTURE_UNAME:-Darwin}"
MOCK
cat > "$temp/bin/id" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' 1000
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
    [[ $3 == -- ]]
    shift 3
    "$@" ;;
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
if FIXTURE_UNAME=Darwin bash "$repo/install.sh" --check > "$temp/linux-error" 2>&1; then exit 1; fi
grep -q 'https://github.com/Knotplane/installer/tree/main/vm' "$temp/linux-error"
printf 'macOS guest launcher fixture tests passed\n'
