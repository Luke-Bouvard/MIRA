#Requires -Version 7.6
<#
.SYNOPSIS
    PoC 6 (task P0.9): Pester 6 code coverage, mocks with parallel code and Run.Parallel reliability.

.DESCRIPTION
    Starts Measure-PesterRun.ps1 in a fresh pwsh process for every measurement and collects the
    summaries in <OutputPath>/results.json, written after every step:

    Coverage   The PoC module tests with Profiler tracer coverage: boundary mocked, the worker in
               a loop, in ForEach-Object -Parallel and in Start-ThreadJob, all tests together
               (two files import the module), the same with breakpoints and with Run.Parallel,
               and coverage paths that hold no script or do not exist.
    Hang       tests/ThreadJobHang.Tests.ps1 alone, killed after -HangTimeoutSeconds.
    Parallel   A generated suite under <OutputPath>/suite, sequential and with Run.Parallel,
               compared container by container. Two files of the suite set $env:MIRA_HOME as
               plan section 7.3 asks and check it after a pause.
    Suite      The repository's tests/Unit, tests/Contract and tests/Build: duration without
               coverage, with the tracer and with breakpoints on src/<module>, -Repeat times
               each, and -Repeat runs with Run.Parallel.

    The script sends no network traffic.

.PARAMETER Repeat
    Runs per coverage mode of the repository suite, and Run.Parallel runs of it. Medians are reported.

.PARAMETER ParallelRuns
    Run.Parallel runs of the generated suite per throttle limit.

.PARAMETER HangTimeoutSeconds
    How long the hang check may run before it is killed.

.PARAMETER OutputPath
    Folder for results.json, the generated suite and the run folders.

.PARAMETER Step
    Steps to run. Default: all.

.EXAMPLE
    pwsh -NoProfile -File ./poc/06-pester6/Invoke-Pester6Poc.ps1

    Runs every step and writes out/poc06/results.json.

.EXAMPLE
    pwsh -NoProfile -Command './poc/06-pester6/Invoke-Pester6Poc.ps1 -Step Coverage, Hang'

    Runs only the coverage scenarios and the hang check.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 20)]
    [int] $Repeat = 5,

    [ValidateRange(1, 100)]
    [int] $ParallelRuns = 10,

    [ValidateRange(5, 600)]
    [int] $HangTimeoutSeconds = 30,

    [ValidateNotNullOrEmpty()]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../out/poc06'),

    [ValidateSet('Coverage', 'Hang', 'Parallel', 'Suite')]
    [string[]] $Step = @('Coverage', 'Hang', 'Parallel', 'Suite')
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
$outputFull = [System.IO.Path]::GetFullPath($OutputPath)
$null = New-Item -ItemType Directory -Path $outputFull -Force
$measureScript = Join-Path -Path $PSScriptRoot -ChildPath 'Measure-PesterRun.ps1'
$pocModule = Join-Path -Path $PSScriptRoot -ChildPath 'PocModule'
$pocTests = Join-Path -Path $PSScriptRoot -ChildPath 'tests'
$resultsFile = Join-Path -Path $outputFull -ChildPath 'results.json'
$results = [ordered]@{
    Date       = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    PowerShell = $PSVersionTable.PSVersion.ToString()
    Dotnet     = [System.Runtime.InteropServices.RuntimeInformation]::FrameworkDescription
    Os         = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription
    Processors = [Environment]::ProcessorCount
}
# Keep the results of steps this run leaves out.
if (Test-Path -LiteralPath $resultsFile -PathType Leaf) {
    $previous = Get-Content -LiteralPath $resultsFile -Raw | ConvertFrom-Json -AsHashtable
    foreach ($name in @('Coverage', 'Hang', 'Parallel', 'Suite')) {
        if ($name -notin $Step -and $previous.ContainsKey($name)) {
            $results[$name] = $previous[$name]
        }
    }
}

function ConvertTo-PocLiteral {
    # Single-quoted PowerShell literal for a -Command line. PowerShell also ends such a string at the
    # typographic quotes U+2018 to U+201B, so use its own escaping, not a plain ' replace.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $Text)

    "'" + [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Text) + "'"
}

function Invoke-PocChild {
    # Runs one pwsh -Command in a fresh process from the repository root. Kills it after the timeout.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Command,
        [int] $TimeoutSeconds = 900
    )

    $info = [System.Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-Command', $Command)) {
        $info.ArgumentList.Add($argument)
    }
    $info.WorkingDirectory = $repositoryRoot
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.UseShellExecute = $false
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $process = [System.Diagnostics.Process]::Start($info)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $exited = $process.WaitForExit($TimeoutSeconds * 1000)
        if (-not $exited) {
            $process.Kill($true)
            $process.WaitForExit()
        }
        $watch.Stop()
        [pscustomobject]@{
            Exited    = $exited
            ExitCode  = if ($exited) { $process.ExitCode } else { $null }
            ElapsedMs = $watch.ElapsedMilliseconds
            StdOut    = $stdout.GetAwaiter().GetResult()
            StdErr    = $stderr.GetAwaiter().GetResult()
        }
    } finally {
        $process.Dispose()
    }
}

function Invoke-PocMeasure {
    # One Measure-PesterRun.ps1 run in a fresh process. Returns its summary.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string[]] $TestPath,
        [string[]] $Tag = @(),
        [string[]] $CoveragePath = @(),
        [switch] $UseBreakpoints,
        [switch] $Parallel,
        [int] $ParallelThrottleLimit = 0
    )

    $folder = Join-Path -Path $outputFull -ChildPath "runs/$Name"
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add("& $(ConvertTo-PocLiteral $measureScript)")
    $parts.Add("-OutputFolder $(ConvertTo-PocLiteral $folder)")
    $parts.Add("-TestPath $((@($TestPath) | ForEach-Object { ConvertTo-PocLiteral $_ }) -join ', ')")
    if (@($Tag).Count -gt 0) { $parts.Add("-Tag $((@($Tag) | ForEach-Object { ConvertTo-PocLiteral $_ }) -join ', ')") }
    if (@($CoveragePath).Count -gt 0) { $parts.Add("-CoveragePath $((@($CoveragePath) | ForEach-Object { ConvertTo-PocLiteral $_ }) -join ', ')") }
    if ($UseBreakpoints) { $parts.Add('-UseBreakpoints') }
    if ($Parallel) { $parts.Add("-Parallel -ParallelThrottleLimit $ParallelThrottleLimit") }

    $child = Invoke-PocChild -Command ($parts -join ' ')
    $summaryFile = Join-Path -Path $folder -ChildPath 'summary.json'
    if (-not $child.Exited -or -not (Test-Path -LiteralPath $summaryFile -PathType Leaf)) {
        throw "Run $Name did not finish or wrote no summary. Exit code $($child.ExitCode). $($child.StdErr)"
    }
    $summary = Get-Content -LiteralPath $summaryFile -Raw | ConvertFrom-Json
    Write-Information -MessageData ("{0}: {1}, {2} tests, {3} passed, {4} failed, {5} not run, {6} failed containers, {7} ms" -f $Name, $summary.Result, $summary.TotalCount, $summary.PassedCount, $summary.FailedCount, $summary.NotRunCount, $summary.FailedContainersCount, $summary.DurationMs) -InformationAction Continue
    $summary
}

function Get-PocMedian {
    [CmdletBinding()]
    [OutputType([double])]
    param([Parameter(Mandatory)] [double[]] $Value)

    $sorted = @($Value | Sort-Object)
    $middle = [int][math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2 -eq 1) { $sorted[$middle] } else { ($sorted[$middle - 1] + $sorted[$middle]) / 2 }
}

function Save-PocResult {
    $results | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $resultsFile -Encoding utf8NoBOM
}

function Write-PocParallelSuite {
    # Writes the generated suite: 40 passing files, a failing setup, a failing test, a file that
    # fails discovery, and two files that rely on $env:MIRA_HOME as plan section 7.3 sets it.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path)

    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
    $null = New-Item -ItemType Directory -Path $Path
    $random = [System.Random]::new(6)
    foreach ($number in 1..40) {
        $setupMs = $random.Next(0, 100)
        $testMs = $random.Next(0, 20)
        Set-Content -LiteralPath (Join-Path -Path $Path -ChildPath ('Basic{0:d2}.Tests.ps1' -f $number)) -Encoding utf8NoBOM -Value @(
            "Describe 'Basic $number' {"
            "    BeforeAll { Start-Sleep -Milliseconds $setupMs }"
            "    It 'test <_>' -ForEach @(1, 2, 3, 4, 5) {"
            "        Start-Sleep -Milliseconds $testMs"
            '        $_ | Should-BeGreaterThan 0'
            '    }'
            '}'
        )
    }
    Set-Content -LiteralPath (Join-Path -Path $Path -ChildPath 'SetupFails.Tests.ps1') -Encoding utf8NoBOM -Value @(
        "BeforeAll { throw 'setup failed on purpose' }"
        "Describe 'Setup fails' {"
        "    It 'test <_>' -ForEach @(1, 2, 3) { `$true | Should-BeTrue }"
        '}'
    )
    Set-Content -LiteralPath (Join-Path -Path $Path -ChildPath 'OneTestFails.Tests.ps1') -Encoding utf8NoBOM -Value @(
        "Describe 'One test fails' {"
        "    It 'passes' { `$true | Should-BeTrue }"
        "    It 'fails on purpose' { `$false | Should-BeTrue }"
        "    It 'passes too' { `$true | Should-BeTrue }"
        '}'
    )
    Set-Content -LiteralPath (Join-Path -Path $Path -ChildPath 'DiscoveryFails.Tests.ps1') -Encoding utf8NoBOM -Value @(
        "throw 'discovery failed on purpose'"
        "Describe 'Never discovered' { It 'never runs' { } }"
    )
    foreach ($name in @('EnvHomeA', 'EnvHomeB')) {
        Set-Content -LiteralPath (Join-Path -Path $Path -ChildPath "$name.Tests.ps1") -Encoding utf8NoBOM -Value @(
            'BeforeAll {'
            '    $script:previousHome = $env:MIRA_HOME'
            "    `$script:myHome = Join-Path -Path `$TestDrive -ChildPath 'mira'"
            '    $env:MIRA_HOME = $myHome'
            '}'
            'AfterAll { $env:MIRA_HOME = $script:previousHome }'
            "Describe '$name' {"
            "    It 'still sees its own MIRA_HOME after a pause (<_>)' -ForEach @(1, 2, 3, 4, 5) {"
            '        Start-Sleep -Milliseconds 100'
            '        $env:MIRA_HOME | Should-Be $myHome'
            '    }'
            '}'
        )
    }
}

function Compare-PocRun {
    # Lists how a run differs from the sequential baseline, container by container.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] $Baseline,
        [Parameter(Mandatory)] $Run
    )

    $baseItems = @{}
    foreach ($container in @($Baseline.Containers)) { $baseItems[$container.Item] = $container }
    $runItems = @{}
    foreach ($container in @($Run.Containers)) { $runItems[$container.Item] = $container }
    foreach ($item in @($baseItems.Keys | Sort-Object)) {
        if (-not $runItems.ContainsKey($item)) {
            "$item missing"
            continue
        }
        $base = $baseItems[$item]
        $other = $runItems[$item]
        if ($base.Result -ne $other.Result -or $base.PassedCount -ne $other.PassedCount -or $base.FailedCount -ne $other.FailedCount) {
            "$item $($base.Result) $($base.PassedCount)/$($base.FailedCount) -> $($other.Result) $($other.PassedCount)/$($other.FailedCount)"
        }
    }
    foreach ($item in @($runItems.Keys | Where-Object { -not $baseItems.ContainsKey($_) })) {
        "$item extra"
    }
    foreach ($property in @('TotalCount', 'PassedCount', 'FailedCount', 'NotRunCount', 'FailedContainersCount', 'ContainerCount')) {
        if ($Baseline.$property -ne $Run.$property) {
            "$property $($Baseline.$property) -> $($Run.$property)"
        }
    }
}

if ('Coverage' -in $Step) {
    $coverageTests = Join-Path -Path $pocTests -ChildPath 'Coverage.Tests.ps1'
    $mockTests = Join-Path -Path $pocTests -ChildPath 'Mocks.Tests.ps1'
    $emptyFolder = Join-Path -Path $outputFull -ChildPath 'empty'
    $null = New-Item -ItemType Directory -Path $emptyFolder -Force
    Set-Content -LiteralPath (Join-Path -Path $emptyFolder -ChildPath '.gitkeep') -Value '' -Encoding utf8NoBOM
    $coverage = [ordered]@{}
    $coverage.Mocked = Invoke-PocMeasure -Name 'coverage-mocked' -TestPath $coverageTests -Tag 'Mocked' -CoveragePath $pocModule
    foreach ($mode in @('Loop', 'Parallel', 'ThreadJob')) {
        $coverage[$mode] = Invoke-PocMeasure -Name "coverage-$($mode.ToLowerInvariant())" -TestPath $coverageTests -Tag $mode -CoveragePath $pocModule
    }
    $coverage.All = Invoke-PocMeasure -Name 'coverage-all' -TestPath $coverageTests, $mockTests -CoveragePath $pocModule
    $coverage.AllBreakpoints = Invoke-PocMeasure -Name 'coverage-all-breakpoints' -TestPath $coverageTests, $mockTests -CoveragePath $pocModule -UseBreakpoints
    $coverage.AllRunParallel = Invoke-PocMeasure -Name 'coverage-all-run-parallel' -TestPath $coverageTests, $mockTests -CoveragePath $pocModule -Parallel
    $coverage.EmptyPath = Invoke-PocMeasure -Name 'coverage-empty-path' -TestPath $coverageTests -Tag 'Mocked' -CoveragePath $emptyFolder
    $coverage.MissingPath = Invoke-PocMeasure -Name 'coverage-missing-path' -TestPath $coverageTests -Tag 'Mocked' -CoveragePath (Join-Path -Path $outputFull -ChildPath 'missing')
    $results.Coverage = $coverage
    Save-PocResult
}

if ('Hang' -in $Step) {
    $hangTests = Join-Path -Path $pocTests -ChildPath 'ThreadJobHang.Tests.ps1'
    # A [version] cannot carry code into the -Command text.
    $pesterVersion = [version](Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath 'build/dependencies.psd1')).DevModules.Pester
    $command = "Import-Module -Name Pester -RequiredVersion $pesterVersion; `$r = Invoke-Pester -Path $(ConvertTo-PocLiteral $hangTests) -Output None -PassThru; [Console]::Out.WriteLine('PESTER-DONE ' + `$r.Result + ' ' + `$r.PassedCount)"
    $child = Invoke-PocChild -Command $command -TimeoutSeconds $HangTimeoutSeconds
    $done = [regex]::Match($child.StdOut, 'PESTER-DONE (\w+) (\d+)')
    $results.Hang = [ordered]@{
        TimeoutSeconds   = $HangTimeoutSeconds
        PesterRunEnded   = $done.Success
        PesterResult     = if ($done.Success) { $done.Groups[1].Value } else { $null }
        PassedCount      = if ($done.Success) { [int]$done.Groups[2].Value } else { $null }
        ProcessExited    = $child.Exited
        KilledAfterMs    = if ($child.Exited) { $null } else { $child.ElapsedMs }
    }
    Write-Information -MessageData "hang: Pester run ended $($done.Success), process exited $($child.Exited)" -InformationAction Continue
    Save-PocResult
}

if ('Parallel' -in $Step) {
    $suite = Join-Path -Path $outputFull -ChildPath 'suite'
    Write-PocParallelSuite -Path $suite
    $sequential = @(foreach ($run in 1..3) {
            Invoke-PocMeasure -Name "suite-sequential-$run" -TestPath $suite
        })
    $baseline = $sequential[0]
    $parallelSummaries = [System.Collections.Generic.List[object]]::new()
    foreach ($throttle in @(0, 4)) {
        foreach ($run in 1..$ParallelRuns) {
            $summary = Invoke-PocMeasure -Name "suite-parallel-t$throttle-$run" -TestPath $suite -Parallel -ParallelThrottleLimit $throttle
            $parallelSummaries.Add([pscustomobject]@{
                    Throttle    = $throttle
                    Run         = $run
                    DurationMs  = $summary.DurationMs
                    Differences = @(Compare-PocRun -Baseline $baseline -Run $summary)
                })
        }
    }
    $results.Parallel = [ordered]@{
        Baseline           = $baseline | Select-Object -Property * -ExcludeProperty Containers, Coverage
        SequentialAgree    = @($sequential | Where-Object { @(Compare-PocRun -Baseline $baseline -Run $_).Count -gt 0 }).Count -eq 0
        SequentialMedianMs = Get-PocMedian -Value @($sequential.DurationMs)
        Runs               = $parallelSummaries.ToArray()
    }
    Save-PocResult
}

if ('Suite' -in $Step) {
    $suitePaths = @('tests/Unit', 'tests/Contract', 'tests/Build') | ForEach-Object { Join-Path -Path $repositoryRoot -ChildPath $_ }
    $moduleName = @(Get-ChildItem -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath 'src') -Directory)[0].Name
    $moduleSource = Join-Path -Path $repositoryRoot -ChildPath "src/$moduleName"
    $timings = [System.Collections.Generic.List[object]]::new()
    foreach ($run in 1..$Repeat) {
        foreach ($mode in @('Off', 'Tracer', 'Breakpoints')) {
            $arguments = @{ Name = "repo-$($mode.ToLowerInvariant())-$run"; TestPath = $suitePaths }
            if ($mode -ne 'Off') { $arguments.CoveragePath = $moduleSource }
            if ($mode -eq 'Breakpoints') { $arguments.UseBreakpoints = $true }
            $summary = Invoke-PocMeasure @arguments
            $timings.Add([pscustomobject]@{ Mode = $mode; Run = $run; DurationMs = $summary.DurationMs; Result = $summary.Result; TotalCount = $summary.TotalCount; Coverage = $summary.Coverage })
        }
    }
    $repoParallel = @(foreach ($run in 1..$Repeat) {
            $summary = Invoke-PocMeasure -Name "repo-run-parallel-$run" -TestPath $suitePaths -Parallel
            [pscustomobject]@{ Run = $run; DurationMs = $summary.DurationMs; Result = $summary.Result; TotalCount = $summary.TotalCount; FailedCount = $summary.FailedCount; FailedContainersCount = $summary.FailedContainersCount; Failed = @($summary.Containers | Where-Object { $_.FailedCount -gt 0 -or $_.Result -ne 'Passed' }) }
        })
    $results.Suite = [ordered]@{
        Medians  = @(foreach ($mode in @('Off', 'Tracer', 'Breakpoints')) {
                [pscustomobject]@{ Mode = $mode; MedianMs = Get-PocMedian -Value @($timings | Where-Object { $_.Mode -eq $mode } | ForEach-Object { $_.DurationMs }) }
            })
        Runs     = $timings.ToArray()
        Parallel = $repoParallel
    }
    Save-PocResult
}

Write-Information -MessageData "Results in $resultsFile" -InformationAction Continue
