function Assert-MiraSnmpCommunity {
    <#
    .SYNOPSIS
        Returns $true for an SNMPv2c community that is not empty, and throws a localized message otherwise.

    .DESCRIPTION
        Read-Host -AsSecureString returns an empty SecureString when the user only presses Enter,
        and ValidateNotNullOrEmpty accepts that. The check reads only the length and never
        converts the community to plain text (plan section 7.6).

        Use it in a ValidateScript attribute. PowerShell shows the message after "Cannot validate
        argument on parameter 'Community'."

    .PARAMETER Value
        The community to check.

    .EXAMPLE
        [ValidateScript({ Assert-MiraSnmpCommunity -Value $_ })] [System.Security.SecureString] $Community

        Checks the Community parameter of a function.

    .EXAMPLE
        Assert-MiraSnmpCommunity -Value (Read-Host -Prompt 'Community' -AsSecureString)

        Returns $true when something was typed.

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
    if ($Value.Length -eq 0) {
        [string] $message = Get-MiraString -Key 'ARGUMENT_SNMP_COMMUNITY' -Part Message
        [string] $remediation = Get-MiraString -Key 'ARGUMENT_SNMP_COMMUNITY' -Part Remediation
        throw [System.ArgumentException]::new("$message $remediation")
    } else {
        $true
    }
}
