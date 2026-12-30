function Group-MiraPartialDevice {
    <#
    .SYNOPSIS
        Finds out which partial devices are one device.

    .DESCRIPTION
        The first two steps of the merge (plan section 5.4), with union-find:
        1. Partial devices that share a strong alias are one device. A MAC address counts as the same
           one, whether it is the bridge address or that of an interface or an ARP entry. A chassis
           id that is not a MAC address must pass Test-MiraIdentityConflict. When it belongs to
           different devices, it is no strong alias in this scan: it joins nothing, and the function
           logs IDENTITY_CHASSIS_CONFLICT once.
        2. The IP rule, per address in the order of their numbers. Devices with strong aliases never
           merge on an address: when several have it, the function logs IDENTITY_IP_CONFLICT. Results
           without strong aliases that share an address are one. They join the only device with strong
           aliases that has the address, or else the only one that lists it as its own.

        An SNMP result shows that a device owns an address: its aliases hold the addresses that the
        device lists, and the one on which it answered. An entry in an ARP table does not.

        Aliases are compared as exact text, with ordinal sets. The comparison operators of PowerShell
        ignore invisible characters, so two different names could join two devices.

        The groups do not depend on the order of the input.

    .PARAMETER Partial
        The partial devices of the providers.

    .EXAMPLE
        Group-MiraPartialDevice -Partial $partials

        Returns one object per device, with its Id and its results in Partial.

    .EXAMPLE
        @(Group-MiraPartialDevice -Partial $icmp, $arp).Count

        Returns 1 when both results have the same address and only one has a MAC address.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Device')]
        [object[]] $Partial
    )

    # How many devices a warning names.
    [int] $maximumNames = 5
    [int] $count = $Partial.Count
    [int[]] $parent = [System.Linq.Enumerable]::ToArray([System.Linq.Enumerable]::Range(0, $count))
    $isStrong = [bool[]]::new($count)
    $isSnmp = [bool[]]::new($count)
    # The first result with each MAC address, and all results with each chassis id and IP address.
    $macHolders = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    $chassisHolders = [System.Collections.Generic.SortedDictionary[string, System.Collections.Generic.List[int]]]::new([System.StringComparer]::Ordinal)
    $addressHolders = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new([System.StringComparer]::Ordinal)

    [int] $holder = 0
    # Untyped: TryGetValue needs a variable that holds $null.
    $list = $null
    for ([int] $index = 0; $index -lt $count; $index++) {
        $isSnmp[$index] = 'Snmp' -cin $Partial[$index].Sources
        foreach ($alias in $Partial[$index].Aliases) {
            if ($alias.StartsWith('ip:', [System.StringComparison]::Ordinal)) {
                [string] $address = $alias.Substring(3)
                if (-not $addressHolders.TryGetValue($address, [ref]$list)) {
                    $list = [System.Collections.Generic.List[int]]::new()
                    $addressHolders.Add($address, $list)
                }
                $list.Add($index)
            } elseif ($alias.StartsWith('chassis:', [System.StringComparison]::Ordinal)) {
                if (-not $chassisHolders.TryGetValue($alias, [ref]$list)) {
                    $list = [System.Collections.Generic.List[int]]::new()
                    $chassisHolders.Add($alias, $list)
                }
                $list.Add($index)
            } else {
                # mac: or basemac:, which hold 12 characters after the colon.
                $isStrong[$index] = $true
                [string] $mac = $alias.Substring($alias.Length - 12)
                if (-not $macHolders.TryGetValue($mac, [ref]$holder)) {
                    $macHolders.Add($mac, $index)
                } elseif ($parent[$holder] -ne $parent[$index]) {
                    Join-MiraIdentityGroup -Parent $parent -First $holder -Second $index
                }
            }
        }
    }

    $sharedChassis = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($chassis in $chassisHolders.Keys) {
        [int[]] $carriers = $chassisHolders[$chassis].ToArray()
        if ($carriers.Count -gt 1) {
            [object[]] $devices = @(foreach ($carrier in $carriers) { $Partial[$carrier] })
            if (Test-MiraIdentityConflict -Device $devices) {
                $null = $sharedChassis.Add($chassis)
                [string[]] $names = @($devices.PrimaryIp | Where-Object -FilterScript { $_ } | Sort-Object -Property { [version]$_ } -Unique | Select-Object -First $maximumNames)
                Write-MiraLog -EventCode 'IDENTITY_CHASSIS_CONFLICT' -ArgumentList $chassis, $carriers.Count, ($names -join ', ') -Target $chassis
                continue
            }
        }
        foreach ($carrier in $carriers) {
            $isStrong[$carrier] = $true
            Join-MiraIdentityGroup -Parent $parent -First $carriers[0] -Second $carrier
        }
    }

    # The results of each group, by the number of its first result. From here on the groups with strong
    # aliases stay as they are, and leader says which group a group without them joins.
    $leader = [int[]]::new($count)
    $members = [System.Collections.Generic.Dictionary[int, System.Collections.Generic.List[object]]]::new()
    for ([int] $index = 0; $index -lt $count; $index++) {
        [int] $first = $parent[$parent[$index]]
        $parent[$index] = $first
        $leader[$index] = $first
        if ($first -eq $index) {
            $members.Add($index, [System.Collections.Generic.List[object]]::new())
        } elseif ($isStrong[$index]) {
            $isStrong[$first] = $true
        }
        $members[$first].Add($Partial[$index])
    }

    # The Id of each device that a warning names. Kept, because a hostile device can claim every address
    # in scope and list 100 000 aliases.
    $strongIds = [System.Collections.Generic.Dictionary[int, string]]::new()
    [string[]] $sharedAddresses = @(foreach ($pair in $addressHolders.GetEnumerator()) { if ($pair.Value.Count -gt 1) { $pair.Key } })
    foreach ($sharedAddress in @($sharedAddresses | Sort-Object -Property { [version]$_ })) {
        $strong = [System.Collections.Generic.HashSet[int]]::new()
        $owners = [System.Collections.Generic.HashSet[int]]::new()
        $weak = [System.Collections.Generic.HashSet[int]]::new()
        foreach ($item in $addressHolders[$sharedAddress]) {
            [int] $group = $item
            while ($leader[$group] -ne $group) {
                $leader[$group] = $leader[$leader[$group]]
                $group = $leader[$group]
            }
            if (-not $isStrong[$group]) {
                $null = $weak.Add($group)
                continue
            }
            $null = $strong.Add($group)
            if ($isSnmp[$item]) {
                $null = $owners.Add($group)
            }
        }
        if ($strong.Count -gt 1) {
            # A result without strong aliases never changes the Id, so those that already joined do not matter.
            [string[]] $ids = @(foreach ($member in $strong) {
                    if (-not $strongIds.ContainsKey($member)) {
                        $strongIds.Add($member, (Resolve-MiraPrimaryId -Partial $members[$member].ToArray() -SharedChassis $sharedChassis))
                    }
                    $strongIds[$member]
                })
            [array]::Sort($ids, [System.StringComparer]::Ordinal)
            [string] $idText = @($ids | Select-Object -First $maximumNames) -join ', '
            Write-MiraLog -EventCode 'IDENTITY_IP_CONFLICT' -ArgumentList $sharedAddress, $strong.Count, $idText -Target $sharedAddress
        }
        if ($weak.Count -gt 0) {
            [int[]] $targets = if ($strong.Count -eq 1) { @($strong) } elseif ($owners.Count -eq 1) { @($owners) } else { @($weak) }
            foreach ($member in $weak) {
                $leader[$member] = $targets[0]
            }
        }
    }

    $merged = [System.Collections.Generic.Dictionary[int, System.Collections.Generic.List[object]]]::new()
    foreach ($start in $members.Keys) {
        [int] $group = $start
        while ($leader[$group] -ne $group) {
            $group = $leader[$group]
        }
        if (-not $merged.TryGetValue($group, [ref]$list)) {
            $list = [System.Collections.Generic.List[object]]::new()
            $merged.Add($group, $list)
        }
        $list.AddRange($members[$start])
    }
    foreach ($results in $merged.Values) {
        [object[]] $partials = $results.ToArray()
        [pscustomobject]@{
            Id      = Resolve-MiraPrimaryId -Partial $partials -SharedChassis $sharedChassis
            Partial = $partials
        }
    }
}
