function Resolve-MiraDeviceRole {
    <#
    .SYNOPSIS
        Chooses the role of a device that answered SNMP.

    .DESCRIPTION
        The first rule that fits gives the role (decision 2026-12-23):
        * Router: the device forwards IP packets and says that it is a router. A Linux host with
          containers forwards too, but does not call itself a router;
        * Switch: the device bridges, and is not an access point or a telephone, which bridge too;
        * Host: the device sent sysServices or LLDP capabilities, and is none of the above;
        * Unknown: the device says nothing about its layers.

    .PARAMETER IpForwarding
        The ipForwarding of the device: $true, $false or $null when it gave none.

    .PARAMETER Capability
        The capabilities from sysServices and LLDP together.

    .PARAMETER HasServices
        The device gave a usable sysServices.

    .EXAMPLE
        Resolve-MiraDeviceRole -IpForwarding $true -Capability 'Bridge', 'Router' -HasServices $true

        Returns Router.

    .EXAMPLE
        Resolve-MiraDeviceRole -IpForwarding $null -Capability @() -HasServices $false

        Returns Unknown.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [System.Nullable[bool]] $IpForwarding,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Capability,

        [Parameter(Mandatory)]
        [bool] $HasServices
    )

    if ($IpForwarding -and $Capability -ccontains 'Router') {
        return 'Router'
    }
    if ($Capability -ccontains 'Bridge' -and $Capability -cnotcontains 'WlanAccessPoint' -and $Capability -cnotcontains 'Telephone') {
        return 'Switch'
    }
    if ($HasServices -or $Capability.Count -gt 0) {
        return 'Host'
    }
    'Unknown'
}
