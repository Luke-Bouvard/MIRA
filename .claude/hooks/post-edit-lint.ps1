#Requires -Version 7.4
<#
PostToolUse hook for Edit and Write. Checks the edited file right away and feeds problems back
to Claude: parse errors, PSScriptAnalyzer Error and Warning results with the repository settings,
and the plan rules that the analyzer does not cover (plan 0.3, 2.1, 4, 7.3, 7.6).
Fails open: a problem in this hook never blocks work.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'HookCommon.psm1') -Force
    $hook = Read-HookInput
    $filePath = [string](Get-HookValue -InputObject $hook -Path 'tool_input.file_path')
    if (-not $filePath -or -not (Test-Path -LiteralPath $filePath -PathType Leaf)) { exit 0 }
    $projectDir = Get-ProjectDir -HookInput $hook
    $rel = Get-RepoRelativePath -ProjectDir $projectDir -Path $filePath
    if ($rel.StartsWith('../')) { exit 0 }

    $issues = [System.Collections.Generic.List[string]]::new()
    $text = [System.IO.File]::ReadAllText($filePath)
    $lines = $text -split '\r?\n'
    $extension = [System.IO.Path]::GetExtension($filePath).ToLowerInvariant()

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
        # Parse errors first: they make every other result meaningless.
        $tokens = $null
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$parseErrors)
        foreach ($e in @($parseErrors)) {
            if ($e) { $issues.Add("line $($e.Extent.StartLineNumber): parse error: $($e.Message)") }
        }

        if (@($parseErrors).Count -eq 0 -and (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
            $settings = Join-Path -Path $projectDir -ChildPath 'build/PSScriptAnalyzerSettings.psd1'
            $analyzerArgs = @{ Path = $filePath; Severity = @('Error', 'Warning', 'ParseError') }
            if (Test-Path -LiteralPath $settings) { $analyzerArgs.Settings = $settings }
            if ($rel -match '^(build|lab)/') { $analyzerArgs.ExcludeRule = @('PSAvoidUsingWriteHost') }
            $results = @(Invoke-ScriptAnalyzer @analyzerArgs | Where-Object { $_.Severity -in 'Error', 'Warning', 'ParseError' })
            foreach ($r in ($results | Select-Object -First 25)) {
                $issues.Add("line $($r.Line): $($r.RuleName): $($r.Message)")
            }
            if ($results.Count -gt 25) { $issues.Add("... and $($results.Count - 25) more analyzer results.") }
        }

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
                Add-LineIssue -Pattern $plainSecret -Message 'SecureString is converted to plain text only inside the SNMP worker (plan 6, 7.6). Move this into the worker or explain in the PR.'
            }
        }

        if ($rel.StartsWith('tests/')) {
            Add-LineIssue -Pattern '(?i)(?<![\w-])Assert-MockCalled(?![\w-])' -Message 'Assert-MockCalled was removed in Pester 6. Use Should -Invoke.'
            Add-LineIssue -Pattern '(?i)Run\.Parallel' -Message 'Do not use Pester Run.Parallel (plan 7.3).'
            Add-LineIssue -Pattern '(?i)\|\s*Should\s+-(Be|BeExactly|BeNullOrEmpty|BeTrue|BeFalse|BeOfType|BeGreaterThan|BeLessThan|HaveCount|Contain|Match|Throw|Not)\b' -Message 'Use the Pester 6 Should-* assertions for new tests (for example Should-Be, Should-BeEquivalent, Should-Throw). Should -Invoke stays (plan 7.3).'
            Add-LineIssue -Pattern '(?i)(\s-Skip\b(?!:\s*\(?\s*(-not\s+|!)?\$Is(Windows|Linux|MacOS)\b)|Set-ItResult\s+-Skipped|\s-Pending\b)' -Message 'A skipped or pending test hides a gap (platform skips such as -Skip:$IsWindows are fine). Fix the cause, or explain it in the PR and ask the human.'
        }
    }

    if ($rel -match '^src/Mira/Data/report/.*\.js$' -and $rel -notmatch '/vendor/') {
        Add-LineIssue -Pattern '(innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\s*\(|new\s+Function\b|setTimeout\s*\(\s*["''])' -Message 'Forbidden in report.js: build DOM nodes and set textContent instead (plan 6, 7.6).' -CaseSensitive
    }

    if ($extension -eq '.md') {
        Add-LineIssue -Pattern '[\u2014\u2013]|\S\s-\s\S' -Message 'Writing rule: no em or en dashes, and no spaced hyphen as a dash. Use a colon, a comma or a new sentence.'
    }

    if ($issues.Count -gt 0) {
        $shown = @($issues | Select-Object -First 30)
        $more = if ($issues.Count -gt 30) { "`n... and $($issues.Count - 30) more, not shown. They appear after you fix these and save the file again." } else { '' }
        Write-BlockDecision -Reason ("Post-edit checks for ${rel}:`n" + ($shown -join "`n") + $more + "`nFix these before moving on.")
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("MIRA post-edit-lint hook error (ignored): $($_.Exception.Message)")
    exit 0
}
