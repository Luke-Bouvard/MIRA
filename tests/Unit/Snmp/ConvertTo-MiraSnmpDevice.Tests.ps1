# Tests of the step that turns the varbinds of one device into its partial device (plan sections 5.3,
# 5.4 and 5.6), with the fixtures of tests/Fixtures/snmp. No test uses the network (plan section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Builds the device with the given varbinds, by default at 198.18.1.11 with a scope of 198.18.1.0/24
    # and 198.18.10.0/27. Returns the result, with what the function logs in the property Log.
    function Get-TestSnmpDevice {
        param(
            [object[]] $Varbind = @(),
            [string] $SnmpVersion = 'V2c',
            [string[]] $EventCode = @(),
            [switch] $NoProfile,
            [switch] $IdentityOnly,
            [string] $Address = '198.18.1.11',
            [string[]] $Subnet = @('198.18.1.0/24', '198.18.10.0/27')
        )
        [hashtable] $arguments = @{
            Varbind      = $Varbind
            SnmpVersion  = $SnmpVersion
            EventCode    = $EventCode
            NoProfile    = [bool]$NoProfile
            IdentityOnly = [bool]$IdentityOnly
            Address      = $Address
            Subnet       = $Subnet
        }
        InModuleScope $MiraModuleName -Parameters $arguments {
            param([object[]] $Varbind, [string] $SnmpVersion, [string[]] $EventCode, [bool] $NoProfile, [bool] $IdentityOnly, [string] $Address, [string[]] $Subnet)

            $script:TestLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:TestLog.Add([hashtable]$PesterBoundParameters) }
            [hashtable] $parameters = @{
                Address       = $Address
                SnmpVersion   = $SnmpVersion
                Varbind       = $Varbind
                EventCode     = $EventCode
                VendorProfile = $NoProfile ? $null : (Select-MiraVendorProfile -SysObjectId $null)
                Scope         = Resolve-MiraScope -Subnet $Subnet -MaxAddressCount 2048
            }
            $result = ConvertTo-MiraSnmpDevice @parameters -IdentityOnly:$IdentityOnly
            $result | Add-Member -NotePropertyName 'Log' -NotePropertyValue $script:TestLog.ToArray() -PassThru
        }
    }

    # One varbind of an address in ipAddrTable, with its netmask.
    function Get-TestIpAddress {
        param([string] $Address, [string] $Netmask = '255.255.255.0')
        New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.20.1.1.$Address" -Type 'IPAddress' -Text $Address
        New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.20.1.3.$Address" -Type 'IPAddress' -Text $Netmask
    }

    function Get-TestChassisId {
        param([int] $Subtype, [string] $Hex)
        if ($Subtype) { New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.1.0' -Type 'Integer32' -Text $Subtype }
        New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.2.0' -Hex $Hex
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertTo-MiraSnmpDevice with a switch' {
    BeforeAll {
        $script:result = Get-TestSnmpDevice -Varbind ((Get-MiraTestSnmpFixture -Name 'switch') + (Get-MiraTestSnmpFixture -Name 'lldp'))
        $script:device = $script:result.Device
    }

    It 'fills the properties of the device from every parser' {
        $device.Name | Should-Be 'core1'
        $device.PrimaryIp | Should-Be '198.18.1.11'
        $device.ChassisId | Should-Be '00005e005300'
        $device.ChassisIdSubtype | Should-Be 4
        $device.SysObjectId | Should-Be '1.3.6.1.4.1.32473.1.1'
        $device.Description | Should-Be 'Example Switch Software, Version 1.0'
        $device.Model | Should-Be 'EX-48P'
        $device.SerialNumber | Should-Be 'EXAMPLE0001'
        $device.Location | Should-Be "Z$([char]0xFC)rich, rack 1"
        $device.Contact | Should-Be 'lab@example.invalid'
        $device.UptimeSeconds | Should-Be 1234
        $device.Role | Should-Be 'Router'
        $device.VendorProfile | Should-Be 'generic'
        @($device.Interfaces).Count | Should-Be 3
        @($device.LldpNeighbors).Count | Should-Be 4
        Assert-MiraTestSequence -Actual $device.Capabilities -Expected @('Bridge', 'Router')
        Assert-MiraTestSequence -Actual $device.Sources -Expected @('Snmp')
        Assert-MiraTestSequence -Actual $device.Errors -Expected @()
        $device.Reachability.Snmp | Should-BeTrue
        $device.Reachability.SnmpVersion | Should-Be 'V2c'
        $device.LastSeen | Should-BeNull
    }

    It 'leaves out the interfaces with -IdentityOnly, because they have only a MAC address then, and keeps every alias' {
        $identity = (Get-TestSnmpDevice -Varbind ((Get-MiraTestSnmpFixture -Name 'switch') + (Get-MiraTestSnmpFixture -Name 'lldp')) -IdentityOnly).Device

        Assert-MiraTestSequence -Actual $identity.Interfaces -Expected @()
        Assert-MiraTestSequence -Actual $identity.Aliases -Expected $device.Aliases
        Assert-MiraTestSequence -Actual $identity.MacAddresses -Expected $device.MacAddresses
    }

    It 'lists its addresses, subnets and MAC addresses' {
        Assert-MiraTestSequence -Actual $device.IpAddresses -Expected @('198.18.1.11', '198.18.10.1')
        Assert-MiraTestSequence -Actual $device.Subnets -Expected @('198.18.1.0/24', '198.18.10.0/25')
        Assert-MiraTestSequence -Actual $device.MacAddresses -Expected @('00005e005300', '00005e005301', '00005e005302')
    }

    It 'gives typed aliases, with the chassis id of a MAC address as mac:' {
        Assert-MiraTestSequence -Actual @($device.Aliases | Sort-Object) -Expected @(
            'basemac:00005e005300', 'ip:198.18.1.11', 'ip:198.18.10.1', 'mac:00005e005300', 'mac:00005e005301', 'mac:00005e005302'
        )
    }

    It 'returns no neighbors and logs nothing' {
        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        $result.Log.Count | Should-Be 0
    }
}

Describe 'ConvertTo-MiraSnmpDevice with a recording from the lab' {
    # The values are those of lab/topologies/small.json. HostCount is what the ARP table lists.
    It 'reads the <Kind> of lab-<Name>.json in full' -ForEach @(
        @{
            Name = 'rtr-1'; Kind = 'router'; Address = '198.18.1.1'; Model = 'LR-100'; SerialNumber = 'LAB000001'; Role = 'Router'
            ChassisId = '00a0c9000100'; InterfaceCount = 6; Neighbor = @('core-1'); HostCount = 55
            Subnet = @('198.18.1.0/24', '198.18.10.0/24', '198.18.11.0/24', '198.18.12.0/24', '198.18.20.0/24')
        }
        @{
            Name = 'core-1'; Kind = 'switch'; Address = '198.18.1.2'; Model = 'LS-900'; SerialNumber = 'LAB000002'; Role = 'Switch'
            ChassisId = '00a0c9000200'; InterfaceCount = 9; Neighbor = @('dist-1', 'dist-2', 'rtr-1', 'srv-1', 'srv-2', 'srv-3'); HostCount = 0
            Subnet = @('198.18.1.0/24')
        }
        @{
            Name = 'srv-1'; Kind = 'Linux server'; Address = '198.18.20.11'; Model = $null; SerialNumber = $null; Role = 'Host'
            ChassisId = '00a0c9001100'; InterfaceCount = 3; Neighbor = @('core-1'); HostCount = 0
            Subnet = @('198.18.20.0/24')
        }
        @{
            Name = 'prn-1'; Kind = 'printer'; Address = '198.18.11.50'; Model = 'LP-30'; SerialNumber = 'LAB000014'; Role = 'Host'
            ChassisId = $null; InterfaceCount = 2; Neighbor = @(); HostCount = 0
            Subnet = @('198.18.11.0/24')
        }
    ) {
        [string[]] $scope = @('198.18.1.0/24', '198.18.10.0/24', '198.18.11.0/24', '198.18.12.0/24', '198.18.20.0/24')

        $recorded = Get-TestSnmpDevice -Varbind (Get-MiraTestSnmpFixture -Name "lab-$Name") -Address $Address -Subnet $scope

        $recorded.Log.Count | Should-Be 0
        @($recorded.Neighbors).Count | Should-Be $HostCount
        $found = $recorded.Device
        Assert-MiraTestSequence -Actual $found.Errors -Expected @()
        $found.Name | Should-Be $Name
        $found.Model | Should-Be $Model
        $found.SerialNumber | Should-Be $SerialNumber
        $found.Role | Should-Be $Role
        $found.ChassisId | Should-Be $ChassisId
        $found.UptimeSeconds | Should-Be 8640000
        @($found.Interfaces).Count | Should-Be $InterfaceCount
        Assert-MiraTestSequence -Actual $found.Subnets -Expected $Subnet
        Assert-MiraTestSequence -Actual @($found.LldpNeighbors | ForEach-Object -Process { $_.SysName } | Sort-Object) -Expected $Neighbor
    }
}

Describe 'ConvertTo-MiraSnmpDevice' {
    It 'keeps every real address of the device, and gives an alias only to those in scope' {
        [object[]] $varbinds = @(
            Get-TestIpAddress -Address '198.18.10.1'
            Get-TestIpAddress -Address '198.18.50.1'
            Get-TestIpAddress -Address '127.0.0.1' -Netmask '255.0.0.0'
            Get-TestIpAddress -Address '0.0.0.0' -Netmask '0.0.0.0'
            Get-TestIpAddress -Address '224.0.0.5'
        )

        $device = (Get-TestSnmpDevice -Varbind $varbinds).Device

        Assert-MiraTestSequence -Actual $device.IpAddresses -Expected @('198.18.1.11', '198.18.10.1', '198.18.50.1')
        Assert-MiraTestSequence -Actual $device.Subnets -Expected @('198.18.10.0/24', '198.18.50.0/24')
        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('ip:198.18.1.11', 'ip:198.18.10.1')
    }

    It 'gives the contacted address no alias either when it is outside the scope' {
        [object[]] $varbinds = @(New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.6.1' -Hex '00005E005301')

        $device = (Get-TestSnmpDevice -Address '198.18.50.1' -Varbind $varbinds).Device

        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('mac:00005e005301')
    }

    It 'lists a subnet once when two addresses are in it' {
        $device = (Get-TestSnmpDevice -Varbind @(Get-TestIpAddress -Address '198.18.10.1'; Get-TestIpAddress -Address '198.18.10.2')).Device

        Assert-MiraTestSequence -Actual $device.Subnets -Expected @('198.18.10.0/24')
    }

    It 'gives an alias once when several interfaces have the same MAC address, in the order of the interfaces' {
        [object[]] $varbinds = @(
            foreach ($entry in @(@(1, '00005E005302'), @(2, '00005E005301'), @(3, '00005E005302'))) {
                New-MiraTestVarbind -Oid "1.3.6.1.2.1.2.2.1.6.$($entry[0])" -Hex $entry[1]
            }
        )

        $device = (Get-TestSnmpDevice -Varbind $varbinds).Device

        [string]::Join(' ', $device.Aliases) | Should-Be 'mac:00005e005302 mac:00005e005301 ip:198.18.1.11'
    }

    It 'leaves the MAC address that redundant routers share out of the aliases and MacAddresses, not out of the interface' {
        [object[]] $varbinds = @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.6.1' -Hex '00005E00010A'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.6.2' -Hex '00005E005301'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.17.1.1.0' -Hex '000000000000'
        )

        $device = (Get-TestSnmpDevice -Varbind $varbinds).Device

        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('mac:00005e005301', 'ip:198.18.1.11')
        Assert-MiraTestSequence -Actual $device.MacAddresses -Expected @('00005e005301')
        Assert-MiraTestSequence -Actual @($device.Interfaces.MacAddress) -Expected @('00005e00010a', '00005e005301')
    }

    It 'gives a chassis id with <Name> the alias <Alias>' -ForEach @(
        @{ Name = 'a MAC address'; Subtype = 4; Hex = '00005E005310'; Id = '00005e005310'; Alias = 'mac:00005e005310' }
        @{ Name = 'text'; Subtype = 7; Hex = '7261636B2034'; Id = 'rack 4'; Alias = 'chassis:7:rack 4' }
        @{ Name = 'a network address'; Subtype = 5; Hex = '01C6120A05'; Id = '198.18.10.5'; Alias = 'chassis:5:198.18.10.5' }
    ) {
        $device = (Get-TestSnmpDevice -Varbind (Get-TestChassisId -Subtype $Subtype -Hex $Hex)).Device

        $device.ChassisId | Should-Be $Id
        Assert-MiraTestSequence -Actual $device.Aliases -Expected @($Alias, 'ip:198.18.1.11')
    }

    It 'gives a chassis id with <Name> no alias, and still shows it' -ForEach @(
        @{ Name = 'the MAC address of a VRRP group'; Subtype = 4; Hex = '00005E00010A'; Id = '00005e00010a' }
        @{ Name = 'a MAC address of zeros'; Subtype = 4; Hex = '000000000000'; Id = '000000000000' }
        @{ Name = 'a loopback address'; Subtype = 5; Hex = '017F000001'; Id = '127.0.0.1' }
        @{ Name = 'the unspecified address'; Subtype = 5; Hex = '0100000000'; Id = '0.0.0.0' }
        @{ Name = 'an address without its family'; Subtype = 5; Hex = '7F000001'; Id = '7f000001' }
        @{ Name = 'no subtype'; Subtype = 0; Hex = '7261636B2034'; Id = 'rack 4' }
    ) {
        $device = (Get-TestSnmpDevice -Varbind (Get-TestChassisId -Subtype $Subtype -Hex $Hex)).Device

        $device.ChassisId | Should-Be $Id
        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('ip:198.18.1.11')
    }

    It 'takes the name from LLDP when the device has no sysName' {
        $device = (Get-TestSnmpDevice -Varbind (New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.3.0' -Text 'access1')).Device

        $device.Name | Should-Be 'access1'
    }

    It 'returns the hosts of a router and logs once how many are outside the scope' {
        $result = Get-TestSnmpDevice -Varbind (Get-MiraTestSnmpFixture -Name 'router-arp')

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.1', '198.18.10.5', '198.18.10.20')
        [object[]] $entries = @($result.Log | Where-Object -FilterScript { $_.EventCode -ceq 'TARGET_OUT_OF_SCOPE' })
        $entries.Count | Should-Be 1
        # 198.18.10.31 (the broadcast address of the subnet), .32, .254, 198.18.20.9 and 224.0.0.5.
        Assert-MiraTestSequence -Actual $entries[0].ArgumentList -Expected @('198.18.1.11', 5)
    }

    It 'logs values that cannot be read once per column, and puts SNMP_DECODE_ERROR in Errors' {
        [object[]] $varbinds = @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.7.0' -Type 'Integer32' -Text '200'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.8.1' -Type 'Integer32' -Text '99'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.8.2' -Type 'Integer32' -Text '99'
        )

        $result = Get-TestSnmpDevice -Varbind $varbinds

        Assert-MiraTestSequence -Actual $result.Device.Errors -Expected @('SNMP_DECODE_ERROR')
        Assert-MiraTestSequence -Actual @($result.Log.EventCode) -Expected @('SNMP_DECODE_ERROR', 'SNMP_DECODE_ERROR')
        Assert-MiraTestSequence -Actual @($result.Log | ForEach-Object { $_.ArgumentList[1] }) -Expected @('sysServices', 'ifOperStatus')
    }

    It 'keeps the codes it is given, each once and sorted' {
        $device = (Get-TestSnmpDevice -EventCode 'SNMP_WALK_PARTIAL', 'SNMP_AUTH_FAILED', 'SNMP_WALK_PARTIAL').Device

        Assert-MiraTestSequence -Actual $device.Errors -Expected @('SNMP_AUTH_FAILED', 'SNMP_WALK_PARTIAL')
    }

    It 'gives a device without a working credential only its address and errors' {
        $device = (Get-TestSnmpDevice -SnmpVersion '' -EventCode 'SNMP_AUTH_FAILED' -NoProfile).Device

        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('ip:198.18.1.11')
        Assert-MiraTestSequence -Actual $device.IpAddresses -Expected @('198.18.1.11')
        Assert-MiraTestSequence -Actual $device.Errors -Expected @('SNMP_AUTH_FAILED')
        $device.Reachability.Snmp | Should-BeFalse
        $device.Reachability.SnmpVersion | Should-BeNull
        $device.VendorProfile | Should-BeNull
        $device.Role | Should-Be 'Unknown'
    }

    Context 'With more than 4096 LLDP neighbors' {
        BeforeAll {
            $script:manyNeighbors = @(foreach ($number in 1..4100) { New-MiraTestVarbind -Oid "1.0.8802.1.1.2.1.4.1.1.9.0.1.$number" -Text "n$number" })
        }

        It 'keeps the first 4096 and says so once' {
            $result = Get-TestSnmpDevice -Varbind $manyNeighbors

            @($result.Device.LldpNeighbors).Count | Should-Be 4096
            Assert-MiraTestSequence -Actual $result.Device.Errors -Expected @('SNMP_DATA_LIMIT_EXCEEDED')
            $result.Log.Count | Should-Be 1
            $result.Log[0].EventCode | Should-Be 'SNMP_DATA_LIMIT_EXCEEDED'
            $result.Log[0].Case | Should-Be 'LldpNeighbors'
            Assert-MiraTestSequence -Actual $result.Log[0].ArgumentList -Expected @('198.18.1.11', 4096, 4)
        }

        It 'does not log the code again when the worker already did' {
            $result = Get-TestSnmpDevice -Varbind $manyNeighbors -EventCode 'SNMP_DATA_LIMIT_EXCEEDED'

            @($result.Device.LldpNeighbors).Count | Should-Be 4096
            $result.Log.Count | Should-Be 0
        }
    }
}
