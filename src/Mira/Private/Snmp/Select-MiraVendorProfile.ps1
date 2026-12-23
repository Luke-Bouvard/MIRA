function Select-MiraVendorProfile {
    <#
    .SYNOPSIS
        Returns the vendor profile for a device, by its sysObjectID.

    .DESCRIPTION
        A profile matches when the sysObjectID starts with one of its prefixes, compared by whole
        numbers: 1.3.6.1.4.1.8072 matches 1.3.6.1.4.1.8072.3 and not 1.3.6.1.4.1.80721. The generic
        profile matches every device.

        Of the profiles that match, the one with the highest priority wins, then the one with the
        longest matching prefix, then the first in the order of loading, which is alphabetical
        (plan section 5.6, decision 2026-12-23).

        Returns $null only when no profile is loaded, because generic.json is missing or not valid.

    .PARAMETER SysObjectId
        The sysObjectID of the device. Empty or $null when the device gave none: only the generic
        profile matches then.

    .EXAMPLE
        Select-MiraVendorProfile -SysObjectId '1.3.6.1.4.1.8072.3.2.10'

        Returns the netsnmp profile.

    .EXAMPLE
        (Select-MiraVendorProfile -SysObjectId $system.SysObjectId).Oids

        Returns the OIDs that the parsers use for this device.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $SysObjectId
    )

    # The prefixes end in a dot, so the dot here makes an equal OID match too.
    [string] $dottedId = "$SysObjectId."
    [pscustomobject] $best = $null
    [int] $bestLength = 0
    foreach ($candidate in $script:MiraVendorProfiles) {
        # The length of the longest prefix that matches: -1 for none, 0 for the empty list of generic.
        [int] $length = (@($candidate.SysObjectIdPrefixes).Count -eq 0) ? 0 : -1
        foreach ($prefix in $candidate.SysObjectIdPrefixes) {
            if ($prefix.Length -gt $length -and $dottedId.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
                $length = $prefix.Length
            }
        }
        if ($length -lt 0) {
            continue
        }
        if ($null -eq $best -or $candidate.Priority -gt $best.Priority -or ($candidate.Priority -eq $best.Priority -and $length -gt $bestLength)) {
            $best = $candidate
            $bestLength = $length
        }
    }
    $best
}
