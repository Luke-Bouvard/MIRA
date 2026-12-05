BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraBuiltModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:builtPath = Get-MiraBuiltModulePath
    $script:manifestData = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $builtPath -ChildPath "$MiraModuleName.psd1")
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Built module in out/' {
    It 'is loaded from the build output, not from src/' {
        $module = Get-Module -Name $MiraModuleName
        @($module).Count | Should-Be 1
        [System.IO.Path]::GetFullPath($module.ModuleBase) | Should-Be ([System.IO.Path]::GetFullPath($builtPath))
    }

    It 'exports exactly the functions listed in the manifest' {
        $exported = @((Get-Module -Name $MiraModuleName).ExportedFunctions.Keys | Sort-Object)
        $expected = @($manifestData.FunctionsToExport | Sort-Object)
        ($exported -join ',') | Should-Be ($expected -join ',')
    }

    It 'has one merged root module that starts with strict mode 3.0' {
        $rootModule = Join-Path -Path $builtPath -ChildPath "$MiraModuleName.psm1"
        $firstLine = @(Get-Content -LiteralPath $rootModule -TotalCount 1)[0]
        $firstLine | Should-Be 'Set-StrictMode -Version 3.0'
        $dotSourced = Select-String -LiteralPath $rootModule -Pattern '^\s*\.\s+\$' -Quiet
        $dotSourced | Should-BeFalse
    }

    It 'loads SharpSnmpLib through RequiredAssemblies' {
        $manifestData.RequiredAssemblies | Should-BeCollection -Expected @('lib/SharpSnmpLib.dll')
        $assembly = [System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq 'SharpSnmpLib' }
        @($assembly).Count | Should-Be 1
        ('Lextm.SharpSnmpLib.ObjectIdentifier' -as [type]) | Should-NotBeNull
    }

    It 'ships <RelativePath>' -ForEach @(
        @{ RelativePath = 'lib/SharpSnmpLib.dll' }
        @{ RelativePath = 'Data/report/vendor/vis-network.min.js' }
        @{ RelativePath = 'Data/report/vendor/vis-network.LICENSE-MIT' }
        @{ RelativePath = 'LICENSE' }
        @{ RelativePath = 'THIRD-PARTY-NOTICES.md' }
    ) {
        Test-Path -LiteralPath (Join-Path -Path $builtPath -ChildPath $RelativePath) -PathType Leaf | Should-BeTrue
    }

    It 'ships no .gitkeep placeholders' {
        $placeholders = @(Get-ChildItem -LiteralPath $builtPath -Recurse -Force -File -Filter '.gitkeep')
        $placeholders.Count | Should-Be 0
    }
}
