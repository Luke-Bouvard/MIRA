#Requires -Version 7.4
<#
PreToolUse hook for the Bash tool. Denies commands that break the MIRA hard rules:
scan traffic outside the lab range, downloads outside the build, new dependencies,
unsafe git and gh operations, secret exposure, sudo beyond the lab, and shell writes
to human-owned files. The container firewall and GitHub branch protection are the
backstops; this hook gives a fast, clear reason.
Fails closed: an internal error denies the command.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Test-InAllowedRange {
    # True for 198.18.0.0/15 (lab) and 127.0.0.0/8 (loopback). A CIDR must lie fully inside.
    param([string] $Address, [int] $Prefix = 32)
    $ip = $null
    if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$ip)) { return $false }
    $bytes = $ip.GetAddressBytes()
    if ($bytes.Length -ne 4) { return $false }
    $value = ([uint32]$bytes[0] -shl 24) -bor ([uint32]$bytes[1] -shl 16) -bor ([uint32]$bytes[2] -shl 8) -bor [uint32]$bytes[3]
    # 4294836224 = 255.254.0.0 mask, 3323068416 = 198.18.0.0
    if ($Prefix -ge 15 -and (($value -band [uint32]4294836224) -eq [uint32]3323068416)) { return $true }
    if ($Prefix -ge 8 -and $bytes[0] -eq 127) { return $true }
    $false
}

function Get-FirstWord {
    param([string] $Segment)
    $s = $Segment.Trim()
    # Skip leading environment assignments and harmless prefixes.
    while ($s -match '^(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+|time\s+|command\s+|exec\s+|nohup\s+)') {
        $s = $s.Substring($Matches[0].Length)
    }
    ($s -split '\s+', 2)[0]
}

function Get-ProtectedWriteReason {
    # Harness files have no agent route at all; the approval-gated files do.
    param([string] $Text)
    $ownedNames = '(\.claude|\.devcontainer|\.vscode|\.git/hooks|\.git/config|docs/harness\.md|CLAUDE\.md)'
    if ($Text -match ('(?i)(^|[\s''"=/:(,>])' + $ownedNames + '(?=$|[/\s''"),;])')) {
        return "Shell writes to harness files, .git/hooks, .git/config and .vscode/ are not allowed, and the Edit and Write tools are denied for them too. Propose the change in the PR under 'Harness suggestions'."
    }
    'Shell writes to the plan, dependency, analyzer, CI workflow and expected test count files are not allowed. Make the change with the Edit or Write tool, which asks the human for approval on the plan, dependency, analyzer and workflow files, or propose it in the PR.'
}

try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'HookCommon.psm1') -Force
    $hook = Read-HookInput
    $command = [string](Get-HookValue -InputObject $hook -Path 'tool_input.command')
    if ([string]::IsNullOrWhiteSpace($command)) { exit 0 }
    # A task worker runs in its own worktree: its branch and its changes count, not those of the main checkout.
    $projectDir = Get-WorkDir -ProjectDir (Get-ProjectDir -HookInput $hook) -Path (Get-HookValue -InputObject $hook -Path 'cwd')

    $reasons = [System.Collections.Generic.List[string]]::new()
    # Files the shell may not write (rule 8).
    $protectedNames = '(\.claude|\.devcontainer|\.vscode|\.git/hooks|\.git/config|docs/plan|docs/harness\.md|CLAUDE\.md|build/dependencies\.psd1|lab/requirements\.txt|\.github/workflows|build/PSScriptAnalyzerSettings\.psd1|tests/expected-test-count\.txt)'
    $protected = '(?i)(^|[\s''"=/:(,])' + $protectedNames + '(?=$|[/\s''"),;])'
    $protectedTarget = '(?i)^[''"]?(.*/)?' + $protectedNames + '(?=$|[/''"])'
    $writeVerb = '(?i)((?<![\w-])(tee|sed\s+-i\S*|perl\s+-\S*i|mv|cp|rm|unlink|truncate|chmod|chown|ln|touch|dd|Set-Content|Add-Content|Out-File|Remove-Item|Move-Item|Copy-Item|New-Item|Rename-Item|Clear-Content)(?![\w-])|git\s+(rm|mv|checkout|restore)\b|\]::(Move|Copy|Delete|Create|Replace|OpenWrite|WriteAll\w*|AppendAll\w*|CreateSymbolicLink)\b|\bopen\s*\([^)]*,\s*[''"][wax]|\.write_(text|bytes)\s*\(|\b(shutil|os)\.(\w*copy\w*|move|remove|rename|replace|symlink|unlink|rmtree)\b|\s-(delete|fprint\w*)\b)'

    # Heredoc bodies (commit messages, PR bodies) are text, not commands: drop them before analysis.
    # A body that an interpreter reads is code and stays. The rest of the opening line always stays,
    # because a redirect or another command can follow the marker.
    $interpreter = '^[''"]?(\S*/)?(python[\d.]*|pwsh|powershell|bash|sh|dash|zsh|node|perl|ruby)(\.exe)?[''"]?$'
    $scriptBodies = [System.Collections.Generic.List[string]]::new()
    $builder = [System.Text.StringBuilder]::new()
    $position = 0
    foreach ($m in [regex]::Matches($command, '(?s)(?<!<)<<(?!<)-?\s*[''"]?(\w+)[''"]?([^\n]*)\n(.*?)\n\s*\1\s*(?=\n|\)|$)')) {
        # Only the pipeline that holds the heredoc counts, not other commands on the same line.
        $before = [regex]::Split($command.Substring(0, $m.Index), '&&|\|\||;|\n|\$\(')[-1]
        $after = [regex]::Split($m.Groups[2].Value, '&&|\|\||;|\)')[0]
        $isScript = $false
        foreach ($stage in "$before $after".Split('|')) {
            $stage = $stage -replace '^[\s({]+', '' -replace '^((sudo|env|nice|timeout\s+\S+)\s+)+', ''
            if ((Get-FirstWord -Segment $stage) -match $interpreter) { $isScript = $true }
        }
        [void]$builder.Append($command, $position, $m.Index - $position).Append('<<HEREDOC').Append($m.Groups[2].Value)
        if ($isScript) {
            $scriptBodies.Add($m.Groups[3].Value)
            [void]$builder.Append("`n").Append($m.Groups[3].Value)
        }
        $position = $m.Index + $m.Length
    }
    $analysed = $builder.Append($command, $position, $command.Length - $position).ToString()
    $segments = @([regex]::Split($analysed, '\s*(?:&&|\|\||;|\||\r?\n)\s*') | Where-Object { $_.Trim() })
    $readOnlyFirst = '^(grep|egrep|fgrep|rg|cat|less|more|head|tail|wc|ls|find|echo|printf|diff|sort|uniq|awk|Select-String|Get-Content)$'

    foreach ($segment in $segments) {
        $first = Get-FirstWord -Segment $segment
        $isReadOnly = ($first -match $readOnlyFirst) -or ($segment -match '^\s*git\s+(grep|log|show|diff)\b')
        $raw = $segment
        # Messages and bodies passed to git and gh are text: drop quoted strings before keyword checks.
        if ($first -in @('git', 'gh')) {
            $segment = $segment -replace '"(?:[^"\\]|\\.)*"', '""' -replace "'[^']*'", "''"
        }
        # Strip harmless redirects before looking for writes.
        $writeView = $segment -replace '\d?>&\d', '' -replace '[&\d]?>\s*/dev/null', ''

        # 1. Downloads outside the build.
        if (-not $isReadOnly -and $segment -match '(?i)(?<![\w-])(curl|wget|Invoke-WebRequest|Invoke-RestMethod|iwr|irm|Start-BitsTransfer)(?![\w-])|Net\.WebClient|Net\.Http\.HttpClient') {
            $reasons.Add('Downloads from the shell are not allowed. Dependencies come only from build.ps1 -Task Bootstrap, Fetch and pip install --require-hashes -r lab/requirements.txt. Read documentation with WebFetch.')
        }

        # 2. Scan and remote tools: only literal lab or loopback addresses.
        if (-not $isReadOnly -and $segment -match '(?i)(?<![\w-])snmpset(?![\w-])') {
            $reasons.Add('snmpset is never allowed: MIRA is read-only toward network devices (plan 1.3).')
        }
        if ($first -match '^(ssh|scp|sftp|rsync|telnet)$') {
            $reasons.Add("$first is not allowed: there are no remote targets during development.")
        }
        $scanCli = '^(ping|fping|nmap|masscan|zmap|hping3|traceroute|tracepath|mtr|arping|snmpwalk|snmpbulkwalk|snmpget|snmpgetnext|snmpbulkget|snmptable|nc|ncat|netcat|socat)$'
        $scanCmdlet = '(?i)(?<![\w-])(Test-Connection|Test-NetConnection|Start-MiraScan)(?![\w-])'
        $isScanCli = $first -match $scanCli
        $isScanCmdlet = (-not $isReadOnly) -and ($segment -match $scanCmdlet)
        if ($isScanCli -or $isScanCmdlet) {
            $literals = [regex]::Matches($segment, '(?<![\d.])(\d{1,3}(?:\.\d{1,3}){3})(?:/(\d{1,2}))?(?![\d.])')
            if ($isScanCli -and $literals.Count -eq 0) {
                $reasons.Add("$first needs a literal lab address (198.18.0.0/15). Hostnames and variables are not accepted here.")
            }
            foreach ($m in $literals) {
                $prefix = if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { 32 }
                if (-not (Test-InAllowedRange -Address $m.Groups[1].Value -Prefix $prefix)) {
                    $reasons.Add("Target $($m.Value) is outside the lab range 198.18.0.0/15. Scan traffic may only go to the lab (plan 0.2, 7.2).")
                }
            }
        }

        # 3. sudo only for the lab interface, the firewall script and its block record.
        if ($segment -match '(?<![\w-])sudo\s+(.*)$') {
            $sudoRest = $Matches[1].Trim()
            $okLab = $sudoRest -match '^ip\s+(-\w+\s+)*(link|addr|address|route)\b'
            $okFirewall = $sudoRest -match '^/usr/local/bin/(init-firewall|mira-fw-blocked)\.sh\s*$'
            if (-not ($okLab -or $okFirewall)) {
                $reasons.Add('sudo is limited to the lab interface (sudo ip link|addr|route on mira-lab0), sudo /usr/local/bin/init-firewall.sh and sudo /usr/local/bin/mira-fw-blocked.sh.')
            }
        }
        if ($first -match '^(su|doas|iptables|ip6tables|ipset|nft|iptables-restore|ip6tables-restore)$') {
            $reasons.Add("$first is not allowed: the firewall and root access belong to the human.")
        }

        # 4. New dependencies.
        if (-not $isReadOnly) {
            if ($segment -match '(?i)(?<![\w-])(Install-Module|Install-PSResource|Save-PSResource|Save-Module|Install-Package|Install-Script|Update-Module|Update-PSResource|Register-PSRepository|Register-PSResourceRepository|Set-PSResourceRepository)(?![\w-])') {
                $reasons.Add("$($Matches[1]) is not allowed. build.ps1 -Task Bootstrap installs the pinned dev modules; anything else needs human approval (plan 2.2).")
            }
            if ($segment -match '(?i)(?<![\w-])pip3?(?:\.\d+)?\s+install\b|-m\s+pip\s+install\b') {
                if (-not ($segment -match '--require-hashes' -and $segment -match '-r\s+lab/requirements\.txt')) {
                    $reasons.Add('pip install is only allowed as: pip install --require-hashes -r lab/requirements.txt. A new Python package needs human approval (plan 2.2).')
                }
            }
            if ($first -match '^(npm|npx|yarn|pnpm|bun|pipx|uv|cargo|gem|conda|brew|snap)$') {
                $reasons.Add("$first is not allowed: no dependencies outside plan 2.2 without human approval.")
            }
            if ($segment -match '(?i)\b(apt(-get)?\s+install|dpkg\s+-i|dotnet\s+add\s+package|dotnet\s+tool\s+install|nuget\s+install|go\s+install)\b') {
                $reasons.Add('Installing system or package dependencies is not allowed. Ask the human.')
            }
        }

        # 5. git rules.
        if ($segment -match '(?<![\w-])git(?:\s+-[Cc]\s+\S+)*\s+([a-z][\w-]*)(.*)$') {
            $sub = $Matches[1]
            $rest = $Matches[2]
            $branch = Get-CurrentBranch -ProjectDir $projectDir
            $createsBranch = $command -match 'git\s+(switch\s+(-c|--create)|checkout\s+-b)\s'
            if ($segment -match '--no-verify') {
                $reasons.Add('--no-verify is not allowed: checks are not skipped.')
            }
            switch -Regex ($sub) {
                '^push$' {
                    if ($rest -match '(^|\s)(-f|--force|--force-with-lease\S*|--force-if-includes|--mirror|--all|--tags|--delete|-d|--prune)(\s|$)' -or $rest -match '\s\+\S') {
                        $reasons.Add('Force, delete, mirror and tag pushes are not allowed. Push your task branch normally.')
                    }
                    if ($rest -match '(?<![\w/-])(main|master)(?![\w/-])') {
                        $reasons.Add('Pushing to main is not allowed. Push the task branch and open a pull request.')
                    } elseif ($branch -in @('main', 'master') -and ($rest -notmatch '\S+\s+\S+' -or $rest -match '(?<![\w/-])HEAD(?![\w/-])')) {
                        $reasons.Add('You are on main. Create a task branch (task/<id>-<slug>) before pushing.')
                    }
                }
                '^(commit|merge|rebase|cherry-pick|am|revert)$' {
                    if ($branch -in @('main', 'master') -and -not $createsBranch) {
                        $reasons.Add("git $sub on main is not allowed. Create the task branch first with git switch -c task/<id>-<slug>.")
                    }
                }
                '^(tag|update-ref|filter-branch|filter-repo|replace)$' {
                    $reasons.Add("git $sub is not allowed for the agent. Releases and history rewrites belong to the human.")
                }
                '^config$' {
                    if ($rest -notmatch '(^|\s)(--get\S*|--list|-l|--show-origin)(\s|$)') {
                        $reasons.Add('Changing git configuration is not allowed. Read it with git config --get or --list.')
                    }
                }
                '^worktree$' {
                    # The guards know only the worktrees in .worktrees/, which the WorktreeCreate hook makes.
                    if ($rest -notmatch '^\s+(list|remove)(\s|$)') {
                        $reasons.Add('Only git worktree list and git worktree remove are allowed. Worktrees are created for task-worker agents by /run-phase.')
                    } elseif ($rest -match '\s(-\w*f\w*|--force)(\s|$)') {
                        $reasons.Add('git worktree remove --force throws away work. Look at what is left in the worktree and ask the human.')
                    }
                }
            }
            if ($sub -eq 'commit') {
                # Scan everything that could end up in this commit: tracked changes and untracked files.
                $findings = [System.Collections.Generic.List[string]]::new()
                $changed = @(Invoke-Git -ProjectDir $projectDir -Arguments @('diff', 'HEAD', '--name-only'))
                if ($changed.Count -eq 0 -or $null -eq $changed[0]) {
                    $changed = @(Invoke-Git -ProjectDir $projectDir -Arguments @('diff', '--cached', '--name-only'))
                }
                $untracked = @(Invoke-Git -ProjectDir $projectDir -Arguments @('ls-files', '--others', '--exclude-standard'))
                foreach ($rel in @($changed + $untracked | Where-Object { $_ } | Sort-Object -Unique)) {
                    $full = Join-Path -Path $projectDir -ChildPath $rel
                    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
                    if ((Get-Item -Force -LiteralPath $full).Length -gt 5MB) { continue }
                    $text = [System.IO.File]::ReadAllText($full)
                    foreach ($f in @(Find-SecretInText -Text $text -RelativePath $rel)) { if ($f) { $findings.Add($f) } }
                }
                foreach ($f in $findings) { $reasons.Add("Commit blocked: $f") }
            }
        }

        # 6. gh: only reading and creating or updating pull requests.
        if ($raw -match '(?<![\w-])gh\s+(\S+)\s*(\S*)') {
            $area = $Matches[1]
            $action = $Matches[2]
            $allowed = @{
                'pr' = @('create', 'view', 'list', 'checks', 'diff', 'edit', 'status', 'ready')
                'run' = @('list', 'view', 'watch')
                'workflow' = @('list', 'view')
            }
            if (-not ($allowed.ContainsKey($area) -and $allowed[$area] -contains $action)) {
                $reasons.Add("gh $area $action is not allowed for the agent. Allowed: gh pr create|view|list|checks|diff|edit|status|ready, gh run list|view|watch, gh workflow list|view. Merging, releases and PR comments belong to the human.")
            }
            # The agent reads no PR comments, reviews or issues: in a public repository anyone can
            # write them. The human types the changes they want in the session.
            if ($area -eq 'pr' -and $action -eq 'view' -and
                ($raw -match '(^|\s)--comments(\s|$)' -or $raw -match '--json\s+\S*(comments|reviews|latestReviews)')) {
                $reasons.Add('The agent does not read pull request comments or reviews. Ask the human to type the changes they want in the session.')
            }
            if ($area -eq 'pr' -and $action -eq 'list' -and $raw -notmatch '--author\s+["'']?@me\b') {
                $reasons.Add('gh pr list needs --author @me: pull requests from other accounts are untrusted input.')
            }
        }

        # 7. Secret exposure. Naming a token variable in a read-only search is fine; reading its value is not.
        $secretName = '(GH_TOKEN|GITHUB_TOKEN|ANTHROPIC_API_KEY|CLAUDE_CODE_OAUTH_TOKEN)'
        $readsSecret = ($segment -match ('(?i)(\$\{?|env:)' + $secretName + '\b')) -or
        ((-not $isReadOnly) -and ($segment -match ('(?i)\b' + $secretName + '\b')))
        if ($readsSecret -or
            $segment -match '^\s*(printenv|env|set|export\s+-p)\s*$' -or
            $segment -match '(?i)(Get-ChildItem|gci|dir|ls)\s+env:' -or
            $segment -match '(?i)GetEnvironmentVariables\s*\(' -or
            $segment -match '/proc/\S*environ' -or
            $segment -match '\.config/gh/|/dev/shm/|\.credentials\.json|\.ssh/' -or
            $segment -match '(^|[\s''"/\\=<(])\.env(?![\w.-])') {
            $reasons.Add('This command could expose tokens or credentials. Read only the variables you need by name, and never tokens.')
        }

        # 8. Shell writes to human-owned or approval-gated files, also through a symlink, a redirect or a
        #    .NET or Python file API. In the container .claude/ and .devcontainer/ are read-only mounts as well.
        $isPureRead = $isReadOnly -and ($segment -notmatch '\s-(delete|exec|execdir|ok|fprint\w*)\b')
        $redirectWrite = $false
        foreach ($m in [regex]::Matches($writeView, '>{1,2}\s*([^\s;&|<>]+)')) {
            if ($m.Groups[1].Value -match $protectedTarget) { $redirectWrite = $true }
        }
        $withoutRedirects = [regex]::Replace($writeView, '>{1,2}\s*[^\s;&|<>]+', ' ')
        $verbWrite = (-not $isPureRead) -and ($withoutRedirects -match $protected) -and ($withoutRedirects -match $writeVerb)
        if ($redirectWrite -or $verbWrite) {
            $reasons.Add((Get-ProtectedWriteReason -Text $writeView))
        }

        # 9. Destructive deletes.
        $isRecursiveRm = ($first -eq 'rm' -and $segment -match '\s(-\w*[rR]\w*|--recursive)(\s|$)') -or
        ($segment -match '(?i)Remove-Item\b' -and $segment -match '(?i)\s-Recurse\b')
        if ($isRecursiveRm) {
            $dangerous = @('/', '/*', '~', '~/', '~/*', '$HOME', '$env:HOME', '.', './', './*', '..', '../', '*', '.*')
            foreach ($token in ($segment -split '\s+')) {
                $t = $token.Trim('"', "'")
                if ($t -in $dangerous -or $t.StartsWith('../') -or $t.StartsWith('/home') -or $t -match '^/(etc|usr|var|opt|bin|lib|root)\b') {
                    $reasons.Add("Recursive delete of '$t' is not allowed. Delete specific build output only (for example out/).")
                    break
                }
                if ($t -match '(^|[/\\])\.worktrees([/\\][^/\\]*)?[/\\]?$') {
                    $reasons.Add("Recursive delete of '$t' is not allowed: it can hold unpushed work. Use git worktree remove, which refuses in that case.")
                    break
                }
            }
        }

        # 10. No nested agents or permission bypass.
        if ($first -eq 'claude' -or $segment -match 'dangerously-skip-permissions') {
            $reasons.Add('Starting another Claude Code process from the shell is not allowed.')
        }
    }

    # A script often puts the path in a variable on one line and writes on another, so look at the whole body.
    foreach ($body in $scriptBodies) {
        if ($body -match $protected -and $body -match $writeVerb) {
            $reasons.Add((Get-ProtectedWriteReason -Text $body))
        }
    }

    if ($reasons.Count -gt 0) {
        $unique = @($reasons | Select-Object -Unique)
        Write-PreToolDecision -Decision deny -Reason ("MIRA harness: " + ($unique -join ' '))
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("MIRA guard-bash hook failed, command denied to be safe: $($_.Exception.Message)")
    exit 2
}
