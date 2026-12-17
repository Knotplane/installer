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

The installer reads a small release manifest from the same HTTPS origin. That
manifest supplies a full Git commit ID, an HTTPS source archive URL, and the
archive SHA-256. The archive is verified before extraction and is built locally
with the release's `compose.yaml`.

For an explicit release, supply all three values. This is useful for testing
and for an independent release mirror.

```bash
sudo bash install.sh \
  --core-ref FULL_GIT_COMMIT \
  --source-url https://codeload.github.com/Knotplane/core/tar.gz/FULL_GIT_COMMIT \
  --source-sha256 ARCHIVE_SHA256
```

`--dry-run` validates platform and release inputs without downloading files,
installing packages, or changing the host. `--skip-resource-check` is intended
only for constrained test environments.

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

The management interface remains bound to `127.0.0.1:4310`. From a workstation
use `ssh -L 4310:127.0.0.1:4310 USER@SERVER`, then visit
`http://localhost:4310`. `sudo knotplane-host setup-token` retrieves the
one-time token directly on the server. The installer itself never prints it.

The Agent needs access to the Docker socket to manage workloads. Use a host
dedicated to Knotplane or an appropriately isolated Docker daemon.

## Release manifest

The public host serves `releases/stable.env` with exactly these entries:

```text
KNOTPLANE_CORE_REF=<40-or-64-lowercase-hex-commit>
KNOTPLANE_CORE_SOURCE_URL=https://...
KNOTPLANE_CORE_SOURCE_SHA256=<64-lowercase-hex-digest>
KNOTPLANE_HOST_COMMAND_URL=https://knotplane.tah5882.dev/releases/<host-command-sha256>/knotplane-host
KNOTPLANE_HOST_COMMAND_SHA256=<64-lowercase-hex-digest>
```

Release automation must create the source archive from the fixed Git commit and
compute its checksum before publishing the manifest. It publishes the host
command under its own checksum-addressed URL. The installer treats the manifest
as data, never a shell file, and verifies both downloads before extracting or
installing them. Release tags and manifests must not be overwritten.

## Development checks

```bash
bash test/install.test.sh
bash install.sh --dry-run --skip-resource-check \
  --core-ref 0123456789abcdef0123456789abcdef01234567 \
  --source-url https://codeload.github.com/Knotplane/core/tar.gz/0123456789abcdef0123456789abcdef01234567 \
  --source-sha256 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```
