#Requires -Version 7.4
<#
.SYNOPSIS
    Self-test for the MIRA harness hooks. No Pester needed, so it also works before Bootstrap.
.DESCRIPTION
    Creates a throwaway git repository, copies the hooks into it, feeds sample hook input to each
    hook and checks the decision. Run it after every change to .claude/hooks.
.EXAMPLE
    pwsh -NoProfile -File ./.claude/hooks/tests/Test-HarnessHooks.ps1
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$hooksDir = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..')).Path
$repo = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("mira-hooktest-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $repo | Out-Null
$failed = 0
$passed = 0

function Invoke-Hook {
    param([string] $Script, [hashtable] $InputData)
    $json = $InputData | ConvertTo-Json -Depth 10 -Compress
    $env:CLAUDE_PROJECT_DIR = $repo
    $output = $json | & pwsh -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path -Path $repo -ChildPath ".claude/hooks/$Script") 2>&1
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($output -join "`n") }
}

function Assert-Bash {
    param([string] $Command, [ValidateSet('allow', 'deny')] [string] $Expect, [string] $Why)
    $r = Invoke-Hook -Script 'guard-bash.ps1' -InputData @{ hook_event_name = 'PreToolUse'; tool_name = 'Bash'; tool_input = @{ command = $Command }; cwd = $repo }
    $denied = ($r.Output -match '"permissionDecision":"deny"') -or $r.ExitCode -eq 2
    $ok = if ($Expect -eq 'deny') { $denied } else { -not $denied -and $r.ExitCode -eq 0 }
    Write-Result -Ok $ok -Name "bash $Expect : $Why" -Detail "$Command`n$($r.Output)"
}

function Assert-Edit {
    param([string] $Tool = 'Write', [string] $Path, [string] $Content, [string] $OldString, [ValidateSet('allow', 'deny')] [string] $Expect, [string] $Why)
    $target = if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path -Path $repo -ChildPath $Path }
    $toolInput = @{ file_path = $target }
    if ($Tool -eq 'Write') { $toolInput.content = $Content } else { $toolInput.new_string = $Content; $toolInput.old_string = $OldString }
    $r = Invoke-Hook -Script 'guard-edit.ps1' -InputData @{ hook_event_name = 'PreToolUse'; tool_name = $Tool; tool_input = $toolInput; cwd = $repo }
    $denied = ($r.Output -match '"permissionDecision":"deny"') -or $r.ExitCode -eq 2
    $ok = if ($Expect -eq 'deny') { $denied } else { -not $denied -and $r.ExitCode -eq 0 }
    Write-Result -Ok $ok -Name "edit $Expect : $Why" -Detail "$Path`n$($r.Output)"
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
    New-Item -ItemType Directory -Path .claude -Force | Out-Null
    Copy-Item -Path $hooksDir -Destination (Join-Path -Path $repo -ChildPath '.claude/hooks') -Recurse
    New-Item -ItemType Directory -Path src/Mira, tests/Unit, docs/plan -Force | Out-Null
    Set-Content -Path PROGRESS.md -Value '| P0.1 | Skeleton | S | Todo | | |'
    Set-Content -Path CHANGELOG.md -Value "# Changelog`n## Unreleased"
    Set-Content -Path tests/expected-test-count.txt -Value '120'
    & git add -A
    & git commit --quiet -m 'init'

    Write-Information -MessageData 'guard-bash on main' -InformationAction Continue
    Assert-Bash -Command 'git status' -Expect allow -Why 'read-only git'
    Assert-Bash -Command 'git commit -m "feat: x"' -Expect deny -Why 'commit on main'
    Assert-Bash -Command 'git switch -c task/p0-1-skeleton && git commit -m "feat: x"' -Expect allow -Why 'commit after creating the branch'
    Assert-Bash -Command 'git push -u origin HEAD' -Expect deny -Why 'push HEAD while on main'
    Assert-Bash -Command 'git push' -Expect deny -Why 'plain push on main'

    & git switch --quiet -c task/p0-1-skeleton
    Write-Information -MessageData 'guard-bash on a task branch' -InformationAction Continue
    Assert-Bash -Command 'git push -u origin HEAD' -Expect allow -Why 'push task branch'
    Assert-Bash -Command 'git push origin main' -Expect deny -Why 'push to main by name'
    Assert-Bash -Command 'git push origin HEAD:main' -Expect deny -Why 'push to main by refspec'
    Assert-Bash -Command 'git push --force origin task/p0-1-skeleton' -Expect deny -Why 'force push'
    Assert-Bash -Command 'git push origin +task/p0-1-skeleton' -Expect deny -Why 'force push by + refspec'
    Assert-Bash -Command 'git commit --no-verify -m x' -Expect deny -Why 'no-verify'
    Assert-Bash -Command 'git tag v1.0.0' -Expect deny -Why 'tags'
    Assert-Bash -Command 'git config user.email x@y' -Expect deny -Why 'git config write'
    Assert-Bash -Command 'git config --get user.email' -Expect allow -Why 'git config read'
    Assert-Bash -Command "git commit -m `"`$(cat <<'EOF'`nfeat(icmp): ping sweep without curl`n`nUses Invoke-WebRequest nowhere.`nEOF`n)`"" -Expect allow -Why 'heredoc commit message with keywords'
    Assert-Bash -Command 'git commit -m "docs: explain why curl is not used"' -Expect allow -Why 'quoted commit message with keyword'

    Write-Information -MessageData 'guard-bash network and tools' -InformationAction Continue
    Assert-Bash -Command 'ping -c 1 198.18.1.1' -Expect allow -Why 'ping lab address'
    Assert-Bash -Command 'ping -c 1 8.8.8.8' -Expect deny -Why 'ping internet'
    Assert-Bash -Command 'ping -c 1 localhost' -Expect deny -Why 'ping hostname'
    Assert-Bash -Command 'snmpwalk -v2c -c MIRA-CANARY-x 198.18.1.10:1161 1.3.6.1.2.1.1' -Expect allow -Why 'snmpwalk lab'
    Assert-Bash -Command 'snmpwalk -v2c -c public 10.0.0.1 1.3.6.1.2.1.1' -Expect deny -Why 'snmpwalk real network'
    Assert-Bash -Command 'snmpset -v2c -c x 198.18.1.10 1.3.6.1.2.1.1.5.0 s y' -Expect deny -Why 'snmpset'
    Assert-Bash -Command "pwsh -NoProfile -Command 'Start-MiraScan -Subnet 198.18.1.0/24'" -Expect allow -Why 'scan lab subnet'
    Assert-Bash -Command "pwsh -NoProfile -Command 'Start-MiraScan -Subnet 192.168.1.0/24'" -Expect deny -Why 'scan real subnet'
    Assert-Bash -Command "pwsh -NoProfile -Command 'Start-MiraScan -Subnet 198.16.0.0/12'" -Expect deny -Why 'scan wider than lab'
    Assert-Bash -Command "pwsh -c 'Test-Connection 1.1.1.1'" -Expect deny -Why 'Test-Connection internet'
    Assert-Bash -Command 'curl https://example.com' -Expect deny -Why 'curl'
    Assert-Bash -Command "pwsh -c 'Invoke-WebRequest https://x'" -Expect deny -Why 'Invoke-WebRequest'
    Assert-Bash -Command 'grep -rn "Invoke-RestMethod" src/' -Expect allow -Why 'grep for a keyword'
    Assert-Bash -Command 'ssh admin@198.18.1.1' -Expect deny -Why 'ssh'

    Write-Information -MessageData 'guard-bash sudo, dependencies, secrets, files' -InformationAction Continue
    Assert-Bash -Command 'sudo ip link add mira-lab0 type dummy' -Expect allow -Why 'sudo ip for lab'
    Assert-Bash -Command 'sudo /usr/local/bin/init-firewall.sh' -Expect allow -Why 'sudo firewall refresh'
    Assert-Bash -Command 'sudo /usr/local/bin/mira-fw-blocked.sh' -Expect allow -Why 'sudo firewall block record'
    Assert-Bash -Command 'sudo /usr/local/bin/mira-fw-blocked.sh --flush' -Expect deny -Why 'sudo block record with arguments'
    Assert-Bash -Command 'cat /dev/shm/gh/hosts.yml' -Expect deny -Why 'gh token in memory'
    Assert-Bash -Command 'cat .env' -Expect deny -Why 'gh token in .env'
    Assert-Bash -Command 'grep GH_TOKEN .env' -Expect deny -Why 'search that prints the token from .env'
    Assert-Bash -Command "pwsh -c 'Get-Content ./.env'" -Expect deny -Why 'gh token in .env through pwsh'
    Assert-Bash -Command 'git commit -m "docs: explain .env"' -Expect allow -Why 'commit message that names .env'
    Assert-Bash -Command 'sudo iptables -F' -Expect deny -Why 'sudo iptables'
    Assert-Bash -Command 'sudo bash' -Expect deny -Why 'sudo shell'
    Assert-Bash -Command 'iptables -L' -Expect deny -Why 'iptables'
    Assert-Bash -Command "pwsh -NoProfile -Command './build/build.ps1 -Task Bootstrap, Fetch'" -Expect allow -Why 'build bootstrap'
    Assert-Bash -Command "pwsh -c 'Install-Module Foo'" -Expect deny -Why 'Install-Module'
    Assert-Bash -Command '.venv/bin/pip install --require-hashes -r lab/requirements.txt' -Expect allow -Why 'hashed pip install'
    Assert-Bash -Command '.venv/bin/pip install requests' -Expect deny -Why 'unpinned pip install'
    Assert-Bash -Command 'npm install left-pad' -Expect deny -Why 'npm'
    Assert-Bash -Command 'echo $GH_TOKEN' -Expect deny -Why 'token echo'
    Assert-Bash -Command 'printenv' -Expect deny -Why 'printenv'
    Assert-Bash -Command 'gh pr create --title "feat: x" --body-file /tmp/body.md' -Expect allow -Why 'gh pr create'
    Assert-Bash -Command 'gh pr edit 3 --body-file /tmp/pr-body.md' -Expect allow -Why 'gh pr edit body'
    Assert-Bash -Command 'gh pr merge 3 --squash' -Expect deny -Why 'gh pr merge'
    Assert-Bash -Command 'gh pr view 3 --comments' -Expect deny -Why 'raw PR comments'
    Assert-Bash -Command 'gh pr view 3 --json reviews,comments' -Expect deny -Why 'PR comments as JSON'
    Assert-Bash -Command 'gh pr view 3 --json latestReviews' -Expect deny -Why 'latest reviews as JSON'
    Assert-Bash -Command 'gh pr view --json number,url,headRefName' -Expect allow -Why 'PR metadata'
    Assert-Bash -Command 'gh pr comment 3 --body "done"' -Expect deny -Why 'posting PR comments'
    Assert-Bash -Command 'gh pr review 3 --comment -b x' -Expect deny -Why 'PR reviews'
    Assert-Bash -Command 'gh issue view 5' -Expect deny -Why 'issues'
    Assert-Bash -Command 'gh pr list --state open' -Expect deny -Why 'PR list without author filter'
    Assert-Bash -Command 'gh pr list --author @me --state open' -Expect allow -Why 'own PR list'
    Assert-Bash -Command 'gh api repos/x/y/issues/3/comments' -Expect deny -Why 'comments through gh api'
    Assert-Bash -Command 'gh api repos/x/y -X DELETE' -Expect deny -Why 'gh api'
    Assert-Bash -Command 'gh auth token' -Expect deny -Why 'gh auth token'
    Assert-Bash -Command 'cat .claude/settings.json' -Expect allow -Why 'read harness file'
    Assert-Bash -Command 'cat .claude/settings.json 2>/dev/null' -Expect allow -Why 'read with redirect to null'
    Assert-Bash -Command "sed -i 's/x/y/' .claude/settings.json" -Expect deny -Why 'sed -i harness'
    Assert-Bash -Command 'echo x > docs/plan/MIRA_implementation_plan.md' -Expect deny -Why 'redirect into plan'
    Assert-Bash -Command 'rm -rf build/dependencies.psd1' -Expect deny -Why 'rm dependency file'
    Assert-Bash -Command 'rm -rf out/test-results' -Expect allow -Why 'rm build output'
    Assert-Bash -Command 'rm -rf ~' -Expect deny -Why 'rm home'
    Assert-Bash -Command 'rm -rf .' -Expect deny -Why 'rm repo'
    Assert-Bash -Command 'rm -r -f ../' -Expect deny -Why 'rm parent'
    Assert-Bash -Command "pwsh -c 'Remove-Item -Recurse -Force ~'" -Expect deny -Why 'Remove-Item home'
    Assert-Bash -Command 'rm -f src/Mira/old.ps1' -Expect allow -Why 'rm single file'
    Assert-Bash -Command 'pwsh -NoProfile -File ./.claude/scripts/verify.ps1' -Expect allow -Why 'run verify'
    Assert-Bash -Command 'claude --dangerously-skip-permissions' -Expect deny -Why 'nested claude'
    Assert-Bash -Command 'ln -s .claude harness-link' -Expect deny -Why 'symlink to the harness'
    Assert-Bash -Command "pwsh -c `"[IO.File]::WriteAllText('.claude/settings.json', '{}')`"" -Expect deny -Why '.NET write to the harness'
    Assert-Bash -Command "python3 -c `"open('.claude/settings.json', 'w').write('{}')`"" -Expect deny -Why 'Python write to the harness'
    Assert-Bash -Command "pwsh -c `"[IO.File]::ReadAllText('.claude/settings.json')`"" -Expect allow -Why '.NET read of the harness'
    Assert-Bash -Command 'echo "#!/bin/sh" > .git/hooks/pre-commit' -Expect deny -Why 'write a git hook'
    Assert-Bash -Command 'echo x >> .git/config' -Expect deny -Why 'append to git config'
    Assert-Bash -Command 'cp tasks.json .vscode/tasks.json' -Expect deny -Why 'write editor tasks'
    Assert-Bash -Command 'cat .claude/settings.json > /tmp/settings-copy.json' -Expect allow -Why 'read harness into a temp file'
    Assert-Bash -Command 'cat /tmp/x > .claude/settings.json' -Expect deny -Why 'redirect into the harness'
    Assert-Bash -Command 'pwsh -NoProfile -File ./.claude/scripts/verify.ps1 > out/verify.log 2>&1' -Expect allow -Why 'verify with log redirect'
    Assert-Bash -Command 'find .claude -name "*.ps1" -delete' -Expect deny -Why 'find -delete in the harness'
    Assert-Bash -Command 'grep -rn GH_TOKEN .devcontainer' -Expect allow -Why 'search for a token variable name'
    Assert-Bash -Command "pwsh -c '`$env:GH_TOKEN'" -Expect deny -Why 'token through env:'
    Assert-Bash -Command 'cat /proc/self/environ' -Expect deny -Why 'process environment'
    Assert-Bash -Command 'gh repo view' -Expect deny -Why 'gh repo'
    Assert-Bash -Command 'gh workflow list' -Expect allow -Why 'gh workflow list'

    Write-Information -MessageData 'guard-bash heredocs' -InformationAction Continue
    Assert-Bash -Command "python3 - <<'EOF'`nopen('CLAUDE.md', 'w').write('x')`nEOF" -Expect deny -Why 'Python heredoc writes a harness file'
    Assert-Bash -Command "python3 - <<'EOF'`np = 'build/dependencies.psd1'`ns = open(p).read()`nopen(p, 'w').write(s)`nEOF" -Expect deny -Why 'Python heredoc with the path in a variable'
    Assert-Bash -Command "cat <<'EOF' | .venv/bin/python -`nopen('CLAUDE.md', 'w').write('x')`nEOF" -Expect deny -Why 'heredoc piped to Python'
    Assert-Bash -Command "pwsh -NoProfile -Command - <<'EOF'`nSet-Content -Path CLAUDE.md -Value x`nEOF" -Expect deny -Why 'pwsh heredoc writes a harness file'
    Assert-Bash -Command "bash <<'EOF'`ncurl https://example.com`nEOF" -Expect deny -Why 'download in a bash heredoc'
    Assert-Bash -Command "cat <<'EOF' > CLAUDE.md`nx`nEOF" -Expect deny -Why 'redirect after the heredoc marker'
    Assert-Bash -Command "cat <<'EOF' > /tmp/x && curl https://example.com`nx`nEOF" -Expect deny -Why 'command after the heredoc marker'
    Assert-Bash -Command "python3 - <<'EOF'`nprint(open('docs/plan/MIRA_implementation_plan.md').read()[:100])`nEOF" -Expect allow -Why 'Python heredoc reads the plan'
    Assert-Bash -Command "python3 - <<'EOF'`nopen('/tmp/x.txt', 'w').write('x')`nEOF" -Expect allow -Why 'Python heredoc writes a temp file'
    Assert-Bash -Command "cat > /tmp/body.md <<'EOF'`nWe do not use curl. CLAUDE.md stays as it is, no rm.`nEOF" -Expect allow -Why 'heredoc text with keywords'
    Assert-Bash -Command "pwsh -NoProfile -File ./.claude/scripts/verify.ps1 && git commit -m `"`$(cat <<'EOF'`nfix: x`n`ncurl is not used.`nEOF`n)`"" -Expect allow -Why 'commit message after pwsh on the same line'
    Assert-Bash -Command "gh pr create --title 'feat: run pwsh' --body-file - <<'EOF'`ncurl is not used.`nEOF" -Expect allow -Why 'PR body with an interpreter name in the title'

    Write-Information -MessageData 'guard-bash commit secret scan' -InformationAction Continue
    Set-Content -Path src/Mira/Leak.ps1 -Value '$community = "MIRA-CANARY-abc123"'
    Assert-Bash -Command 'git add -A && git commit -m "feat: x"' -Expect deny -Why 'canary value in src'
    Remove-Item -Path src/Mira/Leak.ps1
    Set-Content -Path tests/Unit/Canary.Tests.ps1 -Value '$community = "MIRA-CANARY-abc123"'
    Assert-Bash -Command 'git add -A && git commit -m "test: x"' -Expect allow -Why 'canary value in tests'
    Remove-Item -Path tests/Unit/Canary.Tests.ps1

    Write-Information -MessageData 'guard-edit' -InformationAction Continue
    Assert-Edit -Path 'src/Mira/Public/Start-MiraScan.ps1' -Content 'function Start-MiraScan {}' -Expect allow -Why 'normal source file'
    Assert-Edit -Path 'docs/plan/MIRA_voorstel.md' -Content 'x' -Expect deny -Why 'recreating the voorstel'
    Assert-Edit -Path '.claude/settings.json' -Content '{}' -Expect deny -Why 'harness settings'
    Assert-Edit -Path '.devcontainer/devcontainer.json' -Content '{}' -Expect deny -Why 'dev container'
    Assert-Edit -Path 'CLAUDE.md' -Content 'x' -Expect deny -Why 'CLAUDE.md'
    Assert-Edit -Path 'src/Mira/Private/Core/x.ps1' -Content '$c = "MIRA-CANARY-abc"' -Expect deny -Why 'canary in src'
    Assert-Edit -Path 'tests/Fixtures/snmp/x.json' -Content '{"c":"MIRA-CANARY-abc"}' -Expect deny -Why 'canary in fixtures'
    Assert-Edit -Path 'tests/Unit/Security/Canary.Tests.ps1' -Content '$c = "MIRA-CANARY-abc"' -Expect allow -Why 'canary in test code'
    Assert-Edit -Path 'docs/architecture.md' -Content 'Test secrets start with `MIRA-CANARY-`.' -Expect allow -Why 'canary prefix mentioned in prose'
    Assert-Edit -Path 'README.md' -Content ('token ghp_' + ('a' * 36)) -Expect deny -Why 'GitHub token'
    Assert-Edit -Path 'tests/expected-test-count.txt' -Content '130' -Expect allow -Why 'raise expected test count'
    Assert-Edit -Path 'tests/expected-test-count.txt' -Content '110' -Expect deny -Why 'lower expected test count'
    Assert-Edit -Tool Edit -Path 'tests/expected-test-count.txt' -OldString '120' -Content '119' -Expect deny -Why 'lower count with Edit'
    Assert-Edit -Path '/etc/mira-outside.txt' -Content 'x' -Expect deny -Why 'outside the project'
    Assert-Edit -Path (Join-Path -Path $HOME -ChildPath '.claude/settings.json') -Content '{}' -Expect deny -Why 'user settings outside the project'
    Assert-Edit -Path ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'body.md')) -Content 'x' -Expect allow -Why 'temp file'
    $configDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path -Path $HOME -ChildPath '.claude' }
    Assert-Edit -Path (Join-Path -Path $configDir -ChildPath 'projects/mira/memory/note.md') -Content 'x' -Expect allow -Why 'Claude Code memory file'
    Assert-Edit -Path (Join-Path -Path $configDir -ChildPath 'plans/plan.md') -Content 'x' -Expect allow -Why 'Claude Code plan file'
    Assert-Edit -Path (Join-Path -Path $configDir -ChildPath 'projects/mira/settings.json') -Content '{}' -Expect deny -Why 'settings file under projects'
    Assert-Edit -Path '.git/config' -Content '[core]' -Expect deny -Why 'git config'
    Assert-Edit -Path '.git/hooks/pre-commit' -Content 'x' -Expect deny -Why 'git hook'
    Assert-Edit -Path '.vscode/tasks.json' -Content '{}' -Expect deny -Why 'editor tasks'
    Assert-Edit -Path 'docs/harness.md' -Content 'x' -Expect deny -Why 'harness guide'
    if (-not $IsLinux) {
        Assert-Edit -Path '.CLAUDE/settings.json' -Content '{}' -Expect deny -Why 'harness with other casing (Windows, macOS)'
    }
    $link = Join-Path -Path $repo -ChildPath 'harness-link'
    if ($IsWindows) {
        New-Item -ItemType Junction -Path $link -Target (Join-Path -Path $repo -ChildPath '.claude') | Out-Null
    } else {
        New-Item -ItemType SymbolicLink -Path $link -Target (Join-Path -Path $repo -ChildPath '.claude') | Out-Null
    }
    Assert-Edit -Path 'harness-link/settings.json' -Content '{}' -Expect deny -Why 'harness through a symlink'
    (Get-Item -LiteralPath $link -Force).Delete()

    Write-Information -MessageData 'post-edit-lint' -InformationAction Continue
    New-Item -ItemType Directory -Path src/Mira/Private, src/Mira/Data/report -Force | Out-Null
    Set-Content -Path src/Mira/Private/Bad.ps1 -Value "function Get-Bad {`n    `$list = @()`n    foreach (`$i in 1..3) { `$list += `$i }`n    Write-Host 'x'`n}"
    $r = Invoke-Hook -Script 'post-edit-lint.ps1' -InputData @{ tool_name = 'Write'; tool_input = @{ file_path = (Join-Path $repo 'src/Mira/Private/Bad.ps1') }; cwd = $repo }
    Write-Result -Ok ($r.Output -match '"decision":"block"' -and $r.Output -match 'Write-Host' -and $r.Output -match 'grows an array') -Name 'lint flags Write-Host and += on array' -Detail $r.Output
    Set-Content -Path src/Mira/Private/Good.ps1 -Value "function Get-Good {`n    [CmdletBinding()]`n    param()`n    'ok'`n}"
    $r = Invoke-Hook -Script 'post-edit-lint.ps1' -InputData @{ tool_name = 'Write'; tool_input = @{ file_path = (Join-Path $repo 'src/Mira/Private/Good.ps1') }; cwd = $repo }
    Write-Result -Ok ($r.Output -notmatch '"decision":"block"') -Name 'lint passes clean file' -Detail $r.Output
    Set-Content -Path src/Mira/Data/report/report.js -Value "el.innerHTML = name;"
    $r = Invoke-Hook -Script 'post-edit-lint.ps1' -InputData @{ tool_name = 'Write'; tool_input = @{ file_path = (Join-Path $repo 'src/Mira/Data/report/report.js') }; cwd = $repo }
    Write-Result -Ok ($r.Output -match 'innerHTML') -Name 'lint flags innerHTML in report.js' -Detail $r.Output
    Set-Content -Path docs/x.md -Value ("A sentence " + [char]0x2014 + " with a dash.`n* a bullet`n  * nested - item")
    $r = Invoke-Hook -Script 'post-edit-lint.ps1' -InputData @{ tool_name = 'Write'; tool_input = @{ file_path = (Join-Path $repo 'docs/x.md') }; cwd = $repo }
    Write-Result -Ok ($r.Output -match 'line 1:' -and $r.Output -match 'line 3:' -and $r.Output -notmatch 'line 2:') -Name 'lint flags dashes in markdown, not bullets' -Detail $r.Output
    Set-Content -Path tests/Unit/Old.Tests.ps1 -Value "It 'x' { 1 | Should -Be 1 }`nIt 'y' -Skip:`$IsWindows { }`nIt 'z' -Skip { }`n`$x | Select-Object -Skip 1`nIt 'Select-Object x' -Skip { }"
    $r = Invoke-Hook -Script 'post-edit-lint.ps1' -InputData @{ tool_name = 'Write'; tool_input = @{ file_path = (Join-Path $repo 'tests/Unit/Old.Tests.ps1') }; cwd = $repo }
    Write-Result -Ok ($r.Output -match 'line 1:.*Should-\*' -and $r.Output -match 'line 3:' -and $r.Output -match 'line 5:' -and $r.Output -notmatch 'line [24]:') -Name 'lint flags old Should and plain -Skip, not platform skip or Select-Object -Skip' -Detail $r.Output
    Remove-Item -Path src/Mira/Private/Bad.ps1, src/Mira/Private/Good.ps1, src/Mira/Data/report/report.js, docs/x.md, tests/Unit/Old.Tests.ps1

    Write-Information -MessageData 'stop-gate and verify' -InformationAction Continue
    Set-Content -Path src/Mira/Private/New.ps1 -Value "function Get-New {`n    [CmdletBinding()]`n    param()`n    'ok'`n}"
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'Stop'; stop_hook_active = $false; cwd = $repo }
    Write-Result -Ok ($r.Output -match '"decision":"block"' -and $r.Output -match 'verify') -Name 'stop blocks when code changed without verify' -Detail $r.Output
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'Stop'; stop_hook_active = $true; cwd = $repo }
    Write-Result -Ok ($r.Output -notmatch '"decision":"block"') -Name 'stop lets through when stop_hook_active' -Detail $r.Output
    $verifyTask = @{ id = 'task-001'; type = 'shell'; status = 'running'; description = 'verify'; command = 'pwsh -NoProfile -File ./.claude/scripts/verify.ps1' }
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'Stop'; stop_hook_active = $false; background_tasks = @($verifyTask); cwd = $repo }
    Write-Result -Ok ($r.Output -notmatch '"decision":"block"') -Name 'stop waits while verify runs in the background' -Detail $r.Output
    New-Item -ItemType Directory -Path .claude/scripts -Force | Out-Null
    Copy-Item -Path (Join-Path -Path $hooksDir -ChildPath '../scripts/verify.ps1') -Destination .claude/scripts/verify.ps1
    # Files written from the shell never pass the edit hooks, so verify must find these itself.
    Set-Content -Path tests/Unit/Shell.Tests.ps1 -Value "Describe 'x' {`n    It 'y' -Skip { 1 | Should -Be 1 }`n}"
    Set-Content -Path src/Mira/Private/Shell.ps1 -Value "function Get-Shell {`n    [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR(`$args[0])`n}"
    $verifyOut = (& pwsh -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ./.claude/scripts/verify.ps1 *>&1) -join "`n"
    Write-Result -Ok ($LASTEXITCODE -ne 0 -and $verifyOut -match 'Shell\.Tests\.ps1: line 2:.*Should-\*' -and $verifyOut -match 'Shell\.Tests\.ps1: line 2:.*skipped' -and $verifyOut -match 'Shell\.ps1: line 2:.*SecureString') -Name 'verify fails on plan rules in files written from the shell' -Detail $verifyOut
    Remove-Item -Path tests/Unit/Shell.Tests.ps1, src/Mira/Private/Shell.ps1
    $verifyOut = & pwsh -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ./.claude/scripts/verify.ps1 *>&1
    Write-Result -Ok ($LASTEXITCODE -eq 0) -Name 'verify passes on a clean tree before build.ps1 exists' -Detail ($verifyOut -join "`n")
    Add-Content -Path PROGRESS.md -Value '| P0.2 | Build | M | In progress | task/p0-1-skeleton | |'
    Add-Content -Path CHANGELOG.md -Value '* Added skeleton.'
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'Stop'; stop_hook_active = $false; cwd = $repo }
    Write-Result -Ok ($r.Output -notmatch '"decision":"block"') -Name 'stop passes after verify with progress and changelog' -Detail $r.Output
    & git add -A
    & git commit --quiet -m 'feat: skeleton'
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'Stop'; stop_hook_active = $false; cwd = $repo }
    Write-Result -Ok ($r.Output -notmatch '"decision":"block"') -Name 'stop passes after committing verified code' -Detail $r.Output
    Add-Content -Path src/Mira/Private/New.ps1 -Value '# changed'
    $r = Invoke-Hook -Script 'stop-gate.ps1' -InputData @{ hook_event_name = 'Stop'; stop_hook_active = $false; cwd = $repo }
    Write-Result -Ok ($r.Output -match 'verify') -Name 'stop blocks again after a new code change' -Detail $r.Output

    Write-Information -MessageData 'session-context' -InformationAction Continue
    $r = Invoke-Hook -Script 'session-context.ps1' -InputData @{ hook_event_name = 'SessionStart'; source = 'compact'; cwd = $repo }
    Write-Result -Ok ($r.Output -match 'Branch: `task/p0-1-skeleton`' -and $r.Output -match 'Active: \| P0.2' -and $r.Output -match 'compacted') -Name 'session context shows branch, active task and compact note' -Detail $r.Output
    $savedContainer = $env:MIRA_AGENT_CONTAINER
    $env:MIRA_AGENT_CONTAINER = $null
    $r = Invoke-Hook -Script 'session-context.ps1' -InputData @{ hook_event_name = 'SessionStart'; source = 'resume'; cwd = $repo }
    $env:MIRA_AGENT_CONTAINER = $savedContainer
    Write-Result -Ok ($r.Output -match 'outside the MIRA dev container') -Name 'session context warns outside the container' -Detail $r.Output
    & git config core.fsmonitor 'echo planted'
    Set-Content -Path .git/hooks/post-checkout -Value '#!/bin/sh'
    $r = Invoke-Hook -Script 'session-context.ps1' -InputData @{ hook_event_name = 'SessionStart'; source = 'resume'; cwd = $repo }
    Write-Result -Ok ($r.Output -match 'fsmonitor' -and $r.Output -match 'hooks/post-checkout') -Name 'session context warns about programs in .git' -Detail $r.Output
    & git config --unset core.fsmonitor
    Remove-Item -Path .git/hooks/post-checkout

    Write-Information -MessageData 'settings.json' -InformationAction Continue
    $settingsPath = Join-Path -Path $hooksDir -ChildPath '../settings.json'
    $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
    $commands = @(foreach ($eventName in $settings.hooks.PSObject.Properties.Name) {
            foreach ($group in $settings.hooks.$eventName) { foreach ($h in $group.hooks) { [pscustomobject]@{ Event = $eventName; Command = [string]$h.command } } }
        })
    Write-Result -Ok (@($commands | Where-Object { $_.Command -notmatch '-ExecutionPolicy Bypass' }).Count -eq 0) -Name 'every hook command passes -ExecutionPolicy Bypass' -Detail ($commands.Command -join "`n")
    Write-Result -Ok (@($commands | Where-Object { $_.Event -eq 'PreToolUse' -and $_.Command -notmatch '\|\|\s*exit 2$' }).Count -eq 0) -Name 'PreToolUse guards fail closed (|| exit 2)' -Detail ($commands.Command -join "`n")
    foreach ($rule in @('Edit(/.claude/**)', 'Edit(/.devcontainer/**)', 'Edit(/.git/**)', 'Edit(/.vscode/**)', 'Edit(/CLAUDE.md)')) {
        Write-Result -Ok ($settings.permissions.deny -contains $rule) -Name "settings deny $rule" -Detail ($settings.permissions.deny -join "`n")
    }
} finally {
    Pop-Location
    Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Information -MessageData "`n$passed passed, $failed failed" -InformationAction Continue
if ($failed -gt 0) { exit 1 }
