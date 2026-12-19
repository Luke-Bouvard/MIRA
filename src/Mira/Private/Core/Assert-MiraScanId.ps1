function Assert-MiraScanId {
    <#
    .SYNOPSIS
        Returns $true for a scan id, and throws a localized message for anything else.

    .DESCRIPTION
        The single check of a scan id (plan section 5.3). Scan ids become file names, so the check
        is exact: \A and \z instead of ^ and $, which accept a trailing newline, [0-9] instead of
        \d, which matches digits of other scripts, and case-sensitive.

        Use it in a ValidateScript attribute. PowerShell shows the message after "Cannot validate
        argument on parameter 'ScanId'."

    .PARAMETER Value
        The text to check.

    .EXAMPLE
        [ValidateScript({ Assert-MiraScanId -Value $_ })] [string] $ScanId

        Checks the ScanId parameter of a function.

    .EXAMPLE
        Assert-MiraScanId -Value '20261124T101500Z-1a2b3c4d'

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

    if ($Value -cmatch '\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\z') {
        return $true
    }
    # Control and format characters are shown as \uXXXX, as in the log (plan section 5.10).
    [string] $shown = [regex]::Replace($Value, '[\p{Cc}\p{Cf}]', { param([System.Text.RegularExpressions.Match] $match) '\u{0:X4}' -f [int]$match.Value[0] })
    [string] $message = Get-MiraString -Key 'ARGUMENT_SCAN_ID' -Part Message -ArgumentList $shown
    [string] $remediation = Get-MiraString -Key 'ARGUMENT_SCAN_ID' -Part Remediation
    throw [System.ArgumentException]::new("$message $remediation")
}
