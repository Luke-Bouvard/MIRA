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

Describe 'New-MiraDevice' {
    It 'has every property of plan section 5.3, in that order' {
        $device = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' }

        $device.PSObject.TypeNames[0] | Should-Be 'Mira.Device'
        Assert-MiraTestSequence -Actual @($device.PSObject.Properties.Name) -Expected @(
            'Id', 'Aliases', 'DisplayName', 'Name', 'PrimaryIp', 'IpAddresses', 'Subnets', 'MacAddresses', 'ChassisId',
            'ChassisIdSubtype', 'SysObjectId', 'Description', 'Model', 'SerialNumber', 'Location', 'Contact', 'UptimeSeconds', 'Role', 'Capabilities',
            'Interfaces', 'LldpNeighbors', 'Level', 'LevelName', 'Reachability', 'VendorProfile', 'Sources', 'Errors', 'LastSeen'
        )
        Assert-MiraTestSequence -Actual @($device.Reachability.PSObject.Properties.Name) -Expected @('Icmp', 'Snmp', 'SnmpVersion', 'RoundTripMs')
    }

    It 'sets <Property> to $null when it is unknown' -ForEach @(
        foreach ($name in @('Id', 'DisplayName', 'Name', 'PrimaryIp', 'ChassisId', 'ChassisIdSubtype', 'SysObjectId', 'Description', 'Model', 'SerialNumber', 'Location', 'Contact', 'UptimeSeconds', 'Level', 'LevelName', 'VendorProfile', 'LastSeen')) {
            @{ Property = $name }
        }
    ) {
        $device = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' }

        $device.$Property | Should-BeNull
    }

    It 'sets the role to Unknown and the reachability to not reached by default' {
        $device = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Arp' }

        $device.Role | Should-Be 'Unknown'
        $device.Reachability.Icmp | Should-BeFalse
        $device.Reachability.Snmp | Should-BeFalse
        $device.Reachability.SnmpVersion | Should-BeNull
        $device.Reachability.RoundTripMs | Should-BeNull
    }

    It 'keeps <Property> an array without items, with one item and with $null' -ForEach @(
        @{ Property = 'IpAddresses'; Parameter = 'IpAddress'; Value = '198.18.10.5' }
        @{ Property = 'Subnets'; Parameter = 'Subnet'; Value = '198.18.10.0/24' }
        @{ Property = 'MacAddresses'; Parameter = 'MacAddress'; Value = '00a0c9123456' }
        @{ Property = 'Capabilities'; Parameter = 'Capability'; Value = 'Bridge' }
        @{ Property = 'Errors'; Parameter = 'EventCode'; Value = 'SNMP_TIMEOUT' }
    ) {
        $devices = InModuleScope $MiraModuleName -Parameters @{ Parameter = $Parameter; Value = $Value } {
            param($Parameter, $Value)
            $base = @{ Alias = 'ip:198.18.10.5'; Source = 'Icmp' }
            # The branch of an if statement hands over a single string, not an array (PoC 5).
            $computed = if ($true) { @($Value) }
            $one = @{ $Parameter = $computed }
            $none = @{ $Parameter = @() }
            $null_ = @{ $Parameter = $null }
            @{
                Default = New-MiraDevice @base
                None    = New-MiraDevice @base @none
                Null    = New-MiraDevice @base @null_
                One     = New-MiraDevice @base @one
            }
        }

        foreach ($case in @('Default', 'None', 'Null')) {
            Should-HaveType -Actual $devices[$case].$Property -Expected ([string[]])
            $devices[$case].$Property.Length | Should-Be 0
        }
        Should-HaveType -Actual $devices.One.$Property -Expected ([string[]])
        Assert-MiraTestSequence -Actual $devices.One.$Property -Expected @($Value)
    }

    It 'keeps Aliases and Sources arrays with one item' {
        $device = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' }

        Should-HaveType -Actual $device.Aliases -Expected ([string[]])
        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('ip:198.18.10.5')
        Should-HaveType -Actual $device.Sources -Expected ([string[]])
        Assert-MiraTestSequence -Actual $device.Sources -Expected @('Icmp')
    }

    It 'keeps Interfaces and LldpNeighbors arrays with one item, none and $null' {
        $devices = InModuleScope $MiraModuleName {
            $base = @{ Alias = 'ip:198.18.10.5'; Source = 'Snmp' }
            @{
                Default = New-MiraDevice @base
                None    = New-MiraDevice @base -Interface @() -LldpNeighbor @()
                Null    = New-MiraDevice @base -Interface $null -LldpNeighbor $null
                One     = New-MiraDevice @base -Interface (New-MiraInterface -IfIndex 7) -LldpNeighbor ([pscustomobject]@{ LocalPortNum = 49 })
            }
        }

        foreach ($property in @('Interfaces', 'LldpNeighbors')) {
            foreach ($case in @('Default', 'None', 'Null')) {
                Should-HaveType -Actual $devices[$case].$property -Expected ([object[]])
                $devices[$case].$property.Length | Should-Be 0
            }
            Should-HaveType -Actual $devices.One.$property -Expected ([object[]])
            $devices.One.$property.Length | Should-Be 1
        }
        $devices.One.Interfaces[0].IfIndex | Should-Be 7
        $devices.One.LldpNeighbors[0].LocalPortNum | Should-Be 49
    }

    It 'writes one-item and empty arrays as JSON arrays' {
        $json = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' | ConvertTo-Json -Depth 12 -Compress }

        $json.Contains('"Aliases":["ip:198.18.10.5"]') | Should-BeTrue
        $json.Contains('"Sources":["Icmp"]') | Should-BeTrue
        $json.Contains('"Interfaces":[]') | Should-BeTrue
        $json.Contains('"Errors":[]') | Should-BeTrue
    }

    It 'refuses the subnet <Value>' -ForEach @(
        @{ Value = '198.18.10.0' }
        @{ Value = '198.18.10.0/33' }
        @{ Value = "198.18.10.0/24`n" }
    ) {
        {
            InModuleScope $MiraModuleName -Parameters @{ Value = $Value } {
                param($Value)
                New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Snmp' -Subnet $Value
            }
        } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
    }

    It 'puts every given value in its property' {
        $device = InModuleScope $MiraModuleName {
            $parameters = @{
                Id               = 'mac:00a0c9123456'
                Alias            = 'mac:00a0c9123456', 'chassis:7:rack 4', 'basemac:00a0c9123450', 'ip:198.18.0.1'
                Name             = 'sw-core-01'
                PrimaryIp        = '198.18.0.1'
                IpAddress        = '198.18.0.1', '198.18.1.1'
                Subnet           = '198.18.0.0/24', '198.18.1.0/24'
                MacAddress       = '00a0c9123456', '00a0c9123457'
                ChassisId        = 'rack 4'
                ChassisIdSubtype = 7
                SysObjectId      = '1.3.6.1.4.1.8072.3.2.10'
                Description      = 'Linux core'
                Model            = 'EX-4800'
                SerialNumber     = 'EXN00000001'
                Location         = 'Room 1'
                Contact          = 'noc'
                UptimeSeconds    = 5000000000
                Role             = 'Switch'
                Capability       = 'Bridge', 'Router'
                Interface        = (New-MiraInterface -IfIndex 1), (New-MiraInterface -IfIndex 2)
                LldpNeighbor     = [pscustomobject]@{ LocalPortNum = 1 }, [pscustomobject]@{ LocalPortNum = 2 }
                Level            = 0
                LevelName        = 'Core'
                IcmpReachable    = $true
                SnmpReachable    = $true
                SnmpVersion      = 'V2c'
                RoundTripMs      = 0
                VendorProfile    = 'netsnmp'
                Source           = 'Icmp', 'Snmp'
                EventCode        = 'SNMP_WALK_PARTIAL', 'SNMP_TIMEOUT'
                LastSeen         = '2026-12-19T10:15:00.0000000Z'
            }
            New-MiraDevice @parameters
        }

        $device.Id | Should-Be 'mac:00a0c9123456'
        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('mac:00a0c9123456', 'chassis:7:rack 4', 'basemac:00a0c9123450', 'ip:198.18.0.1')
        $device.DisplayName | Should-Be 'sw-core-01'
        $device.Name | Should-Be 'sw-core-01'
        $device.PrimaryIp | Should-Be '198.18.0.1'
        Assert-MiraTestSequence -Actual $device.IpAddresses -Expected @('198.18.0.1', '198.18.1.1')
        Assert-MiraTestSequence -Actual $device.Subnets -Expected @('198.18.0.0/24', '198.18.1.0/24')
        Assert-MiraTestSequence -Actual $device.MacAddresses -Expected @('00a0c9123456', '00a0c9123457')
        $device.ChassisId | Should-Be 'rack 4'
        $device.ChassisIdSubtype | Should-Be 7
        $device.SysObjectId | Should-Be '1.3.6.1.4.1.8072.3.2.10'
        $device.Description | Should-Be 'Linux core'
        $device.Model | Should-Be 'EX-4800'
        $device.SerialNumber | Should-Be 'EXN00000001'
        $device.Location | Should-Be 'Room 1'
        $device.Contact | Should-Be 'noc'
        Should-HaveType -Actual $device.UptimeSeconds -Expected ([long])
        $device.UptimeSeconds | Should-Be 5000000000
        $device.Role | Should-Be 'Switch'
        Assert-MiraTestSequence -Actual $device.Capabilities -Expected @('Bridge', 'Router')
        Assert-MiraTestSequence -Actual @($device.Interfaces.IfIndex) -Expected @(1, 2)
        Assert-MiraTestSequence -Actual @($device.LldpNeighbors.LocalPortNum) -Expected @(1, 2)
        Should-HaveType -Actual $device.Level -Expected ([int])
        $device.Level | Should-Be 0
        $device.LevelName | Should-Be 'Core'
        Should-HaveType -Actual $device.Reachability.Icmp -Expected ([bool])
        $device.Reachability.Icmp | Should-BeTrue
        Should-HaveType -Actual $device.Reachability.Snmp -Expected ([bool])
        $device.Reachability.Snmp | Should-BeTrue
        $device.Reachability.SnmpVersion | Should-Be 'V2c'
        $device.Reachability.RoundTripMs | Should-Be 0
        $device.VendorProfile | Should-Be 'netsnmp'
        Assert-MiraTestSequence -Actual $device.Sources -Expected @('Icmp', 'Snmp')
        Assert-MiraTestSequence -Actual $device.Errors -Expected @('SNMP_WALK_PARTIAL', 'SNMP_TIMEOUT')
        $device.LastSeen | Should-Be '2026-12-19T10:15:00.0000000Z'
    }

    It 'uses the primary IP as display name without a name' {
        $device = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' -PrimaryIp '198.18.10.5' -Name '' }

        $device.DisplayName | Should-Be '198.18.10.5'
        $device.Name | Should-BeNull
    }

    It 'stores an unknown value that is passed as $null or empty text as $null' {
        $device = InModuleScope $MiraModuleName {
            New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Snmp' -Name $null -Model '' -UptimeSeconds $null -Level $null -LevelName $null -SnmpVersion $null -RoundTripMs $null -ChassisIdSubtype $null
        }

        foreach ($property in @('Name', 'Model', 'UptimeSeconds', 'Level', 'LevelName', 'ChassisIdSubtype')) {
            $device.$property | Should-BeNull
        }
        $device.Reachability.SnmpVersion | Should-BeNull
        $device.Reachability.RoundTripMs | Should-BeNull
    }

    It 'shares no arrays between two devices' {
        $devices = InModuleScope $MiraModuleName {
            $addresses = [string[]]@('198.18.10.5')
            $first = New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' -IpAddress $addresses
            $second = New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' -IpAddress $addresses
            $first.IpAddresses[0] = 'changed'
            $first, $second
        }

        $devices[1].IpAddresses[0] | Should-Be '198.18.10.5'
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'an alias without a type'; Parameters = @{ Alias = '198.18.10.5'; Source = 'Icmp' }; Expected = '*is not a typed alias*' }
        @{ Reason = 'an alias without a value'; Parameters = @{ Alias = 'ip:'; Source = 'Icmp' }; Expected = '*is not a typed alias*' }
        @{ Reason = 'a chassis alias without a subtype'; Parameters = @{ Alias = 'chassis:rack'; Source = 'Icmp' }; Expected = '*is not a typed alias*' }
        @{ Reason = 'a MAC alias that is not normalized'; Parameters = @{ Alias = 'mac:00:A0:C9:12:34:56'; Source = 'Arp' }; Expected = '*is not a typed alias*' }
        @{ Reason = 'a base MAC alias in upper case'; Parameters = @{ Alias = 'basemac:00A0C9123456'; Source = 'Snmp' }; Expected = '*is not a typed alias*' }
        @{ Reason = 'a primary IP that is no address'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Icmp'; PrimaryIp = 'host' }; Expected = '*is not an IPv4 address*' }
        @{ Reason = 'an IP address that is no address'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Icmp'; IpAddress = '198.18.10.5', 'host' }; Expected = '*is not an IPv4 address*' }
        @{ Reason = 'a negative uptime'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Snmp'; UptimeSeconds = -1 }; Expected = '*UptimeSeconds*negative*' }
        @{ Reason = 'a negative round trip time'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Icmp'; RoundTripMs = -1 }; Expected = '*RoundTripMs*negative*' }
        @{ Reason = 'text as event code'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Icmp'; EventCode = 'it failed' }; Expected = '*is not an event code*' }
        @{ Reason = 'a date as last seen'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Icmp'; LastSeen = [datetime]::new(2026, 12, 19, 10, 15, 0, [System.DateTimeKind]::Utc) }; Expected = '*is not an ISO 8601 UTC time*' }
        @{ Reason = 'a device without aliases'; Parameters = @{ Alias = @(); Source = 'Icmp' }; Expected = '*Alias*' }
        @{ Reason = 'a MAC address that is not normalized'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Arp'; MacAddress = '00:A0:C9:12:34:56' }; Expected = '*is not a normalized MAC address*' }
        @{ Reason = 'an unknown source'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Guess' }; Expected = '*Source*' }
        @{ Reason = 'an unknown role'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Icmp'; Role = 'Firewall' }; Expected = '*Role*' }
        @{ Reason = 'an interface of another type'; Parameters = @{ Alias = 'ip:198.18.10.5'; Source = 'Snmp'; Interface = @([pscustomobject]@{ IfIndex = 1 }) }; Expected = '*Interface*' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Parameters = $Parameters } { param($Parameters) New-MiraDevice @Parameters }
        }

        $message | Should-BeLikeString $Expected
    }
}

Describe 'New-MiraInterface' {
    It 'has every property of plan section 5.3, in that order, and $null for what is unknown' {
        $interface = InModuleScope $MiraModuleName { New-MiraInterface -IfIndex 3 }

        $interface.PSObject.TypeNames[0] | Should-Be 'Mira.Interface'
        Assert-MiraTestSequence -Actual @($interface.PSObject.Properties.Name) -Expected @('IfIndex', 'Name', 'Description', 'Alias', 'Type', 'MacAddress', 'SpeedMbps', 'AdminStatus', 'OperStatus')
        $interface.IfIndex | Should-Be 3
        foreach ($property in @('Name', 'Description', 'Alias', 'Type', 'MacAddress', 'SpeedMbps', 'AdminStatus', 'OperStatus')) {
            $interface.$property | Should-BeNull
        }
    }

    It 'puts every given value in its property' {
        $interface = InModuleScope $MiraModuleName {
            New-MiraInterface -IfIndex 3 -Name 'Gi1/0/3' -Description 'GigabitEthernet1/0/3' -Alias 'uplink' -Type 6 -MacAddress '00a0c9123456' -SpeedMbps 4294967295 -AdminStatus 'Up' -OperStatus 'LowerLayerDown'
        }

        $interface.Name | Should-Be 'Gi1/0/3'
        $interface.Description | Should-Be 'GigabitEthernet1/0/3'
        $interface.Alias | Should-Be 'uplink'
        $interface.Type | Should-Be 6
        $interface.MacAddress | Should-Be '00a0c9123456'
        $interface.SpeedMbps | Should-Be 4294967295
        $interface.AdminStatus | Should-Be 'Up'
        $interface.OperStatus | Should-Be 'LowerLayerDown'
    }

    It 'stores an unknown value that is passed as $null or empty text as $null' {
        $interface = InModuleScope $MiraModuleName {
            New-MiraInterface -IfIndex 3 -Name '' -Type $null -MacAddress $null -SpeedMbps $null -AdminStatus $null -OperStatus ''
        }

        foreach ($property in @('Name', 'Type', 'MacAddress', 'SpeedMbps', 'AdminStatus', 'OperStatus')) {
            $interface.$property | Should-BeNull
        }
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'a MAC address that is not normalized'; Parameters = @{ IfIndex = 1; MacAddress = '00A0C9123456' }; Expected = '*is not a normalized MAC address*' }
        @{ Reason = 'an index below 1'; Parameters = @{ IfIndex = 0 }; Expected = '*IfIndex*' }
        @{ Reason = 'a type below 1'; Parameters = @{ IfIndex = 1; Type = 0 }; Expected = '*Type*below 1*' }
        @{ Reason = 'a negative speed'; Parameters = @{ IfIndex = 1; SpeedMbps = -1 }; Expected = '*SpeedMbps*negative*' }
        @{ Reason = 'a status number'; Parameters = @{ IfIndex = 1; OperStatus = '1' }; Expected = '*OperStatus*' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Parameters = $Parameters } { param($Parameters) New-MiraInterface @Parameters }
        }

        $message | Should-BeLikeString $Expected
    }
}

Describe 'New-MiraInterface with an unfamiliar type' {
    It 'keeps the number, because IANA adds new types' {
        $interface = InModuleScope $MiraModuleName { New-MiraInterface -IfIndex 3 -Type 999 }

        $interface.Type | Should-Be 999
    }
}

Describe 'New-MiraLink' {
    It 'has every property of plan section 5.3, in that order' {
        $link = InModuleScope $MiraModuleName {
            New-MiraLink -Id 'a:1|b:2' -SourceId 'mac:00a0c9000001' -SourcePort 'Gi1/0/1' -TargetId 'mac:00a0c9000002' -TargetPort 'Te1/1/1' -Kind 'Lldp' -Discovered 'Lldp'
        }

        $link.PSObject.TypeNames[0] | Should-Be 'Mira.Link'
        Assert-MiraTestSequence -Actual @($link.PSObject.Properties.Name) -Expected @('Id', 'SourceId', 'SourcePort', 'TargetId', 'TargetPort', 'Kind', 'Discovered')
        Assert-MiraTestSequence -Actual @($link.PSObject.Properties.Value) -Expected @('a:1|b:2', 'mac:00a0c9000001', 'Gi1/0/1', 'mac:00a0c9000002', 'Te1/1/1', 'Lldp', 'Lldp')
    }

    It 'sets the ports of a subnet link and an unknown origin to $null' {
        $link = InModuleScope $MiraModuleName { New-MiraLink -Id 'x' -SourceId 'mac:00a0c9000001' -TargetId 'subnet:198.18.10.0/24' -Kind 'Subnet' -SourcePort '' }

        $link.SourcePort | Should-BeNull
        $link.TargetPort | Should-BeNull
        $link.Discovered | Should-BeNull
    }

    It 'rejects an unknown kind' {
        { InModuleScope $MiraModuleName { New-MiraLink -Id 'x' -SourceId 'a' -TargetId 'b' -Kind 'Cable' } } | Should-Throw -ExceptionMessage '*Kind*'
    }
}

Describe 'New-MiraTarget' {
    It 'has the address and how it was found, in that order' {
        $target = InModuleScope $MiraModuleName { New-MiraTarget -Address '198.18.10.5' -Source 'Arp' }

        $target.PSObject.TypeNames[0] | Should-Be 'Mira.Target'
        Assert-MiraTestSequence -Actual @($target.PSObject.Properties.Name) -Expected @('Address', 'Source')
        Assert-MiraTestSequence -Actual @($target.PSObject.Properties.Value) -Expected @('198.18.10.5', 'Arp')
    }

    It 'builds one target per address, in the given order' {
        $targets = @(InModuleScope $MiraModuleName { New-MiraTarget -Address '198.18.10.9', '198.18.10.1', '198.18.10.5' -Source 'Scope' })

        # Arrays have an Address method, so member enumeration cannot read the property here.
        Assert-MiraTestSequence -Actual @($targets | ForEach-Object -Process { $_.Address }) -Expected @('198.18.10.9', '198.18.10.1', '198.18.10.5')
        Assert-MiraTestSequence -Actual @($targets | ForEach-Object -Process { $_.Source } | Sort-Object -Unique) -Expected @('Scope')
    }

    It 'accepts the edge address <Address>' -ForEach @(
        @{ Address = '0.0.0.0' }
        @{ Address = '255.255.255.255' }
        @{ Address = '10.200.249.9' }
    ) {
        (InModuleScope $MiraModuleName -Parameters @{ Address = $Address } { param($Address) New-MiraTarget -Address $Address -Source 'Scope' }).Address | Should-Be $Address
    }

    It 'accepts every source: <Source>' -ForEach @(
        @{ Source = 'Scope' }
        @{ Source = 'Icmp' }
        @{ Source = 'Arp' }
        @{ Source = 'RouterArp' }
    ) {
        (InModuleScope $MiraModuleName -Parameters @{ Source = $Source } { param($Source) New-MiraTarget -Address '198.18.1.1' -Source $Source }).Source | Should-Be $Source
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'a host name'; Address = 'printer.example'; Source = 'Scope'; Expected = '*Address*' }
        @{ Reason = 'an address with a trailing newline'; Address = "198.18.1.1`n"; Source = 'Scope'; Expected = '*Address*' }
        @{ Reason = 'a subnet'; Address = '198.18.1.0/24'; Source = 'Scope'; Expected = '*Address*' }
        @{ Reason = 'an octet above 255'; Address = '999.18.1.1'; Source = 'Scope'; Expected = '*Address*' }
        @{ Reason = 'a last octet of 256'; Address = '198.18.1.256'; Source = 'Scope'; Expected = '*Address*' }
        @{ Reason = 'an octet with a leading zero'; Address = '198.18.01.1'; Source = 'Scope'; Expected = '*Address*' }
        @{ Reason = 'empty text'; Address = ''; Source = 'Scope'; Expected = '*Address*' }
        @{ Reason = 'an unknown source'; Address = '198.18.1.1'; Source = 'Snmp'; Expected = '*Source*' }
        @{ Reason = 'a source in lower case'; Address = '198.18.1.1'; Source = 'arp'; Expected = '*Source*' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Address = $Address; Source = $Source } {
                param($Address, $Source)
                New-MiraTarget -Address $Address -Source $Source
            }
        }

        $message | Should-BeLikeString $Expected
    }
}

Describe 'New-MiraScanContext' {
    It 'carries the scan id, the configuration, the log queue, the credentials and the scope' {
        $result = InModuleScope $MiraModuleName {
            $config = Get-MiraConfiguration
            $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
            $credential = [pscustomobject]@{ PSTypeName = 'Mira.SnmpCredential'; Name = 'lab' }
            $scope = [pscustomobject]@{ Name = 'scope' }
            @{
                Config  = $config
                Queue   = $queue
                Context = New-MiraScanContext -ScanId '20261219T101500Z-0000000a' -Config $config -LogQueue $queue -SnmpCredential $credential -Scope $scope
            }
        }
        $context = $result.Context

        $context.PSObject.TypeNames[0] | Should-Be 'Mira.ScanContext'
        Assert-MiraTestSequence -Actual @($context.PSObject.Properties.Name) -Expected @('ScanId', 'Config', 'Credentials', 'LogQueue', 'Scope')
        $context.ScanId | Should-Be '20261219T101500Z-0000000a'
        $context.Config.Icmp.ThrottleLimit | Should-Be 128
        Should-HaveType -Actual $context.Credentials -Expected ([object[]])
        $context.Credentials.Length | Should-Be 1
        $context.Credentials[0].Name | Should-Be 'lab'
        [object]::ReferenceEquals($context.LogQueue, $result.Queue) | Should-BeTrue
        $context.Scope.Name | Should-Be 'scope'
    }

    It 'has no credentials and no scope by default, and the scope can be set later' {
        $context = InModuleScope $MiraModuleName {
            $context = New-MiraScanContext -ScanId '20261219T101500Z-0000000b' -Config @{} -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
            $before = $context.Scope
            $context.Scope = 'resolved'
            @{ Context = $context; Before = $before }
        }

        Should-HaveType -Actual $context.Context.Credentials -Expected ([object[]])
        $context.Context.Credentials.Length | Should-Be 0
        $context.Before | Should-BeNull
        $context.Context.Scope | Should-Be 'resolved'
    }

    It 'opens no log and writes no file' {
        InModuleScope $MiraModuleName {
            $null = New-MiraScanContext -ScanId '20261219T101500Z-0000000c' -Config @{} -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
            $script:MiraLog
        } | Should-BeNull
        Test-Path -LiteralPath $env:MIRA_HOME | Should-BeFalse
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'a scan id in upper case'; ScanId = '20261219T101500Z-0000000A'; Value = $null; Expected = '*is not a scan id*' }
        @{ Reason = 'a scan id with a trailing newline'; ScanId = "20261219T101500Z-0000000a`n"; Value = $null; Expected = '*is not a scan id*' }
        @{ Reason = 'a credential of another type'; ScanId = '20261219T101500Z-0000000a'; Value = 'MIRA-CANARY-community'; Expected = '*SnmpCredential*' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ ScanId = $ScanId; Value = $Value } {
                param($ScanId, $Value)
                New-MiraScanContext -ScanId $ScanId -Config @{} -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()) -SnmpCredential $Value
            }
        }

        $message | Should-BeLikeString $Expected
        $message.Contains('MIRA-CANARY') | Should-BeFalse
    }

    It 'does not show the secret of a credential when it is displayed or converted to JSON' {
        $secret = [securestring]::new()
        foreach ($character in 'MIRA-CANARY-context'.ToCharArray()) {
            $secret.AppendChar($character)
        }
        $context = InModuleScope $MiraModuleName -Parameters @{ Secret = $secret } {
            param($Secret)
            $credential = [pscustomobject]@{ PSTypeName = 'Mira.SnmpCredential'; Name = 'lab'; Community = $Secret }
            New-MiraScanContext -ScanId '20261219T101500Z-0000000d' -Config @{} -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()) -SnmpCredential $credential
        }

        $text = @(
            $context | Format-List -Property * | Out-String -Width 500
            $context.Credentials | Format-List -Property * | Out-String -Width 500
            $context | ConvertTo-Json -Depth 5
        ) -join "`n"

        $text.Contains('lab') | Should-BeTrue
        $text.Contains('MIRA-CANARY') | Should-BeFalse
    }
}

Describe 'New-MiraScope' {
    It 'keeps lists of one item or none as arrays' {
        $scope = InModuleScope $MiraModuleName {
            New-MiraScope -Subnet '198.18.1.5' -Exclude @() -Range ([pscustomobject]@{ First = 3323068677; Last = 3323068677 }) -AddressCount 1
        }

        $scope.PSObject.TypeNames[0] | Should-Be 'Mira.Scope'
        Assert-MiraTestSequence -Actual @($scope.PSObject.Properties.Name) -Expected @('Subnets', 'Exclude', 'Ranges', 'AddressCount')
        Should-HaveType -Actual $scope.Subnets -Expected ([string[]])
        Should-HaveType -Actual $scope.Exclude -Expected ([string[]])
        Should-HaveType -Actual $scope.Ranges -Expected ([object[]])
        $scope.Exclude.Count | Should-Be 0
        $scope.Ranges.Count | Should-Be 1
    }
}

Describe 'New-MiraSnapshot' {
    BeforeAll {
        function Get-TestScanSnapshot {
            # A snapshot with only the mandatory values, and the given ones added or replaced.
            param([hashtable] $Change = @{})
            InModuleScope $MiraModuleName -Parameters @{ Change = $Change } {
                param($Change)
                $scan = @{
                    ScanId       = '20261230T101500Z-1a2b3c4d'
                    StartedAt    = '2026-12-30T10:15:00.0000000Z'
                    FinishedAt   = '2026-12-30T10:16:42.5000000Z'
                    Scope        = Resolve-MiraScope -Subnet '198.18.1.5' -MaxAddressCount 256
                    WarningCount = 3
                    ErrorCount   = 1
                    TopologyMode = 'Free'
                }
                foreach ($key in $Change.Keys) { $scan[$key] = $Change[$key] }
                New-MiraSnapshot @scan
            }
        }
    }

    It 'has every property of plan section 5.7, in that order' {
        $snapshot = Get-TestScanSnapshot

        $snapshot.PSObject.TypeNames[0] | Should-Be 'Mira.Snapshot'
        Assert-MiraTestSequence -Actual @($snapshot.PSObject.Properties.Name) -Expected @(
            'SchemaVersion', 'ScanId', 'MiraVersion', 'StartedAt', 'FinishedAt', 'Parameters', 'Summary', 'Devices', 'Links'
        )
        Assert-MiraTestSequence -Actual @($snapshot.Parameters.PSObject.Properties.Name) -Expected @('Subnets', 'Exclude', 'SnmpEnabled', 'CredentialNames')
        Assert-MiraTestSequence -Actual @($snapshot.Summary.PSObject.Properties.Name) -Expected @(
            'AddressesInScope', 'DevicesFound', 'UnmanagedNeighbors', 'SnmpDevices', 'WarningCount', 'ErrorCount', 'TopologyMode'
        )
        $snapshot.SchemaVersion | Should-Be 1
        $snapshot.MiraVersion | Should-Be (Get-Module -Name $MiraModuleName).Version.ToString()
    }

    It 'holds the name of a credential and never its secrets' {
        $credential = New-MiraSnmpCredential -Name 'lab-v2c' -Community (ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-snapshot')

        $snapshot = Get-TestScanSnapshot -Change @{ SnmpEnabled = $true; SnmpCredential = $credential }
        $json = $snapshot | ConvertTo-Json -Depth 12

        $snapshot.Parameters.SnmpEnabled | Should-BeTrue
        Assert-MiraTestSequence -Actual $snapshot.Parameters.CredentialNames -Expected @('lab-v2c')
        $json.Contains('CANARY') | Should-BeFalse
        $json.Contains('SecureString') | Should-BeFalse
    }

    It 'keeps lists of one item or none as arrays' {
        $snapshot = Get-TestScanSnapshot -Change @{ SnmpCredential = [pscustomobject]@{ PSTypeName = 'Mira.SnmpCredential'; Name = 'lab-v3' } }

        Should-HaveType -Actual $snapshot.Parameters.Subnets -Expected ([string[]])
        Should-HaveType -Actual $snapshot.Parameters.Exclude -Expected ([string[]])
        Should-HaveType -Actual $snapshot.Parameters.CredentialNames -Expected ([string[]])
        Should-HaveType -Actual $snapshot.Devices -Expected ([object[]])
        Should-HaveType -Actual $snapshot.Links -Expected ([object[]])
        Assert-MiraTestSequence -Actual $snapshot.Parameters.Subnets -Expected @('198.18.1.5')
        Assert-MiraTestSequence -Actual $snapshot.Parameters.CredentialNames -Expected @('lab-v3')
        $snapshot.Devices.Count | Should-Be 0
    }

    It 'takes the subnets, the exclusions and the number of addresses from the scope, as the user gave them' {
        $scope = InModuleScope $MiraModuleName {
            Resolve-MiraScope -Subnet '198.18.2.0/24', '198.18.1.5', '198.18.2.0/24' -Exclude '198.18.2.128/25' -MaxAddressCount 256
        }

        $snapshot = Get-TestScanSnapshot -Change @{ Scope = $scope }

        Assert-MiraTestSequence -Actual $snapshot.Parameters.Subnets -Expected @('198.18.2.0/24', '198.18.1.5', '198.18.2.0/24')
        Assert-MiraTestSequence -Actual $snapshot.Parameters.Exclude -Expected @('198.18.2.128/25')
        $snapshot.Summary.AddressesInScope | Should-Be 128
    }

    It 'counts the devices, the unmanaged neighbors and the devices that answered SNMP' {
        $snapshot = New-MiraTestSnapshot

        $snapshot.Summary.DevicesFound | Should-Be 3
        $snapshot.Summary.UnmanagedNeighbors | Should-Be 1
        $snapshot.Summary.SnmpDevices | Should-Be 2
        $snapshot.Summary.WarningCount | Should-Be 3
        $snapshot.Summary.ErrorCount | Should-Be 1
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'a scan id with a trailing newline'; Change = @{ ScanId = "20261230T101500Z-1a2b3c4d`n" }; Expected = '*is not a scan id*' }
        @{ Reason = 'a date object, whose text depends on the culture'; Change = @{ StartedAt = [datetime]'2026-12-30' }; Expected = '*StartedAt*' }
        @{ Reason = 'a time that is not UTC'; Change = @{ FinishedAt = '2026-12-30T10:15:00+01:00' }; Expected = '*FinishedAt*' }
        @{ Reason = 'a scope of another type'; Change = @{ Scope = [pscustomobject]@{ Subnets = '198.18.1.5' } }; Expected = '*Mira.Scope*' }
        @{ Reason = 'a device of another type'; Change = @{ Device = [pscustomobject]@{ Id = 'x' } }; Expected = '*Mira.Device*' }
        @{ Reason = 'an unknown topology mode'; Change = @{ TopologyMode = 'Flat' }; Expected = '*TopologyMode*' }
    ) {
        Get-MiraTestErrorMessage -ScriptBlock { Get-TestScanSnapshot -Change $Change } | Should-BeLikeString $Expected
    }
}

Describe 'New-MiraScanSummary' {
    BeforeAll {
        function Get-TestSummary {
            # A summary with only the mandatory values, and the given ones added or replaced.
            param([hashtable] $Change = @{})
            InModuleScope $MiraModuleName -Parameters @{ Change = $Change } {
                param($Change)
                $scan = @{
                    ScanId             = '20261230T101500Z-1a2b3c4d'
                    StartedAt          = '2026-12-30T10:15:00.0000000Z'
                    FinishedAt         = '2026-12-30T10:16:42.1234567Z'
                    Subnet             = '198.18.1.0/24'
                    AddressesInScope   = 254
                    DevicesFound       = 55
                    UnmanagedNeighbors = 1
                    SnmpDevices        = 15
                    WarningCount       = 3
                    ErrorCount         = 0
                    TopologyMode       = 'Hierarchical'
                }
                foreach ($key in $Change.Keys) { $scan[$key] = $Change[$key] }
                New-MiraScanSummary @scan
            }
        }
    }

    It 'has every property of plan section 5.3, in that order' {
        $summary = Get-TestSummary

        $summary.PSObject.TypeNames[0] | Should-Be 'Mira.ScanSummary'
        Assert-MiraTestSequence -Actual @($summary.PSObject.Properties.Name) -Expected @(
            'ScanId', 'StartedAt', 'FinishedAt', 'DurationSeconds', 'Subnets', 'Exclude', 'AddressesInScope', 'DevicesFound', 'UnmanagedNeighbors',
            'SnmpDevices', 'Added', 'Removed', 'Changed', 'WarningCount', 'ErrorCount', 'TopologyMode', 'SnapshotPath', 'ReportPath', 'CsvPath', 'LogPath'
        )
        Should-HaveType -Actual $summary.Subnets -Expected ([string[]])
        Should-HaveType -Actual $summary.Exclude -Expected ([string[]])
    }

    It 'sets <Property> to $null when it is not given' -ForEach @(
        foreach ($name in @('Added', 'Removed', 'Changed', 'SnapshotPath', 'ReportPath', 'CsvPath', 'LogPath')) { @{ Property = $name } }
    ) {
        (Get-TestSummary).$Property | Should-BeNull
    }

    It 'keeps a comparison that found nothing apart from no comparison' {
        $summary = Get-TestSummary -Change @{ Added = 0; Removed = 0; Changed = 2 }

        $summary.Added | Should-Be 0
        $summary.Removed | Should-Be 0
        $summary.Changed | Should-Be 2
    }

    It 'computes the duration in thousandths of a second' {
        (Get-TestSummary).DurationSeconds | Should-Be 102.123
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'a scan id in upper case'; Change = @{ ScanId = '20261230T101500Z-1A2B3C4D' }; Expected = '*is not a scan id*' }
        @{ Reason = 'a time that is none'; Change = @{ StartedAt = 'yesterday' }; Expected = '*StartedAt*' }
        @{ Reason = 'a negative count'; Change = @{ DevicesFound = -1 }; Expected = '*DevicesFound*' }
        @{ Reason = 'a negative number of changes'; Change = @{ Changed = -1 }; Expected = '*never negative*' }
    ) {
        Get-MiraTestErrorMessage -ScriptBlock { Get-TestSummary -Change $Change } | Should-BeLikeString $Expected
    }
}

Describe 'New-MiraDeviceChange' {
    It 'has every property of plan section 5.3, in that order' {
        $change = InModuleScope $MiraModuleName {
            $property = [pscustomobject]@{ Name = 'Model'; Old = 'EX-1'; New = 'EX-2' }
            New-MiraDeviceChange -ChangeType 'Changed' -DeviceId 'mac:00a0c9000001' -DisplayName 'rtr-1' -Property $property
        }

        $change.PSObject.TypeNames[0] | Should-Be 'Mira.DeviceChange'
        Assert-MiraTestSequence -Actual @($change.PSObject.Properties.Name) -Expected @('ChangeType', 'DeviceId', 'DisplayName', 'Properties')
        $change.ChangeType | Should-Be 'Changed'
        $change.DeviceId | Should-Be 'mac:00a0c9000001'
        $change.DisplayName | Should-Be 'rtr-1'
        Should-HaveType -Actual $change.Properties -Expected ([object[]])
        $change.Properties.Length | Should-Be 1
        $change.Properties[0].New | Should-Be 'EX-2'
    }

    It 'has no properties and no name for a device of which neither is given' {
        $change = InModuleScope $MiraModuleName { New-MiraDeviceChange -ChangeType 'Added' -DeviceId 'mac:00a0c9000001' -DisplayName $null -Property $null }

        $change.DisplayName | Should-BeNull
        Should-HaveType -Actual $change.Properties -Expected ([object[]])
        $change.Properties.Length | Should-Be 0
    }

    It 'rejects an unknown type of change' {
        { InModuleScope $MiraModuleName { New-MiraDeviceChange -ChangeType 'Moved' -DeviceId 'mac:00a0c9000001' } } | Should-Throw -ExceptionMessage '*ChangeType*'
    }
}

Describe 'New-MiraPropertyChange' {
    It 'has the name and both values, and keeps a list with one item or none a list' {
        $change = InModuleScope $MiraModuleName { New-MiraPropertyChange -Name 'IpAddresses' -Old ([string[]]@()) -New ([string[]]@('198.18.1.5')) }

        $change.PSObject.TypeNames[0] | Should-Be 'Mira.PropertyChange'
        Assert-MiraTestSequence -Actual @($change.PSObject.Properties.Name) -Expected @('Name', 'Old', 'New')
        $change.Name | Should-Be 'IpAddresses'
        Should-HaveType -Actual $change.Old -Expected ([string[]])
        $change.Old.Length | Should-Be 0
        Should-HaveType -Actual $change.New -Expected ([string[]])
        $change.New[0] | Should-Be '198.18.1.5'
    }

    It 'keeps an unknown value $null' {
        (InModuleScope $MiraModuleName { New-MiraPropertyChange -Name 'Model' -New 'EX-1' }).Old | Should-BeNull
    }
}

Describe 'New-MiraScanDiff' {
    It 'has every property of plan section 5.3, in that order' {
        $diff = InModuleScope $MiraModuleName {
            $change = @{}
            foreach ($type in @('Added', 'Removed', 'Changed')) {
                $change[$type] = New-MiraDeviceChange -ChangeType $type -DeviceId "id-$type"
            }
            $links = @{
                LinkAdded   = New-MiraLink -Id 'link-added' -SourceId 'a' -TargetId 'b' -Kind 'Lldp'
                LinkRemoved = New-MiraLink -Id 'link-removed' -SourceId 'a' -TargetId 'c' -Kind 'Lldp'
            }
            New-MiraScanDiff -ReferenceScanId '20261229T101500Z-1a2b3c4d' -DifferenceScanId '20261230T101500Z-1a2b3c4d' @change @links
        }

        $diff.PSObject.TypeNames[0] | Should-Be 'Mira.ScanDiff'
        Assert-MiraTestSequence -Actual @($diff.PSObject.Properties.Name) -Expected @('ReferenceScanId', 'DifferenceScanId', 'Added', 'Removed', 'Changed', 'LinksAdded', 'LinksRemoved')
        $diff.ReferenceScanId | Should-Be '20261229T101500Z-1a2b3c4d'
        $diff.DifferenceScanId | Should-Be '20261230T101500Z-1a2b3c4d'
        $diff.Added[0].DeviceId | Should-Be 'id-Added'
        $diff.Removed[0].DeviceId | Should-Be 'id-Removed'
        $diff.Changed[0].DeviceId | Should-Be 'id-Changed'
        $diff.LinksAdded[0].Id | Should-Be 'link-added'
        $diff.LinksRemoved[0].Id | Should-Be 'link-removed'
    }

    It 'has five empty lists when nothing changed' {
        $diff = InModuleScope $MiraModuleName {
            New-MiraScanDiff -ReferenceScanId '20261229T101500Z-1a2b3c4d' -DifferenceScanId '20261230T101500Z-1a2b3c4d' -Added @() -Changed $null
        }

        foreach ($name in @('Added', 'Removed', 'Changed', 'LinksAdded', 'LinksRemoved')) {
            Should-HaveType -Actual $diff.$name -Expected ([object[]])
            $diff.$name.Length | Should-Be 0
        }
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'a scan id in upper case'; Parameters = @{ ReferenceScanId = '20261229T101500Z-1A2B3C4D'; DifferenceScanId = '20261230T101500Z-1a2b3c4d' }; Expected = '*is not a scan id*' }
        @{ Reason = 'a change of another type'; Parameters = @{ ReferenceScanId = '20261229T101500Z-1a2b3c4d'; DifferenceScanId = '20261230T101500Z-1a2b3c4d'; Added = @([pscustomobject]@{ DeviceId = 'x' }) }; Expected = '*Added*' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Parameters = $Parameters } { param($Parameters) New-MiraScanDiff @Parameters }
        }

        $message | Should-BeLikeString $Expected
    }
}
