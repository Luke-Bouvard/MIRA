BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Assert-MiraSnmpCommunity' {
    It 'accepts a community of one character' {
        $secure = ConvertTo-MiraTestSecureString -Text 'x'

        $result = InModuleScope $MiraModuleName -Parameters @{ Secure = $secure } { param($Secure) Assert-MiraSnmpCommunity -Value $Secure }

        Should-HaveType -Actual $result -Expected ([bool])
        $result | Should-BeTrue
    }

    It 'rejects an empty community' {
        $secure = ConvertTo-MiraTestSecureString -Text ''

        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Secure = $secure } { param($Secure) Assert-MiraSnmpCommunity -Value $Secure }
        }

        $message | Should-BeLikeString '*community is empty*'
    }
}
