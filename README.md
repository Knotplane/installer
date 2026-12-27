# Knotplane installer

This repository installs and operates a single-host Knotplane deployment on
AMD64 and ARM64 Linux hosts. It does not install into the computer where this
repository is developed.

## Linux installation paths

| Path | Prerequisites |
| --- | --- |
| Automatic setup (APT) | Ubuntu 22.04, 24.04 or 26.04; Debian 12 or 13. Uses the matching official Docker APT repository. |
| Automatic setup (RPM/DNF) | AlmaLinux, Rocky Linux, RHEL and Oracle Linux 8/9/10; CentOS Stream 9/10; Fedora 43/44/45. Uses the matching official Docker RPM repository. |
| Existing Docker (opt-in) | AMD64/ARM64 Linux, standard GNU host tools, a running local rootful Docker Engine using `/var/run/docker.sock` (or `/run/docker.sock`), and the Compose plugin. Use `--skip-docker-install`. |

The existing-Docker path does not install packages or start/reconfigure Docker.
It is not a guarantee that every distribution has been tested in a real
deployment. The table lists installer targets, not a claim of real-VM validation for every version and architecture. The Linux host path cannot use Docker Desktop, remote daemons, or rootless daemons. The macOS-only Docker Desktop path is separate and explicitly opt-in.

On RPM targets, the installer validates Docker's published signing-key
fingerprint and enables package signature checks. It does not remove conflicting
packages or disable SELinux/firewalld. If Docker packaging conflicts are reported,
review the host first; the existing-Docker path is an alternative for a host
already running Docker Engine and Compose.

## Mac and Windows Server physical hosts

On macOS, run the same `install.sh` **without sudo** in a terminal. If a
verified local Docker Desktop is running, the installer prefers it and asks
before granting the Agent engine access. Otherwise, no local Docker Desktop
endpoint means the private Multipass VM path. Use `--vm` to choose that VM
explicitly, or `--existing-docker` to opt into only Docker Desktop. Scripts
without a terminal must pick a backend. The macOS host routes are local-only.

Windows Server still uses a dedicated Ubuntu VM in Hyper-V; public servers
require the explicit guest networking setup in the [VM host guide](vm/README.md).

## Installation model

The production URL is `https://knotplane.tah5882.dev/install.sh`. On Linux, download
the script first, inspect it if desired, then run it with `sudo`. Do not pipe a
network response into a privileged shell when you need to inspect its exact
contents first.

```bash
curl --fail --show-error --location --proto '=https' --tlsv1.2 \
  https://knotplane.tah5882.dev/install.sh \
  --output /tmp/knotplane-install.sh
sudo bash /tmp/knotplane-install.sh
```

For a fresh host with an automatic Docker setup path, the short form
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

Use `--check` (an alias for `--dry-run`) to validate platform and release inputs
without installing packages, pulling images, or changing the host.
In existing-Docker mode it also checks that Compose and the daemon are usable:

```bash
sudo bash /tmp/knotplane-install.sh --check --skip-docker-install
sudo bash /tmp/knotplane-install.sh --skip-docker-install
```
`--skip-resource-check` is intended only for constrained test environments.

### Select a published server version

Without a version, the installer uses the stable manifest. Inside the Linux host or guest, pass an exact published server version for a fresh install:

```sh
sudo bash /tmp/knotplane-install.sh --version v0.1.1
```

A missing or mismatched release manifest is an error, not a fallback to stable. Existing installations use the separate host update/rollback commands.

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

## Management-plane updates

After the host has been upgraded to a supporting release, an owner can request
an update from the Knotplane management plane. On Linux, a root systemd path
unit consumes a fixed request file and runs only the verified latest-release
path of `knotplane-host update`. The request cannot provide a command, URL,
version, or image reference. A root-generated status file reports the active
version, verified latest version, availability, and generic failure results.

Existing Linux installations bootstrap this once with the current installer:

```bash
sudo bash /tmp/knotplane-install.sh --upgrade
```

The bootstrap replaces the checksum-verified host command, activates the
current verified release, and enables management-plane updates. A failed
activation restores the previously active release.

On macOS Docker Desktop, run the current installer once with
`--existing-docker --upgrade`. It installs a per-user LaunchAgent that handles
the same fixed request and verified-release update flow. The Docker Desktop
path remains local-only.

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
