# Tests of the typed aliases of a partial device (plan section 5.4): their form, their order, and every
# value that never becomes one.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Calls the function with the given parameters and returns its aliases as an array.
    function Get-TestAlias {
        param([hashtable] $Parameter)
        , [string[]]@(InModuleScope $MiraModuleName -Parameters @{ Parameter = $Parameter } {
                param([hashtable] $Parameter)
                ConvertTo-MiraIdentityAlias @Parameter
            })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertTo-MiraIdentityAlias' {
    It 'gives the chassis id, the base address, the MAC addresses and the IP addresses, in that order' {
        $aliases = Get-TestAlias -Parameter @{
            Address          = '198.18.1.11'
            IpAddress        = @('198.18.1.11', '198.18.10.1')
            MacAddress       = @('00005e005302', '00005e005301')
            BaseMacAddress   = '00005e005310'
            ChassisId        = 'rack 4'
            ChassisIdSubtype = 7
        }

        Assert-MiraTestSequence -Actual $aliases -Expected @(
            'chassis:7:rack 4', 'basemac:00005e005310', 'mac:00005e005302', 'mac:00005e005301', 'ip:198.18.1.11', 'ip:198.18.10.1'
        )
    }

    It 'gives the alias <Alias> for a chassis id with subtype <Subtype>' -ForEach @(
        @{ Subtype = 4; Id = '00005e005310'; Alias = 'mac:00005e005310' }
        @{ Subtype = 5; Id = '198.18.10.5'; Alias = 'chassis:5:198.18.10.5' }
        @{ Subtype = 5; Id = '2001:db8::5'; Alias = 'chassis:5:2001:db8::5' }
        @{ Subtype = 6; Id = 'eth0'; Alias = 'chassis:6:eth0' }
        @{ Subtype = 7; Id = 'Rack 4'; Alias = 'chassis:7:Rack 4' }
        @{ Subtype = 7; Id = '127.0.0.1'; Alias = 'chassis:7:127.0.0.1' }
    ) {
        Assert-MiraTestSequence -Actual (Get-TestAlias -Parameter @{ ChassisId = $Id; ChassisIdSubtype = $Subtype }) -Expected @($Alias)
    }

    It 'writes the MAC address <Value> as 12 lowercase characters' -ForEach @(
        @{ Value = '00-00-5E-00-53-A5' }
        @{ Value = '0:0:5e:0:53:a5' }
        @{ Value = '00005E0053A5' }
    ) {
        $aliases = Get-TestAlias -Parameter @{ MacAddress = $Value; BaseMacAddress = $Value; ChassisId = $Value; ChassisIdSubtype = 4 }

        Assert-MiraTestSequence -Actual $aliases -Expected @('mac:00005e0053a5', 'basemac:00005e0053a5')
    }

    It 'gives every alias once' {
        $aliases = Get-TestAlias -Parameter @{
            Address          = '198.18.1.11'
            IpAddress        = @('198.18.1.11', '198.18.1.11')
            MacAddress       = @('00005e005301', '00005E005301', '00:00:5e:00:53:01')
            ChassisId        = '00005e005301'
            ChassisIdSubtype = 4
        }

        Assert-MiraTestSequence -Actual $aliases -Expected @('mac:00005e005301', 'ip:198.18.1.11')
    }

    It 'gives the MAC address <Value> no alias in any place: <Name>' -ForEach @(
        @{ Name = 'all zeros'; Value = '000000000000' }
        @{ Name = 'broadcast'; Value = 'ffffffffffff' }
        @{ Name = 'the lowest multicast address'; Value = '010000000000' }
        @{ Name = 'IPv4 multicast'; Value = '01005e000005' }
        @{ Name = 'IPv6 multicast'; Value = '333300000001' }
        @{ Name = 'the highest multicast address below broadcast'; Value = 'fffffffffffe' }
        @{ Name = 'the first VRRP address for IPv4'; Value = '00005e000100' }
        @{ Name = 'the last VRRP address for IPv4'; Value = '00005e0001ff' }
        @{ Name = 'the first VRRP address for IPv6'; Value = '00005e000200' }
        @{ Name = 'the last VRRP address for IPv6'; Value = '00005e0002ff' }
        @{ Name = 'the first HSRP address'; Value = '00000c07ac00' }
        @{ Name = 'the last HSRP address'; Value = '00000c07acff' }
        @{ Name = 'the first HSRP version 2 address'; Value = '00000c9ff000' }
        @{ Name = 'the last HSRP version 2 address'; Value = '00000c9fffff' }
        @{ Name = 'the first GLBP address'; Value = '0007b4000000' }
        @{ Name = 'the last GLBP address'; Value = '0007b400ffff' }
        @{ Name = 'an address with other separators, once it is normalized'; Value = '00-00-5E-00-01-0A' }
        @{ Name = 'not a MAC address'; Value = '198.51.100.1' }
        @{ Name = 'an InfiniBand address of 20 bytes'; Value = '80000048fe800000000000000002c903000d5ff1' }
        @{ Name = 'empty text'; Value = '' }
        @{ Name = 'nothing'; Value = $null }
    ) {
        $aliases = Get-TestAlias -Parameter @{
            Address          = '198.18.10.254'
            MacAddress       = @($Value, '00005e005301')
            BaseMacAddress   = $Value
            ChassisId        = $Value
            ChassisIdSubtype = 4
        }

        Assert-MiraTestSequence -Actual $aliases -Expected @('mac:00005e005301', 'ip:198.18.10.254')
    }

    It 'keeps the MAC address <Value>: <Name>' -ForEach @(
        @{ Name = 'just below VRRP for IPv4'; Value = '00005e0000ff' }
        @{ Name = 'just above VRRP for IPv6'; Value = '00005e000300' }
        @{ Name = 'just below HSRP'; Value = '00000c07abff' }
        @{ Name = 'just above HSRP'; Value = '00000c07ad00' }
        @{ Name = 'just below HSRP version 2'; Value = '00000c9fefff' }
        @{ Name = 'just above HSRP version 2'; Value = '00000ca00000' }
        @{ Name = 'just below GLBP'; Value = '0007b3ffffff' }
        @{ Name = 'just above GLBP'; Value = '0007b4010000' }
        @{ Name = 'just above all zeros'; Value = '000000000001' }
        @{ Name = 'locally administered'; Value = '02005e005301' }
    ) {
        Assert-MiraTestSequence -Actual (Get-TestAlias -Parameter @{ MacAddress = $Value }) -Expected @("mac:$Value")
    }

    It 'gives the address <Value> no alias, as address or as chassis id: <Name>' -ForEach @(
        @{ Name = 'unspecified'; Value = '0.0.0.0' }
        @{ Name = 'the first loopback address'; Value = '127.0.0.0' }
        @{ Name = 'loopback'; Value = '127.0.0.1' }
        @{ Name = 'the last loopback address'; Value = '127.255.255.255' }
        @{ Name = 'the first multicast address'; Value = '224.0.0.0' }
        @{ Name = 'the last multicast address'; Value = '239.255.255.255' }
        @{ Name = 'broadcast'; Value = '255.255.255.255' }
        @{ Name = 'unspecified IPv6'; Value = '::' }
        @{ Name = 'loopback IPv6'; Value = '::1' }
        @{ Name = 'multicast IPv6'; Value = 'ff02::1' }
        @{ Name = 'loopback IPv4 written as IPv6'; Value = '::ffff:127.0.0.1' }
        @{ Name = 'not a readable address'; Value = '7f000001' }
    ) {
        $aliases = Get-TestAlias -Parameter @{
            Address          = '198.18.1.11'
            IpAddress        = @('198.18.1.11', $Value)
            ChassisId        = $Value
            ChassisIdSubtype = 5
        }

        Assert-MiraTestSequence -Actual $aliases -Expected @('ip:198.18.1.11')
    }

    It 'keeps the address <Value>: <Name>' -ForEach @(
        @{ Name = 'just below loopback'; Value = '126.255.255.255' }
        @{ Name = 'just above loopback'; Value = '128.0.0.0' }
        @{ Name = 'just below multicast'; Value = '223.255.255.255' }
    ) {
        $aliases = Get-TestAlias -Parameter @{ IpAddress = $Value; ChassisId = $Value; ChassisIdSubtype = 5 }

        Assert-MiraTestSequence -Actual $aliases -Expected @("chassis:5:$Value", "ip:$Value")
    }

    It 'gives a chassis id no alias without <Name>' -ForEach @(
        @{ Name = 'its subtype'; Id = 'rack 4'; Subtype = $null }
        @{ Name = 'its value'; Id = $null; Subtype = 7 }
        @{ Name = 'text in its value'; Id = ''; Subtype = 7 }
    ) {
        $aliases = Get-TestAlias -Parameter @{ Address = '198.18.1.11'; ChassisId = $Id; ChassisIdSubtype = $Subtype }

        Assert-MiraTestSequence -Actual $aliases -Expected @('ip:198.18.1.11')
    }

    It 'always gives the address that MIRA found the device on, also a loopback address in scope' {
        # A scan of 127.0.0.1 is allowed (plan section 5.12), and a device needs at least one alias.
        Assert-MiraTestSequence -Actual (Get-TestAlias -Parameter @{ Address = '127.0.0.1' }) -Expected @('ip:127.0.0.1')
    }

    It 'returns nothing when no value can identify the device' {
        (Get-TestAlias -Parameter @{ MacAddress = @(); IpAddress = @() }).Count | Should-Be 0
    }
}
