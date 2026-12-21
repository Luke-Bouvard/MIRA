function ConvertFrom-MiraLocalNeighbor {
    <#
    .SYNOPSIS
        Turns the neighbor table that Get-MiraLocalNeighborRaw read into the usable IPv4 entries.

    .DESCRIPTION
        The parser of the local ARP provider (plan sections 5.1 and 5.6). The platform parser reads
        the entries and drops the states that say no host answered:
        * Windows (Get-NetNeighbor): Unreachable and Incomplete, by name or by number.
        * Linux (ip -4 -j neigh show): FAILED and INCOMPLETE.
        * macOS (arp -an): (incomplete).

        Then the same rules apply to every platform. An entry is dropped when:
        * its address is not an IPv4 address as MIRA reads it (ConvertFrom-MiraIpAddress);
        * its address is 224.0.0.0 or higher: multicast, reserved or the broadcast address;
        * it has no link-layer address, or one of all zeros;
        * its link-layer address is a broadcast or multicast MAC, such as the entry of a subnet
          broadcast address.

        An entry whose link-layer address is not a 48-bit MAC, such as the IPv4 address of a tunnel
        neighbor, is kept with MacAddress $null and the text in LinkLayerAddress: the entry is
        still evidence of a host (decision 2026-12-21), and the provider reports it.

        The function is pure: it reads only its input. Output that is not valid JSON on Linux
        throws, so the provider can report the read as failed.

    .PARAMETER Platform
        The platform the table comes from: Windows, Linux or MacOS.

    .PARAMETER InputObject
        The table: the neighbor objects on Windows, the text of the command elsewhere.

    .EXAMPLE
        ConvertFrom-MiraLocalNeighbor -Platform 'Linux' -InputObject '[{"dst":"198.18.10.1","dev":"eth0","lladdr":"00:00:5e:00:53:01","state":["REACHABLE"]}]'

        Returns the entry 198.18.10.1 with the MAC address 00005e005301.

    .EXAMPLE
        $raw = Get-MiraLocalNeighborRaw
        ConvertFrom-MiraLocalNeighbor -Platform $raw.Platform -InputObject $raw.Output

        Reads the neighbor table of this machine and keeps its usable entries.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Windows', 'Linux', 'MacOS', IgnoreCase = $false)]
        [string] $Platform,

        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [AllowEmptyCollection()]
        [object] $InputObject
    )

    # 224.0.0.0: from here on every address is multicast, reserved or the broadcast address.
    [long] $firstMulticast = 3758096384
    [object[]] $entries = switch ($Platform) {
        'Windows' { @(ConvertFrom-MiraWindowsNeighbor -InputObject @($InputObject)) }
        'Linux' { @(ConvertFrom-MiraLinuxNeighbor -Text ([string]$InputObject)) }
        'MacOS' { @(ConvertFrom-MiraMacNeighbor -Text ([string]$InputObject)) }
    }

    foreach ($entry in $entries) {
        [System.Nullable[long]] $number = ConvertFrom-MiraIpAddress -Value $entry.IpAddress
        if ($null -eq $number -or $number -ge $firstMulticast -or -not $entry.LinkLayerAddress) {
            continue
        }
        [string] $mac = ConvertTo-MiraMacAddress -Value $entry.LinkLayerAddress
        if ($mac) {
            # The least significant bit of the first octet marks multicast, and broadcast with it.
            [bool] $group = ([System.Convert]::ToByte($mac.Substring(0, 2), 16) -band 1) -eq 1
            if ($group -or $mac -ceq '000000000000') {
                continue
            }
        }
        [pscustomobject]@{
            IpAddress        = $entry.IpAddress
            MacAddress       = $mac ? $mac : $null
            LinkLayerAddress = $entry.LinkLayerAddress
        }
    }
}
