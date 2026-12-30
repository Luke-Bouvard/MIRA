function ConvertTo-MiraMergedDevice {
    <#
    .SYNOPSIS
        Builds one device from the partial devices that belong to it.

    .DESCRIPTION
        Each value comes from the best result that has it (plan section 5.4): SNMP before ARP before
        ICMP. Of the SNMP results of a router on several addresses, the one that was read in full
        counts first. Interfaces and LLDP neighbors each come from one result as a whole.

        Aliases, addresses, subnets, capabilities, sources and errors are those of all results. All
        lists are sorted: addresses and subnets by number, interfaces by IfIndex, neighbors by local
        port and the rest as plain text.

        PrimaryIp is the lowest address that answered SNMP, else the lowest that answered a ping, else
        the lowest. An SNMPv3 agent that refused every credential did answer, so its address counts
        before the ping.

    .PARAMETER Id
        The Id of the device, from Resolve-MiraPrimaryId.

    .PARAMETER Partial
        The partial devices of this device.

    .PARAMETER LastSeen
        The start of the scan, in ISO 8601 UTC.

    .EXAMPLE
        ConvertTo-MiraMergedDevice -Id 'mac:00a0c9123456' -Partial $icmp, $arp -LastSeen '2026-11-24T10:15:00Z'

        Returns a device with the round trip time of the ping and the MAC address of the ARP entry.

    .EXAMPLE
        (ConvertTo-MiraMergedDevice -Id $id -Partial $full, $identityOnly -LastSeen $startedAt).Interfaces

        Returns the interfaces of the full result of a router.

    .OUTPUTS
        Mira.Device
    #>
    [CmdletBinding()]
    [OutputType('Mira.Device')]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Id,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.Device')]
        [object[]] $Partial,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $LastSeen
    )

    [System.StringComparer] $ordinal = [System.StringComparer]::Ordinal

    # The best result first. The key holds one digit per question and then the address, so it sorts as text.
    [object[]] $ordered = $Partial
    if ($ordered.Count -gt 1) {
        [string[]] $keys = @(foreach ($item in $ordered) {
                [int] $rank = if ('Snmp' -cin $item.Sources) { 0 } elseif ('Arp' -cin $item.Sources -or 'RouterArp' -cin $item.Sources) { 1 } else { 2 }
                [int] $refused = $item.Reachability.Snmp ? 0 : 1
                [int] $short = $item.Interfaces.Count -gt 0 ? 0 : 1
                [string[]] $octets = @(foreach ($octet in "$($item.PrimaryIp)".Split('.')) { $octet.PadLeft(3, '0') })
                "$rank$refused$short $($octets -join '.')"
            })
        # Results with the same key: only their content tells them apart, whatever their order.
        if ([System.Collections.Generic.HashSet[string]]::new($keys).Count -lt $keys.Count) {
            for ([int] $index = 0; $index -lt $keys.Count; $index++) {
                $keys[$index] = "$($keys[$index]) $(ConvertTo-Json -InputObject $ordered[$index] -Depth 6 -Compress)"
            }
        }
        # The number at the end keeps results with the same content apart. Not [array]::Sort with two
        # arrays: PowerShell sorts a copy of the second one.
        $byKey = [System.Collections.Generic.SortedDictionary[string, object]]::new($ordinal)
        for ([int] $index = 0; $index -lt $keys.Count; $index++) {
            $byKey.Add("$($keys[$index]) $index", $ordered[$index])
        }
        $ordered = @($byKey.Values)
    }

    [hashtable] $sets = @{}
    foreach ($name in @('Aliases', 'MacAddresses', 'Capabilities', 'Sources', 'Errors')) {
        $set = [System.Collections.Generic.SortedSet[string]]::new($ordinal)
        foreach ($item in $ordered) {
            $set.UnionWith([string[]]$item.$name)
        }
        $sets[$name] = [string[]]@($set)
    }
    # [version] compares four numbers, and is much faster here than a call per address.
    $addresses = [System.Collections.Generic.SortedDictionary[version, string]]::new()
    $subnets = [System.Collections.Generic.SortedDictionary[string, string]]::new($ordinal)
    foreach ($item in $ordered) {
        foreach ($address in $item.IpAddresses) {
            $addresses[[version]::Parse($address)] = $address
        }
        foreach ($subnet in $item.Subnets) {
            [string[]] $parts = @(foreach ($part in $subnet.Split([char[]]@('.', '/'))) { $part.PadLeft(3, '0') })
            $subnets[$parts -join '.'] = $subnet
        }
    }

    [hashtable] $deviceParameters = @{
        Id            = $Id
        Alias         = $sets['Aliases']
        Source        = $sets['Sources']
        MacAddress    = $sets['MacAddresses']
        Capability    = $sets['Capabilities']
        IpAddress     = [string[]]@($addresses.Values)
        Subnet        = [string[]]@($subnets.Values)
        IcmpReachable = @($ordered.Reachability.Icmp) -contains $true
        SnmpReachable = @($ordered.Reachability.Snmp) -contains $true
        LastSeen      = $LastSeen
    }
    $deviceParameters['EventCode'] = $sets['Errors']
    # The lowest address of each kind of answer. The kinds are in the order in which they count.
    $answers = [System.Collections.Generic.SortedDictionary[int, version]]::new()
    foreach ($item in $ordered) {
        # The first value of each property that has one.
        foreach ($name in @('Name', 'SysObjectId', 'Description', 'Model', 'SerialNumber', 'Location', 'Contact', 'UptimeSeconds', 'VendorProfile')) {
            if ($null -ne $item.$name -and -not $deviceParameters.ContainsKey($name)) {
                $deviceParameters[$name] = $item.$name
            }
        }
        # An id and its subtype belong together.
        if ($null -ne $item.ChassisId -and -not $deviceParameters.ContainsKey('ChassisId')) {
            $deviceParameters['ChassisId'] = $item.ChassisId
            $deviceParameters['ChassisIdSubtype'] = $item.ChassisIdSubtype
        }
        if ($item.Role -cne 'Unknown' -and -not $deviceParameters.ContainsKey('Role')) {
            $deviceParameters['Role'] = $item.Role
        }
        foreach ($name in @('SnmpVersion', 'RoundTripMs')) {
            if ($null -ne $item.Reachability.$name -and -not $deviceParameters.ContainsKey($name)) {
                $deviceParameters[$name] = $item.Reachability.$name
            }
        }
        if ($item.Interfaces.Count -gt 0 -and -not $deviceParameters.ContainsKey('Interface')) {
            $deviceParameters['Interface'] = [object[]]@($item.Interfaces | Sort-Object -Property 'IfIndex' -Stable)
        }
        if ($item.LldpNeighbors.Count -gt 0 -and -not $deviceParameters.ContainsKey('LldpNeighbor')) {
            $neighbors = [System.Collections.Generic.SortedDictionary[string, object]]::new($ordinal)
            foreach ($neighbor in $item.LldpNeighbors) {
                [string] $content = ConvertTo-Json -InputObject $neighbor -Compress
                $neighbors.Add(('{0:d10} {1} {2}' -f [int]$neighbor.LocalPortNum, $content, $neighbors.Count), $neighbor)
            }
            $deviceParameters['LldpNeighbor'] = @($neighbors.Values)
        }
        if ($item.PrimaryIp) {
            [int] $kind = if ($item.Reachability.Snmp) { 0 } elseif ('Snmp' -cin $item.Sources) { 1 } elseif ($item.Reachability.Icmp) { 2 } else { 3 }
            [version] $number = [version]::Parse($item.PrimaryIp)
            if (-not $answers.ContainsKey($kind) -or $number -lt $answers[$kind]) {
                $answers[$kind] = $number
            }
        }
    }
    [version[]] $candidates = @(@($answers.Values) + @($addresses.Keys) | Select-Object -First 1)
    if ($candidates.Count -gt 0) {
        $deviceParameters['PrimaryIp'] = "$($candidates[0])"
    }
    New-MiraDevice @deviceParameters
}
