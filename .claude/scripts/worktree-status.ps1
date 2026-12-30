#Requires -Version 7.4
<#
.SYNOPSIS
    Shows the state of every task worktree, for the manager in /run-phase.
.DESCRIPTION
    Reads git and the verify stamps, so the manager does not depend on what a worker says. Per worktree: the
    branch, uncommitted files, whether the last green verify matches the code, and whether everything is pushed.
    Then the files that more than one branch changes. It changes nothing and does not contact GitHub, so run
    git fetch origin first.
.EXAMPLE
    pwsh -NoProfile -File ./.claude/scripts/worktree-status.ps1
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$projectDir = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path
Import-Module -Name (Join-Path -Path $projectDir -ChildPath '.claude/hooks/HookCommon.psm1') -Force

$root = Join-Path -Path $projectDir -ChildPath '.worktrees'
$folders = @(if (Test-Path -LiteralPath $root) {
        Get-ChildItem -LiteralPath $root -Directory -Force | Where-Object { Test-Path -LiteralPath (Join-Path -Path $_.FullName -ChildPath '.git') }
    })
if ($folders.Count -eq 0) {
    'No task worktrees.'
    exit 0
}

$changedBy = [System.Collections.Generic.SortedDictionary[string, System.Collections.Generic.List[string]]]::new([System.StringComparer]::Ordinal)
foreach ($folder in $folders) {
    $dir = $folder.FullName
    $branch = Get-CurrentBranch -ProjectDir $dir
    $label = if ($branch) { $branch } else { 'no branch yet' }
    $dirty = @(Invoke-Git -ProjectDir $dir -Arguments @('status', '--porcelain') | Where-Object { $_ }).Count

    $stampPath = Get-VerifyStampPath -ProjectDir $dir
    $verify = 'never green'
    if (Test-Path -LiteralPath $stampPath) {
        $stamp = Get-Content -LiteralPath $stampPath -Raw | ConvertFrom-Json
        $verify = if ($stamp.Fingerprint -eq (Get-HarnessFingerprint -ProjectDir $dir)) { 'green for this code' } else { 'out of date' }
    }

    $pushed = 'not pushed'
    if ($branch) {
        $remote = Invoke-Git -ProjectDir $dir -Arguments @('rev-parse', '--verify', '--quiet', "refs/remotes/origin/$branch")
        if ($remote) {
            $pushed = if ($remote -eq (Invoke-Git -ProjectDir $dir -Arguments @('rev-parse', 'HEAD'))) { 'pushed' } else { 'differs from origin' }
        }
    }
    $base = Get-BaseRef -ProjectDir $dir
    $behind = if ($base) { [int](Invoke-Git -ProjectDir $dir -Arguments @('rev-list', '--count', "HEAD..$base")) } else { 0 }

    ".worktrees/$($folder.Name): $label, $dirty uncommitted, verify $verify, $pushed, $behind commits behind main"
    foreach ($file in @(Get-ChangedFile -ProjectDir $dir | Where-Object { $_ })) {
        if (-not $changedBy.ContainsKey($file)) { $changedBy[$file] = [System.Collections.Generic.List[string]]::new() }
        $changedBy[$file].Add($label)
    }
}

''
'Changed by more than one branch:'
$shared = @(foreach ($file in $changedBy.Keys) {
        if ($changedBy[$file].Count -gt 1) { "  ${file}: $($changedBy[$file] -join ', ')" }
    })
if ($shared.Count -gt 0) { $shared } else { '  none' }
