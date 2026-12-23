# Tests of the addresses that never identify a device (plan section 5.4).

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

Describe 'Test-MiraIdentityMacAddress' {
    It 'refuses <Value>: <Name>' -ForEach @(
        @{ Name = 'nothing'; Value = $null }
        @{ Name = 'empty text'; Value = '' }
        @{ Name = 'text that is not a normalized MAC address'; Value = '00:00:5e:00:53:01' }
        @{ Name = 'all zeros'; Value = '000000000000' }
        @{ Name = 'broadcast'; Value = 'ffffffffffff' }
        @{ Name = 'IPv4 multicast'; Value = '01005e000005' }
        @{ Name = 'IPv6 multicast'; Value = '333300000001' }
        @{ Name = 'VRRP for IPv4'; Value = '00005e00010a' }
        @{ Name = 'VRRP for IPv6'; Value = '00005e00020a' }
        @{ Name = 'HSRP'; Value = '00000c07ac01' }
        @{ Name = 'HSRP version 2'; Value = '00000c9ff123' }
        @{ Name = 'GLBP'; Value = '0007b4000102' }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Test-MiraIdentityMacAddress -Value $Value } | Should-BeFalse
    }

    It 'accepts <Value>: <Name>' -ForEach @(
        @{ Name = 'a documentation MAC address'; Value = '00005e005301' }
        @{ Name = 'next to the VRRP ranges'; Value = '00005e000301' }
        @{ Name = 'next to HSRP'; Value = '00000c07ad01' }
        @{ Name = 'next to HSRP version 2'; Value = '00000c9fe123' }
        @{ Name = 'next to GLBP'; Value = '0007b4010102' }
        @{ Name = 'locally administered'; Value = '02005e005301' }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Test-MiraIdentityMacAddress -Value $Value } | Should-BeTrue
    }
}

Describe 'Test-MiraIdentityIpAddress' {
    It 'refuses <Value>: <Name>' -ForEach @(
        @{ Name = 'nothing'; Value = $null }
        @{ Name = 'empty text'; Value = '' }
        @{ Name = 'text that is not an address'; Value = 'core1' }
        @{ Name = 'a number, which .NET reads as an address'; Value = '1' }
        @{ Name = 'unspecified'; Value = '0.0.0.0' }
        @{ Name = 'loopback'; Value = '127.0.0.1' }
        @{ Name = 'another loopback address'; Value = '127.8.9.10' }
        @{ Name = 'multicast'; Value = '224.0.0.5' }
        @{ Name = 'the last multicast address'; Value = '239.255.255.255' }
        @{ Name = 'broadcast'; Value = '255.255.255.255' }
        @{ Name = 'unspecified IPv6'; Value = '::' }
        @{ Name = 'loopback IPv6'; Value = '::1' }
        @{ Name = 'multicast IPv6'; Value = 'ff02::1' }
        @{ Name = 'loopback IPv4 written as IPv6'; Value = '::ffff:127.0.0.1' }
        @{ Name = 'multicast IPv4 written as IPv6'; Value = '::ffff:224.0.0.5' }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Test-MiraIdentityIpAddress -Value $Value } | Should-BeFalse
    }

    It 'accepts <Value>' -ForEach @(
        @{ Value = '198.18.10.5' }
        @{ Value = '223.255.255.254' }
        @{ Value = '2001:db8::5' }
        @{ Value = 'fe80::1' }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Test-MiraIdentityIpAddress -Value $Value } | Should-BeTrue
    }
}
