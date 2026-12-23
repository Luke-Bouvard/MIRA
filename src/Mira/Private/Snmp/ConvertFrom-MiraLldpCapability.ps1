function ConvertFrom-MiraLldpCapability {
    <#
    .SYNOPSIS
        Returns the names of the LLDP system capabilities that are set in a varbind.

    .DESCRIPTION
        Reads LldpSystemCapabilitiesMap of the LLDP-MIB. SNMP sends BITS as an OctetString in which
        bit 0 is the highest bit of the first byte. The names are those of the MIB, in the order of
        the bits: Other, Repeater, Bridge, WlanAccessPoint, Router, Telephone, DocsisCableDevice and
        StationOnly. sysServices uses the same names (plan section 5.3).

        Most devices send a second byte. Its bits have no name in this MIB and are ignored.

        A missing varbind and a value without bytes give nothing. A value that is not an OctetString
        gives nothing and adds a decode error.

    .PARAMETER Varbind
        The varbind, or $null when the device did not send the object.

    .PARAMETER Column
        The name of the column, for the decode error.

    .PARAMETER DecodeError
        The dictionary of the parser that collects decode errors (Add-MiraSnmpDecodeError).

    .EXAMPLE
        ConvertFrom-MiraLldpCapability -Varbind $row['lldpRemSysCapEnabled'] -Column 'lldpRemSysCapEnabled' -DecodeError $decodeErrors

        Returns Bridge and Router for the bytes 28 00.

    .EXAMPLE
        @(ConvertFrom-MiraLldpCapability -Varbind $null -Column 'lldpLocSysCapEnabled' -DecodeError $decodeErrors).Count

        Returns 0: the device did not send its capabilities.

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
        return
    }
    if ($Varbind.Type -cne 'OctetString') {
        Add-MiraSnmpDecodeError -DecodeError $DecodeError -Column $Column -Value ([string]$Varbind.Text)
        return
    }
    if (-not $Varbind.Hex) {
        return
    }
    [int] $bits = [System.Convert]::ToInt32($Varbind.Hex.Substring(0, 2), 16)
    [string[]] $names = @('Other', 'Repeater', 'Bridge', 'WlanAccessPoint', 'Router', 'Telephone', 'DocsisCableDevice', 'StationOnly')
    for ([int] $bit = 0; $bit -lt $names.Count; $bit++) {
        if ($bits -band (0x80 -shr $bit)) {
            $names[$bit]
        }
    }
}
