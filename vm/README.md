# Run Knotplane on Mac or Windows Server

Use the physical Mac or Windows Server as the hypervisor and a dedicated Ubuntu
24.04 LTS VM as the production Knotplane server. The backend is **Linux**, not
a native macOS or Windows service. Do not point this installer at Docker
Desktop, shared development VMs, or a remote Docker daemon. This setup targets
Apple Silicon/Intel Macs and x64 Windows Server with a supported hypervisor.
The launcher flow is CI-tested with fixtures; actual Mac/Hyper-V deployment,
reboot recovery and public access still require validation on your hardware.

Both launchers reserve 4 vCPUs, 8 GiB RAM, and a 40 GiB virtual disk. Leave
additional headroom for the host, workloads, images, and backups. Use a
dedicated guest with outbound HTTPS/DNS and GitHub Container Registry access.

## Mac mini or other Mac: one command

On Apple Silicon or Intel macOS, run the standard production installer **without
`sudo`**. It creates an Ubuntu 24.04 guest named `knotplane-vm`, makes a
dedicated SSH key, installs the stable release, then opens a loopback-only
SSH tunnel to the console at `http://localhost:4310`.

```bash
curl -fsSL https://knotplane.tah5882.dev/install.sh | bash
```

On macOS 14+, if Multipass is missing, the command downloads the pinned
[Canonical Multipass package](https://github.com/canonical/multipass/releases/tag/v1.17.2).
It verifies its SHA-256 and notarized Canonical developer signature, then
asks for macOS administrator approval to install the package. No Homebrew
required. The command doesn't change the firewall or reboot. For a specific release add
`-s -- --version v0.1.1` after `bash`. To reconnect after a reboot or
display the one-time setup URL, run the same command with `bash -s -- --console`.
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
