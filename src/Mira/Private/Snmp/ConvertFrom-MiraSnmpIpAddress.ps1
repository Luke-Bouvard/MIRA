function ConvertFrom-MiraSnmpIpAddress {
    <#
    .SYNOPSIS
        Reads the IPv4 addresses of a device from ipAddrTable.

    .DESCRIPTION
        A pure parser of the SNMP provider (plan section 5.6). Returns one object with:
        * Addresses: objects with IpAddress, IfIndex and Netmask, sorted by address. IfIndex and
          Netmask are $null when the device did not give them or they cannot be read;
        * DecodeErrors: one entry per column with values that cannot be read (Add-MiraSnmpDecodeError).

        The address comes from the index of the row, which is the address itself, so a missing address
        column does no harm. When the index is not an address, the address column counts. A row
        without a valid address is left out and counted under ipAdEntAddr.

        The function returns every address the device lists, also 0.0.0.0, loopback addresses such as
        127.0.0.1 and multicast addresses. The caller decides which ones identify the device, and
        checks the scope before it uses one as a target. A netmask is checked for its form only: it
        can have gaps, such as 0.255.0.255.

    .PARAMETER Varbind
        The varbinds of one device. Those of other objects are ignored.

    .PARAMETER Oid
        The OIDs by name: the oids section of Data/vendors/generic.json.

    .EXAMPLE
        (ConvertFrom-MiraSnmpIpAddress -Varbind $result.Varbinds -Oid $oids).Addresses

        Returns the addresses of the device with their interface and netmask.

    .EXAMPLE
        [string[]] $addresses = (ConvertFrom-MiraSnmpIpAddress -Varbind $result.Varbinds -Oid $oids).Addresses.IpAddress

        Returns only the addresses.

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

    [string[]] $columns = @('ipAdEntAddr', 'ipAdEntIfIndex', 'ipAdEntNetMask')
    [System.Collections.Generic.Dictionary[string, hashtable]] $table = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $columns
    [System.Collections.Specialized.OrderedDictionary] $decodeErrors = [ordered]@{}

    # By the number of the address, so 198.18.2.1 comes before 198.18.10.1.
    $rows = [System.Collections.Generic.SortedDictionary[long, object]]::new()
    foreach ($index in $table.Keys) {
        [hashtable] $row = $table[$index]
        [string] $address = $index
        [System.Nullable[long]] $number = ConvertFrom-MiraIpAddress -Value $address
        if ($null -eq $number -and $row.ContainsKey('ipAdEntAddr')) {
            $address = $row['ipAdEntAddr'].Text
            $number = ConvertFrom-MiraIpAddress -Value $address
        }
        if ($null -eq $number) {
            Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'ipAdEntAddr' -Value $address
            continue
        }

        [hashtable] $indexParameters = @{
            Varbind     = $row['ipAdEntIfIndex']
            Column      = 'ipAdEntIfIndex'
            Minimum     = 1
            Maximum     = [int]::MaxValue
            DecodeError = $decodeErrors
        }
        [System.Nullable[int]] $ifIndex = ConvertFrom-MiraSnmpNumber @indexParameters

        # Untyped: $null means that the device gave no usable netmask.
        $netmask = ConvertFrom-MiraSnmpText -Varbind $row['ipAdEntNetMask']
        if ($null -ne $netmask -and $null -eq (ConvertFrom-MiraIpAddress -Value $netmask)) {
            Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'ipAdEntNetMask' -Value $netmask
            $netmask = $null
        }
        $rows[$number] = [pscustomobject]@{
            IpAddress = $address
            IfIndex   = $ifIndex
            Netmask   = $netmask
        }
    }

    [pscustomobject]@{
        Addresses    = [object[]]@($rows.Values)
        DecodeErrors = [object[]]@($decodeErrors.Values)
    }
}
