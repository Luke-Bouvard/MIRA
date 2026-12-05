BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:buildScript = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'build/build.ps1'
    $script:pinned = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'build/dependencies.psd1')).DevModules
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task Bootstrap' {
    BeforeEach {
        Mock Install-PSResource { }
        $script:depsPath = Join-Path -Path $TestDrive -ChildPath "$([guid]::NewGuid().ToString('n')).psd1"
    }

    It 'installs a missing module at the exact version from PSGallery for the current user' {
        Write-MiraTestDependencyFile -Path $depsPath -DevModules @{ 'Mira.Test.NotInstalled' = '1.0.0' }

        & $buildScript -Task Bootstrap -DependencyFile $depsPath -InformationAction Ignore

        Should -Invoke Install-PSResource -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Mira.Test.NotInstalled' -and $Version -eq '[1.0.0]' -and $Repository -eq 'PSGallery' -and
            [string]$Scope -eq 'CurrentUser' -and $TrustRepository
        }
    }

    It 'installs nothing when the pinned version is already installed' {
        Write-MiraTestDependencyFile -Path $depsPath -DevModules @{ Pester = $pinned.Pester }

        & $buildScript -Task Bootstrap -DependencyFile $depsPath -InformationAction Ignore

        Should -Invoke Install-PSResource -Times 0 -Exactly
    }
}
