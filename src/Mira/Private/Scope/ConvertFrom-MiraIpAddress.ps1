function ConvertFrom-MiraIpAddress {
    <#
    .SYNOPSIS
        Turns an IPv4 address into its number, or returns $null when the text is not one.

    .DESCRIPTION
        Accepts only four decimal numbers from 0 to 255 without leading zeros. [ipaddress] accepts
        more, such as 10.1 for 10.0.0.1 and 010.0.0.1 for 8.0.0.1. A scan must never reach another
        address than the one the user meant (plan section 5.12).

        The number is a [long], because an [int] holds only half of all IPv4 addresses.

    .PARAMETER Value
        The text to read.

    .EXAMPLE
        ConvertFrom-MiraIpAddress -Value '198.18.10.5'

        Returns 3323070981.

    .EXAMPLE
        ConvertFrom-MiraIpAddress -Value '10.0.0.256'

        Returns $null.

    .OUTPUTS
        System.Int64
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Value
    )

    # \A and \z instead of ^ and $, which accept a trailing newline, and [0-9] instead of \d, which
    # matches digits of other scripts.
    if ($Value -notmatch '\A(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3}\z') {
        return $null
    }
    [long] $number = 0
    foreach ($part in $Value.Split('.')) {
        $number = ($number * 256) + [int]$part
    }
    $number
}
