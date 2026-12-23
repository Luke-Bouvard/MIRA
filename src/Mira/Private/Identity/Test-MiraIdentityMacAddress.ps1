function Test-MiraIdentityMacAddress {
    <#
    .SYNOPSIS
        Tells whether a MAC address may identify a device.

    .DESCRIPTION
        Some addresses belong to no single device, so an alias of them would join devices that have
        nothing to do with each other (plan section 5.4). Refused are:
        * text that is not a normalized MAC address (ConvertTo-MiraMacAddress), and all zeros;
        * multicast and broadcast: the lowest bit of the first byte is set;
        * the virtual addresses that redundant routers share: VRRP, HSRP and GLBP.

        A locally administered address is accepted.

    .PARAMETER Value
        The address as 12 lowercase hexadecimal characters. $null and empty text are refused.

    .EXAMPLE
        Test-MiraIdentityMacAddress -Value '00a0c9123456'

        Returns $true.

    .EXAMPLE
        Test-MiraIdentityMacAddress -Value '00005e00010a'

        Returns $false: two routers share this VRRP address.

    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Value
    )

    if ($Value -cnotmatch '\A[0-9a-f]{12}\z' -or $Value -ceq '000000000000') {
        return $false
    }
    if ([System.Convert]::ToByte($Value.Substring(0, 2), 16) -band 1) {
        return $false
    }
    # VRRP for IPv4 and IPv6, HSRP, HSRP version 2 and GLBP.
    $Value -cnotmatch '\A(?:00005e000[12]|00000c07ac|00000c9ff|0007b400)'
}
