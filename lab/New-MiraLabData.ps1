#Requires -Version 7.6
<#
.SYNOPSIS
    Turns a lab topology into data for snmpsim and into the results that MIRA must find.
.DESCRIPTION
    Reads a file of lab/topologies and writes to the output folder (plan section 7.2):

    snmpsim/            The data of the two snmpsim processes, one .snmprec file per endpoint. v2c/ is
                        for snmpsim-command-responder-lite, v3/<device>/ for snmpsim-command-responder.
    lab.manifest.json   What the lab needs to run: the addresses to assign and the endpoints. It names
                        the credentials, but holds none of their values.
    expected.json       What a scan of the lab must find. It comes from the topology alone and uses no
                        MIRA code, so the integration tests can check MIRA against it.

    The script refuses a topology that the lab cannot simulate, or in which MIRA could not find a
    device or its MAC address, and then writes nothing. Files of an earlier run are replaced. A folder
    snmpsim that this script did not write is never deleted.

    The names of some files and folders hold a community, because snmpsim finds its data that way. The
    credentials must therefore be canary values.
.PARAMETER Topology
    The topology file, such as lab/topologies/small.json. large.json is refused: it is written as a
    snapshot from task P9.5 on.
.PARAMETER OutputPath
    The folder for the results. Defaults to lab/out. It is created when it does not exist.
.PARAMETER AccountPath
    The file with the lab credentials. Defaults to lab/credentials.psd1.
.OUTPUTS
    An object with Topology, ManifestPath and ExpectedPath.
.NOTES
    lab.manifest.json: each endpoint has the process that serves it (v2c or v3), its transportId, the
    names of the credentials it accepts and the dataPath of that process or engine. The endpoints are
    in command line order. In the v3 process each device is one engine.

    expected.json: "name" is the name in the topology file, and "snmp.data.sysName" the one that the
    device sends. "mac" identifies the device. "snmp" is null for a device without SNMP, and
    "snmp.data" for one that gives the scan no data. "errors" are the codes in Errors of the device,
    "eventCodes" the failures that the log must show for its address: a device that never answers has
    no Errors, but is logged as SNMP_TIMEOUT. The log can hold more codes, such as SNMP_SAME_DEVICE for
    the second address of a router, and SNMP_TIMEOUT for a version that a device does not speak.
    "links" are the LLDP links that a readable device reports.
.EXAMPLE
    ./lab/New-MiraLabData.ps1 -Topology ./lab/topologies/small.json

    Writes the data of the small lab to lab/out.
.EXAMPLE
    ./lab/New-MiraLabData.ps1 -Topology ./lab/topologies/small-v2.json -OutputPath ./out/lab-v2

    Writes the data of the changed lab to another folder.
#>
[CmdletBinding()]
[OutputType([pscustomobject])]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string] $Topology,

    [ValidateNotNullOrEmpty()]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath 'out'),

    [ValidateNotNullOrEmpty()]
    [string] $AccountPath = (Join-Path -Path $PSScriptRoot -ChildPath 'credentials.psd1')
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

# The unprivileged SNMP port of the lab.
[int] $script:SnmpPort = 1161
# snmpsim numbers the endpoints of a process below this OID, in command line order.
[string] $script:TransportPrefix = '1.3.6.1.6.1.1'
[string] $script:Location = 'Lab rack 1'
[string] $script:Contact = 'lab@example.invalid'
# More than the highest Snmp.MaxRepetitions (100), so that no bulk request of another walk reaches the
# dropped record behind these rows.
[int] $script:FillerCount = 101

# How each kind of device looks. MainName is the interface with the MAC address of the device, and
# MainType its ifType: 6 Ethernet, 136 VLAN, 161 link aggregation. Services is sysServices.
# LldpCapability is the first byte of the LLDP capabilities, or $null for a kind without LLDP.
[hashtable] $switchProfile = @{
    MainName = 'Vlan1'; MainType = 136; PortName = 'Gi0/'; PortDescription = 'GigabitEthernet0/'
    Services = 2; LldpCapability = '20'; Capabilities = @('Bridge'); Role = 'Switch'
}
[hashtable] $script:KindProfile = @{
    CoreSwitch         = $switchProfile
    DistributionSwitch = $switchProfile
    AccessSwitch       = $switchProfile
    Router             = @{
        MainName = 'mgmt0'; MainType = 6; PortName = 'Gi0/'; PortDescription = 'GigabitEthernet0/'
        Services = 76; LldpCapability = '08'; Capabilities = @('Router'); Role = 'Router'
    }
    LinuxServer        = @{
        MainName = 'bond0'; MainType = 161; PortName = 'eth'; PortDescription = 'eth'
        Services = 72; LldpCapability = '01'; Capabilities = @('StationOnly'); Role = 'Host'
    }
    Printer            = @{
        MainName = 'lan0'; MainType = 6; PortName = 'lan'; PortDescription = 'lan'
        Services = 72; LldpCapability = $null; Capabilities = @(); Role = 'Host'
    }
    # Only an LLDP neighbor, so it needs no more than this.
    AccessPoint        = @{ PortName = 'eth'; PortDescription = 'eth'; LldpCapability = '10'; Capabilities = @('WlanAccessPoint') }
}

function ConvertTo-MiraLabAddressNumber {
    # The number of an IPv4 address, for sorting and for subnets.
    [OutputType([long])]
    param([Parameter(Mandatory)] [string] $Address)
    [long] $number = 0
    foreach ($octet in $Address.Split('.')) { $number = $number * 256 + [int]$octet }
    $number
}

function ConvertTo-MiraLabSubnet {
    # A subnet of the topology with its first and last address as numbers, and its netmask.
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)] [System.Collections.IDictionary] $Subnet)
    [string] $address, [int] $prefix = $Subnet['cidr'].Split('/')
    [long] $size = [long]1 -shl (32 - $prefix)
    [long] $first = ConvertTo-MiraLabAddressNumber -Address $address
    [long] $mask = 4294967296 - $size
    [pscustomobject]@{
        Cidr    = $Subnet['cidr']
        Use     = $Subnet['use']
        First   = $first
        Last    = $first + $size - 1
        IsValid = $first % $size -eq 0
        Netmask = @(24, 16, 8, 0 | ForEach-Object -Process { ($mask -shr $_) -band 255 }) -join '.'
    }
}

function Find-MiraLabSubnet {
    # The subnet in which the address can belong to a host. Nothing for a network or broadcast address.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Address,
        [Parameter(Mandatory)] [object[]] $Subnet
    )
    [long] $number = ConvertTo-MiraLabAddressNumber -Address $Address
    $Subnet | Where-Object -FilterScript { $number -gt $_.First -and $number -lt $_.Last } | Select-Object -First 1
}

function Get-MiraLabTopologyProblem {
    # What the schema cannot check: one text per reason why the lab cannot use this topology.
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Topology,
        [Parameter(Mandatory)] [object[]] $Subnet
    )
    foreach ($item in $Subnet) {
        if (-not $item.IsValid) { "$($item.Cidr) is not a network address." }
        foreach ($other in $Subnet) {
            if ($item -eq $other) { break }
            if ($item.First -le $other.Last -and $other.First -le $item.Last) { "$($item.Cidr) overlaps $($other.Cidr)." }
        }
    }

    [object[]] $devices = $Topology['devices']
    [object[]] $everyone = @($devices) + @($Topology['unmanagedNeighbors'])
    [object[]] $names = @($everyone | ForEach-Object -Process { $_['name'] })
    [object[]] $macs = @($everyone | ForEach-Object -Process { $_['mac'] })
    [object[]] $addresses = @($devices | ForEach-Object -Process { $_['addresses'] })
    foreach ($values in @($names, $macs, $addresses)) {
        $values | Group-Object | Where-Object -Property Count -GT -Value 1 | ForEach-Object -Process { "$($_.Name) is used more than once." }
    }

    # The subnets of which the scan reads the ARP table.
    [object[]] $routed = @(
        $devices | Where-Object -FilterScript { $_['kind'] -ceq 'Router' -and $_['snmp']['accepts'].Values -ccontains 'scan' } |
            ForEach-Object -Process { $_['addresses'] } |
            ForEach-Object -Process { Find-MiraLabSubnet -Address $_ -Subnet $Subnet }
    )
    [hashtable] $ports = @{}
    foreach ($neighbor in $Topology['unmanagedNeighbors']) { $ports[$neighbor['name']] = 1 }
    foreach ($device in $devices) {
        [string] $name = $device['name']
        [System.Collections.IDictionary] $snmp = $device['snmp']
        [bool] $isRead = $null -ne $snmp -and $snmp['accepts'].Values -ccontains 'scan'
        foreach ($address in $device['addresses']) {
            # Untyped: $null means that no subnet has the address.
            $found = Find-MiraLabSubnet -Address $address -Subnet $Subnet
            if ($null -eq $found) {
                "${name}: $address is not a host address of a listed subnet."
            } elseif (-not $isRead -and $found -notin $routed) {
                "${name}: no router that the scan can read has an address in the subnet of $address, so nothing would tell its MAC address."
            }
        }
        [object[]] $claimed = @(
            if ($snmp) { $snmp['addresses'] }
            foreach ($gateway in $device['virtualGateways']) { $gateway['address'] }
        )
        foreach ($address in $claimed) {
            if ($address -cnotin $device['addresses']) { "${name}: $address is not one of its addresses." }
        }
        if ($snmp) {
            if (-not $device['ping']) { "${name}: a device with SNMP must answer ping, because the lab assigns its address." }
            [int] $addressCount = @($device['addresses']).Count
            if ($addressCount -gt 1 -and $addressCount -gt $snmp['ports']) { "${name}: $addressCount addresses need at least $addressCount ports." }
            if ($snmp['slow'] -and -not $snmp['model']) { "${name}: a slow device needs a model, because that is the record it never answers." }
            if ($null -ne $KindProfile[$device['kind']]['LldpCapability']) { $ports[$name] = $snmp['ports'] }
        }
    }

    $used = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($link in $Topology['links']) {
        [string] $text = "$($link['from']):$($link['fromPort'])-$($link['to']):$($link['toPort'])"
        foreach ($end in @('from', 'to')) {
            [string] $name = $link[$end]
            [int] $port = $link["${end}Port"]
            if (-not $ports.ContainsKey($name)) {
                "Link ${text}: $name cannot have a link, because it is not a device or neighbor with LLDP."
            } elseif ($port -gt $ports[$name]) {
                "Link ${text}: $name has no port $port."
            } elseif (-not $used.Add("${name}:$port")) {
                "Link ${text}: port $port of $name has more than one link."
            }
        }
    }
}

function Read-MiraLabTopology {
    # The topology file as dictionaries, checked with the schema and with Get-MiraLabTopologyProblem.
    [OutputType([System.Collections.IDictionary])]
    param([Parameter(Mandatory)] [string] $Path)
    [string] $text = [System.IO.File]::ReadAllText($Path)
    [string] $schema = [System.IO.File]::ReadAllText((Join-Path -Path $PSScriptRoot -ChildPath 'schema/topology.v1.schema.json'))
    # Untyped: -ErrorVariable fills it with a list of error records.
    $schemaErrors = $null
    if (-not (Test-Json -Json $text -Schema $schema -ErrorAction SilentlyContinue -ErrorVariable schemaErrors)) {
        [string] $reason = @($schemaErrors | Select-Object -First 3 | ForEach-Object -Process { $_.Exception.Message }) -join ' '
        throw "$Path does not match lab/schema/topology.v1.schema.json. $reason"
    }
    [System.Collections.IDictionary] $data = $text | ConvertFrom-Json -AsHashtable
    if ($data.Contains('generated')) {
        throw "The topology $($data['name']) has only counts and is never simulated. Task P9.5 adds its snapshot."
    }
    [object[]] $subnets = @($data['subnets'] | ForEach-Object -Process { ConvertTo-MiraLabSubnet -Subnet $_ })
    [string[]] $problems = @(Get-MiraLabTopologyProblem -Topology $data -Subnet $subnets)
    if ($problems.Count -gt 0) {
        throw "The lab cannot use ${Path}: $($problems -join ' ')"
    }
    $data
}

function Read-MiraLabCredential {
    # The lab credentials. A message names the setting and never its value: it could be a real secret.
    [OutputType([hashtable])]
    param([Parameter(Mandatory)] [string] $Path)
    [hashtable] $data = Import-PowerShellDataFile -LiteralPath $Path
    foreach ($version in @('v3', 'v2c')) {
        [string[]] $keys = ($version -ceq 'v3') ? @('AuthPassword', 'PrivacyPassword') : @('Community')
        [string[]] $plainKeys = ($version -ceq 'v3') ? @('Name', 'UserName', 'AuthProtocol', 'PrivacyProtocol') : @('Name')
        foreach ($set in @('scan', 'other')) {
            # These become arguments of snmpsim, so a space could add an option.
            foreach ($key in $plainKeys) {
                if ($data[$set][$version][$key] -cnotmatch '\A[A-Za-z0-9-]+\z') {
                    throw "$set.$version.$key in the lab credentials must hold only letters, digits and hyphens."
                }
            }
            foreach ($key in $keys) {
                if ($data[$set][$version][$key] -cnotmatch '\AMIRA-CANARY-[A-Za-z0-9-]+\z') {
                    throw "$set.$version.$key in the lab credentials must start with MIRA-CANARY- and hold only letters, digits and hyphens."
                }
            }
        }
        if ($data['scan'][$version][$keys[0]] -ceq $data['other'][$version][$keys[0]]) {
            throw "The $version credentials scan and other are the same, so the lab could not tell them apart."
        }
    }
    $data
}

function Get-MiraLabLink {
    # The links of a device, seen from that device.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Topology,
        [Parameter(Mandatory)] [string] $Name
    )
    [object[]] $everyone = @($Topology['devices']) + @($Topology['unmanagedNeighbors'])
    [object[]] $links = @(foreach ($link in $Topology['links']) {
            if ($link['from'] -ceq $Name) { [pscustomobject]@{ Port = $link['fromPort']; Peer = $link['to']; PeerPort = $link['toPort'] } }
            if ($link['to'] -ceq $Name) { [pscustomobject]@{ Port = $link['toPort']; Peer = $link['from']; PeerPort = $link['fromPort'] } }
        })
    foreach ($link in ($links | Sort-Object -Property Port)) {
        [System.Collections.IDictionary] $peer = $everyone | Where-Object -FilterScript { $_['name'] -ceq $link.Peer }
        [hashtable] $kind = $KindProfile[$peer['kind']]
        [pscustomobject]@{
            Port                = $link.Port
            PeerName            = $peer['name']
            PeerSysName         = $peer['snmp'] ? $peer['snmp']['sysName'] : $peer['name']
            PeerMac             = $peer['mac']
            PeerPortName        = "$($kind['PortName'])$($link.PeerPort)"
            PeerPortDescription = "$($kind['PortDescription'])$($link.PeerPort)"
            PeerCapability      = $kind['LldpCapability']
            PeerCapabilities    = [string[]]$kind['Capabilities']
        }
    }
}

function Get-MiraLabInterface {
    # The interfaces of a device: loopback on a server, the one with the MAC address of the device, then
    # the numbered ports. A port has another ifIndex than its number, because LLDP uses the number.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Device,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Link
    )
    [hashtable] $kind = $KindProfile[$Device['kind']]
    if ($Device['kind'] -ceq 'LinuxServer') {
        [pscustomobject]@{
            IfIndex = 1; Name = 'lo'; Description = 'lo'; Alias = ''; Type = 24; Mac = $null; SpeedMbps = 10; IsUp = $true; Address = '127.0.0.1'
        }
    }
    [object[]] $addresses = $Device['addresses']
    [pscustomobject]@{
        IfIndex = 2; Name = $kind['MainName']; Description = $kind['MainName']; Alias = 'management'; Type = $kind['MainType']
        Mac = $Device['mac']; SpeedMbps = 1000; IsUp = $true; Address = $addresses[0]
    }
    foreach ($port in 1..$Device['snmp']['ports']) {
        # Untyped: $null means that nothing is connected.
        $connected = $Link | Where-Object -Property Port -EQ -Value $port
        # The second address is on port 2, and so on: port 1 is the uplink.
        # Untyped: $null means that the port has no address.
        $address = ($port -ge 2 -and $port -le $addresses.Count) ? $addresses[$port - 1] : $null
        [pscustomobject]@{
            IfIndex     = 100 + $port
            Name        = "$($kind['PortName'])$port"
            Description = "$($kind['PortDescription'])$port"
            Alias       = $connected ? "to $($connected.PeerName)" : ''
            Type        = 6
            Mac         = '{0}{1:x2}' -f $Device['mac'].Substring(0, 10), $port
            SpeedMbps   = 1000
            IsUp        = $null -ne $connected -or $null -ne $address
            Address     = $address
        }
    }
}

function ConvertTo-MiraLabTextRecord {
    # The tag and value of a text. snmpsim removes spaces at the end of plain text and reads the file as
    # ISO-8859-1, so every text that is not plain ASCII is written as its UTF-8 bytes.
    [OutputType([string])]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Text)
    if ($Text -cmatch '\A([\x20-\x7e]*[\x21-\x7e])?\z') {
        "4|$Text"
    } else {
        "4x|$([System.Convert]::ToHexStringLower([System.Text.Encoding]::UTF8.GetBytes($Text)))"
    }
}

function Get-MiraLabRecord {
    # Every line of the .snmprec file of a device, in the order of the OIDs.
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Topology,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Device,
        [Parameter(Mandatory)] [object[]] $Subnet
    )
    [hashtable] $kind = $KindProfile[$Device['kind']]
    [System.Collections.IDictionary] $snmp = $Device['snmp']
    [object[]] $links = @(Get-MiraLabLink -Topology $Topology -Name $Device['name'])
    [object[]] $interfaces = @(Get-MiraLabInterface -Device $Device -Link $links)
    [string] $mac = $Device['mac']
    [bool] $isRouter = $Device['kind'] -ceq 'Router'
    [hashtable] $records = @{}

    # The system group and ipForwarding.
    [string] $system = '1.3.6.1.2.1.1'
    $records["$system.1.0"] = ConvertTo-MiraLabTextRecord -Text $snmp['sysDescr']
    $records["$system.2.0"] = "6|$($snmp['sysObjectId'])"
    $records["$system.3.0"] = "67|$([long]$snmp['uptimeSeconds'] * 100)"
    $records["$system.4.0"] = ConvertTo-MiraLabTextRecord -Text $Contact
    $records["$system.5.0"] = ConvertTo-MiraLabTextRecord -Text $snmp['sysName']
    $records["$system.6.0"] = ConvertTo-MiraLabTextRecord -Text $Location
    $records["$system.7.0"] = "2|$($kind['Services'])"
    $records['1.3.6.1.2.1.4.1.0'] = $isRouter ? '2|1' : '2|2'

    # ifTable, ifXTable and ipAddrTable.
    $records['1.3.6.1.2.1.2.1.0'] = "2|$($interfaces.Count)"
    foreach ($interface in $interfaces) {
        [int] $index = $interface.IfIndex
        $records["1.3.6.1.2.1.2.2.1.1.$index"] = "2|$index"
        $records["1.3.6.1.2.1.2.2.1.2.$index"] = ConvertTo-MiraLabTextRecord -Text $interface.Description
        $records["1.3.6.1.2.1.2.2.1.3.$index"] = "2|$($interface.Type)"
        $records["1.3.6.1.2.1.2.2.1.6.$index"] = $interface.Mac ? "4x|$($interface.Mac)" : '4|'
        $records["1.3.6.1.2.1.2.2.1.7.$index"] = '2|1'
        $records["1.3.6.1.2.1.2.2.1.8.$index"] = $interface.IsUp ? '2|1' : '2|2'
        $records["1.3.6.1.2.1.31.1.1.1.1.$index"] = ConvertTo-MiraLabTextRecord -Text $interface.Name
        $records["1.3.6.1.2.1.31.1.1.1.15.$index"] = "66|$($interface.SpeedMbps)"
        $records["1.3.6.1.2.1.31.1.1.1.18.$index"] = ConvertTo-MiraLabTextRecord -Text $interface.Alias
        if ($interface.Address) {
            [string] $address = $interface.Address
            [string] $netmask = ($address -ceq '127.0.0.1') ? '255.0.0.0' : (Find-MiraLabSubnet -Address $address -Subnet $Subnet).Netmask
            $records["1.3.6.1.2.1.4.20.1.1.$address"] = "64|$address"
            $records["1.3.6.1.2.1.4.20.1.2.$address"] = "2|$index"
            $records["1.3.6.1.2.1.4.20.1.3.$address"] = "64|$netmask"
        }
    }

    # The ARP table of a router (ipNetToPhysicalTable): every other device in its subnets, and the
    # virtual MAC address of each gateway. The index is ifIndex, 1 for IPv4, the length and the address.
    if ($isRouter) {
        [object[]] $entries = @(
            foreach ($interface in ($interfaces | Where-Object -Property Address)) {
                [pscustomobject] $connected = Find-MiraLabSubnet -Address $interface.Address -Subnet $Subnet
                foreach ($other in ($Topology['devices'] | Where-Object -FilterScript { $_['name'] -cne $Device['name'] })) {
                    foreach ($address in $other['addresses']) {
                        if ((Find-MiraLabSubnet -Address $address -Subnet $Subnet) -eq $connected) {
                            # Type 3 is dynamic.
                            [pscustomobject]@{ IfIndex = $interface.IfIndex; Address = $address; Mac = $other['mac']; Type = 3 }
                        }
                    }
                }
                foreach ($gateway in ($Device['virtualGateways'] | Where-Object -FilterScript { $_['address'] -ceq $interface.Address })) {
                    # Type 5 is local: an address of the router itself.
                    [pscustomobject]@{ IfIndex = $interface.IfIndex; Address = $gateway['address']; Mac = $gateway['mac']; Type = 5 }
                }
            }
        )
        foreach ($entry in $entries) {
            [string] $index = "$($entry.IfIndex).1.4.$($entry.Address)"
            $records["1.3.6.1.2.1.4.35.1.4.$index"] = "4x|$($entry.Mac)"
            $records["1.3.6.1.2.1.4.35.1.6.$index"] = "2|$($entry.Type)"
            # State 1 is reachable.
            $records["1.3.6.1.2.1.4.35.1.7.$index"] = '2|1'
        }
    }

    # The bridge address of a switch.
    if ($Device['kind'] -clike '*Switch') { $records['1.3.6.1.2.1.17.1.1.0'] = "4x|$mac" }

    # ENTITY-MIB: one chassis (class 3).
    [string] $entity = '1.3.6.1.2.1.47.1.1.1.1'
    if ($snmp['model'] -or $snmp['serialNumber']) {
        $records["$entity.2.1"] = ConvertTo-MiraLabTextRecord -Text 'Chassis'
        $records["$entity.5.1"] = '2|3'
        if ($snmp['serialNumber']) { $records["$entity.11.1"] = ConvertTo-MiraLabTextRecord -Text $snmp['serialNumber'] }
        $records["$entity.12.1"] = ConvertTo-MiraLabTextRecord -Text 'MIRA lab'
        if ($snmp['model']) { $records["$entity.13.1"] = ConvertTo-MiraLabTextRecord -Text $snmp['model'] }
    }
    if ($snmp['slow']) {
        # snmpsim drops an answer with a wait above 99999 ms, also a whole bulk answer that would hold the
        # record. So it is the last record of the file, in the last table that MIRA reads. The rows of
        # entPhysicalMfgName, which MIRA does not read, keep it out of reach of the walk before it.
        foreach ($row in 1..$FillerCount) { $records["$entity.12.$row"] = ConvertTo-MiraLabTextRecord -Text 'MIRA lab' }
        # As bytes, because the settings of the delay are separated by commas.
        [string] $bytes = [System.Convert]::ToHexStringLower([System.Text.Encoding]::UTF8.GetBytes($snmp['model']))
        $records["$entity.13.1"] = "4:delay|hexvalue=$bytes,wait=100000"
    }

    # The LLDP-MIB. A device without a link has none of it.
    [string] $lldp = '1.0.8802.1.1.2.1'
    if ($links.Count -gt 0) {
        # Chassis id subtype 4 is a MAC address, port id subtype 5 the name of the interface.
        $records["$lldp.3.1.0"] = '2|4'
        $records["$lldp.3.2.0"] = "4x|$mac"
        $records["$lldp.3.3.0"] = ConvertTo-MiraLabTextRecord -Text $snmp['sysName']
        $records["$lldp.3.4.0"] = ConvertTo-MiraLabTextRecord -Text $snmp['sysDescr']
        $records["$lldp.3.5.0"] = "4x|$($kind['LldpCapability'])00"
        $records["$lldp.3.6.0"] = "4x|$($kind['LldpCapability'])00"
        foreach ($port in 1..$snmp['ports']) {
            $records["$lldp.3.7.1.2.$port"] = '2|5'
            $records["$lldp.3.7.1.3.$port"] = ConvertTo-MiraLabTextRecord -Text "$($kind['PortName'])$port"
            $records["$lldp.3.7.1.4.$port"] = ConvertTo-MiraLabTextRecord -Text "$($kind['PortDescription'])$port"
        }
        foreach ($link in $links) {
            # The index is the time mark, the number of the local port and the number of the neighbor.
            [string] $index = "0.$($link.Port).1"
            $records["$lldp.4.1.1.4.$index"] = '2|4'
            $records["$lldp.4.1.1.5.$index"] = "4x|$($link.PeerMac)"
            $records["$lldp.4.1.1.6.$index"] = '2|5'
            $records["$lldp.4.1.1.7.$index"] = ConvertTo-MiraLabTextRecord -Text $link.PeerPortName
            $records["$lldp.4.1.1.8.$index"] = ConvertTo-MiraLabTextRecord -Text $link.PeerPortDescription
            $records["$lldp.4.1.1.9.$index"] = ConvertTo-MiraLabTextRecord -Text $link.PeerSysName
            $records["$lldp.4.1.1.12.$index"] = "4x|$($link.PeerCapability)00"
        }
    }

    # snmpsim needs the numeric order of the OIDs.
    $sorted = [System.Collections.Generic.SortedDictionary[string, string]]::new([System.StringComparer]::Ordinal)
    foreach ($oid in $records.Keys) {
        [string] $key = @($oid.Split('.') | ForEach-Object -Process { $_.PadLeft(10, '0') }) -join '.'
        $sorted[$key] = "$oid|$($records[$oid])"
    }
    $sorted.Values
}

function Get-MiraLabEndpoint {
    # The endpoints of both processes, in command line order.
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Topology,
        [Parameter(Mandatory)] [hashtable] $Account
    )
    [object[]] $agents = @($Topology['devices'] | Where-Object -FilterScript { $_['snmp'] })
    foreach ($process in @('v2c', 'v3')) {
        [int] $number = 0
        foreach ($device in $agents) {
            [System.Collections.IDictionary] $accepts = $device['snmp']['accepts']
            # A device that speaks SNMPv3 needs the full snmpsim, also for its SNMPv2c.
            if ($accepts.Contains('v3') -ne ($process -ceq 'v3')) { continue }
            [string[]] $names = @(foreach ($version in @('v3', 'v2c')) {
                    if ($accepts.Contains($version)) { $Account[$accepts[$version]][$version]['Name'] }
                })
            foreach ($address in $device['snmp']['addresses']) {
                [ordered]@{
                    device      = $device['name']
                    process     = $process
                    transportId = "$TransportPrefix.$number"
                    address     = $address
                    credentials = $names
                    dataPath    = ($process -ceq 'v3') ? "snmpsim/v3/$($device['name'])" : 'snmpsim/v2c'
                }
                $number++
            }
        }
    }
}

function Get-MiraLabDataFile {
    # The .snmprec files of one endpoint, relative to the output folder, with their text.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Endpoint,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Accepted,
        [Parameter(Mandatory)] [hashtable] $Account,
        [Parameter(Mandatory)] [string] $Text
    )
    [string] $folder = $Endpoint['dataPath']
    [string] $file = "$($Endpoint['transportId']).snmprec"
    [string] $community = $Accepted.Contains('v2c') ? $Account[$Accepted['v2c']]['v2c']['Community'] : ''
    if ($Endpoint['process'] -ceq 'v2c') {
        [pscustomobject]@{ Path = "$folder/$community/$file"; Text = $Text }
        return
    }
    [pscustomobject]@{ Path = "$folder/$file"; Text = $Text }
    if ($community) {
        # The full snmpsim looks for the data of a community under its MD5 hash. The file with the name of
        # the community only registers it, and its record shows when snmpsim finds no file for an endpoint.
        [string] $hash = [System.Convert]::ToHexStringLower([System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::ASCII.GetBytes($community)))
        [pscustomobject]@{ Path = "$folder/$community.snmprec"; Text = "1.3.6.1.2.1.1.5.0|4|unmapped-endpoint`n" }
        [pscustomobject]@{ Path = "$folder/$hash/$file"; Text = $Text }
    }
}

function Get-MiraLabExpectedSnmp {
    # What a scan must read from a device over SNMP, or $null for a device without SNMP.
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Topology,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Device,
        [Parameter(Mandatory)] [object[]] $Subnet
    )
    [System.Collections.IDictionary] $snmp = $Device['snmp']
    if ($null -eq $snmp) { return $null }

    # MIRA tries SNMPv3 first. A device that refuses it says so, and keeps that error when SNMPv2c works.
    [System.Collections.IDictionary] $accepts = $snmp['accepts']
    # Untyped: $null means that the device accepts no credential of the scan.
    $version = ($accepts['v3'] -ceq 'scan') ? 'V3' : (($accepts['v2c'] -ceq 'scan') ? 'V2c' : $null)
    [string[]] $errors = @(
        if ($accepts['v3'] -ceq 'other') { 'SNMP_AUTH_FAILED' }
        if ($null -ne $version -and $snmp['slow']) { 'SNMP_WALK_PARTIAL' }
    )
    [string[]] $eventCodes = @($errors; if ($null -eq $version -and $errors.Count -eq 0) { 'SNMP_TIMEOUT' })
    # Untyped: $null means that the scan reads nothing.
    $data = $null
    if ($null -ne $version) {
        [hashtable] $kind = $KindProfile[$Device['kind']]
        [object[]] $links = @(Get-MiraLabLink -Topology $Topology -Name $Device['name'])
        # A printer shows its capabilities in no way, and a server only over LLDP.
        [bool] $hasCapability = $links.Count -gt 0 -or $kind['Role'] -cne 'Host'
        $data = [ordered]@{
            sysName       = $snmp['sysName']
            sysObjectId   = $snmp['sysObjectId']
            sysDescr      = $snmp['sysDescr']
            location      = $Location
            contact       = $Contact
            uptimeSeconds = $snmp['uptimeSeconds']
            model         = $snmp['slow'] ? $null : $snmp['model']
            serialNumber  = $snmp['serialNumber']
            chassisId     = ($links.Count -gt 0) ? $Device['mac'] : $null
            role          = $kind['Role']
            capabilities  = [string[]]@(if ($hasCapability) { $kind['Capabilities'] })
            subnets       = [string[]]@($Device['addresses'] | ForEach-Object -Process { (Find-MiraLabSubnet -Address $_ -Subnet $Subnet).Cidr } | Select-Object -Unique)
            interfaces    = [object[]]@(foreach ($interface in (Get-MiraLabInterface -Device $Device -Link $links)) {
                    [ordered]@{
                        ifIndex     = $interface.IfIndex
                        name        = $interface.Name
                        description = $interface.Description
                        # The device sends an empty text, which counts as no value.
                        alias       = $interface.Alias ? $interface.Alias : $null
                        type        = $interface.Type
                        mac         = $interface.Mac
                        speedMbps   = $interface.SpeedMbps
                        adminStatus = 'Up'
                        operStatus  = $interface.IsUp ? 'Up' : 'Down'
                    }
                })
            neighbors     = [object[]]@(foreach ($link in $links) {
                    [ordered]@{
                        localPort    = "$($kind['PortName'])$($link.Port)"
                        chassisId    = $link.PeerMac
                        port         = $link.PeerPortName
                        sysName      = $link.PeerSysName
                        capabilities = $link.PeerCapabilities
                    }
                })
        }
    }
    [ordered]@{ version = $version; errors = $errors; eventCodes = $eventCodes; data = $data }
}

function Get-MiraLabExpected {
    # The content of expected.json.
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Topology,
        [Parameter(Mandatory)] [object[]] $Subnet
    )
    [object[]] $devices = @(foreach ($device in $Topology['devices']) {
            # Untyped: $null means that the device has no SNMP.
            $snmp = Get-MiraLabExpectedSnmp -Topology $Topology -Device $device -Subnet $Subnet
            [bool] $isRead = $null -ne $snmp -and $null -ne $snmp['data']
            [ordered]@{
                name         = $device['name']
                kind         = $device['kind']
                mac          = $device['mac']
                macAddresses = [string[]]@($isRead ? ($snmp['data']['interfaces'] | ForEach-Object -Process { $_['mac'] } | Where-Object -FilterScript { $_ }) : $device['mac'])
                ipAddresses  = [string[]]@($device['addresses'] | Sort-Object -Property { ConvertTo-MiraLabAddressNumber -Address $_ })
                ping         = $device['ping']
                level        = $device['level']
                snmp         = $snmp
            }
        })

    # Only a device that MIRA reads reports its links.
    [string[]] $readNames = @($devices | Where-Object -FilterScript { $_['snmp'] -and $_['snmp']['data'] } | ForEach-Object -Process { $_['name'] })
    [hashtable] $kinds = @{}
    foreach ($item in @($Topology['devices']) + @($Topology['unmanagedNeighbors'])) { $kinds[$item['name']] = $KindProfile[$item['kind']] }
    [object[]] $links = @(foreach ($link in $Topology['links']) {
            if ($link['from'] -cin $readNames -or $link['to'] -cin $readNames) {
                [ordered]@{
                    from     = $link['from']
                    fromPort = "$($kinds[$link['from']]['PortName'])$($link['fromPort'])"
                    to       = $link['to']
                    toPort   = "$($kinds[$link['to']]['PortName'])$($link['toPort'])"
                }
            }
        })
    [string[]] $linkedNames = @($links | ForEach-Object -Process { $_['from'], $_['to'] })
    [object[]] $unmanaged = @(foreach ($neighbor in $Topology['unmanagedNeighbors']) {
            if ($neighbor['name'] -cin $linkedNames) {
                [ordered]@{ name = $neighbor['name']; mac = $neighbor['mac']; level = $neighbor['level'] }
            }
        })
    [object[]] $subnets = @(foreach ($item in $Subnet) {
            [object[]] $members = @($Topology['devices'] | Where-Object -FilterScript {
                    @($_['addresses'] | Where-Object -FilterScript { (Find-MiraLabSubnet -Address $_ -Subnet $Subnet) -eq $item }).Count -gt 0
                })
            [ordered]@{
                cidr    = $item.Cidr
                use     = $item.Use
                routers = [string[]]@($members | Where-Object -FilterScript { $_['kind'] -ceq 'Router' } | ForEach-Object -Process { $_['name'] })
                devices = $members.Count
            }
        })
    [ordered]@{
        schemaVersion      = 1
        topology           = $Topology['name']
        topologyMode       = ($links.Count -gt 0) ? 'Hierarchical' : 'Free'
        counts             = [ordered]@{
            devices            = $devices.Count
            snmpDevicesRead    = $readNames.Count
            unmanagedNeighbors = $unmanaged.Count
            links              = $links.Count
            subnets            = $subnets.Count
        }
        subnets            = $subnets
        devices            = $devices
        unmanagedNeighbors = $unmanaged
        links              = $links
    }
}

function Write-MiraLabFile {
    # Writes a text with LF line endings as UTF-8, and creates its folder.
    [OutputType([System.Void])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Text
    )
    $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
    [System.IO.File]::WriteAllText($Path, $Text.Replace("`r`n", "`n"))
}

# Everything is read, checked and made in memory first, so a problem leaves the old files as they were.
[string] $topologyPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Topology)
[string] $outputFolder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutputPath)
[System.Collections.IDictionary] $network = Read-MiraLabTopology -Path $topologyPath
[hashtable] $labAccount = Read-MiraLabCredential -Path $PSCmdlet.GetUnresolvedProviderPathFromPSPath($AccountPath)
[object[]] $labSubnets = @($network['subnets'] | ForEach-Object -Process { ConvertTo-MiraLabSubnet -Subnet $_ })
[object[]] $endpoints = @(Get-MiraLabEndpoint -Topology $network -Account $labAccount)

[object[]] $dataFiles = @(foreach ($device in ($network['devices'] | Where-Object -FilterScript { $_['snmp'] })) {
        [string] $recordText = (@(Get-MiraLabRecord -Topology $network -Device $device -Subnet $labSubnets) -join "`n") + "`n"
        foreach ($endpoint in ($endpoints | Where-Object -FilterScript { $_['device'] -ceq $device['name'] })) {
            Get-MiraLabDataFile -Endpoint $endpoint -Accepted $device['snmp']['accepts'] -Account $labAccount -Text $recordText
        }
    })
[System.Collections.Specialized.OrderedDictionary] $manifest = [ordered]@{
    schemaVersion   = 1
    topology        = $network['name']
    port            = $SnmpPort
    scanCredentials = [string[]]@('v3', 'v2c' | ForEach-Object -Process { $labAccount['scan'][$_]['Name'] })
    addresses       = [string[]]@(
        $network['devices'] | Where-Object -FilterScript { $_['ping'] } | ForEach-Object -Process { $_['addresses'] } |
            Sort-Object -Property { ConvertTo-MiraLabAddressNumber -Address $_ }
    )
    endpoints       = $endpoints
}
[System.Collections.Specialized.OrderedDictionary] $expected = Get-MiraLabExpected -Topology $network -Subnet $labSubnets

[string] $manifestPath = Join-Path -Path $outputFolder -ChildPath 'lab.manifest.json'
[string] $expectedPath = Join-Path -Path $outputFolder -ChildPath 'expected.json'
# The old data is deleted as a whole, so it must be data of this script and not, for example, a copy of
# the snmpsim project.
[string] $dataFolder = Join-Path -Path $outputFolder -ChildPath 'snmpsim'
if (Test-Path -LiteralPath $dataFolder) {
    [string[]] $foreign = @(Get-ChildItem -LiteralPath $dataFolder -Force | Where-Object -Property Name -CNotIn -Value 'v2c', 'v3' | ForEach-Object -Process { $_.Name })
    if ($foreign.Count -gt 0) {
        throw "$dataFolder holds $($foreign -join ', '), which was not written by this script. Choose another -OutputPath."
    }
}
# A file that is left of another topology would answer on the wrong endpoint. The manifest goes first and
# comes back last, so a manifest means that all other files are there.
foreach ($name in @('lab.manifest.json', 'expected.json', 'snmpsim')) {
    [string] $oldPath = Join-Path -Path $outputFolder -ChildPath $name
    if (Test-Path -LiteralPath $oldPath) { Remove-Item -LiteralPath $oldPath -Recurse -Force }
}
foreach ($file in $dataFiles) { Write-MiraLabFile -Path (Join-Path -Path $outputFolder -ChildPath $file.Path) -Text $file.Text }
Write-MiraLabFile -Path $expectedPath -Text "$(ConvertTo-Json -InputObject $expected -Depth 10)`n"
Write-MiraLabFile -Path $manifestPath -Text "$(ConvertTo-Json -InputObject $manifest -Depth 10)`n"

[pscustomobject]@{
    Topology     = $network['name']
    ManifestPath = $manifestPath
    ExpectedPath = $expectedPath
}
