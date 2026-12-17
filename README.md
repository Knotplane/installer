# Knotplane installer

This repository installs and operates a single-host Knotplane deployment on
Ubuntu 24.04 for AMD64 and ARM64 hosts. It does not install into the computer
where this repository is developed.

## Installation model

The production URL is `https://knotplane.tah5882.dev/install.sh`. Download the
script first, inspect it if desired, then run it with `sudo`. Do not pipe a
network response into a privileged shell when you need to inspect its exact
contents first.

```bash
curl --fail --show-error --location --proto '=https' --tlsv1.2 \
  https://knotplane.tah5882.dev/install.sh \
  --output /tmp/knotplane-install.sh
sudo bash /tmp/knotplane-install.sh
```

For a new Ubuntu 24.04 server where you accept the trade-off, the short form
is also supported:

```bash
curl -fsSL https://knotplane.tah5882.dev/install.sh | sudo bash
```

The download-and-inspect form above is preferred: it lets you verify the exact
script bytes before giving them root privileges.

The installer reads a small image manifest from the same HTTPS origin. It
contains a stable release version, SHA-256-pinned GHCR image references, a
checksum-addressed Compose file, and a checksum-addressed host command. The
VPS downloads those finished images. It does not clone Core or build Docker
images locally.

`--dry-run` reads and validates the image manifest, then validates the platform
without installing packages, pulling images, or changing the host.
`--skip-resource-check` is intended only for constrained test environments.

## Initial console access

For a new host with a public IPv4 directly attached to a local network
interface, the installer opens TCP 80 and 443 in its Compose configuration and
obtains a short-lived IP-address certificate through the bundled ingress. The
installer does not change a cloud firewall or an operating-system firewall. A
cloud NAT needs an explicit address:

```bash
sudo bash /tmp/knotplane-install.sh --public-ip 8.8.8.8
```

Use the real public IPv4 in place of the example. `--local-only` keeps the
initial management and ingress paths on the server. The installer refuses a
new public install when ports 80 or 443 are already in use.

After startup, an interactive terminal prints one-time setup URLs. The public
link uses `https://PUBLIC_IP/setup#token=...`; the fragment stays in the
browser and is removed after the setup screen reads it. A localhost link is
also shown for recovery. No setup URL is printed when stdout is redirected,
including `curl | sudo bash` in CI logs. Run this command on the server to
show a fresh copy while setup is still incomplete:

```bash
sudo knotplane-host setup-url
```

The public link is shown only after the locally verified TLS certificate is
trusted for that IP. If issuance is pending, do not bypass a browser warning.
Keep TCP 80 and 443 reachable, then run `setup-url` again. The token works
once and is deleted when the owner is registered. Anyone holding the link can
create that owner account, so do not share it.

## Host layout

```text
/opt/knotplane/
  current -> releases/<release-id>
  releases/<release-id>/
/etc/knotplane/host.env
```

The initial installer refuses to overwrite an existing installation, Compose
project, configuration file, release directory, named volume, host port, or
`knotplane-host` command. If a first startup reached Compose but was
interrupted before activation, the root-owned incomplete-install marker allows
only the same fixed release to resume; it does not follow symlinks or trust
writable state. `knotplane-host update` and `knotplane-host rollback` handle
later releases while preserving named Docker volumes and `/etc/knotplane/host.env`.

The management container remains bound to `127.0.0.1:4310`; public management
access is handled by the HTTPS ingress and its dedicated route. From a
workstation, `ssh -L 4310:127.0.0.1:4310 USER@SERVER` remains a local recovery
path. `sudo knotplane-host setup-token` retrieves the one-time token directly
on the server. `setup-url` is preferred because it emits a correctly formed
one-time link only to an interactive terminal.

The Agent needs access to the Docker socket to manage workloads. Use a host
dedicated to Knotplane or an appropriately isolated Docker daemon.

## Image release manifest

The public host serves `releases/images.env` with exactly these entries:

```text
KNOTPLANE_VERSION=vMAJOR.MINOR.PATCH
KNOTPLANE_COMPOSE_SHA256=<64-lowercase-hex-digest>
KNOTPLANE_CONTROL_IMAGE=ghcr.io/knotplane/control@sha256:<64-lowercase-hex-digest>
KNOTPLANE_AGENT_IMAGE=ghcr.io/knotplane/agent@sha256:<64-lowercase-hex-digest>
KNOTPLANE_MEDIA_WORKER_IMAGE=ghcr.io/knotplane/media-worker@sha256:<64-lowercase-hex-digest>
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/<host-command-sha256>/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=<64-lowercase-hex-digest>
```

Release automation publishes a multi-architecture GHCR image set first, records
its immutable digests, then publishes the manifest and checksum-addressed
Compose file. The installer treats the manifest as data, never a shell file,
and verifies every downloaded non-image file before use. Release tags and
manifests must not be overwritten.

## Development checks

```bash
bash test/install.test.sh
bash install.sh --dry-run --skip-resource-check
```
