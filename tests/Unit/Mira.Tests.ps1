BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    Import-MiraTestModule
    $script:sourcePath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName"
    $script:manifestData = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $sourcePath -ChildPath "$MiraModuleName.psd1")
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Source module in src/' {
    It 'is loaded from src/ through the development loader' {
        $module = Get-Module -Name $MiraModuleName
        @($module).Count | Should-Be 1
        [System.IO.Path]::GetFullPath($module.ModuleBase) | Should-Be ([System.IO.Path]::GetFullPath($sourcePath))
        [System.IO.Path]::GetFileName($module.Path) | Should-Be "$MiraModuleName.psm1"
    }

    It 'exports exactly the functions listed in the manifest' {
        $exported = @((Get-Module -Name $MiraModuleName).ExportedFunctions.Keys | Sort-Object)
        $expected = @($manifestData.FunctionsToExport | Sort-Object)
        ($exported -join ',') | Should-Be ($expected -join ',')
    }

    It 'runs Initialize-MiraModule, which loads the event catalog and the strings' {
        $loaded = InModuleScope $MiraModuleName { @{ Catalog = $script:MiraEventCatalog; Strings = $script:MiraStrings } }

        $loaded.Catalog['CONFIG_INVALID'] | Should-Be 'Error'
        $loaded.Strings['CONFIG_INVALID']['Remediation'] | Should-BeLikeString '*setting*'
    }
}
