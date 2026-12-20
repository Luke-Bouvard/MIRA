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

Describe 'Assert-MiraSnmpPassword' {
    It 'accepts a password of <Length> characters' -ForEach @(
        @{ Length = 8 }
        @{ Length = 64 }
    ) {
        $secure = ConvertTo-MiraTestSecureString -Text ('x' * $Length)

        $result = InModuleScope $MiraModuleName -Parameters @{ Secure = $secure } { param($Secure) Assert-MiraSnmpPassword -Value $Secure }

        Should-HaveType -Actual $result -Expected ([bool])
        $result | Should-BeTrue
    }

    It 'rejects a password of <Length> characters and names the minimum' -ForEach @(
        @{ Length = 0 }
        @{ Length = 1 }
        @{ Length = 7 }
    ) {
        $secure = ConvertTo-MiraTestSecureString -Text ('x' * $Length)

        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Secure = $secure } { param($Secure) Assert-MiraSnmpPassword -Value $Secure }
        }

        $message | Should-BeLikeString '*at least 8 characters*'
    }
}

Describe 'Assert-MiraSnmpCommunity' {
    It 'accepts a community of one character' {
        $secure = ConvertTo-MiraTestSecureString -Text 'x'

        $result = InModuleScope $MiraModuleName -Parameters @{ Secure = $secure } { param($Secure) Assert-MiraSnmpCommunity -Value $Secure }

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
