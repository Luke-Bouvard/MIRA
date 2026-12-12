# Shared functions of PoC 5 (task P0.8), dot-sourced by Measure-JsonScale.ps1 and Invoke-JsonScalePoc.ps1.
# The network model, the snapshot builder and the diff are PoC approximations of plan 5.3, 5.5, 5.7
# and 5.8. The module tasks P6.1, P6.2 and P6.4 write the real code.

Set-StrictMode -Version 3.0

$script:PocSwitchOui = 0x0c5a10
$script:PocHostOui = 0x3c2a50
$script:PocServerOui = 0x5c3b70
$script:PocSubnetBase = 0xC6120A00L   # 198.18.10.0, first endpoint subnet
$script:PocMgmtBase = 0xC6130000L     # 198.19.0.0, switch management addresses
$script:PocEndpointsPerSubnet = 200   # hosts .10 to .209 of each /24
$script:PocFirstHost = 10
$script:PocFirstFree = 210            # moved and added hosts take .210 and up
$script:PocOrdinal = [System.StringComparer]::Ordinal

function Get-PocMedian {
    param([double[]] $Value)
    $sorted = @($Value | Sort-Object)
    $middle = [math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { $sorted[$middle] } else { ($sorted[$middle - 1] + $sorted[$middle]) / 2 }
}

function ConvertFrom-PocNumber {
    # 32-bit number to dotted IPv4 text.
    param([long] $Number)
    '{0}.{1}.{2}.{3}' -f (($Number -shr 24) -band 255), (($Number -shr 16) -band 255), (($Number -shr 8) -band 255), ($Number -band 255)
}

function Get-PocMac {
    # Globally administered unicast MAC from an OUI and a 24-bit number, normalized as in plan 5.4.
    param([int] $Oui, [long] $Number)
    '{0:x6}{1:x6}' -f $Oui, $Number
}

function Get-PocSwitchId {
    param([hashtable] $Switch)
    'mac:' + (Get-PocMac -Oui $script:PocSwitchOui -Number $Switch.BaseMac)
}

function Get-PocEndpointId {
    # Primary id after plan 5.4 step 4: lowest interface MAC for SNMP hosts, ARP MAC, else the IP.
    param([hashtable] $Endpoint)
    if ($Endpoint.Kind -eq 'Snmp') { return 'mac:' + (Get-PocMac -Oui $script:PocServerOui -Number ($Endpoint.Mac + 1)) }
    if ($null -ne $Endpoint.Mac) { return 'mac:' + (Get-PocMac -Oui $script:PocHostOui -Number $Endpoint.Mac) }
    'ip:' + (ConvertFrom-PocNumber -Number $Endpoint.Ip)
}

function Get-PocSubnetId {
    param([int] $Subnet)
    'subnet:{0}/24' -f (ConvertFrom-PocNumber -Number ($script:PocSubnetBase + 256 * $Subnet))
}

function Get-PocNetworkModel {
    <#
    Lightweight description of one scan: switch and endpoint records as hashtables. One device in ten
    is a switch, as in the large lab (plan 7.2: 500 switches, 5 000 hosts). One core, one
    distribution switch per 25 switches, the rest access switches spread over the distribution
    switches. Endpoints fill /24 subnets with 200 hosts each. Every 20th endpoint answers SNMP
    (two servers, then a printer); every 10th plain host is seen by ICMP only and has no MAC.
    #>
    param([int] $DeviceCount, [int] $Seed)

    $random = [System.Random]::new($Seed)
    $switchCount = [math]::Max(4, [int][math]::Round($DeviceCount / 10))
    $distributionCount = [math]::Max(2, [int][math]::Ceiling($switchCount / 25))
    $nextPort = @{}
    $switches = [System.Collections.Generic.List[hashtable]]::new()
    for ($i = 0; $i -lt $switchCount; $i++) {
        $nextPort[$i] = 0
        if ($i -eq 0) {
            $kind = 'Core'; $name = 'sw-core-01'; $parent = -1
        } elseif ($i -le $distributionCount) {
            $kind = 'Distribution'; $name = 'sw-dist-{0:d2}' -f $i; $parent = 0
        } else {
            $kind = 'Access'; $name = 'sw-acc-{0:d3}' -f ($i - $distributionCount); $parent = 1 + (($i - $distributionCount - 1) % $distributionCount)
        }
        $parentPort = 0
        if ($parent -ge 0) {
            $nextPort[$parent]++
            $parentPort = $nextPort[$parent]
        }
        $switches.Add(@{
                Index         = $i
                Kind          = $kind
                Name          = $name
                BaseMac       = [long]$i * 64
                MgmtIp        = $script:PocMgmtBase + $i + 1
                Parent        = $parent
                ParentPort    = $parentPort
                UptimeSeconds = [long]$random.Next(100000, 30000000)
                Serial        = 'EXN{0:d8}' -f $random.Next(0, 99999999)
                SnmpVersion   = if ($i % 10 -eq 3) { 'V3' } else { 'V2c' }
            })
    }

    $endpointCount = $DeviceCount - $switchCount
    $subnetCount = [int][math]::Ceiling($endpointCount / $script:PocEndpointsPerSubnet)
    $nextFree = @{}
    for ($s = 0; $s -lt $subnetCount; $s++) { $nextFree[$s] = $script:PocFirstFree }
    $endpoints = [System.Collections.Generic.List[hashtable]]::new()
    for ($e = 0; $e -lt $endpointCount; $e++) {
        $subnet = [math]::Floor($e / $script:PocEndpointsPerSubnet)
        $ip = $script:PocSubnetBase + 256 * $subnet + $script:PocFirstHost + ($e % $script:PocEndpointsPerSubnet)
        if ($e % 20 -eq 0) {
            $printer = ([math]::Floor($e / 20) % 3) -eq 2
            $endpoints.Add(@{
                    Index         = $e
                    Kind          = 'Snmp'
                    Printer       = $printer
                    Name          = if ($printer) { 'prn-{0:d4}' -f $e } else { 'srv-{0:d4}' -f $e }
                    Mac           = [long]$e * 4
                    Ip            = $ip
                    Subnet        = $subnet
                    IcmpOnly      = $false
                    IcmpAlive     = $true
                    UptimeSeconds = [long]$random.Next(100000, 30000000)
                    Firmware      = '3.2.1'
                    Serial        = 'PRN{0:d8}' -f $random.Next(0, 99999999)
                    Errors        = if ($e % 400 -eq 40) { @('SNMP_TIMEOUT') } else { @() }
                })
        } else {
            $icmpOnly = ($e % 10) -eq 5
            $endpoints.Add(@{
                    Index         = $e
                    Kind          = 'Plain'
                    Printer       = $false
                    Name          = $null
                    Mac           = if ($icmpOnly) { $null } else { [long]$e }
                    Ip            = $ip
                    Subnet        = $subnet
                    IcmpOnly      = $icmpOnly
                    IcmpAlive     = $icmpOnly -or ($random.Next(0, 2) -eq 1)
                    UptimeSeconds = $null
                    Firmware      = $null
                    Serial        = $null
                    Errors        = @()
                })
        }
    }

    @{
        DeviceCount       = $DeviceCount
        DistributionCount = $distributionCount
        SubnetCount       = $subnetCount
        Switches          = $switches
        Endpoints         = $endpoints
        NextPort          = $nextPort
        NextFree          = $nextFree
    }
}

function Get-PocDifferenceModel {
    <#
    The next day's scan: a copy of the model with known changes, and the counts a correct diff must
    find. Every device's uptime grows by a day (no change). Changes: 1 % of plain hosts removed,
    1 % added, 1 % of plain hosts with a MAC get a new IP (Changed, not Removed plus Added), 5 % of
    SNMP hosts get new firmware (Description), 5 % of SNMP hosts and 2 % of switches reboot
    (lower uptime), and 1 % of access switches (at least one) move to the next distribution switch.
    #>
    param([hashtable] $Model)

    $nextPort = $Model.NextPort.Clone()
    $nextFree = $Model.NextFree.Clone()
    $changed = [System.Collections.Generic.HashSet[string]]::new($script:PocOrdinal)
    $removedCount = 0
    $linksAdded = 0
    $linksRemoved = 0

    $switches = [System.Collections.Generic.List[hashtable]]::new()
    $byIndex = @{}
    foreach ($original in $Model.Switches) {
        $node = $original.Clone()
        $node.UptimeSeconds += 86400
        if ($node.Index % 50 -eq 17) {
            $node.UptimeSeconds = 7200
            $null = $changed.Add((Get-PocSwitchId -Switch $node))
        }
        $switches.Add($node)
        $byIndex[$node.Index] = $node
    }
    $moved = @($switches | Where-Object { $_.Kind -eq 'Access' -and $_.Index % 100 -eq 42 })
    if ($moved.Count -eq 0) { $moved = @($switches | Where-Object { $_.Kind -eq 'Access' } | Select-Object -First 1) }
    foreach ($node in $moved) {
        $oldParent = $node.Parent
        $newParent = ($oldParent % $Model.DistributionCount) + 1
        $nextPort[$newParent]++
        $node.Parent = $newParent
        $node.ParentPort = $nextPort[$newParent]
        foreach ($index in @($node.Index, $oldParent, $newParent)) { $null = $changed.Add((Get-PocSwitchId -Switch $byIndex[$index])) }
        $linksAdded++
        $linksRemoved++
    }

    $endpoints = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($original in $Model.Endpoints) {
        $endpoint = $original.Clone()
        if ($endpoint.Kind -eq 'Plain' -and $endpoint.Index % 100 -eq 37) {
            $removedCount++
            $linksRemoved++
            continue
        }
        if ($null -ne $endpoint.UptimeSeconds) { $endpoint.UptimeSeconds += 86400 }
        if ($endpoint.Kind -eq 'Plain' -and -not $endpoint.IcmpOnly -and $endpoint.Index % 100 -eq 61) {
            $endpoint.Ip = $script:PocSubnetBase + 256 * $endpoint.Subnet + $nextFree[$endpoint.Subnet]
            $nextFree[$endpoint.Subnet]++
            $null = $changed.Add((Get-PocEndpointId -Endpoint $endpoint))
        }
        if ($endpoint.Kind -eq 'Snmp') {
            $slot = [math]::Floor($endpoint.Index / 20) % 20
            if ($slot -eq 7) {
                $endpoint.Firmware = '3.3.0'
                $null = $changed.Add((Get-PocEndpointId -Endpoint $endpoint))
            }
            if ($slot -eq 11) {
                $endpoint.UptimeSeconds = 3600
                $null = $changed.Add((Get-PocEndpointId -Endpoint $endpoint))
            }
        }
        $endpoints.Add($endpoint)
    }

    $addedCount = [math]::Max(1, [int][math]::Round($Model.Endpoints.Count / 100))
    for ($k = 0; $k -lt $addedCount; $k++) {
        $subnet = $k % $Model.SubnetCount
        $endpoints.Add(@{
                Index         = $Model.Endpoints.Count + $k
                Kind          = 'Plain'
                Printer       = $false
                Name          = $null
                Mac           = 0x800000L + $k
                Ip            = $script:PocSubnetBase + 256 * $subnet + $nextFree[$subnet]
                Subnet        = $subnet
                IcmpOnly      = $false
                IcmpAlive     = $true
                UptimeSeconds = $null
                Firmware      = $null
                Serial        = $null
                Errors        = @()
            })
        $nextFree[$subnet]++
        $linksAdded++
    }

    $difference = $Model.Clone()
    $difference.Switches = $switches
    $difference.Endpoints = $endpoints
    $difference.NextPort = $nextPort
    $difference.NextFree = $nextFree
    @{
        Model    = $difference
        Expected = [ordered]@{
            Added        = $addedCount
            Removed      = $removedCount
            Changed      = $changed.Count
            LinksAdded   = $linksAdded
            LinksRemoved = $linksRemoved
        }
    }
}

function Get-PocSortedText {
    param([System.Collections.Generic.IEnumerable[string]] $Value)
    $array = [System.Linq.Enumerable]::ToArray($Value)
    [System.Array]::Sort($array, $script:PocOrdinal)
    , $array
}

function Get-PocLinkKey {
    # Plan 5.5: one link per sorted deviceId:port pair.
    param([string] $AId, [string] $APort, [string] $BId, [string] $BPort)
    $a = '{0}:{1}' -f $AId, $APort
    $b = '{0}:{1}' -f $BId, $BPort
    if ([string]::CompareOrdinal($a, $b) -le 0) {
        [pscustomobject]@{ PSTypeName = 'Mira.Link'; Id = "lldp:$a|$b"; SourceId = $AId; SourcePort = $APort; TargetId = $BId; TargetPort = $BPort; Kind = 'Lldp'; Discovered = 'Lldp' }
    } else {
        [pscustomobject]@{ PSTypeName = 'Mira.Link'; Id = "lldp:$b|$a"; SourceId = $BId; SourcePort = $BPort; TargetId = $AId; TargetPort = $APort; Kind = 'Lldp'; Discovered = 'Lldp' }
    }
}

function ConvertTo-PocSnapshot {
    <#
    Builds the snapshot object of plan 5.7 from a network model: Mira.Device, Mira.Interface and
    Mira.Link objects in the property order of plan 5.3. Interface status changes from scan to scan
    (noise the diff must ignore). Devices and links come out unsorted: the caller sorts them.
    #>
    param([hashtable] $Model, [string] $ScanId, [datetime] $StartedAt, [int] $Seed)

    $random = [System.Random]::new($Seed)
    $lastSeen = $StartedAt.AddSeconds(90).ToString('o')
    $devices = [System.Collections.Generic.List[object]]::new()
    $links = [System.Collections.Generic.List[object]]::new()
    $byIndex = @{}
    $children = @{}
    foreach ($node in $Model.Switches) {
        $byIndex[$node.Index] = $node
        $children[$node.Index] = [System.Collections.Generic.List[hashtable]]::new()
    }
    foreach ($node in $Model.Switches) { if ($node.Parent -ge 0) { $children[$node.Parent].Add($node) } }

    $switchDescription = "Example Networks EX-4800 Series Software, Version 17.9.4a, RELEASE SOFTWARE (fc3)`r`nTechnical Support: https://support.example.com`r`nCopyright (c) 2008-2026 by Example Networks, Inc.`r`nCompiled Fri 20-Oct-26 10:44 by release"
    $core = $null
    foreach ($node in $Model.Switches) {
        $id = Get-PocSwitchId -Switch $node
        $baseMac = Get-PocMac -Oui $script:PocSwitchOui -Number $node.BaseMac
        $portUse = @{}
        $neighbors = [System.Collections.Generic.List[object]]::new()
        if ($node.Parent -ge 0) {
            $parent = $byIndex[$node.Parent]
            $portUse[49] = 'uplink ' + $parent.Name
            $neighbors.Add([pscustomobject]@{
                    LocalPortNum     = 49
                    ChassisIdSubtype = 4
                    ChassisId        = Get-PocMac -Oui $script:PocSwitchOui -Number $parent.BaseMac
                    PortIdSubtype    = 5
                    PortId           = 'Gi1/0/{0}' -f $node.ParentPort
                    PortDescription  = 'GigabitEthernet1/0/{0}' -f $node.ParentPort
                    SysName          = $parent.Name
                    SysCapEnabled    = @(if ($parent.Kind -eq 'Core') { 'Bridge', 'Router' } else { 'Bridge' })
                })
            $links.Add((Get-PocLinkKey -AId $id -APort 'Te1/1/1' -BId (Get-PocSwitchId -Switch $parent) -BPort ('Gi1/0/{0}' -f $node.ParentPort)))
        }
        foreach ($child in $children[$node.Index]) {
            $portUse[$child.ParentPort] = 'downlink ' + $child.Name
            $neighbors.Add([pscustomobject]@{
                    LocalPortNum     = $child.ParentPort
                    ChassisIdSubtype = 4
                    ChassisId        = Get-PocMac -Oui $script:PocSwitchOui -Number $child.BaseMac
                    PortIdSubtype    = 5
                    PortId           = 'Te1/1/1'
                    PortDescription  = 'TenGigabitEthernet1/1/1'
                    SysName          = $child.Name
                    SysCapEnabled    = @('Bridge')
                })
        }

        $interfaces = [System.Collections.Generic.List[object]]::new()
        $macs = [System.Collections.Generic.List[string]]::new()
        $macs.Add($baseMac)
        for ($port = 1; $port -le 52; $port++) {
            $mac = Get-PocMac -Oui $script:PocSwitchOui -Number ($node.BaseMac + $port)
            $macs.Add($mac)
            $tenGig = $port -gt 48
            $used = $portUse.ContainsKey($port)
            $interfaces.Add([pscustomobject]@{
                    PSTypeName  = 'Mira.Interface'
                    IfIndex     = 1000 + $port
                    Name        = if ($tenGig) { 'Te1/1/{0}' -f ($port - 48) } else { 'Gi1/0/{0}' -f $port }
                    Description = if ($tenGig) { 'TenGigabitEthernet1/1/{0}' -f ($port - 48) } else { 'GigabitEthernet1/0/{0}' -f $port }
                    Alias       = if ($used) { $portUse[$port] } else { $null }
                    Type        = 6
                    MacAddress  = $mac
                    SpeedMbps   = if ($tenGig) { 10000 } else { 1000 }
                    AdminStatus = 'Up'
                    OperStatus  = if ($used -or $random.Next(0, 10) -lt 6) { 'Up' } else { 'Down' }
                })
        }
        $ipNumbers = [System.Collections.Generic.List[long]]::new()
        $ipNumbers.Add($node.MgmtIp)
        if ($node.Kind -eq 'Core') {
            for ($s = 0; $s -lt $Model.SubnetCount; $s++) {
                $ipNumbers.Add($script:PocSubnetBase + 256 * $s + 1)
                $interfaces.Add([pscustomobject]@{
                        PSTypeName  = 'Mira.Interface'
                        IfIndex     = 5000 + $s
                        Name        = 'Vl{0}' -f (10 + $s)
                        Description = 'Vlan{0}' -f (10 + $s)
                        Alias       = 'users {0}' -f (10 + $s)
                        Type        = 53
                        MacAddress  = $baseMac
                        SpeedMbps   = 1000
                        AdminStatus = 'Up'
                        OperStatus  = 'Up'
                    })
            }
        }
        $ipNumbers.Sort()
        $ips = [string[]]@(foreach ($number in $ipNumbers) { ConvertFrom-PocNumber -Number $number })
        $aliases = [System.Collections.Generic.List[string]]::new()
        $aliases.Add('basemac:' + $baseMac)
        foreach ($mac in $macs) { $aliases.Add('mac:' + $mac) }
        foreach ($ip in $ips) { $aliases.Add('ip:' + $ip) }
        $isCore = $node.Kind -eq 'Core'
        $device = [pscustomobject]@{
            PSTypeName       = 'Mira.Device'
            Id               = $id
            Aliases          = Get-PocSortedText -Value $aliases
            DisplayName      = $node.Name
            Name             = $node.Name
            PrimaryIp        = ConvertFrom-PocNumber -Number $node.MgmtIp
            IpAddresses      = $ips
            MacAddresses     = Get-PocSortedText -Value $macs
            ChassisId        = $baseMac
            ChassisIdSubtype = 4
            SysObjectId      = '1.3.6.1.4.1.32473.1.4800'
            Description      = $switchDescription
            Model            = 'EX-4800-48P'
            SerialNumber     = $node.Serial
            Location         = 'Building A, floor {0}, rack {1}' -f ($node.Index % 5), ($node.Index % 40)
            Contact          = 'netops@example.com'
            UptimeSeconds    = $node.UptimeSeconds
            Role             = if ($isCore) { 'Router' } else { 'Switch' }
            Capabilities     = @(if ($isCore) { 'Bridge', 'Router' } else { 'Bridge' })
            Interfaces       = $interfaces.ToArray()
            LldpNeighbors    = $neighbors.ToArray()
            Level            = switch ($node.Kind) { 'Core' { 0 } 'Distribution' { 1 } default { 2 } }
            LevelName        = $node.Kind
            Reachability     = [pscustomobject]@{ Icmp = $true; Snmp = $true; SnmpVersion = $node.SnmpVersion; RoundTripMs = $random.Next(0, 3) }
            VendorProfile    = 'generic'
            Sources          = @('Icmp', 'Lldp', 'Snmp')
            Errors           = @()
            LastSeen         = $lastSeen
        }
        if ($isCore) { $core = $device }
        $devices.Add($device)
    }

    for ($s = 0; $s -lt $Model.SubnetCount; $s++) {
        $subnetId = Get-PocSubnetId -Subnet $s
        $links.Add([pscustomobject]@{ PSTypeName = 'Mira.Link'; Id = ('{0}|{1}' -f $core.Id, $subnetId); SourceId = $core.Id; SourcePort = ('Vl{0}' -f (10 + $s)); TargetId = $subnetId; TargetPort = $null; Kind = 'Subnet'; Discovered = 'IpAddrTable' })
    }

    foreach ($endpoint in $Model.Endpoints) {
        $id = Get-PocEndpointId -Endpoint $endpoint
        $ip = ConvertFrom-PocNumber -Number $endpoint.Ip
        $interfaces = [System.Collections.Generic.List[object]]::new()
        $macs = [System.Collections.Generic.List[string]]::new()
        if ($endpoint.Kind -eq 'Snmp') {
            $ports = if ($endpoint.Printer) { 1 } else { 2 }
            if (-not $endpoint.Printer) {
                $interfaces.Add([pscustomobject]@{ PSTypeName = 'Mira.Interface'; IfIndex = 1; Name = 'lo'; Description = 'lo'; Alias = $null; Type = 24; MacAddress = $null; SpeedMbps = 10; AdminStatus = 'Up'; OperStatus = 'Up' })
            }
            for ($port = 1; $port -le $ports; $port++) {
                $mac = Get-PocMac -Oui $script:PocServerOui -Number ($endpoint.Mac + $port)
                $macs.Add($mac)
                $interfaces.Add([pscustomobject]@{
                        PSTypeName  = 'Mira.Interface'
                        IfIndex     = 1 + $port
                        Name        = 'eth{0}' -f ($port - 1)
                        Description = if ($endpoint.Printer) { 'Example Ethernet controller' } else { 'Intel Corporation Ethernet Controller X710 for 10GbE SFP+' }
                        Alias       = $null
                        Type        = 6
                        MacAddress  = $mac
                        SpeedMbps   = if ($endpoint.Printer) { 1000 } else { 10000 }
                        AdminStatus = 'Up'
                        OperStatus  = if ($port -eq 1 -or $random.Next(0, 2) -eq 1) { 'Up' } else { 'Down' }
                    })
            }
        } elseif ($null -ne $endpoint.Mac) {
            $macs.Add((Get-PocMac -Oui $script:PocHostOui -Number $endpoint.Mac))
        }
        $aliases = [System.Collections.Generic.List[string]]::new()
        foreach ($mac in $macs) { $aliases.Add('mac:' + $mac) }
        $aliases.Add('ip:' + $ip)
        $snmp = $endpoint.Kind -eq 'Snmp'
        $snmpUp = $snmp -and @($endpoint.Errors).Count -eq 0
        $description = $null
        if ($snmp) {
            $description = if ($endpoint.Printer) {
                'Example LaserWriter 4200 series; firmware {0}; serial {1}' -f $endpoint.Firmware, $endpoint.Serial
            } else {
                'Linux {0} 6.8.0-49-generic #49-Ubuntu SMP PREEMPT_DYNAMIC Mon Nov  4 02:06:24 UTC 2026 x86_64 (agent {1})' -f $endpoint.Name, $endpoint.Firmware
            }
        }
        $sources = if ($snmp) { @('Icmp', 'RouterArp', 'Snmp') } elseif ($endpoint.IcmpOnly) { @('Icmp') } elseif ($endpoint.IcmpAlive) { @('Icmp', 'RouterArp') } else { @('RouterArp') }
        $devices.Add([pscustomobject]@{
                PSTypeName       = 'Mira.Device'
                Id               = $id
                Aliases          = Get-PocSortedText -Value $aliases
                DisplayName      = if ($snmp) { $endpoint.Name } else { $ip }
                Name             = $endpoint.Name
                PrimaryIp        = $ip
                IpAddresses      = @($ip)
                MacAddresses     = Get-PocSortedText -Value $macs
                ChassisId        = $null
                ChassisIdSubtype = $null
                SysObjectId      = if ($snmp) { if ($endpoint.Printer) { '1.3.6.1.4.1.32473.2.4200' } else { '1.3.6.1.4.1.8072.3.2.10' } } else { $null }
                Description      = $description
                Model            = if ($endpoint.Printer) { 'LaserWriter 4200' } else { $null }
                SerialNumber     = if ($endpoint.Printer) { $endpoint.Serial } else { $null }
                Location         = if ($snmp) { 'Building A, floor {0}' -f ($endpoint.Subnet % 5) } else { $null }
                Contact          = if ($snmp) { 'it@example.com' } else { $null }
                UptimeSeconds    = $endpoint.UptimeSeconds
                Role             = 'Host'
                Capabilities     = @(if ($snmp) { 'Station' })
                Interfaces       = $interfaces.ToArray()
                LldpNeighbors    = @()
                Level            = 4
                LevelName        = 'Endpoint'
                Reachability     = [pscustomobject]@{ Icmp = $endpoint.IcmpAlive; Snmp = $snmpUp; SnmpVersion = if ($snmpUp) { 'V2c' } else { $null }; RoundTripMs = if ($endpoint.IcmpAlive) { $random.Next(0, 6) } else { $null } }
                VendorProfile    = if ($snmp) { if ($endpoint.Printer) { 'generic' } else { 'netsnmp' } } else { $null }
                Sources          = @($sources)
                Errors           = @($endpoint.Errors)
                LastSeen         = $lastSeen
            })
        $subnetId = Get-PocSubnetId -Subnet $endpoint.Subnet
        $links.Add([pscustomobject]@{ PSTypeName = 'Mira.Link'; Id = ('{0}|{1}' -f $subnetId, $id); SourceId = $subnetId; SourcePort = $null; TargetId = $id; TargetPort = $null; Kind = 'Subnet'; Discovered = 'IpAddrTable' })
    }

    $subnets = [string[]]@(for ($s = 0; $s -lt $Model.SubnetCount; $s++) { (Get-PocSubnetId -Subnet $s).Substring(7) })
    [pscustomobject]@{
        SchemaVersion = 1
        ScanId        = $ScanId
        MiraVersion   = '0.1.0'
        StartedAt     = $StartedAt.ToString('o')
        FinishedAt    = $StartedAt.AddSeconds(95.1234567).ToString('o')
        Parameters    = [pscustomobject]@{ Subnets = @('198.19.0.0/22') + $subnets; Exclude = @(); SnmpEnabled = $true; CredentialNames = @('lab-v2c', 'lab-v3') }
        Summary       = [pscustomobject]@{
            DevicesFound       = $devices.Count
            UnmanagedNeighbors = 0
            SnmpDevices        = @($devices | Where-Object { $_.Reachability.Snmp }).Count
            TopologyMode       = 'Hierarchical'
        }
        Devices       = $devices.ToArray()
        Links         = $links.ToArray()
    }
}

function Write-PocFileAtomic {
    # Plan 5.7: temp file in the same folder, then move over the target. On Unix the temp file is
    # created with mode 600 (UnixCreateMode), so no other user can open it, not even during the
    # write. File.WriteAllText would create it with 0666 minus the umask (0644 here) until a later
    # chmod. A failed write or move removes the temp file.
    param([string] $Path, [string] $Text)
    $folder = [System.IO.Path]::GetDirectoryName($Path)
    $temp = [System.IO.Path]::Combine($folder, ('.{0}.{1}.tmp' -f [System.IO.Path]::GetFileName($Path), [guid]::NewGuid().ToString('N')))
    $options = [System.IO.FileStreamOptions]::new()
    $options.Mode = [System.IO.FileMode]::CreateNew
    $options.Access = [System.IO.FileAccess]::Write
    if (-not $IsWindows) { $options.UnixCreateMode = [System.IO.UnixFileMode]'UserRead, UserWrite' }
    try {
        $stream = [System.IO.FileStream]::new($temp, $options)
        try {
            $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($Text)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
        [System.IO.File]::Move($temp, $Path, $true)
    } catch {
        # File.Exists does not throw for a missing folder, so the original error is kept.
        if ([System.IO.File]::Exists($temp)) { [System.IO.File]::Delete($temp) }
        throw
    }
}

function Restore-PocTypeName {
    # What P6.2 does after ConvertFrom-Json: the type names that ConvertTo-Json does not keep.
    param([object] $Snapshot)
    foreach ($device in $Snapshot.Devices) {
        $device.PSObject.TypeNames.Insert(0, 'Mira.Device')
        foreach ($interface in $device.Interfaces) { $interface.PSObject.TypeNames.Insert(0, 'Mira.Interface') }
    }
    foreach ($link in $Snapshot.Links) { $link.PSObject.TypeNames.Insert(0, 'Mira.Link') }
}

function Get-PocCompareKey {
    # The compared properties of plan 5.8 as comparable values. Sets become sorted, joined text.
    param([object] $Device, [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[string]]] $NeighborMap)
    $macs = [System.Collections.Generic.SortedSet[string]]::new($script:PocOrdinal)
    foreach ($mac in $Device.MacAddresses) {
        # Locally administered MACs are ignored between scans (plan 5.4).
        if (([System.Convert]::ToInt32($mac.Substring(0, 2), 16) -band 2) -eq 0) { $null = $macs.Add($mac) }
    }
    $names = [System.Collections.Generic.SortedSet[string]]::new($script:PocOrdinal)
    foreach ($interface in $Device.Interfaces) { if ($null -ne $interface.Name) { $null = $names.Add($interface.Name) } }
    $neighbors = $null
    if (-not $NeighborMap.TryGetValue($Device.Id, [ref]$neighbors)) { $neighbors = [System.Collections.Generic.List[string]]::new() }
    [ordered]@{
        Name          = $Device.Name
        Model         = $Device.Model
        Description   = $Device.Description
        SerialNumber  = $Device.SerialNumber
        IpAddresses   = [string]::Join(',', [System.Collections.Generic.SortedSet[string]]::new([string[]]@($Device.IpAddresses), $script:PocOrdinal))
        MacAddresses  = [string]::Join(',', $macs)
        Interfaces    = [string]::Join(',', $names)
        Level         = $Device.Level
        Neighbors     = [string]::Join(',', [System.Collections.Generic.SortedSet[string]]::new($neighbors, $script:PocOrdinal))
        SnmpReachable = $Device.Reachability.Snmp
    }
}

function Get-PocNeighborMap {
    param([object[]] $Link)
    $map = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[string]]]::new($script:PocOrdinal)
    foreach ($item in $Link) {
        foreach ($pair in @(, @($item.SourceId, $item.TargetId)) + @(, @($item.TargetId, $item.SourceId))) {
            $list = $null
            if (-not $map.TryGetValue($pair[0], [ref]$list)) {
                $list = [System.Collections.Generic.List[string]]::new()
                $map[$pair[0]] = $list
            }
            $list.Add($pair[1])
        }
    }
    , $map
}

function Test-PocStrongAlias {
    param([string] $Alias)
    $Alias.StartsWith('mac:', [System.StringComparison]::Ordinal) -or $Alias.StartsWith('basemac:', [System.StringComparison]::Ordinal) -or $Alias.StartsWith('chassis:', [System.StringComparison]::Ordinal)
}

function Compare-PocSnapshot {
    <#
    Hashtable diff after plan 5.8. Match each device of the newer scan by Id; else by the reference
    device with most shared strong aliases; else, only without strong aliases, by IP with a
    reference device that has no strong alias either. Compares the logical keys of 5.8, adds
    Rebooted for a lower uptime, and compares links by key.
    #>
    param([object] $Reference, [object] $Difference)

    $refById = [System.Collections.Generic.Dictionary[string, object]]::new($script:PocOrdinal)
    $refByAlias = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[object]]]::new($script:PocOrdinal)
    $refByIp = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[object]]]::new($script:PocOrdinal)
    foreach ($device in $Reference.Devices) {
        $refById[$device.Id] = $device
        $strong = $false
        foreach ($alias in $device.Aliases) {
            if (Test-PocStrongAlias -Alias $alias) {
                $strong = $true
                $list = $null
                if (-not $refByAlias.TryGetValue($alias, [ref]$list)) {
                    $list = [System.Collections.Generic.List[object]]::new()
                    $refByAlias[$alias] = $list
                }
                $list.Add($device)
            }
        }
        if (-not $strong) {
            foreach ($ip in $device.IpAddresses) {
                $list = $null
                if (-not $refByIp.TryGetValue($ip, [ref]$list)) {
                    $list = [System.Collections.Generic.List[object]]::new()
                    $refByIp[$ip] = $list
                }
                $list.Add($device)
            }
        }
    }

    $matched = [System.Collections.Generic.HashSet[string]]::new($script:PocOrdinal)
    $pairs = [System.Collections.Generic.List[object]]::new()
    $unmatched = [System.Collections.Generic.List[object]]::new()
    foreach ($device in $Difference.Devices) {
        $match = $null
        if ($refById.TryGetValue($device.Id, [ref]$match)) {
            $null = $matched.Add($match.Id)
            $pairs.Add(@($match, $device))
        } else {
            $unmatched.Add($device)
        }
    }

    $ambiguous = 0
    $added = [System.Collections.Generic.List[object]]::new()
    foreach ($device in $unmatched) {
        $score = [System.Collections.Generic.Dictionary[string, int]]::new($script:PocOrdinal)
        $hasStrong = $false
        foreach ($alias in $device.Aliases) {
            if (-not (Test-PocStrongAlias -Alias $alias)) { continue }
            $hasStrong = $true
            $candidates = $null
            if ($refByAlias.TryGetValue($alias, [ref]$candidates)) {
                foreach ($candidate in $candidates) {
                    if ($matched.Contains($candidate.Id)) { continue }
                    $current = 0
                    $null = $score.TryGetValue($candidate.Id, [ref]$current)
                    $score[$candidate.Id] = $current + 1
                }
            }
        }
        $match = $null
        if ($score.Count -gt 0) {
            if ($score.Count -gt 1) { $ambiguous++ }
            $best = $null
            foreach ($entry in $score.GetEnumerator()) {
                if ($null -eq $best -or $entry.Value -gt $best.Value -or ($entry.Value -eq $best.Value -and [string]::CompareOrdinal($entry.Key, $best.Key) -lt 0)) { $best = $entry }
            }
            $match = $refById[$best.Key]
        } elseif (-not $hasStrong) {
            $candidates = [System.Collections.Generic.List[object]]::new()
            foreach ($ip in $device.IpAddresses) {
                $list = $null
                if ($refByIp.TryGetValue($ip, [ref]$list)) {
                    foreach ($candidate in $list) { if (-not $matched.Contains($candidate.Id)) { $candidates.Add($candidate) } }
                }
            }
            if ($candidates.Count -gt 1) { $ambiguous++ }
            if ($candidates.Count -gt 0) { $match = $candidates[0] }
        }
        if ($null -eq $match) {
            $added.Add([pscustomobject]@{ PSTypeName = 'Mira.DeviceChange'; ChangeType = 'Added'; DeviceId = $device.Id; DisplayName = $device.DisplayName; Properties = @() })
        } else {
            $null = $matched.Add($match.Id)
            $pairs.Add(@($match, $device))
        }
    }

    $removed = [System.Collections.Generic.List[object]]::new()
    foreach ($device in $Reference.Devices) {
        if (-not $matched.Contains($device.Id)) {
            $removed.Add([pscustomobject]@{ PSTypeName = 'Mira.DeviceChange'; ChangeType = 'Removed'; DeviceId = $device.Id; DisplayName = $device.DisplayName; Properties = @() })
        }
    }

    $refNeighbors = Get-PocNeighborMap -Link $Reference.Links
    $diffNeighbors = Get-PocNeighborMap -Link $Difference.Links
    $changed = [System.Collections.Generic.List[object]]::new()
    foreach ($pair in $pairs) {
        $old = $pair[0]
        $new = $pair[1]
        $oldKey = Get-PocCompareKey -Device $old -NeighborMap $refNeighbors
        $newKey = Get-PocCompareKey -Device $new -NeighborMap $diffNeighbors
        $properties = [System.Collections.Generic.List[object]]::new()
        foreach ($name in $oldKey.Keys) {
            if (-not [object]::Equals($oldKey[$name], $newKey[$name])) {
                $properties.Add([pscustomobject]@{ Name = $name; Old = $oldKey[$name]; New = $newKey[$name] })
            }
        }
        if ($null -ne $old.UptimeSeconds -and $null -ne $new.UptimeSeconds -and $new.UptimeSeconds -lt $old.UptimeSeconds) {
            $properties.Add([pscustomobject]@{ Name = 'Rebooted'; Old = $old.UptimeSeconds; New = $new.UptimeSeconds })
        }
        if ($properties.Count -gt 0) {
            $changed.Add([pscustomobject]@{ PSTypeName = 'Mira.DeviceChange'; ChangeType = 'Changed'; DeviceId = $new.Id; DisplayName = $new.DisplayName; Properties = $properties.ToArray() })
        }
    }

    $refLinks = [System.Collections.Generic.HashSet[string]]::new($script:PocOrdinal)
    foreach ($link in $Reference.Links) { $null = $refLinks.Add($link.Id) }
    $diffLinks = [System.Collections.Generic.HashSet[string]]::new($script:PocOrdinal)
    foreach ($link in $Difference.Links) { $null = $diffLinks.Add($link.Id) }
    $linksAdded = [System.Collections.Generic.List[object]]::new()
    foreach ($link in $Difference.Links) { if (-not $refLinks.Contains($link.Id)) { $linksAdded.Add($link) } }
    $linksRemoved = [System.Collections.Generic.List[object]]::new()
    foreach ($link in $Reference.Links) { if (-not $diffLinks.Contains($link.Id)) { $linksRemoved.Add($link) } }

    [pscustomobject]@{
        PSTypeName       = 'Mira.ScanDiff'
        ReferenceScanId  = $Reference.ScanId
        DifferenceScanId = $Difference.ScanId
        Added            = $added.ToArray()
        Removed          = $removed.ToArray()
        Changed          = $changed.ToArray()
        LinksAdded       = $linksAdded.ToArray()
        LinksRemoved     = $linksRemoved.ToArray()
        AmbiguousMatches = $ambiguous
    }
}
