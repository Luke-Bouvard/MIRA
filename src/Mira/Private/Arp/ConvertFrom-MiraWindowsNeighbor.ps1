function ConvertFrom-MiraWindowsNeighbor {
    <#
    .SYNOPSIS
        Reads the entries of Get-NetNeighbor and drops those that say no host answered.

    .DESCRIPTION
        The Windows parser of ConvertFrom-MiraLocalNeighbor. It reads the objects of Get-NetNeighbor
        as they come: IPAddress, LinkLayerAddress and State. Other properties, such as ifIndex and
        PolicyStore, are not used. Entries in the state
        Unreachable or Incomplete are dropped. The state may be its name in any letter case, or its
        number in MSFT_NetNeighbor: 0 is Unreachable, 1 Incomplete, 2 Probe, 3 Delay, 4 Stale,
        5 Reachable and 6 Permanent. Every other state is kept.

        Returns one object per kept entry with IpAddress and LinkLayerAddress as text, in the order
        of the input. ConvertFrom-MiraLocalNeighbor applies the rules shared by every platform.

    .PARAMETER InputObject
        The neighbor objects.

    .EXAMPLE
        ConvertFrom-MiraWindowsNeighbor -InputObject @([pscustomobject]@{ IPAddress = '198.18.10.1'; LinkLayerAddress = '00-00-5E-00-53-01'; State = 'Reachable' })

        Returns the entry of 198.18.10.1.

    .EXAMPLE
        ConvertFrom-MiraWindowsNeighbor -InputObject @([pscustomobject]@{ IPAddress = '198.18.10.5'; LinkLayerAddress = '00-00-00-00-00-00'; State = 0 })

        Returns nothing: state 0 is Unreachable.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]] $InputObject
    )

    [string[]] $dropped = @('Unreachable', 'Incomplete', '0', '1')
    foreach ($neighbor in $InputObject) {
        if ($null -eq $neighbor -or [string]$neighbor.State -in $dropped) {
            continue
        }
        [pscustomobject]@{
            IpAddress        = [string]$neighbor.IPAddress
            LinkLayerAddress = [string]$neighbor.LinkLayerAddress
        }
    }
}
