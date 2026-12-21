function ConvertFrom-MiraMacNeighbor {
    <#
    .SYNOPSIS
        Reads the text of arp -an on macOS and drops the entries that say no host answered.

    .DESCRIPTION
        The macOS parser of ConvertFrom-MiraLocalNeighbor. Each entry is one line such as
        "? (198.18.10.1) at 0:0:5e:0:53:1 on en0 ifscope [ethernet]": a host name (? with -n),
        the address in parentheses and the link-layer address after "at". Entries "at (incomplete)"
        are dropped. Lines in another form are ignored.

        Returns one object per kept entry with IpAddress and LinkLayerAddress as text, in the order
        of the input. ConvertFrom-MiraLocalNeighbor applies the rules shared by every platform.

    .PARAMETER Text
        The output of the command.

    .EXAMPLE
        ConvertFrom-MiraMacNeighbor -Text '? (198.18.10.1) at 0:0:5e:0:53:1 on en0 ifscope [ethernet]'

        Returns the entry of 198.18.10.1.

    .EXAMPLE
        ConvertFrom-MiraMacNeighbor -Text '? (198.18.10.5) at (incomplete) on en0 ifscope [ethernet]'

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

    foreach ($line in [regex]::Split($Text, '\r?\n')) {
        if ($line -notmatch '\A\S+ \((?<address>[^()\s]+)\) at (?<linkLayer>\S+)') {
            continue
        }
        if ($Matches['linkLayer'] -ceq '(incomplete)') {
            continue
        }
        [pscustomobject]@{
            IpAddress        = $Matches['address']
            LinkLayerAddress = $Matches['linkLayer']
        }
    }
}
