function Write-MiraSnmpDecodeError {
    <#
    .SYNOPSIS
        Logs the values of a device that the SNMP parsers cannot read, one warning per column.

    .DESCRIPTION
        The parsers are pure and only return their decode errors. The SNMP provider passes those of a
        device to this function, which logs SNMP_DECODE_ERROR (case Value) once per column, with the
        first bad value and the number of bad values (plan section 5.3). The provider also adds
        SNMP_DECODE_ERROR to the Errors of the device.

    .PARAMETER Address
        The IPv4 address of the device.

    .PARAMETER DecodeError
        The DecodeErrors of one or more parsers. May be empty.

    .EXAMPLE
        Write-MiraSnmpDecodeError -Address $result.Address -DecodeError $interfaces.DecodeErrors

        Warns once for each interface column with values that cannot be read.

    .EXAMPLE
        Write-MiraSnmpDecodeError -Address '198.18.1.11' -DecodeError @()

        Logs nothing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Address,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $DecodeError
    )

    foreach ($item in $DecodeError) {
        [object[]] $logArguments = @($Address, $item.Column, $item.Value, $item.Count)
        Write-MiraLog -EventCode 'SNMP_DECODE_ERROR' -Case 'Value' -ArgumentList $logArguments -Target $Address -Provider 'Snmp'
    }
}
