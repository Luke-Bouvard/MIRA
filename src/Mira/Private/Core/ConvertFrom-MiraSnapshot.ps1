function ConvertFrom-MiraSnapshot {
    <#
    .SYNOPSIS
        Gives a snapshot that was read from JSON its type names back.

    .DESCRIPTION
        JSON does not hold the type names of the objects (plan section 4.3). The function sets them on
        the snapshot, its devices, their interfaces and its links, so format views and parameters with
        a PSTypeName work as for new objects. It changes the given object and returns it.

        The snapshot must be valid: check it against the schema first.

    .PARAMETER InputObject
        The snapshot as ConvertFrom-Json returns it, with -DateKind String.

    .EXAMPLE
        ConvertFrom-MiraSnapshot -InputObject (ConvertFrom-Json -InputObject $json -DateKind String)

        Returns the Mira.Snapshot of a JSON text.

    .EXAMPLE
        (ConvertFrom-MiraSnapshot -InputObject $parsed).Devices | Format-Table

        Shows the devices with the table view of Mira.Device.

    .OUTPUTS
        Mira.Snapshot
    #>
    [CmdletBinding()]
    [OutputType('Mira.Snapshot')]
    param(
        [Parameter(Mandatory)]
        [pscustomobject] $InputObject
    )

    # PSTypeNames is the same list as PSObject.TypeNames, and much faster (docs/poc/05-json-scale.md).
    $InputObject.PSTypeNames.Insert(0, 'Mira.Snapshot')
    foreach ($device in $InputObject.Devices) {
        $device.PSTypeNames.Insert(0, 'Mira.Device')
        foreach ($interface in $device.Interfaces) {
            $interface.PSTypeNames.Insert(0, 'Mira.Interface')
        }
    }
    foreach ($link in $InputObject.Links) {
        $link.PSTypeNames.Insert(0, 'Mira.Link')
    }
    $InputObject
}
