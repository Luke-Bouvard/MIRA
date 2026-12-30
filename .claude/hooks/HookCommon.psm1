#Requires -Version 7.4
# Shared helpers for the MIRA Claude Code hooks. Human-owned: the agent may not edit this folder.
Set-StrictMode -Version 3.0

# Paths the fingerprint covers: a change here means verify must run again.
$script:CodePaths = @('src', 'tests', 'build', 'lab', 'poc', '.github')

function Read-HookInput {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [pscustomobject]@{}
    }
    $raw | ConvertFrom-Json -Depth 50
}

function Get-HookValue {
    # Strict-mode safe property lookup: Get-HookValue $hook 'tool_input.command'
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowNull()] $InputObject,
        [Parameter(Mandatory)] [string] $Path
    )
    $current = $InputObject
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $current) { return $null }
        $property = $current.PSObject.Properties[$part]
        if ($null -eq $property) { return $null }
        $current = $property.Value
    }
    $current
}

function Get-ProjectDir {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] $HookInput)
    if ($env:CLAUDE_PROJECT_DIR) { return $env:CLAUDE_PROJECT_DIR }
    $cwd = if ($null -ne $HookInput) { Get-HookValue -InputObject $HookInput -Path 'cwd' } else { $null }
    if ($cwd) { return [string]$cwd }
    (Get-Location).Path
}

function Get-WorkDir {
    # The checkout that a path belongs to: the task worktree .worktrees/<name> (worktree-create.ps1) when the
    # path is in one, else the project. CLAUDE_PROJECT_DIR stays the main checkout for a worker in a worktree,
    # so without this the guards would check the wrong branch and miss the protected files of the worktree.
    # It goes by the path alone and does not ask git, so files in a worktree cannot change the answer.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $ProjectDir,
        [AllowNull()] [AllowEmptyString()] [string] $Path
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $ProjectDir }
    $rel = Get-RepoRelativePath -ProjectDir $ProjectDir -Path $Path
    if ($rel -match '^(\.worktrees/[^/]+)(/|$)') { return [System.IO.Path]::GetFullPath($Matches[1], $ProjectDir) }
    $ProjectDir
}

function Get-RepoRelativePath {
    # Returns a forward-slash path relative to the project. Paths outside start with '../'.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $ProjectDir,
        [Parameter(Mandatory)] [string] $Path
    )
    $full = [System.IO.Path]::GetFullPath($Path, $ProjectDir)
    [System.IO.Path]::GetRelativePath($ProjectDir, $full).Replace('\', '/')
}

function Write-PreToolDecision {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateSet('deny', 'ask', 'allow')] [string] $Decision,
        [Parameter(Mandatory)] [string] $Reason
    )
    @{
        hookSpecificOutput = @{
            hookEventName = 'PreToolUse'
            permissionDecision = $Decision
            permissionDecisionReason = $Reason
        }
    } | ConvertTo-Json -Depth 5 -Compress
}

function Write-BlockDecision {
    # PostToolUse: feeds the reason back to Claude. Stop: keeps Claude working.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Reason)
    @{ decision = 'block'; reason = $Reason } | ConvertTo-Json -Compress
}

function Invoke-Git {
    # Runs git in the project. Returns $null when git fails (no repo, no HEAD yet, ...).
    # core.fsmonitor is switched off for these calls, so a value planted in .git/config does not run
    # a program when a hook asks for the status. The session-context hook warns about the rest.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ProjectDir,
        [Parameter(Mandatory)] [string[]] $Arguments
    )
    $output = & git -c core.fsmonitor=false -C $ProjectDir @Arguments 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    $output
}

function Get-CurrentBranch {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $ProjectDir)
    $branch = Invoke-Git -ProjectDir $ProjectDir -Arguments @('branch', '--show-current')
    if ($null -eq $branch) { return '' }
    ([string]$branch).Trim()
}

function Get-BaseRef {
    # origin/main when it exists, else main, else $null.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $ProjectDir)
    foreach ($ref in @('origin/main', 'main')) {
        if ($null -ne (Invoke-Git -ProjectDir $ProjectDir -Arguments @('rev-parse', '--verify', '--quiet', $ref))) {
            return $ref
        }
    }
    $null
}

function Get-ChangedFile {
    # Files changed on this branch compared with main, plus uncommitted and untracked files.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)] [string] $ProjectDir)
    $files = [System.Collections.Generic.HashSet[string]]::new()
    $base = Get-BaseRef -ProjectDir $ProjectDir
    if ($base) {
        foreach ($f in @(Invoke-Git -ProjectDir $ProjectDir -Arguments @('diff', '--name-only', "$base...HEAD"))) {
            if ($f) { [void]$files.Add([string]$f) }
        }
    }
    foreach ($line in @(Invoke-Git -ProjectDir $ProjectDir -Arguments @('status', '--porcelain=v1', '--untracked-files=all'))) {
        if ($line -and $line.Length -gt 3) {
            $path = $line.Substring(3)
            if ($path -match ' -> ') { $path = ($path -split ' -> ')[-1] }
            [void]$files.Add($path.Trim('"'))
        }
    }
    [string[]]@($files | Sort-Object)
}

function Test-IsCodePath {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)] [string] $RelativePath)
    foreach ($p in $script:CodePaths) {
        if ($RelativePath -eq $p -or $RelativePath.StartsWith("$p/")) { return $true }
    }
    $false
}

function Get-HarnessFingerprint {
    # Hash of the file contents under the code paths, tracked and untracked, as git would store them.
    # verify.ps1 stores it on success; the Stop hook compares it to decide whether verify must run again.
    # It leaves out the commit id and the platform's line endings, so committing verified code, a commit
    # that touches only docs, or reading a container stamp on the Windows host keeps the stamp valid.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $ProjectDir)
    $listArgs = @('ls-files', '--cached', '--others', '--exclude-standard', '--') + $script:CodePaths
    $listed = [string[]]@(Invoke-Git -ProjectDir $ProjectDir -Arguments $listArgs | Where-Object { $_ })
    [System.Array]::Sort($listed, [System.StringComparer]::Ordinal)
    $files = [System.Collections.Generic.List[string]]::new()
    foreach ($file in $listed) {
        if (Test-Path -LiteralPath (Join-Path -Path $ProjectDir -ChildPath $file) -PathType Leaf) { $files.Add($file) }
    }
    $builder = [System.Text.StringBuilder]::new()
    if ($files.Count -gt 0) {
        # hash-object applies the .gitattributes line-ending rules, so CRLF and LF checkouts hash alike.
        $ids = @($files | & git -c core.fsmonitor=false -C $ProjectDir hash-object --stdin-paths 2>$null)
        if ($LASTEXITCODE -ne 0 -or $ids.Count -ne $files.Count) { throw 'git hash-object failed for the code paths.' }
        for ($i = 0; $i -lt $files.Count; $i++) {
            [void]$builder.Append("$($files[$i]) $($ids[$i])").Append("`n")
        }
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($builder.ToString())
    [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes))
}

function Get-VerifyStampPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $ProjectDir)
    Join-Path -Path $ProjectDir -ChildPath 'out/.harness/verify.json'
}

# Secret patterns that must never be written anywhere in the repository.
$script:SecretPatterns = [ordered]@{
    'private key' = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
    'GitHub token' = '\b(gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,})\b'
    'Anthropic key or token' = '\bsk-ant-[A-Za-z0-9_\-]{20,}'
    'AWS access key' = '\bAKIA[0-9A-Z]{16}\b'
}

function Find-SecretInText {
    # Returns a list of findings for one file's text. Canary strings are allowed only under tests/ and lab/.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Text,
        [Parameter(Mandatory)] [string] $RelativePath
    )
    $findings = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $script:SecretPatterns.Keys) {
        if ($Text -match $script:SecretPatterns[$name]) {
            $findings.Add("$RelativePath contains what looks like a $name.")
        }
    }
    # A canary value (prefix plus characters) is allowed in test code and the lab, never in fixtures,
    # source, docs or generated output. Mentioning the bare prefix in prose is fine.
    $canaryAllowed = ($RelativePath.StartsWith('tests/') -and -not $RelativePath.StartsWith('tests/Fixtures/')) -or
    $RelativePath.StartsWith('lab/') -or $RelativePath.StartsWith('.claude/')
    if (-not $canaryAllowed -and $Text -cmatch 'MIRA-CANARY-[A-Za-z0-9_]') {
        $findings.Add("$RelativePath contains a canary secret (MIRA-CANARY-...). Canary values belong only in test code under tests/ (not tests/Fixtures/) and lab/ (plan 7.6).")
    }
    [string[]]$findings.ToArray()
}

function Find-PlanRuleIssue {
    # The plan rules that the analyzer does not cover (plan 0.3, 2.1, 4, 7.3, 7.6), for one file's text.
    # Returns "line N: ..." strings. The post-edit lint runs it on each edited file, verify.ps1 on the whole
    # repository, so a file written from the shell is checked as well.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Text,
        [Parameter(Mandatory)] [string] $RelativePath
    )
    $rel = $RelativePath
    $issues = [System.Collections.Generic.List[string]]::new()
    $lines = $Text -split '\r?\n'
    $extension = [System.IO.Path]::GetExtension($rel).ToLowerInvariant()

    function Add-LineIssue {
        param([string] $Pattern, [string] $Message, [switch] $CaseSensitive)
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $hit = if ($CaseSensitive) { $lines[$i] -cmatch $Pattern } else { $lines[$i] -match $Pattern }
            if ($hit -and $lines[$i] -notmatch '^\s*#') {
                $code = $lines[$i].Trim()
                if ($code.Length -gt 80) { $code = $code.Substring(0, 77) + '...' }
                $issues.Add("line $($i + 1): $Message Code: $code")
            }
        }
    }

    if ($extension -in @('.ps1', '.psm1', '.psd1')) {
        if ($rel.StartsWith('src/')) {
            Add-LineIssue -Pattern '(?i)(?<![\w-])Write-Host(?![\w-])' -Message 'Write-Host is not allowed in module code (plan 0.3). Use Write-MiraLog, Write-Verbose or output objects.'
            Add-LineIssue -Pattern '(?i)(?<![\w-])(Invoke-Expression|iex)(?![\w-])' -Message 'Invoke-Expression is not allowed in src/ (plan 7.6).'
            Add-LineIssue -Pattern '^\s*class\s+\w+' -Message 'PowerShell classes are not used (plan 2.1). Use PSCustomObject with a Mira.* type name.' -CaseSensitive
            Add-LineIssue -Pattern '(?i)Set-StrictMode\s+-Version\s+Latest' -Message 'Strict mode is pinned to 3.0, not Latest (plan 2.1).'
            # += on a variable that was initialised as an array.
            $arrayVars = [regex]::Matches($text, '\$(\w+)\s*=\s*@\(\s*\)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
            foreach ($v in @($arrayVars)) {
                if ($v) { Add-LineIssue -Pattern ('\$' + [regex]::Escape($v) + '\s*\+=') -Message "`$$v += grows an array by copying. Use a List[T] or collect the loop output (plan 0.3)." }
            }
            $plainSecret = '(?i)(ConvertFrom-SecureString\b.*-AsPlainText|SecureStringToBSTR|PtrToStringBSTR|PtrToStringAuto|NetworkCredential\b.*\.Password|GetNetworkCredential\(\)\.Password)'
            if ($rel -notmatch '^src/Mira/Private/Workers/SnmpWalk\.ps1$' -and $rel -notmatch '(?i)Notification') {
                Add-LineIssue -Pattern $plainSecret -Message 'SecureString is converted to plain text only inside the SNMP worker (plan 6, 7.6). Move this into the worker. verify.ps1 fails on this line, so if it has to stay here, stop and ask the human.'
            }
        }

        if ($rel.StartsWith('tests/')) {
            Add-LineIssue -Pattern '(?i)(?<![\w-])Assert-MockCalled(?![\w-])' -Message 'Assert-MockCalled was removed in Pester 6. Use Should -Invoke.'
            Add-LineIssue -Pattern '(?i)Run\.Parallel' -Message 'Do not use Pester Run.Parallel (plan 7.3).'
            Add-LineIssue -Pattern '(?i)\|\s*Should\s+-(Be|BeExactly|BeNullOrEmpty|BeTrue|BeFalse|BeOfType|BeGreaterThan|BeLessThan|HaveCount|Contain|Match|Throw|Not)\b' -Message 'Use the Pester 6 Should-* assertions for new tests (for example Should-Be, Should-BeEquivalent, Should-Throw). Should -Invoke stays (plan 7.3).'
            Add-LineIssue -Pattern '(?i)(\s-Skip\b(?!:\s*\(?\s*(-not\s+|!)?\$Is(Windows|Linux|MacOS)\b)(?!(?<=\bSelect(-Object)?\s[^|;]*)\s+[\d$(])|Set-ItResult\s+-Skipped|\s-Pending\b)' -Message 'A skipped or pending test hides a gap (platform skips such as -Skip:$IsWindows are fine). Fix the cause. verify.ps1 fails on this line, so if the skip has to stay, stop and ask the human.'
        }
    }

    if ($rel -match '^src/Mira/Data/report/.*\.js$' -and $rel -notmatch '/vendor/') {
        Add-LineIssue -Pattern '(innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\s*\(|new\s+Function\b|setTimeout\s*\(\s*["''])' -Message 'Forbidden in report.js: build DOM nodes and set textContent instead (plan 6, 7.6).' -CaseSensitive
    }

    if ($extension -eq '.md') {
        Add-LineIssue -Pattern '[\u2014\u2013]|\S\s-\s\S' -Message 'Writing rule: no em or en dashes, and no spaced hyphen as a dash. Use a colon, a comma or a new sentence.'
    }

    [string[]]$issues.ToArray()
}

Export-ModuleMember -Function * -Variable CodePaths
