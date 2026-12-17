$ErrorActionPreference = 'Stop'
$file = Join-Path (Split-Path $PSScriptRoot) 'vm/new-hyperv-guest.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -ne 0) { throw ($parseErrors | Out-String) }
if (-not $ast.ScriptRequirements.IsElevationRequired) { throw 'Requires elevation to provision Hyper-V' }
foreach ($param in @('IsoPath', 'SwitchName', 'VmName')) {
    if ($ast.ParamBlock.Parameters.Name.VariablePath.UserPath -notcontains $param) { throw "Missing parameter: $param" }
}

# Test the execution paths without granting Hyper-V access or creating anything.
# Evaluate the parsed body without the #Requires comment; all Hyper-V commands
# below are strict fixtures that fail on unexpected calls.
function Get-Module { param([switch]$ListAvailable, $Name) if ($Name -ceq 'Hyper-V') { 'Fixture' } }
function Import-Module { param($Name) if ($Name -cne 'Hyper-V') { throw 'Unexpected module' } }
function Get-VMSwitch { [pscustomobject]@{ Name = 'Fixture Switch' } }
function Get-VM { if ($script:VmExists) { [pscustomobject]@{ Name = 'TestVM' } } }
function Get-VMHost { [pscustomobject]@{ VirtualHardDiskPath = $fixture } }
function New-VM {
    [CmdletBinding()]
    param($Name, $Generation, $MemoryStartupBytes, $NewVHDPath, $NewVHDSizeBytes, $SwitchName)
    if ($Name -cne 'TestVM' -or $Generation -ne 2 -or $MemoryStartupBytes -ne 8GB -or
        $NewVHDPath -ne (Join-Path $fixture 'TestVM.vhdx') -or $NewVHDSizeBytes -ne 40GB -or
        $SwitchName -cne 'Fixture Switch') { throw 'Invalid New-VM args' }
    $script:Calls.Add('new')
    'fixture-vm'
}
function Set-VM {
    param($VM, $ProcessorCount, $AutomaticStartAction, $AutomaticStopAction)
    if ($VM -ne 'fixture-vm' -or $ProcessorCount -ne 4 -or $AutomaticStartAction -ne 'Start' -or
        $AutomaticStopAction -ne 'ShutDown') { throw 'Invalid Set-VM args' }
    $script:Calls.Add('lifecycle')
}
function Add-VMDvdDrive {
    param($VM, $Path, [switch]$Passthru)
    if ($VM -ne 'fixture-vm' -or $Path -ne $iso -or -not $Passthru) { throw 'Invalid DVD args' }
    $script:Calls.Add('dvd')
    'fixture-dvd'
}
function Set-VMFirmware {
    param($VM, $EnableSecureBoot, $SecureBootTemplate, $FirstBootDevice)
    if ($VM -ne 'fixture-vm' -or $EnableSecureBoot -ne 'On' -or
        $SecureBootTemplate -ne 'MicrosoftUEFICertificateAuthority' -or
        $FirstBootDevice -ne 'fixture-dvd') { throw 'Invalid Secure Boot args' }
    $script:Calls.Add('firmware')
}
function Start-VM {
    param($VM)
    if ($VM -ne 'fixture-vm') { throw 'Invalid Start-VM args' }
    $script:Calls.Add('start')
}
function Test-Failure($pattern, $params) {
    try {
        & $launcher @params
        throw 'An invalid input should have failed'
    } catch {
        if ($_.Exception.Message -notmatch $pattern) { throw }
    }
    if ($Calls.Count -ne 0) { throw 'Rejected inputs must not mutate the host' }
}

$fixture = (New-Item -ItemType Directory -Path (Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid()))).FullName
$iso = Join-Path $fixture 'fixture iso.iso'
New-Item -ItemType File -Path $iso | Out-Null
$fixtureScript = (Get-Content -LiteralPath $file -Raw) -replace '(?im)^#Requires -RunAsAdministrator\s*', ''
$launcher = [scriptblock]::Create($fixtureScript)
$base = @{ IsoPath = $iso; SwitchName = 'Fixture Switch'; VmName = 'TestVM' }
$script:Calls = [System.Collections.Generic.List[string]]::new()
$script:VmExists = $false
try {
    & $launcher @base -WhatIf
    if ($Calls.Count -ne 0) { throw 'WhatIf must not mutate the host' }
    $badSwitch = $base.Clone()
    $badSwitch.SwitchName = '*'
    Test-Failure 'existing Hyper-V virtual switch' $badSwitch
    $script:VmExists = $true
    Test-Failure 'already exists' $base
    $script:VmExists = $false
    $disk = Join-Path $fixture 'TestVM.vhdx'
    New-Item -ItemType File -Path $disk | Out-Null
    Test-Failure 'virtual disk already exists' $base
    Remove-Item -LiteralPath $disk
    & $launcher @base
    if (($Calls -join ',') -cne 'new,lifecycle,dvd,firmware,start') { throw "Unexpected call sequence: $Calls" }
} finally {
    Remove-Item -LiteralPath $fixture -Recurse
}
Write-Host 'Hyper-V guest launcher fixture tests passed'
