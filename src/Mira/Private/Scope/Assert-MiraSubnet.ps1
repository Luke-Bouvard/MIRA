function Assert-MiraSubnet {
    <#
    .SYNOPSIS
        Returns $true for an IPv4 subnet or address, and throws a localized message otherwise.

    .DESCRIPTION
        The single check of a subnet that the user gives (plan section 5.12), for the subnets to
        scan and for the exclusions. It accepts CIDR notation such as 10.0.0.0/24 and a single
        address such as 10.0.0.5.

        An address that is not the network address, as in 10.0.0.5/24, is refused with both likely
        meanings: the subnet 10.0.0.0/24 or the address 10.0.0.5. A typo can then never widen a
        scan (decision 2026-12-20).

        With ForScan it also refuses a subnet that holds 224.0.0.0 or a higher address. Those are
        multicast, reserved and broadcast addresses: none belongs to one device, and one ping there
        can reach many hosts. An exclusion may hold them.

        Use it in a ValidateScript attribute. PowerShell shows the message after "Cannot validate
        argument on parameter 'Subnet'."

    .PARAMETER Value
        The text to check.

    .PARAMETER ForScan
        The text names addresses to scan, not addresses to leave out.

    .EXAMPLE
        [ValidateScript({ Assert-MiraSubnet -Value $_ -ForScan })] [string[]] $Subnet

        Checks every value of the Subnet parameter of a function.

    .EXAMPLE
        Assert-MiraSubnet -Value '10.0.0.0/24'

        Returns $true.

    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value,

        [Parameter()]
        [switch] $ForScan
    )

    # One if statement with $true in its last branch: -ErrorAction SilentlyContinue also silences throw,
    # and the function then goes on after it.
    [pscustomobject] $subnet = ConvertFrom-MiraSubnet -Value $Value
    if ($null -eq $subnet) {
        # Control and format characters are shown as \uXXXX, as in the log (plan section 5.10).
        [string] $shown = [regex]::Replace($Value, '[\p{Cc}\p{Cf}]', { param([System.Text.RegularExpressions.Match] $match) '\u{0:X4}' -f [int]$match.Value[0] })
        [string] $message = Get-MiraString -Key 'ARGUMENT_SUBNET' -Part Message -ArgumentList $shown
        [string] $remediation = Get-MiraString -Key 'ARGUMENT_SUBNET' -Part Remediation
        throw [System.ArgumentException]::new("$message $remediation")
    } elseif ($subnet.Address -ne $subnet.First) {
        [string] $network = '{0}/{1}' -f (ConvertTo-MiraIpAddress -Number $subnet.First), $subnet.PrefixLength
        [string] $address = ConvertTo-MiraIpAddress -Number $subnet.Address
        [string] $message = Get-MiraString -Key 'ARGUMENT_SUBNET' -Case 'NotNetworkAddress' -Part Message -ArgumentList $Value
        [string] $remediation = Get-MiraString -Key 'ARGUMENT_SUBNET' -Case 'NotNetworkAddress' -Part Remediation -ArgumentList $Value, $network, $address
        throw [System.ArgumentException]::new("$message $remediation")
    } elseif ($ForScan -and $subnet.Last -ge (ConvertFrom-MiraIpAddress -Value '224.0.0.0')) {
        [string] $message = Get-MiraString -Key 'ARGUMENT_SUBNET' -Case 'NotDeviceAddress' -Part Message -ArgumentList $Value
        [string] $remediation = Get-MiraString -Key 'ARGUMENT_SUBNET' -Case 'NotDeviceAddress' -Part Remediation
        throw [System.ArgumentException]::new("$message $remediation")
    } else {
        $true
    }
}
