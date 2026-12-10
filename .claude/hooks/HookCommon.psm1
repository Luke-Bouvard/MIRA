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

Export-ModuleMember -Function * -Variable CodePaths
