function ConvertFrom-MiraLldpId {
    <#
    .SYNOPSIS
        Reads an LLDP chassis id or port id with its subtype.

    .DESCRIPTION
        The subtype says how to read the bytes of the id (LLDP-MIB, LldpChassisIdSubtype and
        LldpPortIdSubtype). Returns one object with Subtype and Id:
        * a MAC address (chassis 4, port 3) as 12 lowercase hexadecimal characters. Anything that is
          not a MAC address gives $null and a decode error;
        * a network address (chassis 5, port 4) as text, when its first byte names IPv4 or IPv6 and
          the length fits;
        * every other id as text when it is readable, else as its bytes in lowercase hexadecimal
          characters. Readable means valid UTF-8 without control characters. The id identifies a
          device, and replacement characters would make different ids equal, so that two devices
          could be merged (decision 2026-12-23).

        An id that is empty or only spaces counts as missing, whatever its subtype, and so does a
        chassis id of only FF bytes, which several devices with an unset id could share. A port id of
        FF bytes can be a binary port number, so it is kept. NUL bytes at the end of a text are
        removed. The MIB allows 255 bytes: a longer id gives $null and a decode error.

        The function keeps every address, also all zeros, multicast MAC addresses and 0.0.0.0. The
        identity code decides which ids it uses (plan section 5.4).

        A subtype that is missing or not in the MIB is $null, the second with a decode error. The id
        is then read as text or bytes.

    .PARAMETER Kind
        Chassis or Port. The two number their subtypes differently.

    .PARAMETER IdVarbind
        The varbind of the id, or $null when the device did not send it.

    .PARAMETER IdColumn
        The name of the column of the id, for the decode error.

    .PARAMETER SubtypeVarbind
        The varbind of the subtype, or $null when the device did not send it.

    .PARAMETER SubtypeColumn
        The name of the column of the subtype, for the decode error.

    .PARAMETER DecodeError
        The dictionary of the parser that collects decode errors (Add-MiraSnmpDecodeError).

    .EXAMPLE
        $chassis = @{ IdVarbind = $row['lldpRemChassisId']; IdColumn = 'lldpRemChassisId' }
        $subtype = @{ SubtypeVarbind = $row['lldpRemChassisIdSubtype']; SubtypeColumn = 'lldpRemChassisIdSubtype' }
        ConvertFrom-MiraLldpId -Kind 'Chassis' @chassis @subtype -DecodeError $decodeErrors

        Returns Subtype 4 and Id 00005e005300 for a neighbor that identifies itself by a MAC address.

    .EXAMPLE
        (ConvertFrom-MiraLldpId -Kind 'Port' @port @subtype -DecodeError $decodeErrors).Id

        Returns Gi1/0/1 for a port with the subtype interfaceName.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Chassis', 'Port', IgnoreCase = $false)]
        [string] $Kind,

        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject] $IdVarbind,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $IdColumn,

        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject] $SubtypeVarbind,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $SubtypeColumn,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Specialized.OrderedDictionary] $DecodeError
    )

    # Both lists have seven subtypes, but not in the same order.
    [int] $macSubtype = ($Kind -ceq 'Chassis') ? 4 : 3
    [int] $networkSubtype = ($Kind -ceq 'Chassis') ? 5 : 4
    [hashtable] $subtypeParameters = @{
        Varbind     = $SubtypeVarbind
        Column      = $SubtypeColumn
        Minimum     = 1
        Maximum     = 7
        DecodeError = $DecodeError
    }
    [System.Nullable[int]] $subtype = ConvertFrom-MiraSnmpNumber @subtypeParameters
    [pscustomobject] $result = [pscustomobject]@{ Subtype = $subtype; Id = $null }

    if ($null -eq $IdVarbind) {
        return $result
    }
    # Two hexadecimal characters per byte.
    [int] $maximumLength = 2 * 255
    [string] $hex = $IdVarbind.Hex
    if ($IdVarbind.Type -cne 'OctetString' -or $hex.Length -gt $maximumLength) {
        Add-MiraSnmpDecodeError -DecodeError $DecodeError -Column $IdColumn -Value ([string]$IdVarbind.Text)
        return $result
    }

    if ($subtype -eq $macSubtype) {
        # The rules for a missing id, on the bytes and with NUL bytes at the end, as below: six spaces
        # would be a normal MAC address, and several devices with an unset id would share it. All
        # zeros stays, see above.
        if ($hex -cmatch '\A(?:20)+(?:00)*\z' -or ($Kind -ceq 'Chassis' -and $hex -cmatch '\A(?:FF)+(?:00)*\z')) {
            return $result
        }
        $result.Id = ConvertFrom-MiraSnmpMacAddress -Varbind $IdVarbind -Column $IdColumn -DecodeError $DecodeError -MacOnly
        return $result
    }
    # The first byte is the address family: 1 is IPv4 and 2 is IPv6 (IANA address family numbers).
    if ($subtype -eq $networkSubtype -and $hex -cmatch '\A(?:01[0-9A-F]{8}|02[0-9A-F]{32})\z') {
        $result.Id = [System.Net.IPAddress]::new([System.Convert]::FromHexString($hex.Substring(2))).ToString()
        return $result
    }

    # Untyped: $null means that the id has no text.
    $text = ConvertFrom-MiraSnmpText -Varbind $IdVarbind
    # Not IsNullOrWhiteSpace: that also drops a tab or a line feed, which can be a binary id. Length, because
    # -eq '' ignores control characters.
    [bool] $isBlank = $null -eq $text -or $text.Trim([char]' ').Length -eq 0
    if ($isBlank -or ($Kind -ceq 'Chassis' -and $hex -cmatch '\A(?:FF)+(?:00)*\z')) {
        return $result
    }
    # Bytes that are not valid UTF-8 became U+FFFD in the text, so they do not come back the same.
    [bool] $isUtf8 = [System.Convert]::ToHexString([System.Text.Encoding]::UTF8.GetBytes([string]$IdVarbind.Text)) -ceq $hex
    $result.Id = ($isUtf8 -and $text -cnotmatch '\p{Cc}') ? $text : $hex.ToLowerInvariant()
    $result
}
