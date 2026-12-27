BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:topologyFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab/topologies'
    $script:schema = [System.IO.File]::ReadAllText((Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab/schema/topology.v1.schema.json'))

    function Get-TestTopologyText {
        param([string] $Name)
        [System.IO.File]::ReadAllText((Join-Path -Path $topologyFolder -ChildPath "$Name.json"))
    }

    function Get-TestTopology {
        # Hashtables, so that a property that a device does not have reads as $null.
        param([string] $Name)
        Get-TestTopologyText -Name $Name | ConvertFrom-Json -AsHashtable
    }

    function Get-TestTopologyDevice {
        param([System.Collections.IDictionary] $Topology, [string] $Name)
        $Topology['devices'] | Where-Object -FilterScript { $_['name'] -ceq $Name }
    }

    function Test-TestTopology {
        param([System.Collections.IDictionary] $Topology)
        Test-Json -Json (ConvertTo-Json -InputObject $Topology -Depth 10) -Schema $schema -ErrorAction SilentlyContinue
    }

    function ConvertTo-TestAddressNumber {
        param([string] $Address)
        $bytes = [System.Net.IPAddress]::Parse($Address).GetAddressBytes()
        [array]::Reverse($bytes)
        [System.BitConverter]::ToUInt32($bytes, 0)
    }

    function ConvertTo-TestFlatDevice {
        # One 'name.property' or 'name.snmp.property' key per value, with the value as JSON.
        param([System.Collections.IDictionary] $Topology)
        $flat = [ordered]@{}
        foreach ($device in $Topology['devices']) {
            foreach ($key in $device.Keys) {
                if ($key -ceq 'snmp') {
                    foreach ($snmpKey in $device['snmp'].Keys) {
                        $flat["$($device['name']).snmp.$snmpKey"] = ConvertTo-Json -InputObject $device['snmp'][$snmpKey] -Compress
                    }
                } else {
                    $flat["$($device['name']).$key"] = ConvertTo-Json -InputObject $device[$key] -Compress
                }
            }
        }
        $flat
    }

    function Get-TestLinkText {
        param([System.Collections.IDictionary] $Topology)
        foreach ($link in $Topology['links']) { "$($link['from']):$($link['fromPort'])-$($link['to']):$($link['toPort'])" }
    }

    function Get-TestLinkedName {
        # The names at the other end of every link of a device.
        param([System.Collections.IDictionary] $Topology, [string] $Name)
        foreach ($link in $Topology['links']) {
            if ($link['from'] -ceq $Name) { $link['to'] }
            if ($link['to'] -ceq $Name) { $link['from'] }
        }
    }
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'lab/schema/topology.v1.schema.json' {
    It 'is a schema that Test-Json can read' {
        # Test-Json answers "valid" for every file when it cannot read the schema.
        Test-Json -Json '{}' -Schema $schema -ErrorAction SilentlyContinue | Should-BeFalse
    }

    It 'accepts <Name>.json' -ForEach @(
        @{ Name = 'small' }
        @{ Name = 'small-v2' }
        @{ Name = 'small-nolldp' }
        @{ Name = 'large' }
    ) {
        $text = Get-TestTopologyText -Name $Name

        Test-Json -Json $text -Schema $schema -ErrorAction Stop | Should-BeTrue
        ($text | ConvertFrom-Json -AsHashtable)['name'] | Should-Be $Name
    }

    It 'covers every file in lab/topologies' {
        $names = @(Get-ChildItem -LiteralPath $topologyFolder -File -Filter '*.json' | ForEach-Object -Process { $_.BaseName } | Sort-Object)

        Assert-MiraTestSequence -Actual $names -Expected @('large', 'small', 'small-nolldp', 'small-v2')
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'an address outside 198.18.0.0/15'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['addresses'] = @('198.20.0.1') } }
        @{ Case = 'an SNMP address outside 198.18.0.0/15'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1')['snmp']['addresses'] = @('10.0.0.1') } }
        @{ Case = 'an address with an octet above 255'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['addresses'] = @('198.18.10.256') } }
        @{ Case = 'an address with a line break'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['addresses'] = @("198.18.10.101`n") } }
        @{ Case = 'a device without an address'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['addresses'] = @() } }
        @{ Case = 'a subnet outside 198.18.0.0/15'; Change = { param($t) $t['subnets'][0]['cidr'] = '10.0.0.0/24' } }
        @{ Case = 'a subnet that reaches past 198.18.0.0/15'; Change = { param($t) $t['subnets'][0]['cidr'] = '198.18.0.0/14' } }
        @{ Case = 'a MAC address with separators'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['mac'] = '00:a0:c9:01:01:00' } }
        @{ Case = 'a MAC address that leaves no room for the ports'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['mac'] = '00a0c9010101' } }
        @{ Case = 'an unknown kind'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['kind'] = 'Phone' } }
        @{ Case = 'an unknown level'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1')['level'] = 'Backbone' } }
        @{ Case = 'an unknown property'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['colour'] = 'red' } }
        @{ Case = 'a switch without SNMP data'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1').Remove('snmp') } }
        @{ Case = 'a host with SNMP data'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'host-01')['snmp'] = (Get-TestTopologyDevice -Topology $t -Name 'srv-1')['snmp'] } }
        @{ Case = 'an SNMP device that accepts no version'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1')['snmp']['accepts'] = @{} } }
        @{ Case = 'a credential instead of "scan" or "other"'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1')['snmp']['accepts'] = @{ v2c = 'public' } } }
        @{ Case = 'a description with a line break'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1')['snmp']['sysDescr'] = "x`n1.3.6.1.2.1.1.5.0|4|other" } }
        @{ Case = 'a model that ends in a line break'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1')['snmp']['model'] = "LS-900`n" } }
        @{ Case = 'a router without virtual gateways'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'rtr-1').Remove('virtualGateways') } }
        @{ Case = 'a switch with virtual gateways'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'core-1')['virtualGateways'] = @() } }
        @{ Case = 'a virtual gateway without a VRRP MAC address'; Change = { param($t) (Get-TestTopologyDevice -Topology $t -Name 'rtr-1')['virtualGateways'][0]['mac'] = '00a0c9000100' } }
        @{ Case = 'a link without a port'; Change = { param($t) $t['links'][0].Remove('toPort') } }
        @{ Case = 'a topology without links'; Change = { param($t) $t.Remove('links') } }
        @{ Case = 'devices and counts in one file'; Change = { param($t) $t['generated'] = (Get-TestTopology -Name 'large')['generated'] } }
        @{ Case = 'another schema version'; Change = { param($t) $t['schemaVersion'] = 2 } }
    ) {
        $topology = Get-TestTopology -Name 'small'
        Test-TestTopology -Topology $topology | Should-BeTrue

        & $Change $topology

        Test-TestTopology -Topology $topology | Should-BeFalse
    }
}

Describe 'lab/topologies/<Name>.json' -ForEach @(
    @{ Name = 'small' }
    @{ Name = 'small-v2' }
    @{ Name = 'small-nolldp' }
) {
    BeforeAll {
        $script:topology = Get-TestTopology -Name $Name
        $script:devices = @($topology['devices'])
    }

    It 'gives every device its own name, MAC address and addresses' {
        $everyone = $devices + @($topology['unmanagedNeighbors'])
        foreach ($values in @(
                , @($everyone | ForEach-Object -Process { $_['name'] })
                , @($everyone | ForEach-Object -Process { $_['mac'] })
                , @($devices | ForEach-Object -Process { $_['addresses'] })
            )) {
            @($values | Group-Object | Where-Object -Property Count -GT 1 | ForEach-Object -Process { $_.Name }) -join ', ' | Should-Be ''
        }
    }

    It 'puts every address in one of its subnets, and not on the network or broadcast address' {
        $ranges = @(foreach ($subnet in $topology['subnets']) {
                $address, $prefix = $subnet['cidr'] -split '/'
                $first = ConvertTo-TestAddressNumber -Address $address
                $size = [long][math]::Pow(2, 32 - [int]$prefix)
                $first % $size | Should-Be 0
                [pscustomobject]@{ First = [long]$first; Last = [long]$first + $size - 1 }
            })
        $misplaced = foreach ($device in $devices) {
            foreach ($address in $device['addresses']) {
                $number = ConvertTo-TestAddressNumber -Address $address
                if (@($ranges | Where-Object -FilterScript { $number -gt $_.First -and $number -lt $_.Last }).Count -ne 1) { $address }
            }
        }

        @($misplaced) -join ', ' | Should-Be ''
    }

    It 'answers SNMP and lists virtual gateways only on addresses of the device' {
        $foreign = foreach ($device in $devices) {
            $claimed = @(
                if ($device['snmp']) { $device['snmp']['addresses'] }
                foreach ($gateway in $device['virtualGateways']) { $gateway['address'] }
            )
            foreach ($address in $claimed) {
                if ($address -cnotin $device['addresses']) { "$($device['name']) $address" }
            }
        }

        @($foreign) -join ', ' | Should-Be ''
    }

    It 'links only devices with LLDP that it names, each port once and within the ports of the device' {
        $ports = @{}
        foreach ($device in $devices) {
            if ($device['kind'] -cnotin @('Host', 'Printer')) { $ports[$device['name']] = $device['snmp']['ports'] }
        }
        foreach ($neighbor in $topology['unmanagedNeighbors']) { $ports[$neighbor['name']] = 1 }
        $used = [System.Collections.Generic.HashSet[string]]::new()
        $wrong = foreach ($link in $topology['links']) {
            foreach ($end in @(@($link['from'], $link['fromPort']), @($link['to'], $link['toPort']))) {
                if (-not $ports.ContainsKey($end[0]) -or $end[1] -gt $ports[$end[0]] -or -not $used.Add($end -join ':')) { $end -join ':' }
            }
        }

        @($wrong) -join ', ' | Should-Be ''
    }

    It 'has the 55 devices and 5 subnets of plan section 7.2' {
        $counts = foreach ($kind in @('CoreSwitch', 'DistributionSwitch', 'AccessSwitch', 'Router', 'LinuxServer', 'Printer', 'Host')) {
            "$kind=$(@($devices | Where-Object -FilterScript { $_['kind'] -ceq $kind }).Count)"
        }

        Assert-MiraTestSequence -Actual @($counts) -Expected @('CoreSwitch=1', 'DistributionSwitch=2', 'AccessSwitch=6', 'Router=1', 'LinuxServer=3', 'Printer=2', 'Host=40')
        $devices.Count | Should-Be 55
        Assert-MiraTestSequence -Actual @($topology['subnets'] | ForEach-Object -Process { "$($_['cidr']) $($_['use'])" }) -Expected @(
            '198.18.1.0/24 Management', '198.18.10.0/24 Users', '198.18.11.0/24 Users', '198.18.12.0/24 Users', '198.18.20.0/24 Servers'
        )
    }

    It 'has 20 hosts that answer ping and 20 that only the router knows, all in user subnets' {
        $hosts = @($devices | Where-Object -FilterScript { $_['kind'] -ceq 'Host' })

        @($hosts | Where-Object -FilterScript { $_['ping'] }).Count | Should-Be 20
        @($hosts | Where-Object -FilterScript { $_['addresses'][0] -cnotmatch '\A198\.18\.1[0-2]\.' }).Count | Should-Be 0
        @($devices | Where-Object -FilterScript { -not $_['ping'] -and $_['kind'] -cne 'Host' }).Count | Should-Be 0
    }

    It 'has the SNMP versions of plan section 7.2' {
        $accepts = @{}
        foreach ($device in ($devices | Where-Object -FilterScript { $_['snmp'] })) {
            $versions = $device['snmp']['accepts']
            $accepts[$device['name']] = @('v3', 'v2c' | Where-Object -FilterScript { $versions[$_] } | ForEach-Object -Process { "$_=$($versions[$_])" }) -join ' '
        }
        $groups = @{}
        foreach ($group in ($accepts.GetEnumerator() | Group-Object -Property Value)) {
            $groups[$group.Name] = @($group.Group | ForEach-Object -Process { $_.Key } | Sort-Object)
        }

        Assert-MiraTestSequence -Actual $groups['v3=scan'] -Expected @('acc-2', 'dist-1')
        Assert-MiraTestSequence -Actual $groups['v3=scan v2c=scan'] -Expected @('acc-6')
        Assert-MiraTestSequence -Actual $groups['v3=other v2c=scan'] -Expected @('acc-5')
        Assert-MiraTestSequence -Actual $groups['v3=other'] -Expected @('srv-3')
        Assert-MiraTestSequence -Actual $groups['v2c=other'] -Expected @('prn-2')
        $groups['v2c=scan'].Count | Should-Be 9
        $accepts.Count | Should-Be 15
    }

    It 'has a router that answers SNMP on two of its addresses and has an address in every subnet' {
        $router = Get-TestTopologyDevice -Topology $topology -Name 'rtr-1'

        Assert-MiraTestSequence -Actual $router['snmp']['addresses'] -Expected @('198.18.1.1', '198.18.10.1')
        Assert-MiraTestSequence -Actual $router['addresses'] -Expected @('198.18.1.1', '198.18.10.1', '198.18.11.1', '198.18.12.1', '198.18.20.1')
        $router['virtualGateways'].Count | Should-Be 1
        $router['virtualGateways'][0]['address'] | Should-Be '198.18.10.1'
        @($devices | Where-Object -FilterScript { $_['kind'] -cne 'Router' -and @($_['addresses']).Count -ne 1 }).Count | Should-Be 0
    }

    It 'has one device with a malicious name and one slow device, which speaks only SNMPv2c' {
        # The CSV cell of the name must start with '= (plan section 7.6), so the formula comes first.
        $malicious = @($devices | Where-Object -FilterScript { $_['snmp'] -and $_['snmp']['sysName'] -cne $_['name'] })
        $slow = @($devices | Where-Object -FilterScript { $_['snmp']?['slow'] })

        $malicious.Count | Should-Be 1
        $malicious[0]['snmp']['sysName'] | Should-BeString '=HYPERLINK("http://x","y")</script><img src=x onerror=alert(1)>' -CaseSensitive
        $slow.Count | Should-Be 1
        Assert-MiraTestSequence -Actual @($slow[0]['snmp']['accepts'].Keys) -Expected @('v2c')
        $slow[0]['snmp']['accepts']['v2c'] | Should-Be 'scan'
    }
}

Describe 'LLDP in lab/topologies/<Name>.json' -ForEach @(
    @{ Name = 'small' }
    @{ Name = 'small-v2' }
) {
    BeforeAll {
        $script:topology = Get-TestTopology -Name $Name
        $script:devices = @($topology['devices'])
    }

    It 'gives the core switch more neighbors than any other device, so MIRA picks it as the core' {
        $others = @($devices | Where-Object -FilterScript { $_['name'] -cne 'core-1' } | ForEach-Object -Process {
                @(Get-TestLinkedName -Topology $topology -Name $_['name']).Count
            })

        @(Get-TestLinkedName -Topology $topology -Name 'core-1').Count | Should-BeGreaterThan ($others | Measure-Object -Maximum).Maximum
    }

    It 'links the core to both distribution switches, and every access switch to one of them' {
        $core = @(Get-TestLinkedName -Topology $topology -Name 'core-1')
        Assert-MiraTestSequence -Actual @($core | Where-Object -FilterScript { $_ -clike 'dist-*' } | Sort-Object) -Expected @('dist-1', 'dist-2')

        foreach ($number in 1..6) {
            @(Get-TestLinkedName -Topology $topology -Name "acc-$number" | Where-Object -FilterScript { $_ -clike 'dist-*' }).Count | Should-Be 1
        }
    }

    It 'links every device but printers and hosts' {
        $unlinked = @($devices | Where-Object -FilterScript {
                $_['kind'] -cnotin @('Host', 'Printer') -and @(Get-TestLinkedName -Topology $topology -Name $_['name']).Count -eq 0
            } | ForEach-Object -Process { $_['name'] })

        $unlinked -join ', ' | Should-Be ''
    }

    It 'names the level that MIRA must find for every device' {
        $expected = @{
            CoreSwitch = 'Core'; DistributionSwitch = 'Distribution'; AccessSwitch = 'Access'; Router = 'Access'
            LinuxServer = 'Endpoint'; Printer = 'Endpoint'; Host = 'Endpoint'
        }
        $wrong = @($devices | Where-Object -FilterScript { $_['level'] -cne $expected[$_['kind']] } | ForEach-Object -Process { $_['name'] })

        $wrong -join ', ' | Should-Be ''
    }

    It 'has one unmanaged neighbor on an access switch, which is not one of the devices' {
        $neighbors = @($topology['unmanagedNeighbors'])

        $neighbors.Count | Should-Be 1
        Get-TestTopologyDevice -Topology $topology -Name $neighbors[0]['name'] | Should-BeNull
        @(Get-TestLinkedName -Topology $topology -Name $neighbors[0]['name']) -join ', ' | Should-Be 'acc-2'
    }
}

Describe 'lab/topologies/small-v2.json compared with small.json' {
    BeforeAll {
        $script:before = Get-TestTopology -Name 'small'
        $script:after = Get-TestTopology -Name 'small-v2'
        $script:beforeFlat = ConvertTo-TestFlatDevice -Topology $before
        $script:afterFlat = ConvertTo-TestFlatDevice -Topology $after
    }

    It 'removes one host and adds one' {
        $beforeNames = @($before['devices'] | ForEach-Object -Process { $_['name'] })
        $afterNames = @($after['devices'] | ForEach-Object -Process { $_['name'] })

        Assert-MiraTestSequence -Actual @($beforeNames | Where-Object -FilterScript { $_ -cnotin $afterNames }) -Expected @('host-20')
        Assert-MiraTestSequence -Actual @($afterNames | Where-Object -FilterScript { $_ -cnotin $beforeNames }) -Expected @('host-41')
        # A new host with an old address or MAC address would be a changed device.
        $beforeFlat.Values -ccontains $afterFlat['host-41.mac'] | Should-BeFalse
        $beforeFlat.Values -ccontains $afterFlat['host-41.addresses'] | Should-BeFalse
    }

    It 'changes one address, one firmware and one uptime, and nothing else' {
        $changed = @($beforeFlat.Keys | Where-Object -FilterScript { $_ -cnotlike 'host-20.*' -and $beforeFlat[$_] -cne $afterFlat[$_] } | Sort-Object)

        Assert-MiraTestSequence -Actual $changed -Expected @('host-10.addresses', 'prn-1.snmp.sysDescr', 'srv-1.snmp.uptimeSeconds')
        @($afterFlat.Keys | Where-Object -FilterScript { $_ -cnotlike 'host-41.*' -and -not $beforeFlat.Contains($_) }).Count | Should-Be 0
        [long]$afterFlat['srv-1.snmp.uptimeSeconds'] | Should-BeLessThan ([long]$beforeFlat['srv-1.snmp.uptimeSeconds'])
        $beforeFlat.Values -ccontains $afterFlat['host-10.addresses'] | Should-BeFalse
    }

    It 'moves one access switch to the other distribution switch, on the same port of its own' {
        $beforeLinks = @(Get-TestLinkText -Topology $before)
        $afterLinks = @(Get-TestLinkText -Topology $after)

        Assert-MiraTestSequence -Actual @($beforeLinks | Where-Object -FilterScript { $_ -cnotin $afterLinks }) -Expected @('dist-1:2-acc-1:1')
        Assert-MiraTestSequence -Actual @($afterLinks | Where-Object -FilterScript { $_ -cnotin $beforeLinks }) -Expected @('dist-2:5-acc-1:1')
    }

    It 'keeps the subnets and the unmanaged neighbor' {
        foreach ($key in @('subnets', 'unmanagedNeighbors')) {
            ConvertTo-Json -InputObject $after[$key] -Depth 10 | Should-BeString (ConvertTo-Json -InputObject $before[$key] -Depth 10) -CaseSensitive
        }
    }
}

Describe 'lab/topologies/small-nolldp.json compared with small.json' {
    It 'has the same devices and subnets, without links, unmanaged neighbors and levels' {
        $small = Get-TestTopology -Name 'small'
        $noLldp = Get-TestTopology -Name 'small-nolldp'

        $noLldp['links'].Count | Should-Be 0
        $noLldp['unmanagedNeighbors'].Count | Should-Be 0
        foreach ($device in $small['devices']) { $device['level'] = $null }
        foreach ($key in @('subnets', 'devices')) {
            ConvertTo-Json -InputObject $noLldp[$key] -Depth 10 | Should-BeString (ConvertTo-Json -InputObject $small[$key] -Depth 10) -CaseSensitive
        }
    }
}

Describe 'lab/topologies/large.json' {
    BeforeAll {
        $script:switches = (Get-TestTopology -Name 'large')['generated']['switches']
        $script:hosts = (Get-TestTopology -Name 'large')['generated']['hosts']
    }

    It 'has 500 switches and 5 000 hosts in 100 subnets' {
        $switches['core'] + $switches['distribution'] + $switches['access'] | Should-Be 500
        $hosts['count'] | Should-Be 5000
        $hosts['subnetCount'] | Should-Be 100
    }

    It 'gives the core switch more neighbors than a distribution switch, so MIRA picks it as the core' {
        $switches['core'] | Should-Be 1
        $switches['distribution'] | Should-BeGreaterThan ([math]::Ceiling($switches['access'] / $switches['distribution']) + 1)
    }

    It 'has room for every switch and host, and keeps the two ranges apart' {
        $address, $prefix = $switches['subnet'] -split '/'
        $firstSwitch = ConvertTo-TestAddressNumber -Address $address
        $firstHost, $hostPrefix = $hosts['firstSubnet'] -split '/'
        $hostSubnetSize = [math]::Pow(2, 32 - [int]$hostPrefix)
        $lastHost = (ConvertTo-TestAddressNumber -Address $firstHost) + $hosts['subnetCount'] * $hostSubnetSize - 1

        [math]::Pow(2, 32 - [int]$prefix) - 2 | Should-BeGreaterThanOrEqual 500
        # One address of each host subnet is the gateway.
        $hosts['subnetCount'] * ($hostSubnetSize - 3) | Should-BeGreaterThanOrEqual $hosts['count']
        $lastHost | Should-BeLessThan $firstSwitch
    }
}
