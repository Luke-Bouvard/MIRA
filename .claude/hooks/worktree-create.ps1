#Requires -Version 7.4
<#
WorktreeCreate hook. Creates the git worktree for a task worker (/run-phase) and prints its path.
Claude Code puts worktrees in .claude/worktrees/ by default, but .claude/ is read-only in the dev container,
and the guards must know where worktrees are (Get-WorkDir in HookCommon.psm1). So they go in .worktrees/.
The worktree starts detached at origin/main; the worker creates its task branch. Nothing secret is copied:
only .cache/, whose packages build.ps1 checks against their hashes again.
Any error makes the creation fail. Only the path goes to stdout.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'HookCommon.psm1') -Force
    $hook = Read-HookInput
    $projectDir = [System.IO.Path]::GetFullPath((Get-ProjectDir -HookInput $hook))
    $name = [string](Get-HookValue -InputObject $hook -Path 'name')
    if ($name -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z') { throw "'$name' is not a valid worktree name." }

    $path = [System.IO.Path]::Combine($projectDir, '.worktrees', $name)
    if (Test-Path -LiteralPath $path) { throw "$path already exists. Remove it with git worktree remove, or use another name." }
    if ($null -eq (Invoke-Git -ProjectDir $projectDir -Arguments @('check-ignore', ".worktrees/$name/x"))) {
        throw '.worktrees/ is not in .gitignore, so its files would show up in the main checkout.'
    }
    $base = Get-BaseRef -ProjectDir $projectDir
    if (-not $base) { throw 'There is no main branch to start from.' }

    # No programs from .git/config or .git/hooks: git worktree add would run a post-checkout hook.
    $noHooks = [System.IO.Path]::Combine($projectDir, '.worktrees', '.no-hooks')
    & git -c core.fsmonitor=false -c "core.hooksPath=$noHooks" -C $projectDir worktree add --detach $path $base 2>&1 |
        ForEach-Object -Process { [Console]::Error.WriteLine([string]$_) }
    if ($LASTEXITCODE -ne 0) { throw "git worktree add failed with exit code $LASTEXITCODE." }

    $cache = Join-Path -Path $projectDir -ChildPath '.cache'
    if (Test-Path -LiteralPath $cache -PathType Container) {
        Copy-Item -LiteralPath $cache -Destination (Join-Path -Path $path -ChildPath '.cache') -Recurse
    }
    [Console]::Out.WriteLine($path)
    exit 0
} catch {
    [Console]::Error.WriteLine("MIRA worktree-create hook failed: $($_.Exception.Message)")
    exit 1
}
