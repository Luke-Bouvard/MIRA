function ConvertTo-MiraIdentityAlias {
    <#
    .SYNOPSIS
        Turns the identifiers of a partial device into its typed aliases.

    .DESCRIPTION
        Every provider builds the aliases of its devices with this function, so that the merge step
        joins results only on identifiers that belong to one device (plan section 5.4). It returns
        the aliases in this order, each one once:
        * mac:<mac> for a chassis id of subtype 4, chassis:<subtype>:<value> for any other;
        * basemac:<mac> for the bridge address;
        * mac:<mac> for each MAC address;
        * ip:<address> for each IP address.

        MAC addresses are written as 12 lowercase hexadecimal characters. A value that several
        devices can share, or that cannot be read, gives no alias: see Test-MiraIdentityMacAddress
        and Test-MiraIdentityIpAddress. A chassis id counts only with its subtype.

        The function does not look at the scope of the scan: the caller gives only the addresses in
        scope.

    .PARAMETER Address
        The address on which MIRA found the device. It always gives an alias, also when the user
        scans a loopback address, because a device needs at least one.

    .PARAMETER IpAddress
        The IPv4 addresses that the device lists as its own. They may hold Address, which then keeps
        its place in the order.

    .PARAMETER MacAddress
        The MAC addresses of its interfaces, or the one from an ARP table.

    .PARAMETER BaseMacAddress
        The bridge address, dot1dBaseBridgeAddress.

    .PARAMETER ChassisId
        The LLDP chassis id.

    .PARAMETER ChassisIdSubtype
        The LLDP subtype of the chassis id: 4 is a MAC address and 5 a network address.

    .EXAMPLE
        ConvertTo-MiraIdentityAlias -Address '198.18.10.5' -MacAddress '00a0c9123456'

        Returns mac:00a0c9123456 and ip:198.18.10.5.

    .EXAMPLE
        ConvertTo-MiraIdentityAlias -Address '198.18.10.254' -MacAddress '00005e00010a'

        Returns only ip:198.18.10.254, because the routers of a VRRP group share the MAC address.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string] $Address,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]] $IpAddress = @(),

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]] $MacAddress = @(),

        [Parameter()]
        [string] $BaseMacAddress,

        [Parameter()]
        [string] $ChassisId,

        [Parameter()]
        [System.Nullable[int]] $ChassisIdSubtype
    )

    # A set, because a hostile device can send 100 000 different values.
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    [bool] $isMacChassis = $ChassisIdSubtype -eq 4

    if ($ChassisId -and $null -ne $ChassisIdSubtype -and -not $isMacChassis) {
        if ($ChassisIdSubtype -ne 5 -or (Test-MiraIdentityIpAddress -Value $ChassisId)) {
            "chassis:${ChassisIdSubtype}:$ChassisId"
        }
    }

    foreach ($entry in @(
            if ($isMacChassis) { , @('mac', $ChassisId) }
            , @('basemac', $BaseMacAddress)
            foreach ($item in $MacAddress) { , @('mac', $item) }
        )) {
        [string] $mac = ConvertTo-MiraMacAddress -Value $entry[1]
        if ($mac -and $seen.Add("$($entry[0]):$mac") -and (Test-MiraIdentityMacAddress -Value $mac)) {
            "$($entry[0]):$mac"
        }
    }

    [string[]] $addresses = @(if ($Address -and $Address -cnotin $IpAddress) { $Address }; $IpAddress)
    foreach ($item in $addresses) {
        if ($item -and $seen.Add("ip:$item") -and ($item -ceq $Address -or (Test-MiraIdentityIpAddress -Value $item))) {
            "ip:$item"
        }
    }
}
