function New-MiraSnmpCredential {
    <#
    .SYNOPSIS
        Creates a credential that MIRA uses to read devices over SNMPv3 or SNMPv2c.

    .DESCRIPTION
        Builds a Mira.SnmpCredential object for Start-MiraScan. It only makes the object: it
        contacts no device and writes no file. Whether a device accepts the credential shows
        during the scan.

        Prefer SNMPv3 with authentication and privacy, and an account that can only read.

        Use SNMPv2c only for devices that do not support SNMPv3. It sends the community and all data
        unencrypted over the network. A scan tries all SNMPv3 credentials first, and then sends the
        community to every address where none of them worked, also to a host that is no network
        device. Use a community that can only read, and scan only the addresses that need it.

        SNMPv3 needs a user name, an authentication protocol and an authentication password. With
        -PrivacyProtocol and -PrivacyPassword the traffic is encrypted too (AuthPriv). Without
        both, the traffic is authenticated but not encrypted (AuthNoPriv), and MIRA warns. One
        without the other is an error. The protocols have no default: they must be the ones set
        on the device.

        MIRA does not offer MD5, DES and 3DES, because they are no longer secure, and does not
        support SNMPv3 without authentication.

        SHA-1 with AES-192 or AES-256 does not work with every device. SHA-1 gives a key that is
        too short for them, and devices extend it in one of two ways that do not work together:
        Reeder (used by Cisco) or Blumenthal. MIRA supports Reeder only. On a device that uses
        Blumenthal, the scan reports a failed login although the passwords are right. Use SHA-256
        or longer: those keys need no extension, so they work with both kinds of device. If the
        device has only SHA-1, use AES-128.

        Passwords and communities are SecureString values. The table view of the object does not
        show them.

    .PARAMETER Community
        The SNMPv2c community, as a SecureString.

    .PARAMETER UserName
        The SNMPv3 user name, as set on the device.

    .PARAMETER AuthProtocol
        The authentication protocol of the SNMPv3 user: SHA1, SHA256, SHA384 or SHA512. Use
        SHA256 or longer when the device supports it.

    .PARAMETER AuthPassword
        The authentication password of the SNMPv3 user, as a SecureString of at least 8 characters.

    .PARAMETER PrivacyProtocol
        The encryption protocol of the SNMPv3 user: AES128, AES192 or AES256. Needs
        -PrivacyPassword. With SHA1, AES192 and AES256 do not work with every device: see the
        description.

    .PARAMETER PrivacyPassword
        The encryption password of the SNMPv3 user, as a SecureString of at least 8 characters.
        Needs -PrivacyProtocol.

    .PARAMETER Name
        A name that tells this credential apart from others. The default is the user name for
        SNMPv3 and V2c for SNMPv2c. MIRA shows it in messages, so do not put a secret in it.

    .EXAMPLE
        $authPassword = Read-Host -Prompt 'Authentication password' -AsSecureString
        $privacyPassword = Read-Host -Prompt 'Privacy password' -AsSecureString
        $credential = New-MiraSnmpCredential -UserName 'mira-ro' -AuthProtocol SHA256 -AuthPassword $authPassword -PrivacyProtocol AES128 -PrivacyPassword $privacyPassword

        Asks for both passwords without showing them, and creates an SNMPv3 credential with
        authentication and encryption.

    .EXAMPLE
        $credential = New-MiraSnmpCredential -Community (Read-Host -Prompt 'Community' -AsSecureString) -Name 'Branch offices'

        Creates an SNMPv2c credential with a name of its own, for devices that do not support
        SNMPv3.

    .INPUTS
        None. This command takes no input from the pipeline.

    .OUTPUTS
        Mira.SnmpCredential

    .NOTES
        PowerShell encrypts a SecureString in memory on Windows only. On Linux and macOS, do not
        save the object with Export-Clixml: the file would hold the passwords in a readable form.

        Give a password parameter only a SecureString. When it gets a whole object, such as a row
        from Import-Csv, the error message of PowerShell shows the values in that object.

        MIRA sends passwords and communities as UTF-8, as a Net-SNMP agent reads them from its
        configuration file. For plain ASCII text that makes no difference. A device that stores a
        password with other characters in another encoding rejects it as a wrong password.

    .LINK
        Start-MiraScan
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding(DefaultParameterSetName = 'V3')]
    [OutputType('Mira.SnmpCredential')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'V2c')]
        [ValidateScript({ Assert-MiraSnmpCommunity -Value $_ })]
        [System.Security.SecureString] $Community,

        [Parameter(Mandatory, ParameterSetName = 'V3')]
        [ValidateNotNullOrWhiteSpace()]
        [string] $UserName,

        [Parameter(Mandatory, ParameterSetName = 'V3')]
        [ValidateSet('SHA1', 'SHA256', 'SHA384', 'SHA512')]
        [string] $AuthProtocol,

        [Parameter(Mandatory, ParameterSetName = 'V3')]
        [ValidateScript({ Assert-MiraSnmpPassword -Value $_ })]
        [System.Security.SecureString] $AuthPassword,

        [Parameter(ParameterSetName = 'V3')]
        [ValidateSet('AES128', 'AES192', 'AES256')]
        [string] $PrivacyProtocol,

        [Parameter(ParameterSetName = 'V3')]
        [ValidateScript({ Assert-MiraSnmpPassword -Value $_ })]
        [System.Security.SecureString] $PrivacyPassword,

        [Parameter()]
        [ValidateNotNullOrWhiteSpace()]
        [string] $Name
    )

    [bool] $isV2c = $PSCmdlet.ParameterSetName -eq 'V2c'
    [bool] $hasPrivacy = $PSBoundParameters.ContainsKey('PrivacyProtocol')
    if ($hasPrivacy -ne $PSBoundParameters.ContainsKey('PrivacyPassword')) {
        [string] $missing = if ($hasPrivacy) { '-PrivacyPassword' } else { '-PrivacyProtocol' }
        [string] $message = Get-MiraString -Key 'ARGUMENT_SNMP_PRIVACY' -Part Message -ArgumentList $missing
        [string] $remediation = Get-MiraString -Key 'ARGUMENT_SNMP_PRIVACY' -Part Remediation
        $exception = [System.ArgumentException]::new("$message $remediation")
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'ARGUMENT_SNMP_PRIVACY', 'InvalidArgument', $null))
    }
    if (-not $PSBoundParameters.ContainsKey('Name')) {
        $Name = if ($isV2c) { 'V2c' } else { $UserName }
    }

    # ValidateSet ignores case and invisible characters, such as a zero width space in a pasted name.
    # So the credential gets the name from this list, never the text that was typed.
    [string[]] $protocolNames = @('SHA1', 'SHA256', 'SHA384', 'SHA512', 'AES128', 'AES192', 'AES256')

    # Copies of the secrets: the credential stays valid when the caller clears its own.
    [pscustomobject] $credential = if ($isV2c) {
        [pscustomobject]@{
            PSTypeName      = 'Mira.SnmpCredential'
            Name            = $Name
            Version         = 'V2c'
            Community       = $Community.Copy()
            UserName        = $null
            SecurityLevel   = $null
            AuthProtocol    = $null
            AuthPassword    = $null
            PrivacyProtocol = $null
            PrivacyPassword = $null
        }
    } else {
        [pscustomobject]@{
            PSTypeName      = 'Mira.SnmpCredential'
            Name            = $Name
            Version         = 'V3'
            Community       = $null
            UserName        = $UserName
            SecurityLevel   = if ($hasPrivacy) { 'AuthPriv' } else { 'AuthNoPriv' }
            AuthProtocol    = @($protocolNames -eq $AuthProtocol)[0]
            AuthPassword    = $AuthPassword.Copy()
            PrivacyProtocol = if ($hasPrivacy) { @($protocolNames -eq $PrivacyProtocol)[0] } else { $null }
            PrivacyPassword = if ($hasPrivacy) { $PrivacyPassword.Copy() } else { $null }
        }
    }
    foreach ($secret in @($credential.Community, $credential.AuthPassword, $credential.PrivacyPassword)) {
        if ($null -ne $secret) {
            $secret.MakeReadOnly()
        }
    }

    if (-not $isV2c -and -not $hasPrivacy) {
        Write-MiraLog -EventCode 'SNMP_NO_PRIVACY' -ArgumentList $Name
    }
    $credential
}
