function Compare-MiraDevice {
    <#
    .SYNOPSIS
        Finds what differs in one device between two scans.

    .DESCRIPTION
        Returns an object with Name, Old and New for each property that differs (plan section 5.8). Text
        is compared exactly, and lists without their order.

        When the device gave SNMP data in only one of the scans, SnmpReachable shows that (decisions
        2026-12-30). A value or a list item that is only missing from the scan without that data is no
        change, because MIRA could not read it: a switch then has one MAC address, from an ARP table,
        and not those of all its ports. A value or an item that is new in that scan is reported. The
        price: a real change can be missed in a comparison with that scan.

        When the device answered SNMP in both scans, every difference is reported. So a device whose
        data is incomplete, with a code such as SNMP_WALK_PARTIAL in its Errors, can show a change that
        is none.

        An uptime that is lower than before gives the property Rebooted, with both uptimes in seconds.
        The counter of a device starts again after 497 days, and that looks the same.

    .PARAMETER Reference
        The device in the reference scan.

    .PARAMETER Difference
        The device in the newer scan.

    .PARAMETER Property
        The names of the properties to compare, from Diff.Properties. Rebooted is always reported.

    .PARAMETER ReferenceNeighbor
        The ids of its neighbors in the reference scan, with the ids of the newer scan where those differ.

    .PARAMETER DifferenceNeighbor
        The ids of its neighbors in the newer scan.

    .EXAMPLE
        Compare-MiraDevice -Reference $old -Difference $new -Property 'Name', 'Model'

        Returns the old and the new model when only the model differs.

    .EXAMPLE
        Compare-MiraDevice -Reference $old -Difference $new -Property 'Neighbors' -ReferenceNeighbor $oldIds -DifferenceNeighbor $newIds

        Returns both lists of neighbors when they differ.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Device')]
        [pscustomobject] $Reference,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.Device')]
        [pscustomobject] $Difference,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string[]] $Property,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]] $ReferenceNeighbor = @(),

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]] $DifferenceNeighbor = @()
    )

    [hashtable] $oldValues = ConvertTo-MiraDiffValue -Device $Reference -Neighbor $ReferenceNeighbor
    [hashtable] $newValues = ConvertTo-MiraDiffValue -Device $Difference -Neighbor $DifferenceNeighbor
    [bool] $isOneSilent = $oldValues.SnmpReachable -ne $newValues.SnmpReachable
    # When the device gave SNMP data in only one of the scans: the values without and with that data.
    [hashtable] $silentValues = $oldValues.SnmpReachable ? $newValues : $oldValues
    [hashtable] $fullValues = $oldValues.SnmpReachable ? $oldValues : $newValues

    foreach ($name in $Property) {
        [bool] $isAlike = if ($oldValues[$name] -is [array]) {
            $silentItems = [System.Collections.Generic.HashSet[string]]::new([string[]]$silentValues[$name], [System.StringComparer]::Ordinal)
            [string[]] $fullItems = $fullValues[$name]
            # An empty list is a subset too.
            $isOneSilent ? $silentItems.IsSubsetOf($fullItems) : $silentItems.SetEquals($fullItems)
        } else {
            # As text: a level read from a file is a long, and -eq ignores case and invisible characters.
            ($isOneSilent -and $null -eq $silentValues[$name]) -or [string]::Equals("$($oldValues[$name])", "$($newValues[$name])", [System.StringComparison]::Ordinal)
        }
        if (-not $isAlike) {
            # The spelling of MIRA: the configuration accepts the names in any case.
            [string] $spelledName = @($oldValues.Keys) -eq $name
            [pscustomobject]@{ Name = $spelledName; Old = $oldValues[$name]; New = $newValues[$name] }
        }
    }

    if ($null -ne $Reference.UptimeSeconds -and $null -ne $Difference.UptimeSeconds -and $Difference.UptimeSeconds -lt $Reference.UptimeSeconds) {
        [pscustomobject]@{ Name = 'Rebooted'; Old = $Reference.UptimeSeconds; New = $Difference.UptimeSeconds }
    }
}
