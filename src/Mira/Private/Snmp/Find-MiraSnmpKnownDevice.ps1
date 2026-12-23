function Find-MiraSnmpKnownDevice {
    <#
    .SYNOPSIS
        Finds the device that an address belongs to among those that MIRA reads or has read.

    .DESCRIPTION
        A router answers SNMP on each of its addresses, and each time with all of its tables. This
        check lets Invoke-MiraSnmpDeviceWalk read such a device in full only once (plan section 5.6,
        decision 2026-12-23).

        Two addresses belong to one device when all of this is true:
        * the same credential worked on both;
        * the device at each address lists the other address as its own;
        * both list the same MAC address, and it is not one that several devices can share, such as
          that of a VRRP group.

        Two firewalls that share addresses have different MAC addresses, so they stay two devices.
        When a device does not list its addresses, the function finds nothing, and MIRA reads the
        address in full.

        A hostile device can copy the identity of a router. That hides the router only when the
        hostile device answers on one of the addresses of the router, because the router must list
        that address too. The rule about the credential protects SNMPv3: a device that answers any
        SNMPv2c community does not count as a router that was read over SNMPv3. When both are read
        over SNMPv2c nothing prevents it, because SNMPv2c proves nothing about who answers.

        This only decides how much to read. Merge-MiraDevice decides which results are one device.

    .PARAMETER Address
        The address that MIRA contacted.

    .PARAMETER SnmpCredential
        The credential that worked on that address. It must be the same object as that of the known
        device: two credentials can have the same name.

    .PARAMETER Identity
        What Get-MiraSnmpIdentity returned for that address.

    .PARAMETER KnownDevice
        The known devices, by the address that was read first. Each has an Address, a Credential and
        an Identity.

    .EXAMPLE
        Find-MiraSnmpKnownDevice -Address '198.18.2.1' -SnmpCredential $credential -Identity $identity -KnownDevice $known

        Returns the known device that also has the address 198.18.2.1, or nothing.

    .EXAMPLE
        $null -eq (Find-MiraSnmpKnownDevice -Address $address -SnmpCredential $credential -Identity $identity -KnownDevice $known)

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
        [PSTypeName('Mira.SnmpCredential')]
        [pscustomobject] $SnmpCredential,

        [Parameter(Mandatory)]
        [pscustomobject] $Identity,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.Dictionary[string, pscustomobject]] $KnownDevice
    )

    # By the addresses that this device lists, not by all known devices: a large network has thousands.
    foreach ($ownAddress in $Identity.IpAddresses) {
        [pscustomobject] $known = $null
        if (
            $KnownDevice.TryGetValue($ownAddress, [ref]$known) -and
            [object]::ReferenceEquals($known.Credential, $SnmpCredential) -and
            $known.Identity.IpAddresses.Contains($Address) -and
            $known.Identity.MacAddresses.Overlaps($Identity.MacAddresses)
        ) {
            return $known
        }
    }
}
