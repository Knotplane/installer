# Knotplane host operations

`knotplane-host` manages the Docker host installation. It is separate from the
SDK's `knotplane` application CLI.

The installer creates `/etc/knotplane/host.env`, an active release link at
`/opt/knotplane/current`, and retained source releases under
`/opt/knotplane/releases/`. The Compose project is always named by the
root-owned host configuration, so it does not operate on unrelated Compose
projects.

## Commands

```bash
sudo knotplane-host status
sudo knotplane-host doctor
sudo knotplane-host restart
sudo knotplane-host setup-token
sudo knotplane-host setup-url
sudo knotplane-host update
sudo knotplane-host rollback
sudo knotplane-host backup
```

`update` fetches the official `images.env`, verifies its checksum-addressed
Compose definition, pulls the immutable GHCR image digests for Control, Agent,
the media worker, and ensures the ingress image is present before activation.
It does not build images on the host. Each retained GHCR release keeps its own
`images.env` and Compose file, so `rollback` reuses the exact image digests
that were previously verified. A retained image is used directly, so rollback
does not need a registry connection when the images are already local. If a
new release fails its Control API health check or Compose startup, the previous
release is started again without removing volumes and `current` is left
unchanged.

## Migrating an existing source installation

An installation created before the GHCR release needs the current host command
before its first no-argument `update`. Download the manifest as data, verify
the checksum-addressed command, then replace the root-owned command:

```bash
curl --fail --show-error --location https://knotplane.tah5882.dev/releases/images.env \
  --output /tmp/knotplane-images.env
host_url=$(awk -F= '$1 == "KNOTPLANE_HOST_COMMAND_URL" { print $2 }' /tmp/knotplane-images.env)
host_sha=$(awk -F= '$1 == "KNOTPLANE_HOST_COMMAND_SHA256" { print $2 }' /tmp/knotplane-images.env)
curl --fail --show-error --location "$host_url" --output /tmp/knotplane-host
printf '%s  %s\n' "$host_sha" /tmp/knotplane-host | sha256sum --check --status
sudo install -m 0755 /tmp/knotplane-host /usr/local/bin/knotplane-host
sudo knotplane-host update
```

The old source release stays retained. `sudo knotplane-host rollback` can still
return to it while its images remain on the host.

Existing source installations remain supported. To install a reviewed source
archive as a retained legacy release, provide all three fixed values:

```bash
sudo knotplane-host update \
  --url https://codeload.github.com/Knotplane/core/tar.gz/COMMIT \
  --sha256 SHA256 \
  --release-id COMMIT
```

That legacy path builds on the host and can be rolled back alongside GHCR
releases.

`setup-token` prints the one-time owner setup token only to the terminal of a
root operator on the server. `setup-url` prints the one-time registration URL
only to an interactive terminal. It includes the token in the URL fragment,
which is removed by the setup page after it is read. Neither command writes a
token to logs. A public URL is emitted only after its HTTPS certificate passes
a local verification. If it is pending, make TCP 80 and 443 reachable and run
`setup-url` again. Do not bypass a browser certificate warning.

`backup` saves the host configuration, active Compose definition, release
history, and a SQLite-consistent copy of the Control Plane state. It does not
include managed database or cache data. Create resource backups for those
workloads through Knotplane before relying on a host backup.

```bash
sudo knotplane-host uninstall --yes
```

The normal uninstall stops the Knotplane Compose project and keeps its
configuration, source releases, named volumes, and managed application data.
`--purge-data` additionally removes them and must only be used after backups
have been verified.

The host configuration is a root-owned `0600` data file parsed with a strict
allow-list; it is never sourced as shell code. The management command accepts
only the `knotplane` Compose project and paths under `/opt/knotplane`, rejects
configuration and managed-directory symlinks, and never uses
`--remove-orphans`, so it does not adopt or delete another Compose project.
