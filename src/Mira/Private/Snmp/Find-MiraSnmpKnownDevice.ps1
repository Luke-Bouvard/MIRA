function Find-MiraSnmpKnownDevice {
    <#
    .SYNOPSIS
        Finds the device that an address belongs to among those that MIRA reads or has read.

    .DESCRIPTION
        A router answers SNMP on each of its addresses, and each time with all of its tables. This
        check lets Invoke-MiraSnmpDeviceWalk read such a device in full only once (plan section 5.6,
        decision 2026-12-23).

        Two addresses belong to one device when all of this is true:
        * the device at each address lists the other address as its own;
        * both list the same MAC address, and it is not one that several devices can share, such as
          that of a VRRP group.

        Both sides must agree, so a hostile device that claims the addresses and MAC addresses of a
        router cannot hide the router. Two firewalls that share addresses have different MAC
        addresses, so they stay two devices. When a device does not list its addresses, the function
        finds nothing, and MIRA reads the address in full.

        This only decides how much to read. Merge-MiraDevice decides which results are one device.

    .PARAMETER Address
        The address that MIRA contacted.

    .PARAMETER Identity
        What Get-MiraSnmpIdentity returned for that address.

    .PARAMETER KnownDevice
        The known devices, by the address that was read first. Each has an Address and an Identity.

    .EXAMPLE
        Find-MiraSnmpKnownDevice -Address '198.18.2.1' -Identity $identity -KnownDevice $known

        Returns the known device that also has the address 198.18.2.1, or nothing.

    .EXAMPLE
        $null -eq (Find-MiraSnmpKnownDevice -Address $address -Identity $identity -KnownDevice $known)

        Tells whether the device at the address is new.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Address,

        [Parameter(Mandatory)]
        [pscustomobject] $Identity,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.Dictionary[string, pscustomobject]] $KnownDevice
    )

    # By the addresses that this device lists, so the time does not grow with the number of devices.
    foreach ($ownAddress in $Identity.IpAddresses) {
        [pscustomobject] $known = $null
        if (-not $KnownDevice.TryGetValue($ownAddress, [ref]$known) -or -not $known.Identity.IpAddresses.Contains($Address)) {
            continue
        }
        foreach ($mac in $Identity.MacAddresses) {
            if ($known.Identity.MacAddresses.Contains($mac) -and (Test-MiraIdentityMacAddress -Value $mac)) {
                return $known
            }
        }
    }
}
