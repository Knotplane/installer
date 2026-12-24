# Run Knotplane on Mac or Windows Server

Use the physical Mac or Windows Server as the hypervisor and a dedicated Ubuntu
24.04 LTS VM as the production Knotplane server. The backend is **Linux**, not
a native macOS or Windows service. The VM setup does not use Docker
Desktop, shared development VMs, or a remote Docker daemon. The separate
[local Docker Desktop route](#mac-shortcut-use-your-existing-docker-desktop-engine) is for development. This setup targets
Apple Silicon/Intel Macs and x64 Windows Server with a supported hypervisor.
The launcher flow is CI-tested with fixtures; actual Mac/Hyper-V deployment,
reboot recovery and public access still require validation on your hardware.

Both launchers reserve 4 vCPUs, 8 GiB RAM, and a 40 GiB virtual disk. Leave
additional headroom for the host, workloads, images, and backups. Use a
dedicated guest with outbound HTTPS/DNS and GitHub Container Registry access.

## macOS: dedicated VM in one command

On Apple Silicon or Intel macOS, run the standard installer with `--vm`
**without `sudo`** to choose a dedicated VM regardless of Docker Desktop. It creates an Ubuntu 24.04 guest named `knotplane-vm`, makes a
dedicated SSH key, installs the stable release, then opens a loopback-only
SSH tunnel to the console at `http://localhost:4310`.

```bash
curl -fsSL https://knotplane.tah5882.dev/install.sh | bash -s -- --vm
```

On macOS 14+, if Multipass is missing, the command downloads the pinned
[Canonical Multipass package](https://github.com/canonical/multipass/releases/tag/v1.17.2).
It verifies its SHA-256 and notarized Canonical developer signature, then
asks for macOS administrator approval to install the package. No Homebrew
required. The command doesn't change the firewall or reboot. Add
`--version v0.1.1` to pin the server release. To reconnect after a reboot or
display the one-time setup URL, run with `--vm --console` (or `--console` if only
one backend has saved installer state).
Run the command in a terminal to see the setup link; it is suppressed in
redirected output. The dedicated private SSH key and known host key are stored
in `~/.knotplane-vm`; never share that directory.

If installation fails, the launcher does not delete the guest or reuse an
existing VM. Inspect `multipass info knotplane-vm`. If the newly created VM
exists, use `multipass shell knotplane-vm` to inspect it and follow the Linux
guest recovery instructions. If no VM was created, review and move the
stale `~/.knotplane-vm` aside before retrying. Public deployments require the
separate network decisions below.

## Mac advanced: manual preparation with Multipass

1. Install [Canonical Multipass](https://canonical.com/multipass/install).
   In a Git checkout of this repository, review [the launcher](install-macos.sh).
   Run the command as your normal macOS user, without `sudo`. Supply the public
   half of a login key you control (create one using `ssh-keygen -t ed25519` if
   necessary); never provide the private key to the launcher.

   ```bash
   bash vm/install-macos.sh --ssh-public-key ~/.ssh/id_ed25519.pub
   ```

   The launcher creates a new Ubuntu guest named `knotplane`, then fetches
   the stable Linux installer and runs it with `--local-only` **inside the VM**.
   Add `--version v0.1.1` to choose that exact image release. If you want to
   inspect the installer inside the guest first or select direct public-IP
   mode, add `--prepare-only` **instead**; then perform the guest steps below.
   The launcher does not modify Mac networking or reuse an existing VM.
2. Run `multipass info knotplane` and note the guest IPv4 address. From the
   Mac, follow [Private admin](#private-admin) using the guest user `ubuntu`.
   Get the setup URL in `multipass shell knotplane`.
3. For unattended service, verify that macOS is configured not to sleep and
   that the VM and Docker recover after a full power cycle. Multipass start
   after a Mac reboot is not configured by this launcher. If the VM remains
   stopped, use `multipass start knotplane`; arrange and test startup on your
   own Mac before relying on it.

## Windows Server: Hyper-V

1. Install the Hyper-V role and management tools and prepare an **existing**
   virtual switch with an outbound path (and private management connectivity).
   The script never creates a switch or changes the host firewall or physical
   NIC settings. Download the **Ubuntu Server 24.04 LTS AMD64 ISO** from
   [Ubuntu](https://ubuntu.com/download/server) and verify its checksum.
2. In elevated PowerShell from a checkout, review [the script](new-hyperv-guest.ps1).
   Use your actual ISO location and existing switch name. Preview with
   `-WhatIf` if desired.

   ```powershell
   .\vm\new-hyperv-guest.ps1 -IsoPath C:\ISO\ubuntu-24.04-live-server-amd64.iso -SwitchName 'Server Network'
   ```

   The script creates and boots a **new Generation 2** guest named `Knotplane`,
   with Ubuntu-compatible Secure Boot and automatic startup on host boot.
   It won't overwrite an existing VM or virtual disk.
3. Open the VM console in Hyper-V Manager and install Ubuntu into its guest
   disk. Select OpenSSH if you want private management access, and install
   your public key during Ubuntu setup. Eject the ISO after installation;
   ensure the installed guest boots from its virtual disk. Verify reboot
   recovery on your Windows Server. Ubuntu Secure Boot follows the
   [Microsoft Hyper-V guidance](https://learn.microsoft.com/en-gb/troubleshoot/windows-server/virtualization/linux-virtual-machine-issue-hyper-v).
4. Run the Linux guest installation below. Use your Ubuntu username and the
   guest's actual private IP for the SSH tunnel.

## Install inside Ubuntu

For Hyper-V, or when using `--prepare-only` on Mac, open the Ubuntu terminal
(not the macOS Terminal or Windows PowerShell prompt). Fetch and inspect the
Linux installer before giving it root permissions:

```bash
curl --fail --show-error --location --proto '=https' --tlsv1.2 \
  https://knotplane.tah5882.dev/install.sh --output knotplane-install.sh
sudo bash knotplane-install.sh --local-only
sudo knotplane-host doctor
```

To select an exact image release on a new guest, append `--version v0.1.1`.
Choose networking at first install. Re-running `install.sh` is not a migration
from a local-only install to direct public ingress.

## Private admin

Allow SSH only from your hypervisor/management network or VPN, with a public
key and the guest host key verified. From the management computer:

```bash
ssh -N -L 4310:127.0.0.1:4310 YOUR_UBUNTU_USER@GUEST_PRIVATE_IP
```

If needed, add `-i` pointing to your local private key. In the guest's
interactive terminal, `sudo knotplane-host setup-url` displays the one-time
`http://localhost:4310/setup#token=...` link. Open that link in the browser on
the computer running the SSH tunnel. Never share or log the token. Day-to-day
admin uses the same tunnel and `http://localhost:4310`.

## Public apps and production checks

- **Private admin with public apps:** Keep `--local-only`. If you already
  operate an ingress proxy or tunnel, run its connector in the guest and
  point only explicitly chosen app hostnames to guest-loopback application
  ingress (`127.0.0.1:8080` for HTTP). Preserve the expected Host header.
  Configure TLS at the edge; first verify that the chosen app is actually
  routed over HTTP using that hostname. Do not publish guest admin
  (`4310`), the hosted-sites port (`4311`), or SSH. Verify from another
  network that only desired apps answer over HTTPS.
- **Directly published gateway:** Only for operators who intend to expose
  the setup/admin surface as well as application ingress. Use a fresh guest
  (on Mac, `--prepare-only`) with a dedicated public IPv4 reachable on TCP
  80/443, or arrange equivalent NAT to that guest. Substitute
  `--public-ip YOUR_REAL_PUBLIC_IPV4` for `--local-only` on the first
  install if behind NAT. The wrapper does not configure routing, DNS, NAT,
  TLS forwarding, or a firewall. Follow the main
  [installer README](../README.md#initial-console-access) and never bypass
  certificate warnings.
- **Operations:** Give the VM a predictable private address, verify
  `sudo knotplane-host doctor` after guest/host reboot, and test routing
  from a different network before announcing a public address. Store host
  backups and separate managed-workload backups off the hypervisor. A VM
  checkpoint alone is not a backup. Test restore; see
  [host operations](../OPERATIONS.md).

## Mac shortcut: use your existing Docker Desktop engine

In a terminal, `curl -fsSL https://knotplane.tah5882.dev/install.sh | bash`
(without sudo) prefers an already running and verified local Docker Desktop.
The command explains the Agent's full engine access and waits for you to type
`yes` before writing installation state or changing Docker. If no Docker
Desktop endpoint is found it announces the separate Multipass VM path. A
stopped/stale Desktop setup, wrong context, or existing Knotplane project
stops with remediation instead of silently switching.

Docker Desktop must be running with Linux containers, Docker Engine 28+ and at
least 4 GiB of memory. To select it explicitly (also required for unattended
installation into Docker Desktop), run this **without sudo**:

```bash
curl -fsSL https://knotplane.tah5882.dev/install.sh | bash -s -- --existing-docker
```

This route does not create a separate Knotplane VM. Docker Desktop itself
still runs Linux containers in its own VM. The installer accepts only its
per-user Unix socket and verified `desktop-linux` context; it refuses remote
engines, Colima, and existing Knotplane projects. Without a terminal, choose
`--existing-docker` or `--vm` explicitly. Add `--check` to verify
prerequisites and the matching artifact without changing the engine; add
`--version v0.1.1` to select an exact installation release.

**Use only a private, trusted Docker Desktop engine.** The Agent mounts the
engine socket and therefore has full access to other containers, images,
volumes, and shared host files accessible through that engine. The installer
does not disable Docker security features; if Enhanced Container Isolation or
administrative policy prevents the socket mount, use the separate VM path
instead. This is a localhost-only path, not an unattended/public server
configuration. The launcher is fixture-tested; real Docker Desktop
compatibility still needs to be verified on the target Mac.

After installation, open `http://localhost:4310`. To display the one-time
setup URL later (or after redirected output), run the same command with
`--existing-docker --console` in a terminal. Never share the setup link.
Docker Desktop must be running for Knotplane to be available.

The Linux `knotplane-host` tool is not installed on macOS. For status and
logs, use the exact retained configuration and the same local endpoint from a
trusted shell:

```bash
s="$HOME/.knotplane-docker-desktop"
env -i PATH="$PATH" HOME="$HOME" docker --host "unix://$HOME/.docker/run/docker.sock" \
  compose --project-name knotplane --project-directory "$s" \
  --env-file "$s/desktop.env" --env-file "$s/images.env" \
  --file "$s/compose.yaml" ps
```

If a first start fails, this directory and any named volumes are preserved.
Use the preceding command with `logs --tail 100` instead of `ps` to inspect
the error. Fix the underlying problem and use the same pinned Compose files
with `up --no-build -d` to resume a matching installation. Do not point a
fresh install at existing state or delete volumes to retry. Linux
`knotplane-host` update/rollback/backup parity is not provided on this path;
for a managed production server, use the dedicated Ubuntu guest.
## Windows Server unattended Hyper-V preview (not yet validated)

The opt-in PowerShell script `vm/install-hyperv.ps1` prepares a **new** Ubuntu
24.04 virtual disk, boots it with a NoCloud seed, and lets cloud-init bootstrap
Knotplane without a manual Ubuntu installation. It is a development preview,
not a tested production provisioning path. The existing manual Hyper-V
instructions remain the fallback.

The host needs Hyper-V already enabled, a private/managed guest switch with
outbound network access, trusted local `qemu-img.exe` and Microsoft's
[`oscdimg.exe`](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/oscdimg-command-line-options),
and an Ed25519 SSH public key. Pass explicit absolute paths to those binaries.
Run in elevated PowerShell. Use `-WhatIf` for a read-only preflight.

```powershell
.\vm\install-hyperv.ps1 -SwitchName 'Server Network' -SshPublicKeyPath "$HOME\.ssh\id_ed25519.pub" -QemuImgPath 'C:\Tools\QEMU\qemu-img.exe' -OscdimgPath 'C:\Tools\ADK\oscdimg.exe'
```

It pins a Canonical **generic** cloud image (not an Azure-only VHD), checks its
SHA-256, converts it to VHDX, attaches the seed, configures automatic guest
startup, and starts the guest. Use Hyper-V's admin-protected default storage
location. No existing VM or switch is reused or reconfigured; no role install,
firewall changes or Windows reboot is triggered. In particular it does not
expose any Knotplane port on the Windows host. The guest CLI installs the
verified Knotplane release in `--local-only` mode, like the manual path.

The launcher returns when Hyper-V starts the guest, not when cloud-init
finishes. Use the Hyper-V console to verify its SSH host key fingerprint and
connect over your private management network with the key you supplied.
Run `cloud-init status --wait` and `sudo knotplane-host doctor` in the guest,
then follow [Private admin](#private-admin). Do not bypass host key checks.
