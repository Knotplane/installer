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
sudo knotplane-host update --url https://codeload.github.com/Knotplane/core/tar.gz/COMMIT --sha256 SHA256 --release-id COMMIT
sudo knotplane-host rollback
sudo knotplane-host backup
```

`update` accepts only an HTTPS `Knotplane/core` archive URL and verifies its
SHA-256 before extraction. It builds the new source release before switching
the active release link. `rollback` activates a retained release without
removing named volumes. Images are tagged with that retained release ID (for
example, `knotplane/control:<release-id>`), so rollback never points Compose
at an image tag from a newer release. If a new release fails its Control API
health check or Compose startup, the previous tagged release is started again
without removing volumes and `current` is left unchanged.

`setup-token` prints the one-time owner setup token only to the terminal of a
root operator on the server. It is never printed by the installer or written
to logs.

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
