function ConvertFrom-MiraSubnet {
    <#
    .SYNOPSIS
        Reads an IPv4 subnet in CIDR notation or a single address, or returns $null for other text.

    .DESCRIPTION
        Returns an object with numbers (see ConvertFrom-MiraIpAddress):
        * Address: the address as it was given.
        * PrefixLength: 0 to 32, and 32 for a single address.
        * First and Last: every address of the block, the network and broadcast address included.

        An address that is not the network address, as in 10.0.0.5/24, is read too: Address then
        differs from First. Assert-MiraSubnet refuses it.

    .PARAMETER Value
        The text to read, such as 10.0.0.0/24 or 10.0.0.5.

    .EXAMPLE
        $subnet = ConvertFrom-MiraSubnet -Value '198.18.1.0/24'
        $subnet.Last - $subnet.First + 1

        Returns 256, the size of the block.

    .EXAMPLE
        ConvertFrom-MiraSubnet -Value '10.0.0.0/33'

        Returns $null.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value
    )

    [string[]] $parts = $Value.Split('/')
    [System.Nullable[long]] $address = ConvertFrom-MiraIpAddress -Value $parts[0]
    if ($null -eq $address -or $parts.Count -gt 2) {
        return $null
    }
    [int] $prefixLength = 32
    if ($parts.Count -eq 2) {
        if ($parts[1] -notmatch '\A(?:3[0-2]|[12]?[0-9])\z') {
            return $null
        }
        $prefixLength = [int]$parts[1]
    }
    [long] $size = [long]1 -shl (32 - $prefixLength)
    [long] $first = $address - ($address % $size)
    [pscustomobject]@{
        Address      = [long]$address
        PrefixLength = $prefixLength
        First        = $first
        Last         = $first + $size - 1
    }
}
