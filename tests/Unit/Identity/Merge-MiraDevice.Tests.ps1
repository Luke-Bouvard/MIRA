# Tests of the merge of partial devices (plan section 5.4).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:lastSeen = '2026-12-30T10:15:00.0000000Z'

    function Get-TestPartial {
        # One partial device as a provider builds it. Mac and Ip become aliases as well as addresses.
        # Chassis is an alias such as chassis:7:eth0, or the MAC address of a chassis id of subtype 4.
        param(
            [string] $Source,
            [string[]] $Ip = @(),
            [string[]] $Mac = @(),
            [string] $BaseMac,
            [string] $Chassis,
            [hashtable] $Detail = @{}
        )
        [hashtable] $parameters = @{
            Source     = $Source
            IpAddress  = $Ip
            MacAddress = @($Mac; if ($BaseMac) { $BaseMac })
            Alias      = @(
                if ($Chassis -match '\Achassis:') { $Chassis } elseif ($Chassis) { "mac:$Chassis" }
                if ($BaseMac) { "basemac:$BaseMac" }
                foreach ($item in $Mac) { "mac:$item" }
                foreach ($item in $Ip) { "ip:$item" }
            )
        }
        if ($Ip.Count -gt 0) { $parameters['PrimaryIp'] = $Ip[0] }
        if ($Chassis -match '\Achassis:(\d+):(.+)\z') {
            $parameters['ChassisIdSubtype'] = [int]$Matches[1]
            $parameters['ChassisId'] = $Matches[2]
        } elseif ($Chassis) {
            $parameters['ChassisIdSubtype'] = 4
            $parameters['ChassisId'] = $Chassis
        }
        if ($Source -eq 'Icmp') { $parameters['IcmpReachable'] = $true }
        if ($Source -eq 'Snmp') {
            $parameters['SnmpReachable'] = $true
            $parameters['SnmpVersion'] = 'V2c'
        }
        foreach ($key in $Detail.Keys) { $parameters[$key] = $Detail[$key] }
        InModuleScope $MiraModuleName -Parameters @{ Parameters = $parameters } { param([hashtable] $Parameters) New-MiraDevice @Parameters }
    }

    function Get-TestInterface {
        param([int] $IfIndex, [string] $MacAddress)
        InModuleScope $MiraModuleName -Parameters @{ IfIndex = $IfIndex; MacAddress = $MacAddress } {
            param([int] $IfIndex, [string] $MacAddress)
            New-MiraInterface -IfIndex $IfIndex -MacAddress $MacAddress
        }
    }

    function Get-TestNeighbor {
        param([int] $LocalPortNum, [string] $SysName)
        [pscustomobject]@{ LocalPortNum = $LocalPortNum; SysName = $SysName }
    }

    function Invoke-TestMerge {
        param([object[]] $Partial, [string] $LastSeen = $lastSeen)
        InModuleScope $MiraModuleName -Parameters @{ Partial = $Partial; LastSeen = $LastSeen } {
            param([object[]] $Partial, [string] $LastSeen)
            Merge-MiraDevice -Partial $Partial -LastSeen $LastSeen
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Merge-MiraDevice' {
    BeforeEach {
        Mock Write-MiraLog -ModuleName $MiraModuleName
    }

    Context 'Strong aliases' {
        It 'merges a router that answers on two addresses' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1', '198.18.10.1' -Mac '00a0c9000101', '00a0c9000102'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.10.1', '198.18.1.1' -Mac '00a0c9000102', '00a0c9000101'
                ))

            $result.Count | Should-Be 1
            $result[0].Id | Should-Be 'mac:00a0c9000101'
            Assert-MiraTestSequence -Actual $result[0].IpAddresses -Expected @('198.18.1.1', '198.18.10.1')
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -like 'IDENTITY_*_CONFLICT' } -Times 0 -Exactly
        }

        It 'merges the chassis MAC address of one result with the equal base MAC address of another' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -BaseMac '00a0c9000200'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.3' -Chassis '00a0c9000200'
                    Get-TestPartial -Source 'Arp' -Ip '198.18.1.4' -Mac '00a0c9000200'
                ))

            $result.Count | Should-Be 1
            $result[0].Id | Should-Be 'mac:00a0c9000200'
        }

        It 'merges results that only a third one connects' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Arp' -Ip '198.18.1.1' -Mac '00a0c9000001'
                    Get-TestPartial -Source 'Arp' -Ip '198.18.1.2' -Mac '00a0c9000002'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.3' -Mac '00a0c9000001', '00a0c9000002'
                ))

            $result.Count | Should-Be 1
            Assert-MiraTestSequence -Actual $result[0].Sources -Expected @('Arp', 'Snmp')
        }

        It 'keeps two routers of a VRRP group apart, and gives the virtual address to the one that lists it' {
            [object[]] $interfaces = @(Get-TestInterface -IfIndex 1 -MacAddress '00005e00010a')
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2', '198.18.1.1' -Mac '00a0c9000001' -Detail @{ Interface = $interfaces }
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.3' -Mac '00a0c9000002' -Detail @{ Interface = $interfaces }
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.1.1'
                    Get-TestPartial -Source 'RouterArp' -Ip '198.18.1.1'
                ))

            Assert-MiraTestSequence -Actual $result.Id -Expected @('mac:00a0c9000001', 'mac:00a0c9000002')
            Assert-MiraTestSequence -Actual $result[0].Sources -Expected @('Icmp', 'RouterArp', 'Snmp')
            Assert-MiraTestSequence -Actual $result[1].Sources -Expected @('Snmp')
        }
    }

    Context 'Chassis ids that are only a name' {
        It 'keeps two devices with the chassis id eth0 apart and warns once' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1' -Mac '00a0c9000001' -Chassis 'chassis:7:eth0'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -Mac '00a0c9000002' -Chassis 'chassis:7:eth0'
                ))

            Assert-MiraTestSequence -Actual $result.Id -Expected @('mac:00a0c9000001', 'mac:00a0c9000002')
            # The topology must see that the id belongs to both.
            foreach ($device in $result) { 'chassis:7:eth0' -cin $device.Aliases | Should-BeTrue }
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'IDENTITY_CHASSIS_CONFLICT' } -Times 1 -Exactly
        }

        It 'merges one device with that id on two addresses, <Name>' -ForEach @(
            @{ Name = 'with MAC addresses'; Mac = @('00a0c9000001'); Id = 'mac:00a0c9000001' }
            @{ Name = 'without MAC addresses'; Mac = @(); Id = 'chassis:7:eth0' }
        ) {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1', '198.18.1.2' -Mac $Mac -Chassis 'chassis:7:eth0'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2', '198.18.1.1' -Mac $Mac -Chassis 'chassis:7:eth0'
                ))

            $result.Count | Should-Be 1
            $result[0].Id | Should-Be $Id
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -like 'IDENTITY_*_CONFLICT' } -Times 0 -Exactly
        }

        It 'merges on a unique name when nothing contradicts it' {
            # They share only an address outside the scope, which is no alias.
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1' -Mac '00a0c9000001' -Chassis 'chassis:7:core-1' -Detail @{ IpAddress = '10.9.9.9', '198.18.1.1' }
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -Chassis 'chassis:7:core-1' -Detail @{ IpAddress = '10.9.9.9', '198.18.1.2' }
                ))

            $result.Count | Should-Be 1
            $result[0].Id | Should-Be 'mac:00a0c9000001'
        }

        It 'treats ids that differ only in <Name> as different' -ForEach @(
            @{ Name = 'upper and lower case'; Other = 'chassis:7:ETH0' }
            # The comparison operators of PowerShell ignore this character.
            @{ Name = 'an invisible character'; Other = "chassis:7:eth0$([char]0x200B)" }
        ) {
            # They share an address outside the scope, so an equal id would merge them.
            [hashtable] $evidence = @{ IpAddress = '10.9.9.9' }
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1' -Chassis 'chassis:7:eth0' -Detail $evidence
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -Chassis $Other -Detail $evidence
                ))

            $result.Count | Should-Be 2
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -like 'IDENTITY_*_CONFLICT' } -Times 0 -Exactly
        }

        It 'merges nothing on an id of different devices, also not two results that fit together' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1' -Mac '00a0c9000001' -Chassis 'chassis:7:eth0' -Detail @{ IpAddress = '10.9.9.9', '198.18.1.1' }
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -Chassis 'chassis:7:eth0' -Detail @{ IpAddress = '10.9.9.9', '198.18.1.2' }
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.3' -Mac '00a0c9000003' -Chassis 'chassis:7:eth0'
                ))

            # The one without a MAC address does not get the shared name as its Id.
            Assert-MiraTestSequence -Actual $result.Id -Expected @('ip:198.18.1.2', 'mac:00a0c9000001', 'mac:00a0c9000003')
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'IDENTITY_CHASSIS_CONFLICT' } -Times 1 -Exactly
        }

        It 'does not count the id of different devices as a strong alias in the IP rule' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1' -Chassis 'chassis:7:eth0'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -Chassis 'chassis:7:eth0'
                    Get-TestPartial -Source 'Arp' -Ip '198.18.1.1' -Mac '00a0c9000001'
                ))

            Assert-MiraTestSequence -Actual $result.Id -Expected @('ip:198.18.1.2', 'mac:00a0c9000001')
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'IDENTITY_IP_CONFLICT' } -Times 0 -Exactly
        }
    }

    Context 'The IP rule' {
        It 'merges a host seen by ping and in the ARP table of a router, and takes the MAC address' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.5' -Detail @{ RoundTripMs = 2 }
                    Get-TestPartial -Source 'RouterArp' -Ip '198.18.10.5' -Mac '00a0c9123456'
                ))

            $result.Count | Should-Be 1
            $result[0].Id | Should-Be 'mac:00a0c9123456'
            Assert-MiraTestSequence -Actual $result[0].MacAddresses -Expected @('00a0c9123456')
            Assert-MiraTestSequence -Actual $result[0].Sources -Expected @('Icmp', 'RouterArp')
            $result[0].Reachability.Icmp | Should-BeTrue
            $result[0].Reachability.RoundTripMs | Should-Be 2
        }

        It 'does not merge two devices with different MAC addresses that claim one address, and warns once' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Arp' -Ip '198.18.10.5' -Mac '00a0c9000001'
                    Get-TestPartial -Source 'RouterArp' -Ip '198.18.10.5' -Mac '00a0c9000002'
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.5'
                ))

            # Neither owns the address, so the ping result stays on its own.
            Assert-MiraTestSequence -Actual $result.Id -Expected @('ip:198.18.10.5', 'mac:00a0c9000001', 'mac:00a0c9000002')
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter {
                $EventCode -eq 'IDENTITY_IP_CONFLICT' -and $Target -eq '198.18.10.5' -and $ArgumentList[1] -eq 2 -and
                $ArgumentList[2] -ceq 'mac:00a0c9000001, mac:00a0c9000002'
            } -Times 1 -Exactly
        }

        It 'gives a ping result to the device that lists the address as its own, and still warns' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Arp' -Ip '198.18.10.5' -Mac '00a0c9000001'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.10.1', '198.18.10.5' -Mac '00a0c9000002'
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.5'
                ))

            Assert-MiraTestSequence -Actual $result.Id -Expected @('mac:00a0c9000001', 'mac:00a0c9000002')
            Assert-MiraTestSequence -Actual $result[1].Sources -Expected @('Icmp', 'Snmp')
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'IDENTITY_IP_CONFLICT' } -Times 1 -Exactly
        }

        It 'keeps a ping result apart when two devices list the address as their own' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.10.2', '198.18.10.1' -Mac '00a0c9000001'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.10.3', '198.18.10.1' -Mac '00a0c9000002'
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.1'
                ))

            Assert-MiraTestSequence -Actual $result.Id -Expected @('ip:198.18.10.1', 'mac:00a0c9000001', 'mac:00a0c9000002')
        }

        It 'merges results without strong aliases that share an address, also next to a conflict' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.5'
                    Get-TestPartial -Source 'RouterArp' -Ip '198.18.10.5'
                    Get-TestPartial -Source 'Arp' -Ip '198.18.10.5' -Mac '00a0c9000001'
                    Get-TestPartial -Source 'RouterArp' -Ip '198.18.10.5' -Mac '00a0c9000002'
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.6'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.10.6', '198.18.10.7'
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.7'
                ))

            Assert-MiraTestSequence -Actual $result.Id -Expected @('ip:198.18.10.5', 'ip:198.18.10.6', 'mac:00a0c9000001', 'mac:00a0c9000002')
            Assert-MiraTestSequence -Actual $result[0].Sources -Expected @('Icmp', 'RouterArp')
            Assert-MiraTestSequence -Actual $result[1].IpAddresses -Expected @('198.18.10.6', '198.18.10.7')
        }

        It 'never joins two devices with strong aliases through a result without them' {
            # The address with the lowest number decides, not the order of the input.
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.10.10', '198.18.10.9'
                    Get-TestPartial -Source 'Arp' -Ip '198.18.10.10' -Mac '00a0c9000001'
                    Get-TestPartial -Source 'Arp' -Ip '198.18.10.9' -Mac '00a0c9000002'
                ))

            Assert-MiraTestSequence -Actual $result.Id -Expected @('mac:00a0c9000001', 'mac:00a0c9000002')
            Assert-MiraTestSequence -Actual $result[1].Sources -Expected @('Arp', 'Snmp')
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'IDENTITY_IP_CONFLICT' -and $Target -eq '198.18.10.10' } -Times 1 -Exactly
        }

        It 'works out the Id of a device once for all warnings, however many addresses it shares' {
            # A hostile device can claim every address in scope and list 100 000 MAC addresses. Reading
            # them again for each address would hold up the scan for hours.
            [string[]] $addresses = @('198.18.10.1', '198.18.10.2', '198.18.10.3')
            Mock Resolve-MiraPrimaryId -ModuleName $MiraModuleName { "mac:$($Partial[0].MacAddresses[0])" }

            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip $addresses -Mac '00a0c9000001'
                    Get-TestPartial -Source 'Snmp' -Ip $addresses -Mac '00a0c9000002'
                ))

            $result.Count | Should-Be 2
            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'IDENTITY_IP_CONFLICT' } -Times 3 -Exactly
            # Per device: once for the warnings and once for the result.
            Should -Invoke Resolve-MiraPrimaryId -ModuleName $MiraModuleName -Times 4 -Exactly
        }
    }

    Context 'Primary id' {
        It 'takes <Expected> from <Name>' -ForEach @(
            @{ Name = 'a chassis MAC address over all others'; Expected = 'mac:00a0c90000ff'; Partial = @(@{ Source = 'Snmp'; Ip = '198.18.1.1'; Chassis = '00a0c90000ff'; BaseMac = '00a0c9000002'; Mac = '00a0c9000001' }) }
            @{ Name = 'the base address over the interfaces'; Expected = 'basemac:00a0c9000002'; Partial = @(@{ Source = 'Snmp'; Ip = '198.18.1.1'; BaseMac = '00a0c9000002'; Mac = '00a0c9000001' }) }
            @{ Name = 'the lowest of its interfaces'; Expected = 'mac:00a0c9000003'; Partial = @(@{ Source = 'Snmp'; Ip = '198.18.1.1'; Mac = '00a0c9000004', '00a0c9000003' }) }
            @{ Name = 'a name over an address'; Expected = 'chassis:7:sw'; Partial = @(@{ Source = 'Snmp'; Ip = '198.18.1.1'; Chassis = 'chassis:7:sw' }) }
            @{ Name = 'the lowest address by number'; Expected = 'ip:198.18.1.9'; Partial = @(@{ Source = 'Snmp'; Ip = '198.18.1.10', '198.18.1.9' }) }
        ) {
            [object[]] $result = @(Invoke-TestMerge -Partial @(foreach ($item in $Partial) { Get-TestPartial @item }))

            Assert-MiraTestSequence -Actual @($result.Id) -Expected @($Expected)
        }

        It 'prefers <Name>, whatever the order of the results' -ForEach @(
            @{ Name = 'a higher interface address to a lower one from an ARP table'; Expected = 'mac:00a0c9000004'; Partial = @(@{ Source = 'Snmp'; Ip = '198.18.1.1'; Mac = '00a0c9000004' }, @{ Source = 'Arp'; Ip = '198.18.1.1'; Mac = '00a0c9000003' }) }
            @{ Name = 'an address from an ARP table to a name'; Expected = 'mac:00a0c9000001'; Partial = @(@{ Source = 'Snmp'; Ip = '198.18.1.1'; Chassis = 'chassis:7:sw' }, @{ Source = 'Arp'; Ip = '198.18.1.1'; Mac = '00a0c9000001' }) }
        ) {
            # Directly, because the merge rarely joins two such results.
            [object[]] $partials = @(foreach ($item in $Partial) { Get-TestPartial @item })
            [object[]] $reversed = @($partials[1], $partials[0])
            foreach ($list in @($partials, $reversed)) {
                InModuleScope $MiraModuleName -Parameters @{ List = $list } {
                    param([object[]] $List)
                    Resolve-MiraPrimaryId -Partial $List -SharedChassis ([System.Collections.Generic.HashSet[string]]::new())
                } | Should-Be $Expected
            }
        }

        It 'does not take a shared MAC address as chassis id' {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1' -Mac '00a0c9000001' -Detail @{ ChassisId = '00005e00010a'; ChassisIdSubtype = 4 }
                ))

            $result[0].Id | Should-Be 'mac:00a0c9000001'
            $result[0].ChassisId | Should-Be '00005e00010a'
        }
    }

    Context 'Properties' {
        It 'keeps every detail of a router with one full result and one with only its identity' {
            [hashtable] $full = @{
                Name = 'rtr-1'; Description = 'Lab Router'; SysObjectId = '1.3.6.1.4.1.32473.1.1'; Model = 'LR-100'; SerialNumber = 'LAB1'
                Location = 'Rack 1'; Contact = 'lab@example.invalid'; UptimeSeconds = 500; Role = 'Router'; Capability = 'Router', 'Bridge'
                VendorProfile = 'generic'; Subnet = '198.18.10.0/24', '198.18.2.0/24'; EventCode = 'SNMP_WALK_PARTIAL'
                Interface = @((Get-TestInterface -IfIndex 10 -MacAddress '00a0c9000102'), (Get-TestInterface -IfIndex 2 -MacAddress '00a0c9000101'))
                LldpNeighbor = @((Get-TestNeighbor -LocalPortNum 10 -SysName 'a'), (Get-TestNeighbor -LocalPortNum 9 -SysName 'b'))
            }
            [hashtable] $identity = @{ Name = 'rtr-1'; Description = 'Lab Router'; UptimeSeconds = 501; Role = 'Unknown'; EventCode = 'SNMP_DECODE_ERROR' }
            [hashtable] $shared = @{ Source = 'Snmp'; Mac = '00a0c9000102', '00a0c9000101'; Chassis = '00a0c9000101' }

            # The full result is on the higher address, so it does not win only by its address.
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial @shared -Ip '198.18.2.1', '198.18.10.1' -Detail $identity
                    Get-TestPartial @shared -Ip '198.18.10.1', '198.18.2.1' -Detail $full
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.10.1' -Detail @{ RoundTripMs = 7 }
                ))

            $result.Count | Should-Be 1
            $device = $result[0]
            foreach ($name in @('Name', 'Description', 'SysObjectId', 'Model', 'SerialNumber', 'Location', 'Contact', 'UptimeSeconds', 'Role', 'VendorProfile')) {
                $device.$name | Should-Be $full[$name] -Because $name
            }
            $device.DisplayName | Should-Be 'rtr-1'
            $device.ChassisId | Should-Be '00a0c9000101'
            $device.ChassisIdSubtype | Should-Be 4
            $device.PrimaryIp | Should-Be '198.18.2.1'
            Assert-MiraTestSequence -Actual $device.Interfaces.IfIndex -Expected @(2, 10)
            Assert-MiraTestSequence -Actual $device.LldpNeighbors.SysName -Expected @('b', 'a')
            Assert-MiraTestSequence -Actual $device.IpAddresses -Expected @('198.18.2.1', '198.18.10.1')
            Assert-MiraTestSequence -Actual $device.Subnets -Expected @('198.18.2.0/24', '198.18.10.0/24')
            Assert-MiraTestSequence -Actual $device.MacAddresses -Expected @('00a0c9000101', '00a0c9000102')
            Assert-MiraTestSequence -Actual $device.Capabilities -Expected @('Bridge', 'Router')
            Assert-MiraTestSequence -Actual $device.Errors -Expected @('SNMP_DECODE_ERROR', 'SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual $device.Aliases -Expected @('ip:198.18.10.1', 'ip:198.18.2.1', 'mac:00a0c9000101', 'mac:00a0c9000102')
            ConvertTo-Json -InputObject $device.Reachability -Compress | Should-Be '{"Icmp":true,"Snmp":true,"SnmpVersion":"V2c","RoundTripMs":7}'
        }

        It 'takes the primary address from <Name>' -ForEach @(
            @{ Name = 'SNMP over ping'; Expected = '198.18.1.3'; Source = @('Snmp', 'Icmp', 'Arp') }
            @{ Name = 'ping over ARP'; Expected = '198.18.1.2'; Source = @('Arp', 'Icmp', 'Arp') }
            @{ Name = 'the lowest address otherwise'; Expected = '198.18.1.1'; Source = @('Arp', 'RouterArp', 'Arp') }
        ) {
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source $Source[0] -Ip '198.18.1.3' -Mac '00a0c9000001'
                    Get-TestPartial -Source $Source[1] -Ip '198.18.1.2' -Mac '00a0c9000001'
                    Get-TestPartial -Source $Source[2] -Ip '198.18.1.1' -Mac '00a0c9000001'
                ))

            $result.Count | Should-Be 1
            $result[0].PrimaryIp | Should-Be $Expected
            $result[0].DisplayName | Should-Be $Expected
        }

        It 'takes a value from <Name>, also when that result has a higher address' -ForEach @(
            @{ Name = 'ARP over ping'; Expected = 'Arp'; Count = 2 }
            @{ Name = 'an SNMP agent that refused the credentials over ARP'; Expected = 'Refused'; Count = 3 }
            @{ Name = 'an SNMP agent that answered over one that refused'; Expected = 'Snmp'; Count = 4 }
        ) {
            [hashtable] $refused = @{ Name = 'Refused'; SnmpReachable = $false; SnmpVersion = '' }
            [object[]] $partials = @(
                Get-TestPartial -Source 'Icmp' -Ip '198.18.1.1' -Mac '00a0c9000001' -Detail @{ Name = 'Icmp' }
                Get-TestPartial -Source 'Arp' -Ip '198.18.1.2' -Mac '00a0c9000001' -Detail @{ Name = 'Arp' }
                Get-TestPartial -Source 'Snmp' -Ip '198.18.1.3' -Mac '00a0c9000001' -Detail $refused
                Get-TestPartial -Source 'Snmp' -Ip '198.18.1.4' -Mac '00a0c9000001' -Detail @{ Name = 'Snmp' }
            )

            [object[]] $result = @(Invoke-TestMerge -Partial $partials[0..($Count - 1)])

            $result.Count | Should-Be 1
            $result[0].Name | Should-Be $Expected
        }

        It 'takes the primary address from <Name>' -ForEach @(
            @{ Name = 'an SNMP agent that refused the credentials over ping'; Expected = '198.18.1.2'; Other = 'Icmp' }
            @{ Name = 'an SNMP agent that answered over one that refused'; Expected = '198.18.1.3'; Other = 'Snmp' }
        ) {
            [string] $otherAddress = $Other -ceq 'Snmp' ? '198.18.1.3' : '198.18.1.1'
            [object[]] $result = @(Invoke-TestMerge -Partial @(
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -Mac '00a0c9000001' -Detail @{ SnmpReachable = $false; SnmpVersion = '' }
                    Get-TestPartial -Source $Other -Ip $otherAddress -Mac '00a0c9000001'
                ))

            $result.Count | Should-Be 1
            $result[0].PrimaryIp | Should-Be $Expected
        }

        It 'gives every device the time of -LastSeen' {
            [object[]] $result = @(Invoke-TestMerge -LastSeen '2026-11-24T10:15:00Z' -Partial @(
                    Get-TestPartial -Source 'Icmp' -Ip '198.18.1.1'
                    Get-TestPartial -Source 'Arp' -Ip '198.18.1.2' -Mac '00a0c9000001'
                    Get-TestPartial -Source 'Snmp' -Ip '198.18.1.3' -Chassis 'chassis:7:sw'
                ))

            Assert-MiraTestSequence -Actual $result.LastSeen -Expected @(@('2026-11-24T10:15:00Z') * 3)
        }

        It 'returns Mira.Device objects and does not change the partial devices' {
            $partial = Get-TestPartial -Source 'Icmp' -Ip '198.18.1.1'
            [string] $before = ConvertTo-Json -InputObject $partial -Depth 6

            [object[]] $result = @(Invoke-TestMerge -Partial $partial)

            $result[0].PSTypeNames[0] | Should-Be 'Mira.Device'
            ConvertTo-Json -InputObject $partial -Depth 6 | Should-Be $before
        }
    }

    Context 'Input and log' {
        It 'returns nothing for no partial devices' {
            @(Invoke-TestMerge -Partial @()).Count | Should-Be 0
        }

        It 'logs how many results became how many devices' {
            $null = Invoke-TestMerge -Partial @(
                Get-TestPartial -Source 'Icmp' -Ip '198.18.1.1'
                Get-TestPartial -Source 'Arp' -Ip '198.18.1.1' -Mac '00a0c9000001'
                Get-TestPartial -Source 'Icmp' -Ip '198.18.1.2'
            )

            Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'IDENTITY_MERGED' -and $ArgumentList[0] -eq 3 -and $ArgumentList[1] -eq 2 } -Times 1 -Exactly
        }

        It 'refuses <Name> as the time of the scan' -ForEach @(
            @{ Name = 'empty text'; Value = '' }
            @{ Name = 'a local time'; Value = '2026-12-30T10:15:00+01:00' }
            @{ Name = 'a trailing newline'; Value = "2026-12-30T10:15:00Z`n" }
        ) {
            { Invoke-TestMerge -Partial (Get-TestPartial -Source 'Icmp' -Ip '198.18.1.1') -LastSeen $Value } | Should-Throw
        }

        It 'throws when a result has nothing that can become an Id' {
            # Only a MIRA bug gives a device of an ambiguous name without an address in scope.
            [object[]] $partials = @(
                Get-TestPartial -Source 'Snmp' -Chassis 'chassis:7:eth0' -Detail @{ IpAddress = '10.0.0.1' }
                Get-TestPartial -Source 'Snmp' -Chassis 'chassis:7:eth0' -Detail @{ IpAddress = '10.0.0.2' }
            )

            { Invoke-TestMerge -Partial $partials } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
        }
    }
}

Describe 'Merge-MiraDevice with a mixed network' {
    BeforeAll {
        [hashtable] $detail = @{ Name = 'rtr'; Interface = @(Get-TestInterface -IfIndex 1 -MacAddress '00a0c9000001'); UptimeSeconds = 10 }
        $script:network = [object[]]@(
            # A router: one full result and one with only its identity.
            Get-TestPartial -Source 'Snmp' -Ip '198.18.1.1', '198.18.10.1' -Mac '00a0c9000001' -Chassis '00a0c9000001' -Detail $detail
            Get-TestPartial -Source 'Snmp' -Ip '198.18.10.1', '198.18.1.1' -Mac '00a0c9000001' -Chassis '00a0c9000001' -Detail @{ Name = 'rtr'; UptimeSeconds = 11 }
            Get-TestPartial -Source 'Icmp' -Ip '198.18.1.1' -Detail @{ RoundTripMs = 1 }
            Get-TestPartial -Source 'Icmp' -Ip '198.18.10.1' -Detail @{ RoundTripMs = 2 }
            # Two devices with the same name, and one that the name does fit.
            Get-TestPartial -Source 'Snmp' -Ip '198.18.1.2' -Mac '00a0c9000002' -Chassis 'chassis:7:eth0'
            Get-TestPartial -Source 'Snmp' -Ip '198.18.1.3' -Chassis 'chassis:7:eth0'
            Get-TestPartial -Source 'Snmp' -Ip '198.18.1.4', '198.18.1.3' -Chassis 'chassis:7:eth0'
            # An address of two devices, and a result without strong aliases on two addresses.
            Get-TestPartial -Source 'Arp' -Ip '198.18.1.5' -Mac '00a0c9000005'
            Get-TestPartial -Source 'RouterArp' -Ip '198.18.1.5' -Mac '00a0c9000006'
            Get-TestPartial -Source 'Icmp' -Ip '198.18.1.5'
            Get-TestPartial -Source 'Snmp' -Ip '198.18.1.10', '198.18.1.9'
            Get-TestPartial -Source 'Arp' -Ip '198.18.1.9' -Mac '00a0c9000009'
            Get-TestPartial -Source 'Arp' -Ip '198.18.1.10' -Mac '00a0c900000a'
            # Two results for one address with different values.
            Get-TestPartial -Source 'Snmp' -Ip '198.18.1.20' -Mac '00a0c9000020' -Detail @{ Name = 'first' }
            Get-TestPartial -Source 'Snmp' -Ip '198.18.1.20' -Mac '00a0c9000020' -Detail @{ Name = 'second' }
        )

        function Get-TestMergeText {
            # The devices as JSON and the warnings, in the order in which the merge gave them.
            param([object[]] $Partial)
            [object[]] $output = @(Invoke-TestMerge -Partial $Partial 3>&1)
            [object[]] $warnings = @($output | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] })
            [object[]] $devices = @($output | Where-Object -FilterScript { $_ -isnot [System.Management.Automation.WarningRecord] })
            [pscustomobject]@{ Json = ConvertTo-Json -InputObject $devices -Depth 6; Warning = $warnings.Message -join "`n"; Ids = $devices.Id }
        }
    }

    It 'gives byte-identical JSON and the same warnings for every order of the input' {
        $reference = Get-TestMergeText -Partial $network
        $reference.Warning.Length | Should-BeGreaterThan 0

        foreach ($seed in 1..25) {
            [object[]] $shuffled = $network.Clone()
            [System.Random]::new($seed).Shuffle[object]($shuffled)
            $result = Get-TestMergeText -Partial $shuffled

            Should-BeString -Actual $result.Json -Expected $reference.Json -CaseSensitive -Because "seed $seed"
            Should-BeString -Actual $result.Warning -Expected $reference.Warning -CaseSensitive -Because "seed $seed"
        }
    }

    It 'sorts the devices by Id and gives no Id twice' {
        [string[]] $ids = (Get-TestMergeText -Partial $network).Ids
        [string[]] $sorted = [System.Linq.Enumerable]::ToArray([System.Collections.Generic.SortedSet[string]]::new($ids, [System.StringComparer]::Ordinal))

        Assert-MiraTestSequence -Actual $ids -Expected $sorted
    }

    It 'stays fast with two results of 10 000 MAC addresses each' {
        # Comparing every address with every other would take minutes.
        [string[]] $macs = @(foreach ($number in 1..10000) { '00a0ca{0:x6}' -f $number })
        [object[]] $partials = @(foreach ($address in @('198.18.1.1', '198.18.1.2')) {
                Get-TestPartial -Source 'Snmp' -Ip $address -Mac $macs -Chassis 'chassis:7:eth0'
            })
        [System.Diagnostics.Stopwatch] $watch = [System.Diagnostics.Stopwatch]::StartNew()

        @(Invoke-TestMerge -Partial $partials).Count | Should-Be 1
        $watch.Elapsed.TotalSeconds | Should-BeLessThan 30
    }
}
