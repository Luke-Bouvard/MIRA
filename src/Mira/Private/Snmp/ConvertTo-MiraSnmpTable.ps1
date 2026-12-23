function ConvertTo-MiraSnmpTable {
    <#
    .SYNOPSIS
        Groups the varbinds of a device by row index and column name.

    .DESCRIPTION
        Every SNMP parser reads its varbinds through this function (plan section 5.6). The result is
        a dictionary with one hashtable per row: the key is the index, the part of the OID after the
        column, and the hashtable holds the varbind of each column that the device sent. Columns of
        two tables with the same index, such as ifTable and ifXTable, end up in the same row.

        A scalar, whose OID in the table of OIDs ends in .0, is in the row with the empty index.

        Varbinds of other objects are ignored. So are varbinds that say there is no value: Null,
        NoSuchObject, NoSuchInstance and EndOfMibView.

        A column that the table of OIDs does not have is a MIRA bug.

    .PARAMETER Varbind
        The varbinds of one device, as the SnmpWalk worker returns them. May be empty.

    .PARAMETER Oid
        The OID of each column by name: the oids section of Data/vendors/generic.json.

    .PARAMETER Column
        The names of the columns and scalars to read.

    .EXAMPLE
        $table = ConvertTo-MiraSnmpTable -Varbind $result.Varbinds -Oid $oids -Column 'ifDescr', 'ifName'
        $table['10101']['ifName'].Text

        Returns the ifName of the interface with ifIndex 10101.

    .EXAMPLE
        $scalars = (ConvertTo-MiraSnmpTable -Varbind $result.Varbinds -Oid $oids -Column 'sysName')['']

        Returns the hashtable with the varbind of sysName, or $null when the device did not send it.

    .OUTPUTS
        System.Collections.Generic.Dictionary[string, hashtable]
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Generic.Dictionary[string, hashtable]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Varbind,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Oid,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string[]] $Column
    )

    # A device can send tens of thousands of varbinds, so each one is looked up by the start of its
    # OID, once per length that occurs, instead of compared with every column.
    $names = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    $lengths = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($name in $Column) {
        if (-not $Oid.Contains($name)) {
            throw [System.Diagnostics.UnreachableException]::new("The table of OIDs has no '$name'.")
        }
        [string] $columnOid = $Oid[$name]
        $names[$columnOid] = $name
        $null = $lengths.Add($columnOid.Length)
    }

    $noValue = [System.Collections.Generic.HashSet[string]]::new([string[]]@('Null', 'NoSuchObject', 'NoSuchInstance', 'EndOfMibView'))
    $table = [System.Collections.Generic.Dictionary[string, hashtable]]::new([System.StringComparer]::Ordinal)
    [string] $found = ''
    foreach ($item in $Varbind) {
        if ($noValue.Contains($item.Type)) {
            continue
        }
        [string] $itemOid = $item.Oid
        foreach ($length in $lengths) {
            if ($itemOid.Length -lt $length -or ($itemOid.Length -gt $length -and $itemOid[$length] -ne '.')) {
                continue
            }
            if (-not $names.TryGetValue($itemOid.Substring(0, $length), [ref]$found)) {
                continue
            }
            [string] $index = if ($itemOid.Length -gt $length) { $itemOid.Substring($length + 1) } else { '' }
            if (-not $table.ContainsKey($index)) {
                $table[$index] = @{}
            }
            $table[$index][$found] = $item
            break
        }
    }
    $table
}
