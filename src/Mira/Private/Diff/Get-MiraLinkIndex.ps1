function Get-MiraLinkIndex {
    <#
    .SYNOPSIS
        Indexes the links of a scan for the comparison with another scan.

    .DESCRIPTION
        Returns an object with two dictionaries:
        * Links: every link by its key. The key is the two ends, each a device id and a port, in a fixed
          order (plan section 5.5). So a link has the same key whichever end it was read from.
        * Neighbors: the ids at the other end of the links of each device, sorted.

        The function makes the key from the ends and does not read the Id of a link: that holds the
        device ids of its own scan, and a device can have another id in the other scan.

    .PARAMETER Link
        The links of one scan.

    .PARAMETER IdMap
        The id to use for a device id of this scan, for devices that have another id in the other scan.

    .EXAMPLE
        Get-MiraLinkIndex -Link $Difference.Links

        Indexes the links of the newer scan.

    .EXAMPLE
        Get-MiraLinkIndex -Link $Reference.Links -IdMap $newIds

        Indexes the links of the reference scan with the device ids of the newer scan.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSTypeName('Mira.Link')]
        [object[]] $Link,

        [Parameter()]
        [ValidateNotNull()]
        [System.Collections.Generic.Dictionary[string, string]] $IdMap = [System.Collections.Generic.Dictionary[string, string]]::new()
    )

    [System.StringComparer] $ordinal = [System.StringComparer]::Ordinal
    # Keeps the order of the snapshot, so the result does not depend on the hash of a key.
    $links = [System.Collections.Generic.OrderedDictionary[string, object]]::new($ordinal)
    $neighbors = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.SortedSet[string]]]::new($ordinal)
    [string] $mapped = ''
    foreach ($item in $Link) {
        [string] $source = $IdMap.TryGetValue($item.SourceId, [ref]$mapped) ? $mapped : $item.SourceId
        [string] $target = $IdMap.TryGetValue($item.TargetId, [ref]$mapped) ? $mapped : $item.TargetId
        # A NUL character is in no id and in no port, so two different links never have the same key.
        [string[]] $ends = @("$source`0$($item.SourcePort)", "$target`0$($item.TargetPort)")
        [array]::Sort($ends, $ordinal)
        $null = $links.TryAdd(($ends -join "`0"), $item)

        foreach ($end in @(, @($source, $target)) + @(, @($target, $source))) {
            if (-not $neighbors.ContainsKey($end[0])) {
                $neighbors.Add($end[0], [System.Collections.Generic.SortedSet[string]]::new($ordinal))
            }
            $null = $neighbors[$end[0]].Add($end[1])
        }
    }
    [pscustomobject]@{
        Links     = $links
        Neighbors = $neighbors
    }
}
