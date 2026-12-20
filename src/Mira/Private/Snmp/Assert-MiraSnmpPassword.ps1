function Assert-MiraSnmpPassword {
    <#
    .SYNOPSIS
        Returns $true for an SNMPv3 password that is long enough, and throws a localized message otherwise.

    .DESCRIPTION
        The user-based security model of SNMPv3 (RFC 3414) needs passwords of at least 8
        characters.

        The check reads only the length of the SecureString. It never converts the password to
        plain text: only the SNMP worker does that (plan section 7.6).

        Use it in a ValidateScript attribute. PowerShell shows the message after "Cannot validate
        argument on parameter 'AuthPassword'."

    .PARAMETER Value
        The password to check.

    .EXAMPLE
        [ValidateScript({ Assert-MiraSnmpPassword -Value $_ })] [System.Security.SecureString] $AuthPassword

        Checks the AuthPassword parameter of a function.

    .EXAMPLE
        Assert-MiraSnmpPassword -Value (Read-Host -Prompt 'Password' -AsSecureString)

        Returns $true when the typed password has 8 or more characters.

    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Security.SecureString] $Value
    )

    # $true only in the else branch: -ErrorAction SilentlyContinue also silences throw, and the
    # function then goes on after it.
    [int] $minimumLength = 8
    if ($Value.Length -lt $minimumLength) {
        [string] $message = Get-MiraString -Key 'ARGUMENT_SNMP_PASSWORD' -Part Message -ArgumentList $minimumLength
        [string] $remediation = Get-MiraString -Key 'ARGUMENT_SNMP_PASSWORD' -Part Remediation
        throw [System.ArgumentException]::new("$message $remediation")
    } else {
        $true
    }
}
