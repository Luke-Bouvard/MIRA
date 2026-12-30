function Resolve-MiraPrimaryId {
    <#
    .SYNOPSIS
        Chooses the Id of a merged device from the aliases of its results.

    .DESCRIPTION
        The order of plan section 5.4: a chassis id that is a MAC address, the bridge address, the
        lowest MAC address that the device itself lists, the lowest MAC address from an ARP table,
        any other chassis id, and the lowest IP address. Of several values of one kind, the lowest
        counts, so the order of the results makes no difference.

        A chassis id that belongs to different devices never becomes an Id, because those devices
        would then get the same one.

    .PARAMETER Partial
        The partial devices of one device.

    .PARAMETER SharedChassis
        The chassis aliases that belong to different devices in this scan.

    .EXAMPLE
        Resolve-MiraPrimaryId -Partial $icmp, $arp -SharedChassis $shared

        Returns mac:00a0c9123456 for a host with that address in an ARP table.

    .EXAMPLE
        Resolve-MiraPrimaryId -Partial $icmp -SharedChassis $shared

        Returns ip:198.18.10.5 for a host that only answered a ping.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Device')]
        [object[]] $Partial,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.HashSet[string]] $SharedChassis
    )

    # The lowest alias of each kind. The kinds are in the order in which they count.
    [string[]] $lowest = @('', '', '', '', '')
    # Untyped: $null means that no result has an address.
    $lowestIp = $null
    foreach ($item in $Partial) {
        [bool] $isSnmp = 'Snmp' -cin $item.Sources
        [string] $chassisMac = $item.ChassisIdSubtype -eq 4 ? "mac:$($item.ChassisId)" : ''
        foreach ($alias in $item.Aliases) {
            [int] $kind = 4
            if ($alias.StartsWith('ip:', [System.StringComparison]::Ordinal)) {
                # [version] compares four numbers, and is much faster here than a call per address.
                [version] $number = [version]::Parse($alias.Substring(3))
                if ($null -eq $lowestIp -or $number -lt $lowestIp) {
                    $lowestIp = $number
                }
                continue
            } elseif ($alias.StartsWith('mac:', [System.StringComparison]::Ordinal)) {
                $kind = if ([string]::Equals($alias, $chassisMac, [System.StringComparison]::Ordinal)) { 0 } elseif ($isSnmp) { 2 } else { 3 }
            } elseif ($alias.StartsWith('basemac:', [System.StringComparison]::Ordinal)) {
                $kind = 1
            } elseif ($SharedChassis.Contains($alias)) {
                continue
            }
            if (-not $lowest[$kind] -or [string]::CompareOrdinal($alias, $lowest[$kind]) -lt 0) {
                $lowest[$kind] = $alias
            }
        }
    }
    foreach ($alias in $lowest) {
        if ($alias) {
            return $alias
        }
    }
    if ($null -eq $lowestIp) {
        throw [System.Diagnostics.UnreachableException]::new('A device has no alias that can become its Id. Every provider adds the address that it contacted.')
    }
    "ip:$lowestIp"
}
