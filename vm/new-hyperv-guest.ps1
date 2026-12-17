#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$IsoPath,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$SwitchName,

    [ValidatePattern('^[a-zA-Z][a-zA-Z0-9-]{0,62}$')]
    [string]$VmName = 'Knotplane'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not (Get-Module -ListAvailable -Name Hyper-V)) {
    throw 'Enable the Hyper-V role and management tools on Windows Server first.'
}
Import-Module Hyper-V
$iso = Get-Item -LiteralPath $IsoPath
if ($iso -isnot [System.IO.FileInfo] -or $iso.Extension -ine '.iso') {
    throw 'Supply a verified local Ubuntu Server 24.04 AMD64 installation ISO.'
}
# Match a single existing switch exactly; do not create or change host networking.
if (@(Get-VMSwitch | Where-Object Name -EQ $SwitchName).Count -ne 1) {
    throw 'Supply the name of an existing Hyper-V virtual switch.'
}
if (@(Get-VM | Where-Object Name -EQ $VmName).Count -ne 0) {
    throw "A VM named $VmName already exists. No changes made."
}
$hostConfig = Get-VMHost
$vhd = Join-Path $hostConfig.VirtualHardDiskPath "$VmName.vhdx"
if (Test-Path -LiteralPath $vhd) {
    throw "A virtual disk already exists at $vhd. No changes made."
}

if (-not $PSCmdlet.ShouldProcess($VmName, 'Create and start a new Ubuntu VM')) { return }
try {
    $vm = New-VM -Name $VmName -Generation 2 -MemoryStartupBytes 8GB -NewVHDPath $vhd `
        -NewVHDSizeBytes 40GB -SwitchName $SwitchName -ErrorAction Stop
    Set-VM -VM $vm -ProcessorCount 4 -AutomaticStartAction Start -AutomaticStopAction ShutDown
    $dvd = Add-VMDvdDrive -VM $vm -Path $iso.FullName -Passthru
    Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority -FirstBootDevice $dvd
    Start-VM -VM $vm
} catch {
    Write-Warning 'If Hyper-V created a VM or disk, it has been left in place for inspection. No existing VM or disk was intentionally modified.'
    throw
}
Write-Host "Open $VmName in Hyper-V Manager, install Ubuntu Server with OpenSSH, eject the ISO, and follow the Linux guest instructions in vm/README.md."
