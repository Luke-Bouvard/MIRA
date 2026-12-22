#Requires -Version 7.4
<#
.SYNOPSIS
    Runs every local check a MIRA task must pass before a commit or pull request.
.DESCRIPTION
    Adapts to the phase the repository is in:
    * Once build/build.ps1 exists: Bootstrap and Fetch when needed, then Build, Analyze and UnitTest
      (only the tasks build.ps1 declares in its ValidateSet).
    * Before that (P0.1, early P0.2): parse check of every PowerShell file, PSScriptAnalyzer when
      installed, a module import smoke test, and Pester when Pester 6 is installed.
    * Always: harness checks that do not depend on the build (canary values, secrets, and the
      plan rules of the post-edit lint, so files written from the shell are checked too).
    On success it writes out/.harness/verify.json with a fingerprint of the code. The Stop hook uses
    that fingerprint to see whether the code changed after the last green run.
.EXAMPLE
    pwsh -NoProfile -File ./.claude/scripts/verify.ps1
.EXAMPLE
    pwsh -NoProfile -File ./.claude/scripts/verify.ps1 -IncludeIntegration
    Also runs the integration tests. Start the lab first with ./lab/Start-MiraLab.ps1.
#>
[CmdletBinding()]
param(
    [switch] $IncludeIntegration
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$projectDir = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path
Import-Module -Name (Join-Path -Path $projectDir -ChildPath '.claude/hooks/HookCommon.psm1') -Force
Set-Location -LiteralPath $projectDir

$failures = [System.Collections.Generic.List[string]]::new()
$ran = [System.Collections.Generic.List[string]]::new()

function Invoke-Step {
    param([string] $Name, [scriptblock] $Action)
    Write-Information -MessageData "==> $Name" -InformationAction Continue
    $ran.Add($Name)
    try {
        & $Action
    } catch {
        $failures.Add("${Name}: $($_.Exception.Message)")
    }
}

function Invoke-Pwsh {
    # Runs a command in a clean child pwsh so build scripts cannot change this process.
    param([string] $CommandText)
    & pwsh -NoLogo -NoProfile -NonInteractive -Command $CommandText
    if ($LASTEXITCODE -ne 0) { throw "exit code $LASTEXITCODE from: $CommandText" }
}

# Taken before the checks, so an edit made while they run is not stamped as verified.
$fingerprint = Get-HarnessFingerprint -ProjectDir $projectDir

$buildScript = Join-Path -Path $projectDir -ChildPath 'build/build.ps1'

if (Test-Path -LiteralPath $buildScript) {
    # Read the task names build.ps1 accepts, so verify works while build.ps1 grows during P0.2.
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($buildScript, [ref]$null, [ref]$null)
    $taskParam = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Task' } | Select-Object -First 1
    $declared = @()
    if ($taskParam) {
        $validateSet = $taskParam.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' } | Select-Object -First 1
        if ($validateSet) { $declared = @($validateSet.PositionalArguments | ForEach-Object { $_.Value }) }
    }
    $wanted = [System.Collections.Generic.List[string]]::new()
    $hasPester6 = [bool](Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -ge 6 })
    $hasAnalyzer = [bool](Get-Module -ListAvailable -Name PSScriptAnalyzer)
    if (-not ($hasPester6 -and $hasAnalyzer)) { $wanted.Add('Bootstrap') }
    $depsFile = Join-Path -Path $projectDir -ChildPath 'build/dependencies.psd1'
    $libFile = Join-Path -Path $projectDir -ChildPath 'src/Mira/lib/SharpSnmpLib.dll'
    if ((Test-Path -LiteralPath $depsFile) -and -not (Test-Path -LiteralPath $libFile)) { $wanted.Add('Fetch') }
    foreach ($t in @('Build', 'Analyze', 'UnitTest')) { $wanted.Add($t) }
    if ($IncludeIntegration) { $wanted.Add('IntegrationTest') }
    $tasks = if ($declared.Count -gt 0) { @($wanted | Where-Object { $_ -in $declared }) } else { @($wanted) }
    if ($IncludeIntegration -and $tasks -notcontains 'IntegrationTest') {
        $failures.Add('IntegrationTest: build.ps1 has no such task yet, so no integration test ran. Run verify without -IncludeIntegration, and run the files in tests/Integration by hand.')
    }
    if ($tasks.Count -gt 0) {
        Invoke-Step -Name "build.ps1 -Task $($tasks -join ', ')" -Action {
            Invoke-Pwsh -CommandText "`$ErrorActionPreference = 'Stop'; & ./build/build.ps1 -Task $($tasks -join ', ')"
        }
    }
} else {
    Invoke-Step -Name 'Parse check (no build.ps1 yet)' -Action {
        $bad = [System.Collections.Generic.List[string]]::new()
        $files = Get-ChildItem -Path src, tests, build, lab, poc -Include *.ps1, *.psm1, *.psd1 -Recurse -File -ErrorAction SilentlyContinue
        foreach ($f in $files) {
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
            foreach ($e in @($errors)) { if ($e) { $bad.Add("$($f.FullName):$($e.Extent.StartLineNumber) $($e.Message)") } }
        }
        if ($bad.Count -gt 0) { throw ($bad -join "`n") }
    }
    if (Get-Module -ListAvailable -Name PSScriptAnalyzer) {
        Invoke-Step -Name 'PSScriptAnalyzer (default rules, no settings file yet)' -Action {
            $results = foreach ($p in @('src', 'tests', 'lab', 'build', 'poc')) {
                if (Test-Path -LiteralPath $p) { Invoke-ScriptAnalyzer -Path $p -Recurse -Severity Error, Warning }
            }
            $results = @($results | Where-Object { $_ })
            if ($results.Count -gt 0) {
                throw (($results | ForEach-Object { "$($_.ScriptPath):$($_.Line) $($_.RuleName) $($_.Message)" }) -join "`n")
            }
        }
    }
    $manifest = Join-Path -Path $projectDir -ChildPath 'src/Mira/Mira.psd1'
    if (-not (Test-Path -LiteralPath $manifest)) { $manifest = Join-Path -Path $projectDir -ChildPath 'src/PSMira/PSMira.psd1' }
    if (Test-Path -LiteralPath $manifest) {
        Invoke-Step -Name 'Module import smoke test' -Action {
            Invoke-Pwsh -CommandText "Import-Module -Name '$manifest' -Force -ErrorAction Stop"
        }
    }
    if ((Test-Path -LiteralPath tests) -and (Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -ge 6 })) {
        Invoke-Step -Name 'Pester 6 (tests/)' -Action {
            Invoke-Pwsh -CommandText "Import-Module Pester -MinimumVersion 6.0.0; `$r = Invoke-Pester -Path ./tests -PassThru -Output Normal; if (`$r.Result -ne 'Passed' -or `$r.FailedContainersCount -gt 0) { exit 1 }"
        }
    }
}

Invoke-Step -Name 'Harness checks (secrets, canary values, plan rules)' -Action {
    $found = [System.Collections.Generic.List[string]]::new()
    $files = @(Invoke-Git -ProjectDir $projectDir -Arguments @('ls-files', '--cached', '--others', '--exclude-standard'))
    foreach ($rel in $files) {
        if (-not $rel) { continue }
        $full = Join-Path -Path $projectDir -ChildPath $rel
        if (-not (Test-Path -LiteralPath $full -PathType Leaf) -or (Get-Item -Force -LiteralPath $full).Length -gt 5MB) { continue }
        $text = [System.IO.File]::ReadAllText($full)
        foreach ($f in @(Find-SecretInText -Text $text -RelativePath $rel)) { if ($f) { $found.Add($f) } }
        foreach ($f in @(Find-PlanRuleIssue -Text $text -RelativePath $rel)) { if ($f) { $found.Add("${rel}: $f") } }
    }
    if ($found.Count -gt 0) { throw ($found -join "`n") }
}

if ($failures.Count -gt 0) {
    Write-Information -MessageData "`nVERIFY FAILED" -InformationAction Continue
    foreach ($f in $failures) { Write-Information -MessageData "* $f" -InformationAction Continue }
    exit 1
}

$stampPath = Get-VerifyStampPath -ProjectDir $projectDir
New-Item -ItemType Directory -Path (Split-Path -Path $stampPath -Parent) -Force | Out-Null
[ordered]@{
    Fingerprint = $fingerprint
    Time = (Get-Date).ToString('o')
    Branch = Get-CurrentBranch -ProjectDir $projectDir
    Steps = @($ran)
} | ConvertTo-Json | Set-Content -LiteralPath $stampPath -Encoding utf8NoBOM

Write-Information -MessageData "`nVERIFY PASSED: $($ran -join '; ')" -InformationAction Continue
if ((Get-HarnessFingerprint -ProjectDir $projectDir) -ne $fingerprint) {
    Write-Information -MessageData 'The code changed while verify ran. This result covers the code as it was at the start: run verify again.' -InformationAction Continue
}
exit 0
