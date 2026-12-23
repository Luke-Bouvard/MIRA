function Test-MiraIdentityIpAddress {
    <#
    .SYNOPSIS
        Tells whether an IP address may identify a device.

    .DESCRIPTION
        Refuses the addresses that every device or no device has: loopback, unspecified, multicast
        and broadcast (plan section 5.4). An IPv4 address written as IPv6, such as
        ::ffff:127.0.0.1, follows the rules of the IPv4 address.

        The function does not look at the scope of the scan: that is Test-MiraTargetInScope.

    .PARAMETER Value
        The address as text. $null, empty text and other text are refused.

    .EXAMPLE
        Test-MiraIdentityIpAddress -Value '198.18.10.5'

        Returns $true.

    .EXAMPLE
        Test-MiraIdentityIpAddress -Value '127.0.0.1'

        Returns $false.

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

    [string] $ipv4 = $Value
    if ($Value -and $Value.Contains(':')) {
        # Untyped: TryParse needs a variable that holds $null.
        $parsed = $null
        if (-not [System.Net.IPAddress]::TryParse($Value, [ref]$parsed)) {
            return $false
        }
        if (-not $parsed.IsIPv4MappedToIPv6) {
            return -not ($parsed.IsIPv6Multicast -or $parsed.Equals([System.Net.IPAddress]::IPv6Any) -or [System.Net.IPAddress]::IsLoopback($parsed))
        }
        $ipv4 = $parsed.MapToIPv4().ToString()
    }

    [System.Nullable[long]] $number = ConvertFrom-MiraIpAddress -Value $ipv4
    if ($null -eq $number -or $number -eq 0 -or $number -eq 4294967295) {
        return $false
    }
    [long] $firstByte = $number -shr 24
    $firstByte -ne 127 -and ($firstByte -lt 224 -or $firstByte -gt 239)
}
