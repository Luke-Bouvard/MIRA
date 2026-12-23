function ConvertFrom-MiraLldpLocalSystem {
    <#
    .SYNOPSIS
        Reads what a device tells about itself through LLDP: chassis id, name and capabilities.

    .DESCRIPTION
        A pure parser of the SNMP provider (plan sections 5.3 and 5.6). Returns one object with:
        * ChassisIdSubtype and ChassisId: lldpLocChassisIdSubtype and lldpLocChassisId, read by
          ConvertFrom-MiraLldpId. The chassis id is the strongest identifier of a device (plan section
          5.4), which also needs the subtype: without one the id cannot be compared;
        * Name: lldpLocSysName, for a device without a sysName;
        * Capabilities: the names of lldpLocSysCapEnabled (ConvertFrom-MiraLldpCapability);
        * DecodeErrors: one entry per object whose value cannot be read (Add-MiraSnmpDecodeError).

        A value that the device did not give, or that cannot be read, is $null, and Capabilities is
        then empty.

        ConvertFrom-MiraLldpRemoteTable reads the table of local ports, because only ports with a
        neighbor matter.

    .PARAMETER Varbind
        The varbinds of one device. Those of other objects are ignored.

    .PARAMETER Oid
        The OIDs by name: the oids section of Data/vendors/generic.json.

    .EXAMPLE
        $local = ConvertFrom-MiraLldpLocalSystem -Varbind $result.Varbinds -Oid $oids
        $local.ChassisId

        Returns the chassis id, such as 00005e005300.

    .EXAMPLE
        (ConvertFrom-MiraLldpLocalSystem -Varbind @() -Oid $oids).Capabilities.Count

        Returns 0: the device has no LLDP.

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

    [string[]] $columns = @('lldpLocChassisIdSubtype', 'lldpLocChassisId', 'lldpLocSysName', 'lldpLocSysCapEnabled')
    [System.Collections.Generic.Dictionary[string, hashtable]] $table = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $columns
    # Every object here is a scalar, so all values are in the row with the empty index.
    [hashtable] $values = $table.ContainsKey('') ? $table[''] : @{}
    [System.Collections.Specialized.OrderedDictionary] $decodeErrors = [ordered]@{}

    [hashtable] $chassisParameters = @{
        Kind           = 'Chassis'
        IdVarbind      = $values['lldpLocChassisId']
        IdColumn       = 'lldpLocChassisId'
        SubtypeVarbind = $values['lldpLocChassisIdSubtype']
        SubtypeColumn  = 'lldpLocChassisIdSubtype'
        DecodeError    = $decodeErrors
    }
    [pscustomobject] $chassis = ConvertFrom-MiraLldpId @chassisParameters
    [string[]] $capabilities = @(
        ConvertFrom-MiraLldpCapability -Varbind $values['lldpLocSysCapEnabled'] -Column 'lldpLocSysCapEnabled' -DecodeError $decodeErrors
    )

    [pscustomobject]@{
        ChassisIdSubtype = $chassis.Subtype
        ChassisId        = $chassis.Id
        Name             = ConvertFrom-MiraSnmpText -Varbind $values['lldpLocSysName']
        Capabilities     = $capabilities
        DecodeErrors     = [object[]]@($decodeErrors.Values)
    }
}
