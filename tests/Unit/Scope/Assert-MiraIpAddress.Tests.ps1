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

Describe 'Assert-MiraIpAddress' {
    It 'returns $true for an IPv4 address' {
        InModuleScope $MiraModuleName { Assert-MiraIpAddress -Value '198.18.1.5' } | Should-BeTrue
    }

    It 'refuses <Reason> with an example of a valid address' -ForEach @(
        @{ Reason = 'empty text'; Value = '' }
        @{ Reason = 'three numbers, which [ipaddress] accepts'; Value = '198.18.5' }
        @{ Reason = 'a leading zero'; Value = '198.18.1.05' }
        @{ Reason = 'a subnet'; Value = '198.18.1.0/24' }
        @{ Reason = 'an IPv6 address'; Value = '2001:db8::1' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Assert-MiraIpAddress -Value $Value }
        }

        $message | Should-BeLikeString "*'$Value' is not an IPv4 address*such as*"
    }
}
