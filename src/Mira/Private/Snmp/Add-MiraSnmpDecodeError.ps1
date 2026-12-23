function Add-MiraSnmpDecodeError {
    <#
    .SYNOPSIS
        Adds a value that cannot be read to the decode errors of a device, one entry per column.

    .DESCRIPTION
        A device whose firmware sends a wrong value usually does so in every row, so the errors are
        counted per column (plan section 5.3). The entry of a column has Column, Value (the first bad
        value, at most 64 characters) and Count. Write-MiraSnmpDecodeError logs the entries.

    .PARAMETER DecodeError
        The dictionary of the parser that collects the entries, by column. It is changed.

    .PARAMETER Column
        The name of the column, such as ifOperStatus.

    .PARAMETER Value
        The value as text.

    .EXAMPLE
        Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'ifIndex' -Value '0'

        Counts one bad ifIndex.

    .EXAMPLE
        $decodeErrors = [ordered]@{}
        Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'ifType' -Value '0'
        Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'ifType' -Value '-1'

        Leaves one entry: ifType with the value 0 and the count 2.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Specialized.OrderedDictionary] $DecodeError,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Column,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value
    )

    if ($DecodeError.Contains($Column)) {
        $DecodeError[$Column].Count++
        return
    }
    # A device can send up to 64 KB in one value, which would fill the log.
    [int] $maximumLength = 64
    $DecodeError[$Column] = [pscustomobject]@{
        Column = $Column
        Value  = ($Value.Length -gt $maximumLength) ? "$($Value.Substring(0, $maximumLength))..." : $Value
        Count  = 1
    }
}
