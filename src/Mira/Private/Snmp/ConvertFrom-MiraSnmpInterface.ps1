function ConvertFrom-MiraSnmpInterface {
    <#
    .SYNOPSIS
        Reads the interfaces of a device from ifTable and ifXTable, joined on ifIndex.

    .DESCRIPTION
        A pure parser of the SNMP provider (plan sections 5.3 and 5.6). Returns one object with:
        * Interfaces: Mira.Interface objects, sorted by IfIndex. An interface that only one of the two
          tables lists is kept, because old devices have no ifXTable and a walk can fail;
        * DecodeErrors: one entry per column with values that cannot be read (Add-MiraSnmpDecodeError).

        A value that the device did not give is $null. So is a status outside the list of RFC 2863
        and a type below 1, both with a decode error. An unfamiliar type is kept (plan section 5.3).
        A row whose index is not an ifIndex is left out and counted under ifIndex.

        MacAddress is $null for a link-layer address that is not a MAC address. Only on an Ethernet
        interface (type 6) that is a decode error: other types may have other addresses.

    .PARAMETER Varbind
        The varbinds of one device. Those of other objects are ignored.

    .PARAMETER Oid
        The OIDs by name: the oids section of Data/vendors/generic.json.

    .EXAMPLE
        (ConvertFrom-MiraSnmpInterface -Varbind $result.Varbinds -Oid $oids).Interfaces

        Returns the interfaces of the device.

    .EXAMPLE
        $parsed = ConvertFrom-MiraSnmpInterface -Varbind $result.Varbinds -Oid $oids
        Write-MiraSnmpDecodeError -Address $result.Address -DecodeError $parsed.DecodeErrors

        Logs the columns that the device filled with values MIRA cannot use.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Varbind,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Oid
    )

    [string[]] $columns = @('ifDescr', 'ifType', 'ifPhysAddress', 'ifAdminStatus', 'ifOperStatus', 'ifName', 'ifHighSpeed', 'ifAlias')
    [System.Collections.Generic.Dictionary[string, hashtable]] $table = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $columns
    [System.Collections.Specialized.OrderedDictionary] $decodeErrors = [ordered]@{}

    # RFC 2863 numbers both lists from 1.
    [string[]] $adminStatus = @('Up', 'Down', 'Testing')
    [string[]] $operStatus = @('Up', 'Down', 'Testing', 'Unknown', 'Dormant', 'NotPresent', 'LowerLayerDown')

    # ethernetCsmacd(6). RFC 2863 leaves the format of ifPhysAddress to the type of interface, and only
    # for Ethernet it must be a MAC address. IP over InfiniBand has 20 bytes (RFC 4391).
    [int] $ethernetType = 6

    $rows = [System.Collections.Generic.SortedDictionary[int, hashtable]]::new()
    [int] $ifIndex = 0
    foreach ($index in $table.Keys) {
        if ([int]::TryParse($index, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$ifIndex) -and $ifIndex -ge 1) {
            $rows[$ifIndex] = $table[$index]
        } else {
            Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'ifIndex' -Value $index
        }
    }

    [object[]] $interfaces = @(
        foreach ($entry in $rows.GetEnumerator()) {
            [hashtable] $row = $entry.Value
            [hashtable] $shared = @{ DecodeError = $decodeErrors; Minimum = 1 }
            [System.Nullable[long]] $admin = ConvertFrom-MiraSnmpNumber -Varbind $row['ifAdminStatus'] -Column 'ifAdminStatus' -Maximum $adminStatus.Count @shared
            [System.Nullable[long]] $oper = ConvertFrom-MiraSnmpNumber -Varbind $row['ifOperStatus'] -Column 'ifOperStatus' -Maximum $operStatus.Count @shared
            [System.Nullable[long]] $type = ConvertFrom-MiraSnmpNumber -Varbind $row['ifType'] -Column 'ifType' -Maximum ([int]::MaxValue) @shared
            [hashtable] $addressParameters = @{
                Varbind     = $row['ifPhysAddress']
                Column      = 'ifPhysAddress'
                DecodeError = $decodeErrors
                MacOnly     = $type -eq $ethernetType
            }
            [hashtable] $speedParameters = @{
                Varbind     = $row['ifHighSpeed']
                Column      = 'ifHighSpeed'
                Minimum     = 0
                Maximum     = [System.UInt32]::MaxValue
                DecodeError = $decodeErrors
            }
            [hashtable] $interfaceParameters = @{
                IfIndex     = $entry.Key
                Name        = ConvertFrom-MiraSnmpText -Varbind $row['ifName']
                Description = ConvertFrom-MiraSnmpText -Varbind $row['ifDescr']
                Alias       = ConvertFrom-MiraSnmpText -Varbind $row['ifAlias']
                Type        = $type
                MacAddress  = ConvertFrom-MiraSnmpMacAddress @addressParameters
                SpeedMbps   = ConvertFrom-MiraSnmpNumber @speedParameters
                AdminStatus = ($null -eq $admin) ? $null : $adminStatus[$admin - 1]
                OperStatus  = ($null -eq $oper) ? $null : $operStatus[$oper - 1]
            }
            New-MiraInterface @interfaceParameters
        }
    )

    [pscustomobject]@{
        Interfaces   = $interfaces
        DecodeErrors = [object[]]@($decodeErrors.Values)
    }
}
