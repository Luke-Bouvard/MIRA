function ConvertTo-MiraIpAddress {
    <#
    .SYNOPSIS
        Turns the number of an IPv4 address into text, the reverse of ConvertFrom-MiraIpAddress.

    .PARAMETER Number
        The address as a number from 0 to 4294967295.

    .EXAMPLE
        ConvertTo-MiraIpAddress -Number 3323070981

        Returns 198.18.10.5.

    .EXAMPLE
        ConvertTo-MiraIpAddress -Number $subnet.First

        Returns the first address of a subnet from ConvertFrom-MiraSubnet.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateRange(0, 4294967295)]
        [long] $Number
    )

    '{0}.{1}.{2}.{3}' -f ($Number -shr 24), (($Number -shr 16) -band 255), (($Number -shr 8) -band 255), ($Number -band 255)
}
