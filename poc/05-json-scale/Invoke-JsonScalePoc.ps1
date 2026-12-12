#Requires -Version 7.6
<#
.SYNOPSIS
    PoC 5 (task P0.8): measures writing, reading, schema validation and diff of JSON snapshots of 1 000 and 5 000 devices.

.DESCRIPTION
    For every device count and every repeat, starts Measure-JsonScale.ps1 in fresh pwsh processes:
    one Write step (two snapshots), one Read step with snapshot.poc.schema.json and one Read step
    with snapshot.poc.anyof.schema.json, the same schema with anyOf for nullable values that
    carry a pattern. Repeats form the outer loop, so drift in machine load spreads over all
    sizes. Reports the median of every number per step, schema and size. Results go to
    <OutputPath>/results.json after every run, so an aborted run keeps what it measured.

    The processes start in -WorkingDirectory, the home folder by default. The snapshots go to a
    new folder that only the current user can open (mode 700 on Unix): by default under the system
    temporary folder, else under -DataPath. At the end the script removes that folder and nothing
    else. The PoC sends no network traffic.

.PARAMETER DeviceCount
    Snapshot sizes to measure.

.PARAMETER Repeat
    How often each step runs per size. The summary uses the median.

.PARAMETER DataPath
    Parent folder for the run's snapshot folder. Without it the folder goes under the system
    temporary folder. Only the run's own folder is removed at the end, unless -KeepData is set.

.PARAMETER OutputPath
    Folder for results.json.

.PARAMETER WorkingDirectory
    Folder the measurement processes start in.

.PARAMETER Seed
    Seed of the snapshot generator.

.PARAMETER KeepData
    Keep the run's snapshot folder after the run.

.EXAMPLE
    pwsh -NoProfile -File ./poc/05-json-scale/Invoke-JsonScalePoc.ps1

    Measures 1 000 and 5 000 devices, three runs each, and writes out/poc05/results.json.

.EXAMPLE
    pwsh -NoProfile -Command './poc/05-json-scale/Invoke-JsonScalePoc.ps1 -DeviceCount 1000 -Repeat 1 -KeepData'

    One quick run of 1 000 devices. The snapshots stay in the temporary folder for inspection.
#>
[CmdletBinding()]
param(
    [ValidateRange(100, 100000)]
    [int[]] $DeviceCount = @(1000, 5000),

    [ValidateRange(1, 20)]
    [int] $Repeat = 3,

    [ValidateNotNullOrEmpty()]
    [string] $DataPath,

    [ValidateNotNullOrEmpty()]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../out/poc05'),

    [ValidateNotNullOrEmpty()]
    [string] $WorkingDirectory = $HOME,

    [int] $Seed = 5,

    [switch] $KeepData
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path -Path $PSScriptRoot -ChildPath 'JsonScalePoc.Common.ps1')

$measurePath = Join-Path -Path $PSScriptRoot -ChildPath 'Measure-JsonScale.ps1'
$schemas = [ordered]@{
    TypeArray = Join-Path -Path $PSScriptRoot -ChildPath 'snapshot.poc.schema.json'
    AnyOf     = Join-Path -Path $PSScriptRoot -ChildPath 'snapshot.poc.anyof.schema.json'
}
$outputRoot = [System.IO.Path]::GetFullPath($OutputPath)
if ($DataPath) {
    # A new folder of this run's own, so the cleanup at the end never touches existing data.
    $dataRoot = Join-Path -Path ([System.IO.Path]::GetFullPath($DataPath)) -ChildPath ('mira-poc05-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    if (Test-Path -LiteralPath $dataRoot) { throw "Folder $dataRoot exists already. Run again for a new name." }
    if ($IsWindows) {
        $null = [System.IO.Directory]::CreateDirectory($dataRoot)
    } else {
        $null = [System.IO.Directory]::CreateDirectory($dataRoot, [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
    }
} else {
    $dataRoot = [System.IO.Directory]::CreateTempSubdirectory('mira-poc05-').FullName
}
$workingRoot = (Resolve-Path -LiteralPath $WorkingDirectory).ProviderPath
$pwshPath = [System.Environment]::ProcessPath

function Get-PocPlatform {
    # Versions and file systems, for the record.
    $platform = [ordered]@{
        PowerShell  = $PSVersionTable.PSVersion.ToString()
        DotNet      = [System.Runtime.InteropServices.RuntimeInformation]::FrameworkDescription
        Os          = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription
        LogicalCpus = [System.Environment]::ProcessorCount
        WorkingDir  = $workingRoot
        DataPath    = $dataRoot
    }
    if ($IsLinux) {
        $platform.Os = ((Get-Content -LiteralPath '/etc/os-release') -match '^PRETTY_NAME=' -replace '^PRETTY_NAME="?|"$', '') | Select-Object -First 1
        $platform.Kernel = (& uname -r)
        $platform.Cpu = ((Get-Content -LiteralPath '/proc/cpuinfo') -match '^model name' | Select-Object -First 1) -replace '^model name\s*:\s*', ''
        $platform.MemoryGB = [math]::Round([long](((Get-Content -LiteralPath '/proc/meminfo') -match '^MemTotal:' -replace '\D', '') | Select-Object -First 1) / 1MB, 1)
        $platform.DataPathFs = (& stat -f -c '%T' $dataRoot) -join ''
        $platform.WorkingDirFs = (& stat -f -c '%T' $workingRoot) -join ''
    } elseif ($IsWindows) {
        $platform.Cpu = $env:PROCESSOR_IDENTIFIER
    }
    $platform
}

function Invoke-PocMeasure {
    # One step in a fresh pwsh process. Returns the parsed JSON line.
    param([string] $Step, [int] $Count, [string] $Schema)
    $arguments = @('-NoProfile', '-NonInteractive', '-File', $measurePath, '-Step', $Step, '-DeviceCount', $Count, '-DataPath', $dataRoot, '-Seed', $Seed, '-SchemaPath', $Schema)
    Push-Location -LiteralPath $workingRoot
    try {
        $output = @(& $pwshPath @arguments 2>&1 | ForEach-Object { [string]$_ })
    } finally {
        Pop-Location
    }
    $json = $output | Where-Object { $_.StartsWith('{') } | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0 -or -not $json) { throw "Measure-JsonScale.ps1 failed ($Step, $Count): $($output -join ' ')" }
    $json | ConvertFrom-Json
}

function Get-PocSummary {
    # Median of every number per step, schema and size; booleans must hold in every run.
    param([object[]] $Run)
    foreach ($group in @($Run | Group-Object -Property Step, Schema, DeviceCount)) {
        $summary = [ordered]@{ Runs = $group.Count }
        foreach ($property in $group.Group[0].PSObject.Properties) {
            $values = @($group.Group | ForEach-Object { $_.($property.Name) })
            $first = $values[0]
            if ($first -is [bool]) {
                $summary[$property.Name] = -not ($values -contains $false)
            } elseif ($first -is [int] -or $first -is [long] -or $first -is [double] -or $first -is [decimal]) {
                $summary[$property.Name] = Get-PocMedian -Value $values
            } else {
                $summary[$property.Name] = (@($values | Select-Object -Unique) -join ' | ')
            }
        }
        [pscustomobject]$summary
    }
}

$null = New-Item -ItemType Directory -Path $outputRoot -Force
$results = [ordered]@{
    Date     = (Get-Date).ToString('yyyy-MM-dd')
    Platform = Get-PocPlatform
    Seed     = $Seed
    Runs     = [System.Collections.Generic.List[object]]::new()
    Summary  = @()
}
$resultsPath = Join-Path -Path $outputRoot -ChildPath 'results.json'
try {
    $steps = @(
        @{ Step = 'Write'; Schema = 'TypeArray' }
        @{ Step = 'Read'; Schema = 'TypeArray' }
        @{ Step = 'Read'; Schema = 'AnyOf' }
    )
    $total = $Repeat * @($DeviceCount).Count * $steps.Count
    $done = 0
    for ($run = 1; $run -le $Repeat; $run++) {
        foreach ($count in $DeviceCount) {
            foreach ($item in $steps) {
                $measured = Invoke-PocMeasure -Step $item.Step -Count $count -Schema $schemas[$item.Schema]
                $measured | Add-Member -NotePropertyName Schema -NotePropertyValue $item.Schema
                $measured | Add-Member -NotePropertyName Run -NotePropertyValue $run
                $results.Runs.Add($measured)
                $done++
                $detail = if ($item.Step -eq 'Write') {
                    'save {0} ms, {1:n1} MB' -f $measured.SaveMs, ($measured.Bytes / 1MB)
                } else {
                    'load {0} ms (validate {1} ms), diff {2} ms, diff as expected: {3}' -f $measured.LoadMs, $measured.ValidateMs, $measured.DiffMs, $measured.DiffMatchesExpected
                }
                Write-Information -MessageData ('[{0}/{1}] {2} devices, {3} {4}: {5}' -f $done, $total, $count, $item.Step, $item.Schema, $detail) -InformationAction Continue
                Set-Content -LiteralPath $resultsPath -Value ($results | ConvertTo-Json -Depth 6)
            }
        }
    }
    $results.Summary = @(Get-PocSummary -Run $results.Runs.ToArray())
    Set-Content -LiteralPath $resultsPath -Value ($results | ConvertTo-Json -Depth 6)
    $results.Summary
} finally {
    if (-not $KeepData) { Remove-Item -LiteralPath $dataRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
