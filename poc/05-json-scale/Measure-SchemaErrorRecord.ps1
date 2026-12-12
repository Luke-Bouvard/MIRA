#Requires -Version 7.6
<#
.SYNOPSIS
    PoC 5 (task P0.8): counts the Test-Json error records for one invalid value, with both PoC schemas.

.DESCRIPTION
    Builds one snapshot of -DeviceCount devices with JsonScalePoc.Common.ps1 and makes one value
    invalid at a time: Role of the last device (an enum), PrimaryIp of the last device and
    MacAddress of the last interface of the last switch (both nullable values with a pattern).
    For each case and each schema it runs Test-Json -SchemaFile and reports how many error records
    Test-Json wrote and the first of them. snapshot.poc.schema.json writes nullable values with a
    pattern as type arrays, snapshot.poc.anyof.schema.json as anyOf with null. Times nothing.

.PARAMETER DeviceCount
    Devices in the snapshot. One in ten is a switch.

.PARAMETER Seed
    Seed of the generator.

.EXAMPLE
    pwsh -NoProfile -File ./poc/05-json-scale/Measure-SchemaErrorRecord.ps1

    Prints one line per case and schema for a snapshot of 200 devices.
#>
[CmdletBinding()]
param(
    [ValidateRange(100, 100000)]
    [int] $DeviceCount = 200,

    [int] $Seed = 5
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path -Path $PSScriptRoot -ChildPath 'JsonScalePoc.Common.ps1')

$schemas = [ordered]@{
    TypeArray = Join-Path -Path $PSScriptRoot -ChildPath 'snapshot.poc.schema.json'
    AnyOf     = Join-Path -Path $PSScriptRoot -ChildPath 'snapshot.poc.anyof.schema.json'
}
$model = Get-PocNetworkModel -DeviceCount $DeviceCount -Seed $Seed
$snapshot = ConvertTo-PocSnapshot -Model $model -ScanId '20261201T020000Z-0a5c0005' -StartedAt ([datetime]::new(2026, 12, 1, 2, 0, 0, [System.DateTimeKind]::Utc)) -Seed ($Seed + 100)
$snapshot.Devices = @($snapshot.Devices | Sort-Object -Property Id)
$last = $snapshot.Devices[-1]
$lastSwitch = @($snapshot.Devices | Where-Object { $_.Role -eq 'Switch' })[-1]
$cases = @(
    @{ Name = 'Role'; Target = $last; Property = 'Role'; Value = 'Toaster' }
    @{ Name = 'PrimaryIp'; Target = $last; Property = 'PrimaryIp'; Value = '198.18.300.1' }
    @{ Name = 'Interfaces[].MacAddress'; Target = $lastSwitch.Interfaces[-1]; Property = 'MacAddress'; Value = 'not-a-mac' }
)

foreach ($case in $cases) {
    $original = $case.Target.($case.Property)
    $case.Target.($case.Property) = $case.Value
    $text = ConvertTo-Json -InputObject $snapshot -Depth 12
    $case.Target.($case.Property) = $original
    foreach ($schema in $schemas.GetEnumerator()) {
        $schemaErrors = $null
        $valid = Test-Json -Json $text -SchemaFile $schema.Value -ErrorVariable schemaErrors -ErrorAction SilentlyContinue
        [pscustomobject]@{
            Invalid      = $case.Name
            Schema       = $schema.Key
            Valid        = $valid
            ErrorRecords = @($schemaErrors).Count
            FirstError   = if (@($schemaErrors).Count -gt 0) { [string]@($schemaErrors)[0] } else { $null }
        }
    }
}
