function ConvertFrom-MiraLinuxNeighbor {
    <#
    .SYNOPSIS
        Reads the JSON of ip -4 -j neigh show and drops the entries that say no host answered.

    .DESCRIPTION
        The Linux parser of ConvertFrom-MiraLocalNeighbor. Each entry of the JSON array has dst (the
        address), lladdr (the link-layer address, missing when there is none) and state (a list of
        flags such as REACHABLE or STALE). Entries with the flag FAILED or INCOMPLETE are dropped,
        and so are entries without dst. An entry without state is kept.

        Returns one object per kept entry with IpAddress and LinkLayerAddress as text, in the order
        of the input. Empty text gives nothing. Text that is not valid JSON throws.
        ConvertFrom-MiraLocalNeighbor applies the rules shared by every platform.

    .PARAMETER Text
        The output of the command.

    .EXAMPLE
        ConvertFrom-MiraLinuxNeighbor -Text '[{"dst":"198.18.10.1","dev":"eth0","lladdr":"00:00:5e:00:53:01","state":["REACHABLE"]}]'

        Returns the entry of 198.18.10.1.

    .EXAMPLE
        ConvertFrom-MiraLinuxNeighbor -Text '[{"dst":"198.18.10.5","dev":"eth0","state":["FAILED"]}]'

        Returns nothing.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Text
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return
    }
    [string[]] $dropped = @('FAILED', 'INCOMPLETE')
    foreach ($neighbor in @(ConvertFrom-Json -InputObject $Text)) {
        # Strict mode: a property that is missing throws when read, so look it up first.
        [System.Management.Automation.PSPropertyInfo] $address = $neighbor.PSObject.Properties['dst']
        if ($null -eq $address -or $address.Value -isnot [string]) {
            continue
        }
        [System.Management.Automation.PSPropertyInfo] $state = $neighbor.PSObject.Properties['state']
        [string[]] $flags = if ($null -ne $state) { @($state.Value) } else { @() }
        if (@($flags | Where-Object -FilterScript { $_ -cin $dropped }).Count -gt 0) {
            continue
        }
        [System.Management.Automation.PSPropertyInfo] $linkLayer = $neighbor.PSObject.Properties['lladdr']
        [pscustomobject]@{
            IpAddress        = $address.Value
            LinkLayerAddress = if ($null -ne $linkLayer) { [string]$linkLayer.Value } else { '' }
        }
    }
}
