$ErrorActionPreference = 'Stop'
$file = Join-Path (Split-Path $PSScriptRoot) 'vm/install-hyperv.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -ne 0) { throw ($parseErrors | Out-String) }
if (-not $ast.ScriptRequirements.IsElevationRequired) { throw 'Requires administrator approval before provisioning' }

# Simulate required host tools and Hyper-V inventory, without touching the
# Windows hypervisor or executing the placeholder .exe files.
function Get-Module { param([switch]$ListAvailable, $Name) if ($Name -ceq 'Hyper-V') { 'Fixture' } }
function Import-Module { param($Name) if ($Name -cne 'Hyper-V') { throw 'Unexpected module' } }
function Get-VMSwitch { [pscustomobject]@{ Name = 'Fixture Switch' } }
function Get-VM { if ($script:VmExists) { [pscustomobject]@{ Name = 'TestVM' } } }
function Get-VMHost { [pscustomobject]@{ VirtualHardDiskPath = $fixture } }
function New-VM { throw 'Fixture must not provision a VM' }
function Invoke-WebRequest { throw 'Fixture must not download a cloud image' }
function Test-ExpectedFailure($pattern, $parameters) {
    try {
        & $launcher @parameters
        throw 'An invalid input should have failed'
    } catch {
        if ($_.Exception.Message -notmatch $pattern) { throw }
    }
}

$fixture = (New-Item -ItemType Directory -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid()))).FullName
$key = Join-Path $fixture 'id_ed25519.pub'
$qemu = Join-Path $fixture 'qemu-img.exe'
$oscdimg = Join-Path $fixture 'oscdimg.exe'
$fixtureScript = (Get-Content -LiteralPath $file -Raw) -replace '(?im)^#Requires -RunAsAdministrator\s*', ''
$launcher = [scriptblock]::Create($fixtureScript)
$arguments = @{ SwitchName = 'Fixture Switch'; SshPublicKeyPath = $key; QemuImgPath = $qemu; OscdimgPath = $oscdimg; VmName = 'TestVM'; Version = 'v0.1.1' }
$script:VmExists = $false
try {
    New-Item -ItemType File -Path $qemu, $oscdimg | Out-Null
    Set-Content -LiteralPath $key 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFixtureAAAAAFileAAAAANotARealKey fixture'
    & $launcher @arguments -WhatIf
    if (Test-Path -LiteralPath (Join-Path $fixture 'TestVM-Knotplane')) { throw 'WhatIf must not write installation state' }

    $invalid = $arguments.Clone()
    $invalid.SwitchName = '*'
    Test-ExpectedFailure 'existing Hyper-V virtual switch' $invalid
    $script:VmExists = $true
    Test-ExpectedFailure 'already exists' $arguments
    $script:VmExists = $false
    $existingStorage = Join-Path $fixture 'TestVM-Knotplane'
    New-Item -ItemType Directory -Path $existingStorage | Out-Null
    Test-ExpectedFailure 'Storage already exists' $arguments
    Remove-Item -LiteralPath $existingStorage
    Add-Content -LiteralPath $key 'another key'
    Test-ExpectedFailure 'single Ed25519 SSH public key' $arguments
} finally {
    Remove-Item -LiteralPath $fixture -Recurse
}
Write-Host 'Unattended Hyper-V launcher preflight fixtures passed'
