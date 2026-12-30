#Requires -Version 7.4
<#
PreToolUse hook for Edit, Write and NotebookEdit. Denies:
* writes outside the project, except temp folders and Claude Code's own memory and plan files,
* writes to human-owned harness files, git internals and editor settings, also through a symlink,
  and recreating the proposal in the repository,
* lowering tests/expected-test-count.txt,
* content with secrets or canary values in the wrong place.
Approval prompts for the plan, dependency files and CI are permission "ask" rules in settings.json.
Fails closed: an internal error denies the edit.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Resolve-RealPath {
    # Follows symlinks and junctions in every existing part of the path, so a link cannot hide a
    # protected target. Parts that do not exist yet are kept as they are.
    param([Parameter(Mandatory)] [string] $Path)
    $current = [System.IO.Path]::GetFullPath($Path)
    for ($round = 0; $round -lt 8; $round++) {
        $root = [System.IO.Path]::GetPathRoot($current)
        $parts = $current.Substring($root.Length).Split([char[]]@('/', '\'), [System.StringSplitOptions]::RemoveEmptyEntries)
        $resolved = $root
        $changed = $false
        foreach ($part in $parts) {
            $next = Join-Path -Path $resolved -ChildPath $part
            $item = Get-Item -LiteralPath $next -Force -ErrorAction SilentlyContinue
            if ($null -ne $item -and $item.LinkTarget) {
                $next = [System.IO.Path]::GetFullPath($item.LinkTarget, $resolved)
                $changed = $true
            }
            $resolved = $next
        }
        $current = $resolved
        if (-not $changed) { break }
    }
    $current
}

function Test-PathUnder {
    param([string] $Path, [string] $Parent)
    $comparison = if ($IsLinux) { [System.StringComparison]::Ordinal } else { [System.StringComparison]::OrdinalIgnoreCase }
    $p = $Parent.TrimEnd('/', '\')
    $Path.Equals($p, $comparison) -or $Path.StartsWith($p + '/', $comparison) -or $Path.StartsWith($p + '\', $comparison)
}

function Get-ProtectedReason {
    # Reason text when a repository-relative path is human-owned, else $null. Case-insensitive,
    # because Windows and macOS file systems are.
    param([string] $RelativePath)
    $r = $RelativePath.ToLowerInvariant()
    if ($r -eq 'docs/plan/mira_voorstel.md') {
        return 'The proposal (voorstel) is not part of this repository. The plan is the single source of truth.'
    }
    if ($r.StartsWith('.claude/') -or $r -eq '.claude' -or $r.StartsWith('.devcontainer/') -or $r -eq '.devcontainer' -or
        $r -eq 'claude.md' -or $r -eq 'docs/harness.md') {
        return "$RelativePath is a harness file owned by the human. Propose the change in the PR under 'Harness suggestions'."
    }
    if ($r.StartsWith('.git/') -or $r -eq '.git') {
        return "$RelativePath is inside .git. Git on the host runs hooks and commands from there. Use git commands instead."
    }
    if ($r.StartsWith('.vscode/') -or $r -eq '.vscode') {
        return "$RelativePath is an editor setting. VS Code on the host can run tasks from it. Propose the change in the PR under 'Harness suggestions'."
    }
    $null
}

try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'HookCommon.psm1') -Force
    $hook = Read-HookInput
    $filePath = [string](Get-HookValue -InputObject $hook -Path 'tool_input.file_path')
    if (-not $filePath) { $filePath = [string](Get-HookValue -InputObject $hook -Path 'tool_input.notebook_path') }
    if (-not $filePath) { exit 0 }
    $projectDir = Get-ProjectDir -HookInput $hook
    $full = [System.IO.Path]::GetFullPath($filePath, $projectDir)
    $real = Resolve-RealPath -Path $full
    $realProject = Resolve-RealPath -Path $projectDir
    $reasons = [System.Collections.Generic.List[string]]::new()
    $cwd = [string](Get-HookValue -InputObject $hook -Path 'cwd')
    $cwdInProject = if ($cwd) { Resolve-RealPath -Path $cwd } else { $realProject }

    # Check the path as written and the path after following links.
    foreach ($candidate in @($full, $real) | Select-Object -Unique) {
        $rel = Get-RepoRelativePath -ProjectDir $realProject -Path $candidate
        if ($rel.StartsWith('../') -or $rel -eq '..') {
            $rel = Get-RepoRelativePath -ProjectDir $projectDir -Path $candidate
        }
        if ($rel.StartsWith('../') -or $rel -eq '..') {
            # Outside the project: temp folders, and Claude Code's own memory and plan files.
            $configDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path -Path $HOME -ChildPath '.claude' }
            $allowedRoots = @(
                [System.IO.Path]::GetTempPath(),
                '/tmp',
                (Join-Path -Path $configDir -ChildPath 'projects'),
                (Join-Path -Path $configDir -ChildPath 'plans')
            )
            $inAllowed = $false
            foreach ($root in $allowedRoots) {
                if (Test-PathUnder -Path $candidate -Parent ([System.IO.Path]::GetFullPath($root))) { $inAllowed = $true }
            }
            # Settings and hooks under projects/ would still be harness: only memory and plan files.
            if ($inAllowed -and $candidate -match '(?i)[/\\](settings(\.local)?\.json|hooks[/\\])') { $inAllowed = $false }
            if (-not $inAllowed) {
                $reasons.Add("Writing outside the project is not allowed ($candidate). Use the repository or a temp folder.")
            }
        } else {
            # The same files are protected in every task worktree, so look at the path inside its checkout.
            $checkout = Get-WorkDir -ProjectDir $realProject -Path ([System.IO.Path]::GetFullPath($rel, $realProject))
            $rel = Get-RepoRelativePath -ProjectDir $checkout -Path ([System.IO.Path]::GetFullPath($rel, $realProject))
            $why = Get-ProtectedReason -RelativePath $rel
            if ($why) { $reasons.Add($why) }
            # A worker in a worktree changes only its own checkout.
            $ownDir = Get-WorkDir -ProjectDir $realProject -Path $cwdInProject
            if ($ownDir -ne $realProject -and $checkout -ne $ownDir) {
                $reasons.Add("This agent works in $ownDir. The main checkout and the worktrees of other tasks are not yours to change.")
            }
        }
    }

    $workDir = Get-WorkDir -ProjectDir $projectDir -Path $full
    $rel = Get-RepoRelativePath -ProjectDir $workDir -Path $full

    # New text written by this call.
    $tool = [string](Get-HookValue -InputObject $hook -Path 'tool_name')
    $newText = switch ($tool) {
        'Write' { [string](Get-HookValue -InputObject $hook -Path 'tool_input.content') }
        'Edit' { [string](Get-HookValue -InputObject $hook -Path 'tool_input.new_string') }
        'NotebookEdit' { [string](Get-HookValue -InputObject $hook -Path 'tool_input.new_source') }
        default { '' }
    }

    # Lowering the expected test count needs the human.
    if ($rel -eq 'tests/expected-test-count.txt') {
        if (Test-Path -LiteralPath $full) {
            $oldText = [System.IO.File]::ReadAllText($full)
            $resulting = $newText
            if ($tool -eq 'Edit') {
                $oldString = [string](Get-HookValue -InputObject $hook -Path 'tool_input.old_string')
                $resulting = if ($oldString) { $oldText.Replace($oldString, $newText) } else { $oldText }
            }
            if ($oldText -match '^\s*(\d+)' ) {
                $oldCount = [int]$Matches[1]
                if ($resulting -match '^\s*(\d+)' -and [int]$Matches[1] -lt $oldCount) {
                    $reasons.Add("Lowering the expected test count ($oldCount to $($Matches[1])) is refused here, also after approval. Explain which tests were removed and why, and ask the human to change the file themselves (plan 7.3).")
                }
            }
        }
    }

    foreach ($finding in @(Find-SecretInText -Text $newText -RelativePath $rel)) {
        if ($finding) { $reasons.Add($finding) }
    }

    if ($reasons.Count -gt 0) {
        Write-PreToolDecision -Decision deny -Reason ("MIRA harness: " + (@($reasons | Select-Object -Unique) -join ' '))
    } elseif ($workDir -ne $projectDir -and
        $rel -match '^(docs/plan/MIRA_implementation_plan\.md|build/dependencies\.psd1|build/PSScriptAnalyzerSettings\.psd1|lab/requirements\.txt|\.github/workflows/.+)$') {
        # The "ask" rules in settings.json start at the main checkout, so they do not match a file in a worktree.
        Write-PreToolDecision -Decision ask -Reason "MIRA harness: $rel needs the approval of the human, also in a task worktree."
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("MIRA guard-edit hook failed, edit denied to be safe: $($_.Exception.Message)")
    exit 2
}
