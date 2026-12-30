function ConvertTo-MiraDiffValue {
    <#
    .SYNOPSIS
        Gives the values of a device that the comparison of two scans looks at.

    .DESCRIPTION
        Returns a table with one entry per name that Diff.Properties can hold (plan section 5.8). Lists
        are always arrays. MacAddresses is without the locally administered addresses, because a device
        can choose a new one at any time. Interfaces holds the names of the interfaces.

    .PARAMETER Device
        The device.

    .PARAMETER Neighbor
        The ids of the devices and subnets that it has a link with.

    .EXAMPLE
        ConvertTo-MiraDiffValue -Device $device -Neighbor 'mac:00a0c9000002'

        Returns the values of a device with one neighbor.

    .EXAMPLE
        (ConvertTo-MiraDiffValue -Device $device).SnmpReachable

        Returns $true when the device answered SNMP.

    .OUTPUTS
        System.Collections.Hashtable
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Device')]
        [pscustomobject] $Device,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]] $Neighbor = @()
    )

    $interfaces = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($item in $Device.Interfaces) {
        if ($item.Name) {
            $null = $interfaces.Add($item.Name)
        }
    }
    @{
        Name          = $Device.Name
        Model         = $Device.Model
        Description   = $Device.Description
        SerialNumber  = $Device.SerialNumber
        IpAddresses   = [string[]]@($Device.IpAddresses)
        # The second lowest bit of the first byte marks a locally administered address.
        MacAddresses  = [string[]]@(foreach ($mac in $Device.MacAddresses) { if (-not ([System.Convert]::ToByte($mac.Substring(0, 2), 16) -band 2)) { $mac } })
        Interfaces    = [string[]]@($interfaces)
        Level         = $Device.Level
        Neighbors     = [string[]]@($Neighbor)
        SnmpReachable = $Device.Reachability.Snmp
    }
}
