#Requires -Version 7.6
<#
.SYNOPSIS
    Writes the golden file of the snapshot tests again.
.DESCRIPTION
    Saves the snapshot of New-MiraTestSnapshot with the JSON backend of MIRA in a temporary data root,
    and writes the text to snapshot.v1.json in tests/Fixtures/snapshots, with LF line endings (plan
    section 7.3). The snapshot is fixed, so a second run gives the same file.

    Run it only after a deliberate change of the snapshot, in a new process, so that it uses the module
    as it is in src/. No test runs it. git diff then shows what changed in the stored format.
.PARAMETER OutputPath
    The folder for the file. It must exist. The default is tests/Fixtures/snapshots.
.OUTPUTS
    The file that was written.
.EXAMPLE
    pwsh -NoProfile -File ./tests/Helpers/Export-MiraSnapshotFixture.ps1

    Writes the golden file again.
.EXAMPLE
    pwsh -NoProfile -File ./tests/Helpers/Export-MiraSnapshotFixture.ps1 -OutputPath /tmp

    Writes the file outside the repository, to compare it first.
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([System.IO.FileInfo])]
param(
    [ValidateNotNullOrEmpty()]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../Fixtures/snapshots')
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.psm1')
Import-MiraTestModule

[string] $target = Join-Path -Path (Resolve-Path -LiteralPath $OutputPath).ProviderPath -ChildPath 'snapshot.v1.json'
if (-not $PSCmdlet.ShouldProcess($target)) {
    return
}
# Untyped: $null means that MIRA_HOME was not set.
$previousHome = $env:MIRA_HOME
[string] $temporaryHome = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "mira-golden-$([guid]::NewGuid().ToString('n'))"
$env:MIRA_HOME = $temporaryHome
try {
    [string] $path = & (Get-Module -Name (Get-MiraTestModuleName)) { Save-MiraJsonSnapshot -Snapshot $args[0] } (New-MiraTestSnapshot)
    [string] $text = [System.IO.File]::ReadAllText($path).Replace("`r`n", "`n")
    [System.IO.File]::WriteAllText($target, $text)
} finally {
    $env:MIRA_HOME = $previousHome
    Remove-Item -LiteralPath $temporaryHome -Recurse -Force -ErrorAction Ignore
}
Get-Item -LiteralPath $target
