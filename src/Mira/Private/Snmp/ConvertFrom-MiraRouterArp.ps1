function ConvertFrom-MiraRouterArp {
    <#
    .SYNOPSIS
        Reads the IPv4 hosts in scope from the ARP table of a router.

    .DESCRIPTION
        A pure parser of the SNMP provider (plan section 5.6). Returns one object with:
        * Neighbors: objects with IpAddress and MacAddress, sorted by address and then by MAC address.
          An address with two MAC addresses is in the list twice, and the merge decides;
        * OutOfScopeCount: the number of IPv4 entries that Test-MiraTargetInScope refuses;
        * DecodeErrors: one entry per column with values that cannot be read (Add-MiraSnmpDecodeError).

        The entries come from ipNetToPhysicalTable. When that table has no IPv4 entry at all, they come
        from the older ipNetToMediaTable (decision 2026-12-23): some routers do not have the new table,
        or list only IPv6 in it. The two are never mixed, so an old entry cannot bring back a host that
        the new table marks as gone.

        The address comes from the index: ifIndex.type.length.address, where IPv4 has type 1 and length
        4, or ifIndex.address in the older table. There the address column counts when the index has no
        address. A row without a readable address is left out and counted under the address column.
        Entries of another type, such as IPv6, are left out without an error.

        The scope check comes first, so nothing else of an entry outside the scope is read. After it, an
        entry is dropped when:
        * its type is invalid, or its state is invalid or incomplete (RFC 4293);
        * it has no link-layer address, or one of all zeros;
        * its link-layer address is a broadcast or multicast MAC.

        An entry whose link-layer address is not a MAC address still shows a host. It is kept with
        MacAddress $null and a decode error, as in the local ARP provider.

        The function keeps the entry of the router itself and virtual MAC addresses, such as that of a
        VRRP gateway. The identity code decides which MAC addresses it uses (plan section 5.4).

    .PARAMETER Varbind
        The varbinds of one device. Those of other objects are ignored.

    .PARAMETER Oid
        The OIDs by name: the oids section of Data/vendors/generic.json.

    .PARAMETER Scope
        The Mira.Scope of the scan. Without a valid scope no entry is in scope.

    .EXAMPLE
        (ConvertFrom-MiraRouterArp -Varbind $result.Varbinds -Oid $oids -Scope $Context.Scope).Neighbors

        Returns the hosts in scope that the router knows, with their MAC address.

    .EXAMPLE
        $arp = ConvertFrom-MiraRouterArp -Varbind $result.Varbinds -Oid $oids -Scope $Context.Scope
        Write-MiraSnmpOutOfScope -Address $result.Address -Count $arp.OutOfScopeCount

        Logs how many entries of the router MIRA ignores.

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
        [System.Collections.IDictionary] $Oid,

        # [object]: Test-MiraTargetInScope answers $false for anything that is not a Mira.Scope.
        [Parameter(Mandatory)]
        [AllowNull()]
        [object] $Scope
    )

    [System.Collections.Specialized.OrderedDictionary] $decodeErrors = [ordered]@{}
    [int] $outOfScopeCount = 0
    # The key is the number of the address in 10 digits and the MAC address, so it sorts by both.
    $neighbors = [System.Collections.Generic.SortedDictionary[string, object]]::new([System.StringComparer]::Ordinal)

    foreach ($prefix in @('ipNetToPhysical', 'ipNetToMedia')) {
        [bool] $isPhysical = $prefix -ceq 'ipNetToPhysical'
        [string] $macColumn = "${prefix}PhysAddress"
        [string] $typeColumn = "${prefix}Type"
        [string] $addressColumn = "${prefix}NetAddress"
        [string] $stateColumn = 'ipNetToPhysicalState'
        # The address of ipNetToPhysicalTable is only in the index, and only that table has a state.
        [string[]] $columns = @($macColumn, $typeColumn, ($isPhysical ? $stateColumn : $addressColumn))
        [System.Collections.Generic.Dictionary[string, hashtable]] $table = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $columns

        [bool] $hasIpv4Entry = $false
        foreach ($index in $table.Keys) {
            [hashtable] $row = $table[$index]
            # InetAddressType 1 is IPv4. Another type is no error, but it is not for MIRA.
            if ($isPhysical -and $index -match '\A[0-9]+\.(?!1\.)[0-9]+\.') {
                continue
            }
            [string] $address = $index -replace ($isPhysical ? '\A[0-9]+\.1\.4\.' : '\A[0-9]+\.'), ''
            [System.Nullable[long]] $number = ConvertFrom-MiraIpAddress -Value $address
            # Without the part before the address, the whole index is no valid index either.
            if ($address -ceq $index) {
                $number = $null
            }
            if ($null -eq $number -and $row.ContainsKey($addressColumn)) {
                $address = $row[$addressColumn].Text
                $number = ConvertFrom-MiraIpAddress -Value $address
            }
            if ($null -eq $number) {
                Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column $addressColumn -Value $index
                continue
            }
            $hasIpv4Entry = $true

            # The single scope check (plan section 5.12).
            if (-not (Test-MiraTargetInScope -Address $address -Scope $Scope)) {
                $outOfScopeCount++
                continue
            }

            # Type: 1 other, 2 invalid, 3 dynamic, 4 static, and 5 local in ipNetToPhysicalTable only.
            [hashtable] $typeParameters = @{
                Varbind     = $row[$typeColumn]
                Column      = $typeColumn
                Minimum     = 1
                Maximum     = $isPhysical ? 5 : 4
                DecodeError = $decodeErrors
            }
            [System.Nullable[int]] $type = ConvertFrom-MiraSnmpNumber @typeParameters
            # State: 1 reachable, 2 stale, 3 delay, 4 probe, 5 invalid, 6 unknown, 7 incomplete.
            [hashtable] $stateParameters = @{
                Varbind     = $row[$stateColumn]
                Column      = $stateColumn
                Minimum     = 1
                Maximum     = 7
                DecodeError = $decodeErrors
            }
            [System.Nullable[int]] $state = ConvertFrom-MiraSnmpNumber @stateParameters
            if ($type -eq 2 -or $state -in @(5, 7)) {
                continue
            }

            [pscustomobject] $macVarbind = $row[$macColumn]
            if ($null -eq $macVarbind -or ($macVarbind.Type -ceq 'OctetString' -and -not $macVarbind.Hex)) {
                continue
            }
            # Untyped: $null means that the link-layer address is not a MAC address.
            $mac = ConvertFrom-MiraSnmpMacAddress -Varbind $macVarbind -Column $macColumn -DecodeError $decodeErrors -MacOnly
            if ($null -ne $mac) {
                # The least significant bit of the first octet marks multicast, and broadcast with it.
                [bool] $isGroup = ([System.Convert]::ToByte($mac.Substring(0, 2), 16) -band 1) -eq 1
                if ($isGroup -or $mac -ceq '000000000000') {
                    continue
                }
            }
            $neighbors['{0:D10}|{1}' -f [long]$number, $mac] = [pscustomobject]@{
                IpAddress  = $address
                MacAddress = $mac
            }
        }
        if ($hasIpv4Entry) {
            break
        }
    }

    [pscustomobject]@{
        Neighbors       = [object[]]@($neighbors.Values)
        OutOfScopeCount = $outOfScopeCount
        DecodeErrors    = [object[]]@($decodeErrors.Values)
    }
}
