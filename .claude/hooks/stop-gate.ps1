#Requires -Version 7.4
<#
Stop hook, and SubagentStop hook for task-worker. Keeps Claude working when the task branch is not in a finished state:
* code changed since the last green verify run,
* code changed on the branch but PROGRESS.md or CHANGELOG.md did not.
Blocks at most once in a row (stop_hook_active), so a question to the human always gets through.
Fails open.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'HookCommon.psm1') -Force
    $hook = Read-HookInput
    if ((Get-HookValue -InputObject $hook -Path 'stop_hook_active') -eq $true) { exit 0 }

    # While verify still runs in the background, the turn is paused, not finished. Claude Code wakes the
    # session when the task ends, and this hook checks again at the next stop. For a worker this list holds
    # the tasks of the manager's session, such as the verify run of another worker, so it says nothing.
    $isWorker = (Get-HookValue -InputObject $hook -Path 'hook_event_name') -eq 'SubagentStop'
    foreach ($task in @(Get-HookValue -InputObject $hook -Path 'background_tasks')) {
        if (-not $isWorker -and
(Get-HookValue -InputObject $task -Path 'status') -eq 'running' -and
            [string](Get-HookValue -InputObject $task -Path 'command') -match 'verify\.ps1') { exit 0 }
    }

    $projectDir = Get-WorkDir -ProjectDir (Get-ProjectDir -HookInput $hook) -Path (Get-HookValue -InputObject $hook -Path 'cwd')
    if ($null -eq (Invoke-Git -ProjectDir $projectDir -Arguments @('rev-parse', '--git-dir'))) { exit 0 }

    $changed = @(Get-ChangedFile -ProjectDir $projectDir | Where-Object { $_ })
    $codeChanged = @($changed | Where-Object { Test-IsCodePath -RelativePath $_ })
    if ($codeChanged.Count -eq 0) { exit 0 }

    $problems = [System.Collections.Generic.List[string]]::new()

    $stampPath = Get-VerifyStampPath -ProjectDir $projectDir
    $fingerprint = Get-HarnessFingerprint -ProjectDir $projectDir
    $stamp = $null
    if (Test-Path -LiteralPath $stampPath) {
        $stamp = Get-Content -LiteralPath $stampPath -Raw | ConvertFrom-Json
    }
    if ($null -eq $stamp -or $stamp.Fingerprint -ne $fingerprint) {
        $problems.Add('Code changed since the last green verify run. Run /verify (pwsh -NoProfile -File ./.claude/scripts/verify.ps1) and fix what fails.')
    }

    $branch = Get-CurrentBranch -ProjectDir $projectDir
    if ($branch -like 'task/*') {
        if ($changed -notcontains 'PROGRESS.md') {
            $problems.Add('PROGRESS.md does not show this task yet. Mark your task row In progress (or Done when the PR is ready).')
        }
        $changelog = Join-Path -Path $projectDir -ChildPath 'CHANGELOG.md'
        if ((Test-Path -LiteralPath $changelog) -and $changed -notcontains 'CHANGELOG.md') {
            $problems.Add('CHANGELOG.md has no entry under Unreleased for this task yet (plan 0.2). Add it before opening the PR.')
        }
    }

    if ($problems.Count -gt 0) {
        $reason = ($problems -join ' ') + ' If you are stopping on purpose (to ask the human, or the task is blocked), say so in one line and stop again.'
        Write-BlockDecision -Reason $reason
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("MIRA stop-gate hook error (ignored): $($_.Exception.Message)")
    exit 0
}
