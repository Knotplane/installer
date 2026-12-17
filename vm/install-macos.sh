#!/usr/bin/env bash
set -euo pipefail

fail() { printf '[knotplane-vm] %s\n' "$*" >&2; exit 1; }
usage() {
  cat <<'USAGE'
Usage: vm/install-macos.sh --ssh-public-key FILE [--name NAME] [--version vX.Y.Z | --prepare-only]

Create a new Ubuntu 24.04 guest on macOS using installed Multipass,
then install Knotplane inside it with private, guest-loopback-only ingress.
Run as your normal macOS user. The public key enables your own SSH tunnel.
--prepare-only launches the guest without installing Knotplane, so you can
select a different network mode before the first Linux install.
USAGE
}

name=knotplane
version=
prepare_only=0
public_key=
while (($#)); do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --prepare-only) prepare_only=1; shift ;;
    --name|--version|--ssh-public-key)
      (($# >= 2)) || fail "$1 needs a value"
      case "$1" in
        --name) name=$2 ;;
        --version)
          [[ $2 =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'use --version vX.Y.Z'
          version=$2 ;;
        --ssh-public-key) public_key=$2 ;;
      esac
      shift 2 ;;
    *) fail "unknown option: $1" ;;
  esac
done

[[ -z $version || $prepare_only == 0 ]] || fail '--version selects the installed release and cannot be used with --prepare-only'
[[ $name =~ ^[a-z][a-z0-9-]{0,61}[a-z0-9]$ ]] || fail 'use a lowercase VM name of 2–63 letters, digits, or hyphens'
[[ $(uname -s) == Darwin ]] || fail 'this launcher runs on macOS'
[[ $(id -u) != 0 ]] || fail 'run as your normal macOS user, without sudo'
command -v multipass >/dev/null 2>&1 || fail 'install Canonical Multipass first: https://canonical.com/multipass/install'
[[ -n $public_key && -f $public_key && -r $public_key ]] || fail 'supply a local OpenSSH public key with --ssh-public-key'
# Only interpolate the key type and base64 data, never the arbitrary comment.
IFS=$' \t' read -r key_type key_data _ < "$public_key" || [[ -n ${key_data:-} ]] || fail 'could not read the public key'
[[ ${key_type:-} =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521))$ &&
   ${key_data:-} =~ ^[A-Za-z0-9+/]+=*$ ]] || fail 'expected a single Ed25519, RSA, or ECDSA OpenSSH public key'
ssh-keygen -l -f "$public_key" >/dev/null 2>&1 || fail 'the public key could not be decoded'
# The daemon rejects an existing instance name (including under a concurrent launch).
cloud_init=$(mktemp)
trap 'rm -f -- "$cloud_init"' EXIT
printf "#cloud-config\nssh_pwauth: false\nssh_authorized_keys:\n  - '%s %s'\n" "$key_type" "$key_data" > "$cloud_init"
multipass launch 24.04 --name "$name" --cpus 4 --memory 8G --disk 40G --cloud-init "$cloud_init"
if ((prepare_only)); then
  printf 'Ubuntu guest %s is ready. Open it with: multipass shell %s\n' "$name" "$name"
  exit 0
fi
# The guest, not the macOS host, downloads and runs the Linux installer.
if ! multipass exec "$name" -- bash -c '
  set -euo pipefail
  setup=$(mktemp)
  trap '\''rm -f -- "$setup"'\'' EXIT
  curl --fail --show-error --silent --location --proto "=https" --tlsv1.2 \
    https://knotplane.tah5882.dev/install.sh --output "$setup"
  args=(--local-only)
  if [[ -n $1 ]]; then args+=(--version "$1"); fi
  sudo bash "$setup" "${args[@]}"
' bash "$version"; then
  fail "guest $name was preserved. Inspect multipass shell $name and follow the Linux guest instructions in vm/README.md"
fi
cat <<NEXT

Knotplane is in the $name guest. Get its IPv4 address with: multipass info $name
From this Mac (replace GUEST_IP):
  ssh -N -L 4310:127.0.0.1:4310 ubuntu@GUEST_IP
In a second terminal, get the one-time link:
  multipass shell $name
  sudo knotplane-host setup-url
NEXT
