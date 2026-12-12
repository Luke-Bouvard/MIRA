#Requires -Version 7.6
<#
.SYNOPSIS
    PoC 6 (task P0.9): runs Pester 6 once with the given settings and writes a summary as JSON.

.DESCRIPTION
    Invoke-Pester6Poc.ps1 starts this script in a fresh pwsh process for every measurement, so
    no Pester state or loaded module carries over between runs. The summary holds the test and
    container counts, the duration, the error records about coverage, and, with coverage on,
    the Pester coverage numbers and the line coverage per file read from the Cobertura file.
    The script sends no network traffic.

.PARAMETER TestPath
    Test files or folders for Run.Path.

.PARAMETER Tag
    Filter.Tag. Without it every test runs.

.PARAMETER CoveragePath
    CodeCoverage.Path. Without it coverage is off.

.PARAMETER UseBreakpoints
    Measures coverage with breakpoints instead of the Profiler tracer (the Pester 6 default).

.PARAMETER Parallel
    Turns on the experimental Run.Parallel.

.PARAMETER ParallelThrottleLimit
    Run.ParallelThrottleLimit. 0 means one file per processor.

.PARAMETER OutputFolder
    Folder for coverage.xml and summary.json. Created if missing.

.EXAMPLE
    pwsh -NoProfile -File ./poc/06-pester6/Measure-PesterRun.ps1 -TestPath ./poc/06-pester6/tests/Coverage.Tests.ps1 -Tag Mocked -CoveragePath ./poc/06-pester6/PocModule -OutputFolder ./out/poc06/run

    Runs the tests tagged Mocked with Profiler tracer coverage of the PoC module.

.EXAMPLE
    pwsh -NoProfile -Command './poc/06-pester6/Measure-PesterRun.ps1 -TestPath ./out/poc06/suite -Parallel -OutputFolder ./out/poc06/run'

    Runs a generated suite with Run.Parallel and no coverage.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string[]] $TestPath,

    [string[]] $Tag = @(),

    [string[]] $CoveragePath = @(),

    [switch] $UseBreakpoints,

    [switch] $Parallel,

    [ValidateRange(0, 256)]
    [int] $ParallelThrottleLimit = 0,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string] $OutputFolder
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
$pesterVersion = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath 'build/dependencies.psd1')).DevModules.Pester
Import-Module -Name Pester -RequiredVersion $pesterVersion -Force

$null = New-Item -ItemType Directory -Path $OutputFolder -Force
$outputFull = [System.IO.Path]::GetFullPath($OutputFolder)
$coverageFile = Join-Path -Path $outputFull -ChildPath 'coverage.xml'
if (Test-Path -LiteralPath $coverageFile) {
    Remove-Item -LiteralPath $coverageFile
}

$configuration = New-PesterConfiguration
$configuration.Run.Path = $TestPath
$configuration.Run.PassThru = $true
$configuration.Run.Parallel = $Parallel.IsPresent
$configuration.Run.ParallelThrottleLimit = $ParallelThrottleLimit
$configuration.Output.Verbosity = 'None'
if (@($Tag).Count -gt 0) {
    $configuration.Filter.Tag = $Tag
}
$coverageOn = @($CoveragePath).Count -gt 0
if ($coverageOn) {
    $configuration.CodeCoverage.Enabled = $true
    $configuration.CodeCoverage.Path = $CoveragePath
    $configuration.CodeCoverage.OutputFormat = 'Cobertura'
    $configuration.CodeCoverage.OutputPath = $coverageFile
    $configuration.CodeCoverage.ReportRoot = $repositoryRoot
    $configuration.CodeCoverage.UseBreakpoints = $UseBreakpoints.IsPresent
}

$errorRecords = [System.Collections.Generic.List[string]]::new()
$watch = [System.Diagnostics.Stopwatch]::StartNew()
$result = $null
try {
    $result = Invoke-Pester -Configuration $configuration -ErrorVariable pesterErrors -ErrorAction Continue -WarningVariable pesterWarnings -WarningAction SilentlyContinue
} catch {
    $errorRecords.Add("terminating: $($_.Exception.Message)")
}
$watch.Stop()
# Tests that check a failure path leave error records too. Keep only the ones about coverage.
foreach ($record in @($pesterErrors)) {
    if ([string]$record -like '*coverage*') {
        $errorRecords.Add([string]$record)
    }
}

$coverage = $null
if ($coverageOn) {
    $files = [System.Collections.Generic.List[object]]::new()
    $fileBytes = $null
    $parseError = $null
    $document = $null
    if (Test-Path -LiteralPath $coverageFile -PathType Leaf) {
        $fileBytes = (Get-Item -LiteralPath $coverageFile).Length
        # The report names a DTD file next to it. Never resolve or load it.
        $settings = [System.Xml.XmlReaderSettings]@{ DtdProcessing = [System.Xml.DtdProcessing]::Ignore; XmlResolver = $null }
        $reader = [System.Xml.XmlReader]::Create($coverageFile, $settings)
        try {
            $document = [System.Xml.XmlDocument]::new()
            $document.Load($reader)
        } catch [System.Xml.XmlException] {
            $parseError = $_.Exception.Message
            $document = $null
        } finally {
            $reader.Dispose()
        }
        if ($null -ne $document) {
            foreach ($class in $document.SelectNodes('/coverage/packages/package/classes/class')) {
                $lines = @($class.SelectNodes('lines/line'))
                $files.Add([pscustomobject]@{
                        File         = $class.GetAttribute('filename')
                        LinesValid   = $lines.Count
                        LinesCovered = @($lines | Where-Object { [int]$_.GetAttribute('hits') -gt 0 }).Count
                    })
            }
        }
    }
    $linesValid = 0
    $linesCovered = 0
    foreach ($file in $files) {
        $linesValid += $file.LinesValid
        $linesCovered += $file.LinesCovered
    }
    $pesterCoverage = if ($null -ne $result) { $result.CodeCoverage } else { $null }
    $coverage = [ordered]@{
        UseBreakpoints   = $UseBreakpoints.IsPresent
        FileExists       = $null -ne $fileBytes
        FileBytes        = $fileBytes
        ParseError       = $parseError
        CommandsAnalyzed = if ($null -ne $pesterCoverage) { $pesterCoverage.CommandsAnalyzedCount } else { $null }
        CommandsExecuted = if ($null -ne $pesterCoverage) { $pesterCoverage.CommandsExecutedCount } else { $null }
        CoveragePercent  = if ($null -ne $pesterCoverage) { [math]::Round($pesterCoverage.CoveragePercent, 2) } else { $null }
        LinesValid       = $linesValid
        LinesCovered     = $linesCovered
        Files            = $files.ToArray()
    }
}

$containers = if ($null -ne $result) {
    @(foreach ($container in $result.Containers) {
            [pscustomobject]@{
                Item        = [System.IO.Path]::GetFileName([string]$container.Item)
                Result      = [string]$container.Result
                PassedCount = $container.PassedCount
                FailedCount = $container.FailedCount
            }
        })
} else {
    @()
}

$summary = [ordered]@{
    PowerShell            = $PSVersionTable.PSVersion.ToString()
    Pester                = $pesterVersion
    Os                    = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription
    Parallel              = $Parallel.IsPresent
    ParallelThrottleLimit = $ParallelThrottleLimit
    DurationMs            = $watch.ElapsedMilliseconds
    Result                = if ($null -ne $result) { [string]$result.Result } else { 'Threw' }
    TotalCount            = if ($null -ne $result) { $result.TotalCount } else { 0 }
    PassedCount           = if ($null -ne $result) { $result.PassedCount } else { 0 }
    FailedCount           = if ($null -ne $result) { $result.FailedCount } else { 0 }
    NotRunCount           = if ($null -ne $result) { $result.NotRunCount } else { 0 }
    FailedContainersCount = if ($null -ne $result) { $result.FailedContainersCount } else { 0 }
    ContainerCount        = @($containers).Count
    Containers            = $containers
    Errors                = $errorRecords.ToArray()
    Coverage              = $coverage
}
$summary | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path -Path $outputFull -ChildPath 'summary.json') -Encoding utf8NoBOM
