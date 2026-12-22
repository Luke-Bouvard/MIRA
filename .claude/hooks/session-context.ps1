#Requires -Version 7.4
<#
SessionStart hook (startup, resume, clear, compact). Prints a short status block that Claude Code
adds to the context: branch, task state from PROGRESS.md, open agent PRs, last verify result,
and the hard rules. After a compaction this restores what matters most.
Fails open.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'HookCommon.psm1') -Force
    $hook = Read-HookInput
    $projectDir = Get-ProjectDir -HookInput $hook
    $source = [string](Get-HookValue -InputObject $hook -Path 'source')
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add('## MIRA session status (from the harness)')

    $branch = Get-CurrentBranch -ProjectDir $projectDir
    if ($branch) { $out.Add("* Branch: ``$branch``") } else { $out.Add('* Not a git repository yet, or no commits.') }

    $progressPath = Join-Path -Path $projectDir -ChildPath 'PROGRESS.md'
    if (Test-Path -LiteralPath $progressPath) {
        $rows = @(Get-Content -LiteralPath $progressPath | Where-Object { $_ -match '^\|\s*(P\d+\.\d+|N\d)\s*\|' })
        $active = @($rows | Where-Object { $_ -match '\|\s*(In progress|Blocked)\s*\|' })
        $next = @($rows | Where-Object { $_ -match '\|\s*Todo\s*\|' } | Select-Object -First 1)
        foreach ($r in $active) { $out.Add("* Active: $($r.Trim())") }
        if ($active.Count -eq 0 -and $next.Count -gt 0) { $out.Add("* Next Todo task: $($next[0].Trim())") }
    } else {
        $out.Add('* PROGRESS.md is missing. Ask the human.')
    }

    # Where this session runs. Outside the dev container only the hooks and permission rules apply.
    $inContainer = ($env:MIRA_AGENT_CONTAINER -eq '1') -and
    ((Test-Path -LiteralPath '/.dockerenv') -or (Test-Path -LiteralPath '/run/.containerenv'))
    if (-not $inContainer) {
        $out.Add('* WARNING: this session runs outside the MIRA dev container. The firewall, the read-only harness mounts and the limited sudo do not apply here, only the hooks and permission rules do. Use the container for task work.')
    } elseif (Test-Path -LiteralPath '/proc/self/mountinfo') {
        $mountLines = @(Get-Content -LiteralPath '/proc/self/mountinfo')
        foreach ($dir in @('.claude', '.devcontainer')) {
            $target = $projectDir.TrimEnd('/') + '/' + $dir
            $mount = @($mountLines | Where-Object { ($_ -split ' ')[4] -eq $target }) | Select-Object -First 1
            if (-not $mount -or (($mount -split ' ')[5] -split ',') -notcontains 'ro') {
                $out.Add("* WARNING: $dir is not mounted read-only. Rebuild the container from .devcontainer/devcontainer.json.")
            }
        }
    }

    # Git on the host runs programs named in .git/config and .git/hooks. Look before running git status.
    $gitRisk = [System.Collections.Generic.List[string]]::new()
    $gitDir = Invoke-Git -ProjectDir $projectDir -Arguments @('rev-parse', '--absolute-git-dir')
    if ($gitDir) {
        $gitDir = ([string]@($gitDir)[0]).Trim()
        $configPath = Join-Path -Path $gitDir -ChildPath 'config'
        if (Test-Path -LiteralPath $configPath) {
            $configText = [System.IO.File]::ReadAllText($configPath)
            $riskyKeys = '(?im)^\s*(fsmonitor|hookspath|sshcommand|askpass|editor|pager|textconv|clean|smudge|process|helper|gitproxy|command|driver|program)\s*='
            foreach ($m in [regex]::Matches($configText, $riskyKeys)) { $gitRisk.Add($m.Groups[1].Value) }
            if ($configText -match '(?im)^\s*[\w.-]+\s*=\s*"?!') { $gitRisk.Add('alias running a shell command') }
        }
        $hooksDir = Join-Path -Path $gitDir -ChildPath 'hooks'
        if (Test-Path -LiteralPath $hooksDir) {
            foreach ($h in @(Get-ChildItem -LiteralPath $hooksDir -File -Force | Where-Object { $_.Name -notlike '*.sample' })) {
                $gitRisk.Add("hooks/$($h.Name)")
            }
        }
    }
    if ($gitRisk.Count -gt 0) {
        $out.Add("* WARNING: .git contains entries that make git run programs: $(@($gitRisk | Select-Object -Unique) -join ', '). Tell the human. They must check these on the host before running git there. Do not write to .git yourself.")
    } else {
        $dirty = @(Invoke-Git -ProjectDir $projectDir -Arguments @('status', '--porcelain') | Where-Object { $_ })
        if ($dirty.Count -gt 0) { $out.Add("* Uncommitted changes: $($dirty.Count) file(s).") }
    }

    $stampPath = Get-VerifyStampPath -ProjectDir $projectDir
    if ($gitRisk.Count -eq 0 -and (Test-Path -LiteralPath $stampPath)) {
        $stamp = Get-Content -LiteralPath $stampPath -Raw | ConvertFrom-Json
        $current = (Get-HarnessFingerprint -ProjectDir $projectDir) -eq $stamp.Fingerprint
        $state = if ($current) { 'matches the current code' } else { 'is out of date' }
        $out.Add("* Last green verify: $($stamp.Time), $state.")
    }

    if ($source -in @('startup', 'clear', '')) {
        # gh is signed in through GH_TOKEN or through its own config (post-start.sh signs it in from .env).
        $ghReady = $false
        if (Get-Command -Name gh -ErrorAction SilentlyContinue) {
            $ghReady = [bool]$env:GH_TOKEN
            if (-not $ghReady) {
                & gh auth token *> $null
                $ghReady = ($LASTEXITCODE -eq 0)
            }
        }
        if (-not $ghReady) {
            $out.Add('* Open PRs: not checked here (gh is missing or not signed in). /next-task checks before a new task starts.')
        } else {
            $job = Start-ThreadJob -ScriptBlock {
                Set-Location -LiteralPath $using:projectDir
                $lines = @(& gh pr list --author '@me' --state open --json 'number,title,headRefName' --jq '.[] | "#\(.number) \(.headRefName): \(.title)"' 2>$null)
                [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Lines = $lines }
            }
            if (-not (Wait-Job -Job $job -Timeout 8)) {
                $out.Add('* Open PRs: not checked (gh did not answer within 8 seconds). /next-task checks before a new task starts.')
            } else {
                $result = Receive-Job -Job $job
                $prs = @($result.Lines | Where-Object { $_ })
                if (-not $result.Ok) {
                    $out.Add('* Open PRs: not checked (gh pr list failed). /next-task checks before a new task starts.')
                } elseif ($prs.Count -eq 0) {
                    $out.Add('* Open PRs: none.')
                } else {
                    foreach ($pr in $prs) { $out.Add("* Open PR: $pr") }
                    $out.Add('* An open PR means the previous task waits for the human. Do not start a new task unless the human says so.')
                }
            }
            Remove-Job -Job $job -Force
        }
    }

    $out.Add('')
    $out.Add('Hard rules: scan traffic only to 198.18.0.0/15; no downloads outside build.ps1 Bootstrap/Fetch and the hashed lab/requirements.txt; no credentials or canary values outside tests/ and lab/; no new dependencies without the human; read-only toward devices; one task per branch and PR, then stop; never merge; ask when the plan is unclear.')
    if ($source -eq 'compact') {
        $out.Add('Context was compacted, and Claude Code has loaded CLAUDE.md again. Before you rely on a detail of the task or the plan that the summary does not state in full, look it up in PROGRESS.md or the plan.')
    } elseif (-not $branch -or $branch -eq 'main') {
        $out.Add('Start with /next-task unless the human asked for something else.')
    }
    $out -join "`n"
    exit 0
} catch {
    "MIRA session-context hook error: $($_.Exception.Message). Read CLAUDE.md and PROGRESS.md before you start."
    exit 0
}
