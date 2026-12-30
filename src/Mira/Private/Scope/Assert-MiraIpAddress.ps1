function Assert-MiraIpAddress {
    <#
    .SYNOPSIS
        Returns $true for an IPv4 address, and throws a localized message otherwise.

    .DESCRIPTION
        The check of a single address that the user gives. It accepts what ConvertFrom-MiraIpAddress
        reads: four numbers from 0 to 255 without leading zeros, as MIRA writes every address.

        Use it in a ValidateScript attribute. PowerShell shows the message after "Cannot validate
        argument on parameter 'IPAddress'."

    .PARAMETER Value
        The text to check.

    .EXAMPLE
        [ValidateScript({ Assert-MiraIpAddress -Value $_ })] [string] $IPAddress

        Checks the IPAddress parameter of a function.

    .EXAMPLE
        Assert-MiraIpAddress -Value '10.0.0.5'

        Returns $true.

    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value
    )

    if ($null -ne (ConvertFrom-MiraIpAddress -Value $Value)) {
        return $true
    }
    [string] $shown = ConvertTo-MiraVisibleText -Text $Value
    [string] $message = Get-MiraString -Key 'ARGUMENT_IP_ADDRESS' -Part Message -ArgumentList $shown
    [string] $remediation = Get-MiraString -Key 'ARGUMENT_IP_ADDRESS' -Part Remediation
    throw [System.ArgumentException]::new("$message $remediation")
}
