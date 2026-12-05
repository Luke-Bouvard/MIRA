Set-StrictMode -Version 3.0

# Shared helpers for every MIRA test file (plan section 7.3). Each test file imports this module in
# its BeforeAll block, so the files stay self-contained under Pester 6 discovery.

$script:RepositoryRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path

function Get-MiraTestRepositoryRoot {
    <#
    .SYNOPSIS
        Returns the absolute path of the repository root.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $script:RepositoryRoot
}

function Get-MiraTestModuleName {
    <#
    .SYNOPSIS
        Returns the module name: Mira, or PSMira when the module was renamed in P0.1.
    .DESCRIPTION
        Tests read the module name from here and never hard-code it, for example in InModuleScope.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    foreach ($name in @('Mira', 'PSMira')) {
        $manifest = Join-Path -Path $script:RepositoryRoot -ChildPath "src/$name/$name.psd1"
        if (Test-Path -LiteralPath $manifest -PathType Leaf) {
            return $name
        }
    }
    throw "No module manifest found under $(Join-Path -Path $script:RepositoryRoot -ChildPath 'src')."
}

function Import-MiraTestModule {
    <#
    .SYNOPSIS
        Imports the source module from src/ and sets $MiraModuleName in the caller's scope.
    .DESCRIPTION
        Unit and contract tests import the source module so that code coverage maps to the source
        files (plan section 7.3).
    #>
    [CmdletBinding()]
    param()

    $name = Get-MiraTestModuleName
    $manifest = Join-Path -Path $script:RepositoryRoot -ChildPath "src/$name/$name.psd1"
    Import-Module -Name $manifest -Force -Global -ErrorAction Stop
    $PSCmdlet.SessionState.PSVariable.Set('MiraModuleName', $name)
}

function Get-MiraBuiltModulePath {
    <#
    .SYNOPSIS
        Returns the folder of the built module (out/<name>), which may not exist yet.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path $script:RepositoryRoot -ChildPath "out/$(Get-MiraTestModuleName)"
}

function Import-MiraBuiltModule {
    <#
    .SYNOPSIS
        Imports the built module from out/ and sets $MiraModuleName in the caller's scope.
    .DESCRIPTION
        Only the tests in tests/Build use the built module. They fail with a clear message when the
        Build task has not run.
    #>
    [CmdletBinding()]
    param()

    $name = Get-MiraTestModuleName
    $manifest = Join-Path -Path (Get-MiraBuiltModulePath) -ChildPath "$name.psd1"
    if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) {
        throw "Built module not found at $manifest. Run ./build/build.ps1 -Task Build first."
    }
    Import-Module -Name $manifest -Force -Global -ErrorAction Stop
    $PSCmdlet.SessionState.PSVariable.Set('MiraModuleName', $name)
}

Export-ModuleMember -Function Get-MiraTestRepositoryRoot, Get-MiraTestModuleName, Import-MiraTestModule, Get-MiraBuiltModulePath, Import-MiraBuiltModule
