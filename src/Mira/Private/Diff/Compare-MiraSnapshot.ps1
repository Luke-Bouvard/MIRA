function Compare-MiraSnapshot {
    <#
    .SYNOPSIS
        Compares two scans: which devices and links are new, gone or changed.

    .DESCRIPTION
        Find-MiraDeviceMatch finds the devices that are in both scans, also when they have a new address
        or a new id (plan section 5.8). Compare-MiraDevice compares their properties. A device that is in
        only one of the scans is added or removed.

        For a device that gave SNMP data in only one of the scans, values that are only missing from the
        other scan are not reported, so a real change can be missed there. A device that answered with
        incomplete data can show a change that is none. The help of Compare-MiraDevice explains both.

        Links are compared by their two ends, each a device and a port. A device with a new id keeps its
        links: the function first gives the links of the reference scan the ids of the newer scan. The Id
        of a link is not read. The links in the result are those of the snapshots, unchanged, so a removed
        link has the ids of the reference scan.

        Added and changed devices are in the order of the newer snapshot, and removed ones in the order of
        the reference snapshot. The function changes neither snapshot, and does not check that both scans
        have the same scope.

    .PARAMETER Reference
        The snapshot to compare with, normally the older one.

    .PARAMETER Difference
        The other snapshot, normally the newer one.

    .PARAMETER Property
        The device properties to compare, from Diff.Properties in the configuration.

    .EXAMPLE
        Compare-MiraSnapshot -Reference $previous -Difference $snapshot -Property $config.Diff.Properties

        Returns everything that changed since the previous scan.

    .EXAMPLE
        (Compare-MiraSnapshot -Reference $previous -Difference $snapshot -Property 'Model', 'SerialNumber').Changed

        Returns the devices whose hardware was replaced or that rebooted.

    .OUTPUTS
        Mira.ScanDiff
    #>
    [CmdletBinding()]
    [OutputType('Mira.ScanDiff')]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Snapshot')]
        [pscustomobject] $Reference,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.Snapshot')]
        [pscustomobject] $Difference,

        [Parameter(Mandatory)]
        # In any case, as Test-MiraConfiguration accepts them.
        [ValidateSet('Name', 'Model', 'Description', 'SerialNumber', 'IpAddresses', 'MacAddresses', 'Interfaces', 'Level', 'Neighbors', 'SnmpReachable')]
        [string[]] $Property
    )

    [object[]] $oldDevices = $Reference.Devices
    [object[]] $newDevices = $Difference.Devices
    [System.Collections.Generic.Dictionary[int, int]] $match = Find-MiraDeviceMatch -Reference $oldDevices -Difference $newDevices

    # The id in the newer scan of every device of the reference scan that is still there.
    $newIds = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    foreach ($pair in $match.GetEnumerator()) {
        $newIds[$oldDevices[$pair.Value].Id] = $newDevices[$pair.Key].Id
    }
    [pscustomobject] $oldLinks = Get-MiraLinkIndex -Link $Reference.Links -IdMap $newIds
    [pscustomobject] $newLinks = Get-MiraLinkIndex -Link $Difference.Links

    $added = [System.Collections.Generic.List[object]]::new()
    $changed = [System.Collections.Generic.List[object]]::new()
    for ([int] $index = 0; $index -lt $newDevices.Count; $index++) {
        [pscustomobject] $device = $newDevices[$index]
        if (-not $match.ContainsKey($index)) {
            $added.Add((New-MiraDeviceChange -ChangeType 'Added' -DeviceId $device.Id -DisplayName $device.DisplayName))
            continue
        }
        [hashtable] $comparison = @{
            Reference          = $oldDevices[$match[$index]]
            Difference         = $device
            Property           = $Property
            ReferenceNeighbor  = [string[]]@(if ($oldLinks.Neighbors.ContainsKey($device.Id)) { $oldLinks.Neighbors[$device.Id] })
            DifferenceNeighbor = [string[]]@(if ($newLinks.Neighbors.ContainsKey($device.Id)) { $newLinks.Neighbors[$device.Id] })
        }
        [object[]] $changes = @(Compare-MiraDevice @comparison)
        if ($changes.Count -gt 0) {
            $changed.Add((New-MiraDeviceChange -ChangeType 'Changed' -DeviceId $device.Id -DisplayName $device.DisplayName -Property $changes))
        }
    }

    $kept = [System.Collections.Generic.HashSet[int]]::new([int[]]@($match.Values))
    [hashtable] $lists = @{
        Added       = $added.ToArray()
        Removed     = @(for ([int] $index = 0; $index -lt $oldDevices.Count; $index++) {
                if (-not $kept.Contains($index)) {
                    New-MiraDeviceChange -ChangeType 'Removed' -DeviceId $oldDevices[$index].Id -DisplayName $oldDevices[$index].DisplayName
                }
            })
        Changed     = $changed.ToArray()
        LinkAdded   = @(foreach ($link in $newLinks.Links.GetEnumerator()) { if (-not $oldLinks.Links.ContainsKey($link.Key)) { $link.Value } })
        LinkRemoved = @(foreach ($link in $oldLinks.Links.GetEnumerator()) { if (-not $newLinks.Links.ContainsKey($link.Key)) { $link.Value } })
    }
    New-MiraScanDiff -ReferenceScanId $Reference.ScanId -DifferenceScanId $Difference.ScanId @lists
}
