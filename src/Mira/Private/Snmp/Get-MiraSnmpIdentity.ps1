function Get-MiraSnmpIdentity {
    <#
    .SYNOPSIS
        Returns the addresses and MAC addresses that a device lists as its own.

    .DESCRIPTION
        Find-MiraSnmpKnownDevice compares two of these to see whether two addresses belong to one
        device (plan section 5.6). Returns one object with two sets:
        * IpAddresses: the addresses in ipAddrTable;
        * MacAddresses: the bridge address, the LLDP chassis id when it is a MAC address, and the
          MAC addresses of the interfaces, in lower case without separators.

        The function reads the varbinds directly, without the parsers. A router with hundreds of
        addresses is compared once per address, and the parsers log what they cannot read:
        ConvertTo-MiraSnmpDevice does that once, when it builds the device.

        MAC addresses that several devices can share are left out (Test-MiraIdentityMacAddress).

        A hostile device can list 100 000 of each, so the sets are limited, and comparing them stays
        fast. The function keeps the first 256 MAC addresses in sorted order: a device gives the same
        ones on each of its addresses, and one is enough to recognize it. A device that lists more
        than 4096 addresses of its own gets empty sets, so it is not compared at all.

    .PARAMETER Varbind
        What the device returned so far.

    .PARAMETER Oid
        The OIDs by name: those of the vendor profile of the device.

    .EXAMPLE
        $identity = Get-MiraSnmpIdentity -Varbind $varbinds -Oid $vendorProfile.Oids

        Returns the identity of a device after the identity step of Get-MiraSnmpWalkRoot.

    .EXAMPLE
        (Get-MiraSnmpIdentity -Varbind $varbinds -Oid $vendorProfile.Oids).IpAddresses.Contains('198.18.1.11')

        Tells whether the device lists 198.18.1.11 as its own address.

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

    [int] $maximumMacAddresses = 256
    [int] $maximumIpAddresses = 4096

    [string] $addressPrefix = "$($Oid['ipAdEntAddr'])."
    [string] $macPrefix = "$($Oid['ifPhysAddress'])."
    [string] $baseOid = $Oid['dot1dBaseBridgeAddress']
    [string] $subtypeOid = $Oid['lldpLocChassisIdSubtype']
    [string] $chassisOid = $Oid['lldpLocChassisId']

    $ipAddresses = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $candidates = [System.Collections.Generic.List[string]]::new()
    [string] $chassisSubtype = ''
    [string] $chassisHex = ''
    foreach ($item in $Varbind) {
        [string] $name = $item.Oid
        if ($name.StartsWith($addressPrefix, [System.StringComparison]::Ordinal)) {
            $null = $ipAddresses.Add($item.Text)
        } elseif ($name.StartsWith($macPrefix, [System.StringComparison]::Ordinal) -or $name -ceq $baseOid) {
            $candidates.Add($item.Hex)
        } elseif ($name -ceq $subtypeOid) {
            $chassisSubtype = $item.Text
        } elseif ($name -ceq $chassisOid) {
            $chassisHex = $item.Hex
        }
    }
    # Subtype 4 is a MAC address. Any other chassis id is a name or an address, which proves nothing.
    if ($chassisSubtype -ceq '4') {
        $candidates.Add($chassisHex)
    }

    $macAddresses = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    if ($ipAddresses.Count -gt $maximumIpAddresses) {
        $ipAddresses.Clear()
        $candidates.Clear()
    }
    $sorted = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($hex in $candidates) {
        # Six bytes. An interface without a MAC address has none, and InfiniBand has 20.
        if ($hex.Length -eq 12) {
            $null = $sorted.Add($hex.ToLowerInvariant())
        }
    }
    foreach ($mac in $sorted) {
        if ($macAddresses.Count -eq $maximumMacAddresses) {
            break
        }
        if (Test-MiraIdentityMacAddress -Value $mac) {
            $null = $macAddresses.Add($mac)
        }
    }

    [pscustomobject]@{
        IpAddresses  = $ipAddresses
        MacAddresses = $macAddresses
    }
}
