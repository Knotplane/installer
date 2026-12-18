#Requires -RunAsAdministrator
<#
.SYNOPSIS
Provisions a new Ubuntu/Knotplane VM on an already configured Hyper-V host.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$SwitchName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$SshPublicKeyPath,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$QemuImgPath,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$OscdimgPath,

    [ValidatePattern('\A[a-zA-Z][a-zA-Z0-9-]{0,47}\z')]
    [string]$VmName = 'Knotplane',

    [ValidatePattern('\Av[0-9]+\.[0-9]+\.[0-9]+\z')]
    [string]$Version
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-VerifiedTool([string]$Path, [string]$ExpectedName) {
    if (-not [System.IO.Path]::IsPathRooted($Path)) {
        throw "Pass the absolute path to the $ExpectedName executable you trust."
    }
    $tool = Get-Item -LiteralPath $Path
    if ($tool -isnot [System.IO.FileInfo] -or $tool.Name -ine $ExpectedName) {
        throw "Expected an installed $ExpectedName executable."
    }
    return $tool.FullName
}

if (-not (Get-Module -ListAvailable -Name Hyper-V)) {
    throw 'Enable Hyper-V and its management tools during a maintenance window. This script never enables roles or restarts Windows.'
}
Import-Module Hyper-V
$qemu = Get-VerifiedTool $QemuImgPath 'qemu-img.exe'
$oscdimg = Get-VerifiedTool $OscdimgPath 'oscdimg.exe'
$keyFile = Get-Item -LiteralPath $SshPublicKeyPath
if ($keyFile -isnot [System.IO.FileInfo] -or $keyFile.Length -gt 4096) { throw 'Expected one SSH public key file.' }
$keyLine = (Get-Content -LiteralPath $keyFile.FullName -Raw).Trim()
if ($keyLine -cnotmatch '\A(ssh-ed25519) ([A-Za-z0-9+/]{40,200}={0,2})(?: [^\r\n]+)?\z') {
    throw 'Expected a single Ed25519 SSH public key, not a private key.'
}
$publicKey = "$($Matches[1]) $($Matches[2])"
if (@(Get-VMSwitch | Where-Object Name -EQ $SwitchName).Count -ne 1) {
    throw 'Specify an existing Hyper-V virtual switch with guest egress. No switches were created or modified.'
}
if (@(Get-VM | Where-Object Name -EQ $VmName).Count -ne 0) {
    throw "A VM named $VmName already exists. It will not be reused."
}
$vmHost = Get-VMHost
$storage = Join-Path $vmHost.VirtualHardDiskPath "$VmName-Knotplane"
if (Test-Path -LiteralPath $storage) { throw "Storage already exists at $storage." }
if (-not $PSCmdlet.ShouldProcess($VmName, 'Download a pinned Ubuntu image and create a Hyper-V guest')) { return }

$release = 'https://cloud-images.ubuntu.com/releases/noble/release-20261213/ubuntu-24.04-server-cloudimg-amd64.img'
$expectedSha = 'ce8aacfc51dca2628edf87901336f21d0443bb9961d8523e727f33d76c2c77e2'
New-Item -ItemType Directory -Path $storage | Out-Null
$source = Join-Path $storage 'ubuntu-amd64.qcow2'
$disk = Join-Path $storage 'ubuntu.vhdx'
$seed = Join-Path $storage 'seed'
$iso = Join-Path $storage 'seed.iso'
$instanceId = [Guid]::NewGuid()
$startup = @'
#!/usr/bin/env bash
set -euo pipefail
if [[ -w /dev/tty1 ]]; then
  { printf '\nKnotplane SSH host key fingerprint:\n'; ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub; } >/dev/tty1 || true
fi
installer=$(mktemp)
trap 'rm -f -- "$installer"' EXIT
curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
  https://knotplane.tah5882.dev/install.sh --output "$installer"
bash "$installer" --local-only@VERSION@ | cat
'@
$versionArg = if ($Version) { " --version $Version" } else { '' }
$startup = $startup.Replace('@VERSION@', $versionArg)
$startupBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($startup.Replace("`r`n", "`n") + "`n"))
try {
    Write-Host 'Downloading pinned Canonical Ubuntu 24.04 cloud image.'
    Invoke-WebRequest -UseBasicParsing -Uri $release -OutFile $source
    if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ine $expectedSha) {
        throw 'Ubuntu image checksum did not match the published image. No VM started.'
    }
    & $qemu convert -f qcow2 -O vhdx -o subformat=dynamic $source $disk
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $disk -PathType Leaf)) {
        throw 'qemu-img could not convert the verified image.'
    }
    Resize-VHD -Path $disk -SizeBytes 40GB
    New-Item -ItemType Directory -Path $seed | Out-Null
    $metaData = "instance-id: knotplane-$instanceId`nlocal-hostname: knotplane`n"
    $userData = @"
#cloud-config
ssh_pwauth: false
disable_root: true
ssh_authorized_keys:
  - '$publicKey'
write_files:
  - path: /usr/local/sbin/knotplane-bootstrap
    owner: root:root
    permissions: '0700'
    encoding: b64
    content: $startupBase64
runcmd:
  - [ /usr/local/sbin/knotplane-bootstrap ]
"@
    $utf8 = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText((Join-Path $seed 'meta-data'), $metaData, $utf8)
    [IO.File]::WriteAllText((Join-Path $seed 'user-data'), $userData.Replace("`r`n", "`n") + "`n", $utf8)
    & $oscdimg '-j2' '-lCIDATA' $seed $iso
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $iso -PathType Leaf)) {
        throw 'Oscdimg could not construct the Ubuntu NoCloud seed.'
    }
    # These files were created by this invocation. Keep the seed ISO for
    # NoCloud reboots, but release the redundant downloaded image.
    Remove-Item -LiteralPath $source
    $vm = New-VM -Name $VmName -Generation 2 -MemoryStartupBytes 8GB -VHDPath $disk -SwitchName $SwitchName
    Set-VM -VM $vm -ProcessorCount 4 -AutomaticStartAction Start -AutomaticStopAction ShutDown
    Add-VMDvdDrive -VM $vm -Path $iso
    Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority
    Start-VM -VM $vm
} catch {
    throw "Provisioning stopped. Review the new guest or files at $storage; existing guest data have not been removed. $($_.Exception.Message)"
}
Write-Host "Hyper-V started $VmName. Ubuntu cloud-init continues in the background; this is not confirmation that Knotplane is up."
Write-Host "Check the guest IP with (Get-VMNetworkAdapter -VMName '$VmName').IPAddresses."
Write-Host 'Verify the guest SSH host key fingerprint from the Hyper-V console before connecting. Use ubuntu@GUEST_IP and run cloud-init status --wait, then sudo knotplane-host doctor.'
Write-Host 'Use an SSH loopback tunnel for the owner setup. See the VM guide; no public ingress or Windows network settings were configured.'
