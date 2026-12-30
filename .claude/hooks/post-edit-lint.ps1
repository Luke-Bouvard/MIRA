#Requires -Version 7.4
<#
PostToolUse hook for Edit and Write. Checks the edited file right away and feeds problems back
to Claude: parse errors, PSScriptAnalyzer Error and Warning results with the repository settings,
and the plan rules that the analyzer does not cover (Find-PlanRuleIssue in HookCommon.psm1).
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
    $projectDir = Get-WorkDir -ProjectDir (Get-ProjectDir -HookInput $hook) -Path $filePath
    $rel = Get-RepoRelativePath -ProjectDir $projectDir -Path $filePath
    if ($rel.StartsWith('../')) { exit 0 }

    $issues = [System.Collections.Generic.List[string]]::new()
    $text = [System.IO.File]::ReadAllText($filePath)
    $extension = [System.IO.Path]::GetExtension($filePath).ToLowerInvariant()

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
    }

    # The plan rules are shared with verify.ps1, which also sees files written from the shell.
    foreach ($issue in @(Find-PlanRuleIssue -Text $text -RelativePath $rel)) { if ($issue) { $issues.Add($issue) } }

    if ($issues.Count -gt 0) {
        $shown = @($issues | Select-Object -First 30)
        $more = if ($issues.Count -gt 30) { "`n... and $($issues.Count - 30) more, not shown. They appear after you fix these and save the file again." } else { '' }
        Write-BlockDecision -Reason ("Post-edit checks for ${rel}:`n" + ($shown -join "`n") + $more + "`nIf the next edit of the same change resolves an item, make that edit first. Fix the rest before you run verify.ps1, which checks the same rules.")
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("MIRA post-edit-lint hook error (ignored): $($_.Exception.Message)")
    exit 0
}
