function ConvertTo-MiraSubnet {
    <#
    .SYNOPSIS
        Turns an IPv4 address and its netmask into a subnet such as 198.18.10.0/24.

    .DESCRIPTION
        Returns $null when the two do not describe a subnet that other devices can be in:
        * the address or the netmask is missing or is not an IPv4 address;
        * the netmask has a gap, such as 255.0.255.0, or is 0.0.0.0;
        * the netmask is 255.255.255.255: a single address;
        * the address is a loopback address or 0.0.0.0.

    .PARAMETER Address
        The address of the interface.

    .PARAMETER Netmask
        The netmask of the interface.

    .EXAMPLE
        ConvertTo-MiraSubnet -Address '198.18.10.77' -Netmask '255.255.255.0'

        Returns 198.18.10.0/24.

    .EXAMPLE
        ConvertTo-MiraSubnet -Address '198.18.10.77' -Netmask '255.255.255.255'

        Returns $null.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Address,

        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Netmask
    )

    [System.Nullable[long]] $number = ConvertFrom-MiraIpAddress -Value $Address
    [System.Nullable[long]] $mask = ConvertFrom-MiraIpAddress -Value $Netmask
    if ($null -eq $number -or $null -eq $mask -or $number -eq 0 -or ($number -shr 24) -eq 127) {
        return $null
    }
    # Without gaps the inverted mask is a power of two minus one, so it shares no bit with the next number.
    [long] $hosts = 4294967295 - $mask
    if ($mask -eq 0 -or $hosts -eq 0 -or ($hosts -band ($hosts + 1)) -ne 0) {
        return $null
    }
    [int] $prefix = 32 - [System.Numerics.BitOperations]::PopCount([System.UInt64]$hosts)
    "$(ConvertTo-MiraIpAddress -Number ($number -band $mask))/$prefix"
}
