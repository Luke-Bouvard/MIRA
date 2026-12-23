function ConvertFrom-MiraSnmpMacAddress {
    <#
    .SYNOPSIS
        Returns the MAC address of a varbind as 12 lowercase hexadecimal characters, or $null.

    .DESCRIPTION
        Six bytes are a MAC address, read from the hex so that no byte is lost. Some devices send the
        address as text, such as 00:00:5e:00:53:a5: ConvertTo-MiraMacAddress reads those forms.

        Anything else gives $null without a decode error, because a link-layer address of another
        length is allowed: an interface without an address sends no bytes, and InfiniBand uses 20.
        Only a value that is not an OctetString adds a decode error.

        The function keeps every MAC address, also all zeros and multicast. The identity code decides
        which ones it uses (plan section 5.4).

    .PARAMETER Varbind
        The varbind, or $null when the device did not send the object.

    .PARAMETER Column
        The name of the column, for the decode error.

    .PARAMETER DecodeError
        The dictionary of the parser that collects decode errors (Add-MiraSnmpDecodeError).

    .EXAMPLE
        ConvertFrom-MiraSnmpMacAddress -Varbind $row['ifPhysAddress'] -Column 'ifPhysAddress' -DecodeError $decodeErrors

        Returns the MAC address of the interface, such as 00005e0053a5.

    .EXAMPLE
        ConvertFrom-MiraSnmpMacAddress -Varbind $null -Column 'ifPhysAddress' -DecodeError $decodeErrors

        Returns $null.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject] $Varbind,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Column,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Specialized.OrderedDictionary] $DecodeError
    )

    if ($null -eq $Varbind) {
        return $null
    }
    if ($Varbind.Type -cne 'OctetString') {
        Add-MiraSnmpDecodeError -DecodeError $DecodeError -Column $Column -Value ([string]$Varbind.Text)
        return $null
    }
    # The bytes first: six bytes can also happen to be printable characters.
    if (([string]$Varbind.Hex).Length -eq 12) {
        return $Varbind.Hex.ToLowerInvariant()
    }
    ConvertTo-MiraMacAddress -Value ([string]$Varbind.Text).TrimEnd([char]0)
}
