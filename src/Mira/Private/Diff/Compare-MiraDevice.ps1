function Compare-MiraDevice {
    <#
    .SYNOPSIS
        Finds what differs in one device between two scans.

    .DESCRIPTION
        Returns an object with Name, Old and New for each property that differs (plan section 5.8). Text
        is compared exactly, and lists without their order.

        A device that answers SNMP in only one of the scans has empty properties in the other one, only
        because MIRA could not read them. Those are no changes: SnmpReachable shows what happened
        (decision 2026-12-30).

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
    # The values of the scan in which the device did not answer SNMP, when it did answer in the other one.
    # Untyped: $null means that both scans are alike in this.
    $silentValues = $null
    if ($oldValues.SnmpReachable -ne $newValues.SnmpReachable) {
        $silentValues = $oldValues.SnmpReachable ? $newValues : $oldValues
    }

    foreach ($name in $Property) {
        if ($null -ne $silentValues -and ($null -eq $silentValues[$name] -or ($silentValues[$name] -is [array] -and $silentValues[$name].Count -eq 0))) {
            continue
        }
        [bool] $isEqual = if ($oldValues[$name] -is [array]) {
            [System.Collections.Generic.HashSet[string]]::new([string[]]$oldValues[$name], [System.StringComparer]::Ordinal).SetEquals([string[]]$newValues[$name])
        } else {
            # As text: a level read from a file is a long, and -eq ignores case and invisible characters.
            [string]::Equals("$($oldValues[$name])", "$($newValues[$name])", [System.StringComparison]::Ordinal)
        }
        if (-not $isEqual) {
            [pscustomobject]@{ Name = $name; Old = $oldValues[$name]; New = $newValues[$name] }
        }
    }

    if ($null -ne $Reference.UptimeSeconds -and $null -ne $Difference.UptimeSeconds -and $Difference.UptimeSeconds -lt $Reference.UptimeSeconds) {
        [pscustomobject]@{ Name = 'Rebooted'; Old = $Reference.UptimeSeconds; New = $Difference.UptimeSeconds }
    }
}
