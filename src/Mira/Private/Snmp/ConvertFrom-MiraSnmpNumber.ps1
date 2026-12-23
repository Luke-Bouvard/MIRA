function ConvertFrom-MiraSnmpNumber {
    <#
    .SYNOPSIS
        Returns the number of a varbind, or $null when it is missing, not a number or out of range.

    .DESCRIPTION
        A value that is not an SNMP number type, or lies outside Minimum and Maximum, gives $null and
        adds a decode error (plan section 5.3). A missing varbind gives $null without an error: the
        device did not give the value.

    .PARAMETER Varbind
        The varbind, or $null when the device did not send the object.

    .PARAMETER Column
        The name of the column, for the decode error.

    .PARAMETER Minimum
        The lowest number that the MIB allows.

    .PARAMETER Maximum
        The highest number that the MIB allows.

    .PARAMETER DecodeError
        The dictionary of the parser that collects decode errors (Add-MiraSnmpDecodeError).

    .EXAMPLE
        ConvertFrom-MiraSnmpNumber -Varbind $row['ifType'] -Column 'ifType' -Minimum 1 -Maximum ([int]::MaxValue) -DecodeError $decodeErrors

        Returns the ifType, such as 6.

    .EXAMPLE
        ConvertFrom-MiraSnmpNumber -Varbind $scalars['sysServices'] -Column 'sysServices' -Minimum 0 -Maximum 127 -DecodeError $decodeErrors

        Returns $null and adds a decode error when the device sends 200.

    .OUTPUTS
        System.Int64
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject] $Varbind,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Column,

        [Parameter(Mandatory)]
        [long] $Minimum,

        [Parameter(Mandatory)]
        [long] $Maximum,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Specialized.OrderedDictionary] $DecodeError
    )

    if ($null -eq $Varbind) {
        return $null
    }
    [long] $number = 0
    [bool] $isNumber = $Varbind.Type -cin @('Integer32', 'Unsigned32', 'Gauge32', 'Counter32', 'Counter64', 'TimeTicks')
    if ($isNumber) {
        $isNumber = [long]::TryParse($Varbind.Text, [System.Globalization.NumberStyles]::AllowLeadingSign, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)
    }
    if (-not $isNumber -or $number -lt $Minimum -or $number -gt $Maximum) {
        Add-MiraSnmpDecodeError -DecodeError $DecodeError -Column $Column -Value ([string]$Varbind.Text)
        return $null
    }
    $number
}
