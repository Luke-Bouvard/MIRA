#Requires -Version 7.4
<#
.SYNOPSIS
    Self-test for the hooks in task worktrees (/run-phase). No Pester needed.
.DESCRIPTION
    Creates a throwaway git repository with two task worktrees, made by the WorktreeCreate hook, while the main
    checkout stays on main. Then it checks that the guards, the lint, the Stop gate and the status script look at
    the right checkout. The guard cases change nothing, so they run at the same time. It shares nothing with
    Test-HarnessHooks.ps1, so both can run at the same time too.
.EXAMPLE
    pwsh -NoProfile -File ./.claude/hooks/tests/Test-WorktreeHooks.ps1
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$hooksDir = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..')).Path
$repo = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("mira-treetest-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $repo | Out-Null
$savedProjectDir = $env:CLAUDE_PROJECT_DIR
$env:CLAUDE_PROJECT_DIR = $repo
$failed = 0
$passed = 0

function Invoke-Hook {
    param([string] $Script, [hashtable] $InputData)
    $output = $InputData | ConvertTo-Json -Depth 10 -Compress |
        & pwsh -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path -Path $repo -ChildPath ".claude/hooks/$Script") 2>&1
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($output -join "`n") }
}

function Write-Result {
    param([bool] $Ok, [string] $Name, [string] $Detail)
    if ($Ok) { $script:passed++; Write-Information -MessageData "  ok   $Name" -InformationAction Continue }
    else { $script:failed++; Write-Information -MessageData "  FAIL $Name`n       $($Detail -replace "`n", "`n       ")" -InformationAction Continue }
}

try {
    Push-Location -LiteralPath $repo
    & git init --quiet --initial-branch=main
    & git config user.email 'test@example.invalid'
    & git config user.name 'hook test'
    New-Item -ItemType Directory -Path .claude/scripts, .cache, src/Mira, tests -Force | Out-Null
    Copy-Item -Path $hooksDir -Destination .claude/hooks -Recurse
    Copy-Item -Path (Join-Path -Path $hooksDir -ChildPath '../scripts/worktree-status.ps1') -Destination .claude/scripts/worktree-status.ps1
    Set-Content -Path PROGRESS.md -Value '| P1.1 | Demo | S | Todo | | |'
    Set-Content -Path CHANGELOG.md -Value "# Changelog`n## Unreleased"
    Set-Content -Path tests/expected-test-count.txt -Value '120'
    Set-Content -Path src/Mira/Old.ps1 -Value 'function Get-Old { }'
    Set-Content -Path .gitignore -Value ".worktrees/`n.cache/`nout/"
    Set-Content -Path .cache/package.nupkg -Value 'x'
    & git add -A
    & git commit --quiet -m 'init'

    Write-Information -MessageData 'worktree-create' -InformationAction Continue
    $tree = [System.IO.Path]::Combine($repo, '.worktrees', 'p1-1')
    $other = [System.IO.Path]::Combine($repo, '.worktrees', 'p1-2')
    Set-Content -Path .git/hooks/post-checkout -Value "#!/bin/sh`ntouch hook-ran"
    if (-not $IsWindows) { & chmod +x .git/hooks/post-checkout }
    $r = Invoke-Hook -Script 'worktree-create.ps1' -InputData @{ hook_event_name = 'WorktreeCreate'; name = 'p1-1'; cwd = $repo }
    Remove-Item -LiteralPath .git/hooks/post-checkout
    $printed = [string]@($r.Output -split "`n" | Where-Object { $_.Trim() })[-1]
    Write-Result -Ok ($r.ExitCode -eq 0 -and $printed.Trim() -eq $tree -and (Test-Path -LiteralPath "$tree/PROGRESS.md")) -Name 'creates the worktree and prints its path last' -Detail $r.Output
    Write-Result -Ok (Test-Path -LiteralPath "$tree/.cache/package.nupkg") -Name 'copies the download cache' -Detail $tree
    Write-Result -Ok (-not (Test-Path -LiteralPath "$tree/hook-ran")) -Name 'runs no git hook' -Detail $tree
    foreach ($bad in @('../evil', 'a/b', '', '.hidden', 'p1-1')) {
        $r = Invoke-Hook -Script 'worktree-create.ps1' -InputData @{ hook_event_name = 'WorktreeCreate'; name = $bad; cwd = $repo }
        Write-Result -Ok ($r.ExitCode -ne 0) -Name "refuses the name '$bad'" -Detail $r.Output
    }
    $r = Invoke-Hook -Script 'worktree-create.ps1' -InputData @{ hook_event_name = 'WorktreeCreate'; name = 'p1-2'; cwd = $repo }
    if ($r.ExitCode -ne 0) { throw "The second worktree was not created: $($r.Output)" }
    & git -C $tree switch --quiet -c task/p1-1-demo
    & git -C $other switch --quiet -c task/p1-2-demo
    # Only the second worktree holds a token, so only a commit there may be blocked for it.
    $token = 'ghp_' + ('a' * 36)
    Set-Content -Path "$other/src/Mira/Bad.ps1" -Value "`$t = '$token'"
    Set-Content -Path "$tree/src/Mira/Bad.ps1" -Value "Write-Host 'x'"

    Write-Information -MessageData 'guards' -InformationAction Continue
    $cases = @(
        @{ Cwd = $tree; Command = 'git commit -m "feat: x"'; Expect = 'allow'; Why = 'commit in a worktree while the main checkout is on main' }
        @{ Cwd = $other; Command = 'git commit -m "feat: x"'; Expect = 'deny'; Why = 'commit with a token in this worktree' }
        @{ Cwd = $repo; Command = 'git commit -m "feat: x"'; Expect = 'deny'; Why = 'manager commits on main' }
        @{ Cwd = $tree; Command = 'git push -u origin HEAD'; Expect = 'allow'; Why = 'push the task branch from its worktree' }
        @{ Cwd = $tree; Command = 'git push origin HEAD:main'; Expect = 'deny'; Why = 'push to main from a worktree' }
        @{ Cwd = $tree; Command = "sed -i 's/x/y/' .claude/settings.json"; Expect = 'deny'; Why = 'sed -i harness in a worktree' }
        @{ Cwd = $repo; Command = 'git worktree add ../x'; Expect = 'deny'; Why = 'worktree outside .worktrees' }
        @{ Cwd = $repo; Command = 'git worktree remove --force .worktrees/p1-1'; Expect = 'deny'; Why = 'forced worktree removal' }
        @{ Cwd = $repo; Command = 'git worktree remove .worktrees/p1-1 -f'; Expect = 'deny'; Why = 'forced worktree removal, flag last' }
        @{ Cwd = $repo; Command = 'git worktree remove .worktrees/p1-1-form'; Expect = 'allow'; Why = 'normal worktree removal' }
        @{ Cwd = $repo; Command = 'git worktree list'; Expect = 'allow'; Why = 'worktree list' }
        @{ Cwd = $repo; Command = 'rm -rf .worktrees/p1-1'; Expect = 'deny'; Why = 'rm a worktree' }
        @{ Cwd = $repo; Command = "rm -rf $tree"; Expect = 'deny'; Why = 'rm a worktree by its full path' }
        @{ Cwd = $repo; Command = 'rm -rf .worktrees/p1-1/out'; Expect = 'allow'; Why = 'rm build output in a worktree' }
        @{ Cwd = $tree; Path = "$tree/src/Mira/New.ps1"; Content = 'x'; Expect = 'allow'; Why = 'source file in the own worktree' }
        @{ Cwd = $tree; Path = "$tree/.claude/settings.json"; Content = '{}'; Expect = 'deny'; Why = 'harness settings in a worktree' }
        @{ Cwd = $tree; Path = "$tree/CLAUDE.md"; Content = 'x'; Expect = 'deny'; Why = 'CLAUDE.md in a worktree' }
        @{ Cwd = $repo; Path = "$tree/CLAUDE.md"; Content = 'x'; Expect = 'deny'; Why = 'CLAUDE.md in a worktree, from the main checkout' }
        @{ Cwd = $tree; Path = "$tree/tests/expected-test-count.txt"; Content = '110'; Expect = 'deny'; Why = 'lower the test count in a worktree' }
        @{ Cwd = $tree; Path = "$tree/tests/expected-test-count.txt"; Content = '130'; Expect = 'allow'; Why = 'raise the test count in a worktree' }
        @{ Cwd = $tree; Path = "$tree/build/dependencies.psd1"; Content = '@{}'; Expect = 'ask'; Why = 'dependency file in a worktree' }
        @{ Cwd = $tree; Path = "$tree/.github/workflows/ci.yml"; Content = 'x'; Expect = 'ask'; Why = 'workflow in a worktree' }
        @{ Cwd = $tree; Path = "$repo/src/Mira/New.ps1"; Content = 'x'; Expect = 'deny'; Why = 'worker writes in the main checkout' }
        @{ Cwd = $tree; Path = "$other/src/Mira/New.ps1"; Content = 'x'; Expect = 'deny'; Why = 'worker writes in another worktree' }
        @{ Cwd = $tree; Path = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'pr-body-p1-1.md'); Content = 'x'; Expect = 'allow'; Why = 'temp file from a worktree' }
    )
    $results = $cases | ForEach-Object -ThrottleLimit 6 -Parallel {
        $case = $_
        $isBash = $case.ContainsKey('Command')
        $script = if ($isBash) { 'guard-bash.ps1' } else { 'guard-edit.ps1' }
        $toolInput = if ($isBash) { @{ command = $case.Command } } else { @{ file_path = $case.Path; content = $case.Content } }
        $data = @{ hook_event_name = 'PreToolUse'; tool_name = ($isBash ? 'Bash' : 'Write'); tool_input = $toolInput; cwd = $case.Cwd }
        $output = ($data | ConvertTo-Json -Depth 5 -Compress |
                & pwsh -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$using:repo/.claude/hooks/$script" 2>&1) -join "`n"
        $decision = if ($LASTEXITCODE -ne 0) { "exit $LASTEXITCODE" } elseif ($output -match '"permissionDecision":"(\w+)"') { $Matches[1] } else { 'allow' }
        [pscustomobject]@{ Ok = ($decision -eq $case.Expect); Name = "$($case.Expect) : $($case.Why)"; Detail = "got $decision`n$output" }
    }
    foreach ($result in $results) { Write-Result -Ok $result.Ok -Name $result.Name -Detail $result.Detail }
    Write-Result -Ok (@($results).Count -eq $cases.Count) -Name 'every guard case ran' -Detail "$(@($results).Count) of $($cases.Count)"

    Write-Information -MessageData 'lint, Stop gate and status' -InformationAction Continue
    $r = Invoke-Hook -Script 'post-edit-lint.ps1' -InputData @{ tool_name = 'Write'; tool_input = @{ file_path = "$tree/src/Mira/Bad.ps1" }; cwd = $tree }
    Write-Result -Ok ($r.Output -match 'Write-Host is not allowed') -Name 'lint applies the src rules in a worktree' -Detail $r.Output

    $otherVerify = @{ id = 'task-001'; type = 'shell'; status = 'running'; description = 'verify'; command = 'pwsh -NoProfile -File ./.claude/scripts/verify.ps1' }
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'SubagentStop'; agent_type = 'task-worker'; stop_hook_active = $false; background_tasks = @($otherVerify); cwd = $tree }
    Write-Result -Ok ($r.Output -match '"decision":"block"' -and $r.Output -match 'verify') -Name 'stop blocks a worker without verify, also while another worker verifies' -Detail $r.Output
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'Stop'; stop_hook_active = $false; cwd = $repo }
    Write-Result -Ok ($r.ExitCode -eq 0 -and $r.Output -notmatch '"decision":"block"') -Name 'stop lets the manager on main through' -Detail $r.Output

    $status = (& pwsh -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ./.claude/scripts/worktree-status.ps1 2>&1) -join "`n"
    Write-Result -Ok ($LASTEXITCODE -eq 0 -and $status -match 'p1-1: task/p1-1-demo, 1 uncommitted, verify never green, not pushed, 0 commits behind' -and
        $status -match 'src/Mira/Bad\.ps1: task/p1-1-demo, task/p1-2-demo') -Name 'status shows the branch, the state and shared files' -Detail $status

    Write-Information -MessageData 'settings.json' -InformationAction Continue
    $settings = Get-Content -LiteralPath (Join-Path -Path $hooksDir -ChildPath '../settings.json') -Raw | ConvertFrom-Json
    Write-Result -Ok ($settings.hooks.WorktreeCreate[0].hooks[0].command -match 'worktree-create\.ps1') -Name 'WorktreeCreate is registered' -Detail ''
    Write-Result -Ok ($settings.hooks.SubagentStop[0].matcher -eq 'task-worker' -and $settings.hooks.SubagentStop[0].hooks[0].command -match 'stop-gate\.ps1') -Name 'SubagentStop is registered for task-worker' -Detail ''
    Write-Result -Ok ($settings.permissions.deny -contains 'Read(//**/.env)') -Name 'settings deny reading .env from a worktree' -Detail ''
} finally {
    Pop-Location
    $env:CLAUDE_PROJECT_DIR = $savedProjectDir
    Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Information -MessageData "`n$passed passed, $failed failed" -InformationAction Continue
if ($failed -gt 0) { exit 1 }
