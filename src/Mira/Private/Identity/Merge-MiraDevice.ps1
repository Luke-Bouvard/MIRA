function Merge-MiraDevice {
    <#
    .SYNOPSIS
        Turns the partial devices of all providers into one device each (plan section 5.4).

    .DESCRIPTION
        Several providers find the same device, and a router answers on each of its addresses. The
        merge recognizes them by their aliases (Group-MiraPartialDevice), chooses a stable Id
        (Resolve-MiraPrimaryId) and takes each value from the best result that has it
        (ConvertTo-MiraMergedDevice).

        The devices are sorted by Id, and all their lists are sorted. The same partial devices always
        give the same output, whatever their order: the merge never reads the clock.

        Logs a warning for an address that several devices claim (IDENTITY_IP_CONFLICT) and for a
        chassis id that belongs to different devices (IDENTITY_CHASSIS_CONFLICT), and the result as
        IDENTITY_MERGED.

    .PARAMETER Partial
        The partial devices of the providers. Their aliases are normalized and hold no address that
        several devices can share. The merge does not change them.

    .PARAMETER LastSeen
        The start of the scan in ISO 8601 UTC: the time in the scan id, as in ScanSummary.StartedAt.
        Every device gets it.

    .EXAMPLE
        Merge-MiraDevice -Partial $partials -LastSeen '2026-11-24T10:15:00Z'

        Returns the devices of a scan that started at that time.

    .EXAMPLE
        @(Merge-MiraDevice -Partial $icmp, $arp -LastSeen $startedAt).Count

        Returns 1 when the ping result and the ARP entry have the same address.

    .OUTPUTS
        Mira.Device
    #>
    [CmdletBinding()]
    [OutputType('Mira.Device')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSTypeName('Mira.Device')]
        [object[]] $Partial,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z', Options = 'None', ErrorMessage = 'LastSeen "{0}" is not an ISO 8601 UTC time such as 2026-11-24T10:15:00Z.')]
        [string] $LastSeen
    )

    $devices = [System.Collections.Generic.SortedDictionary[string, object]]::new([System.StringComparer]::Ordinal)
    if ($Partial.Count -gt 0) {
        foreach ($group in @(Group-MiraPartialDevice -Partial $Partial)) {
            # Add, and not an assignment: it throws when two devices get the same Id.
            $devices.Add($group.Id, (ConvertTo-MiraMergedDevice -Id $group.Id -Partial $group.Partial -LastSeen $LastSeen))
        }
    }
    Write-MiraLog -EventCode 'IDENTITY_MERGED' -ArgumentList $Partial.Count, $devices.Count
    $devices.Values
}
