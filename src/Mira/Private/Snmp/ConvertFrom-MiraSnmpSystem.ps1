function ConvertFrom-MiraSnmpSystem {
    <#
    .SYNOPSIS
        Reads the values that a device has once: the system group, ipForwarding and the bridge address.

    .DESCRIPTION
        A pure parser of the SNMP provider (plan sections 5.3 and 5.6). Returns one object with:
        * Description, Contact, Name and Location: sysDescr, sysContact, sysName and sysLocation;
        * SysObjectId: sysObjectID;
        * UptimeSeconds: sysUpTime in whole seconds;
        * Capabilities: the layers of sysServices by the names that LLDP uses. Layer 1 is Repeater,
          layer 2 Bridge and layer 3 Router. The other layers give nothing (decision 2026-12-23);
        * IpForwarding: $true when ipForwarding is 1 (forwarding), $false when it is 2;
        * BaseMacAddress: dot1dBaseBridgeAddress as 12 lowercase hexadecimal characters;
        * DecodeErrors: one entry per object whose value cannot be read (Add-MiraSnmpDecodeError).

        A value that the device did not give, or that cannot be read, is $null.

    .PARAMETER Varbind
        The varbinds of one device. Those of other objects are ignored.

    .PARAMETER Oid
        The OIDs by name: the oids section of Data/vendors/generic.json.

    .EXAMPLE
        $system = ConvertFrom-MiraSnmpSystem -Varbind $result.Varbinds -Oid $oids
        $system.Name

        Returns the sysName of the device.

    .EXAMPLE
        (ConvertFrom-MiraSnmpSystem -Varbind $result.Varbinds -Oid $oids).Capabilities

        Returns Bridge and Router for a layer 3 switch that reports sysServices 6.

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

    [string[]] $columns = @(
        'sysDescr', 'sysObjectID', 'sysUpTime', 'sysContact', 'sysName', 'sysLocation', 'sysServices', 'ipForwarding', 'dot1dBaseBridgeAddress'
    )
    [System.Collections.Generic.Dictionary[string, hashtable]] $table = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $columns
    # Every object here is a scalar, so all values are in the row with the empty index.
    [hashtable] $values = $table.ContainsKey('') ? $table[''] : @{}
    [System.Collections.Specialized.OrderedDictionary] $decodeErrors = [ordered]@{}

    # Untyped: $null means that the device gave no usable sysObjectID.
    $sysObjectId = ConvertFrom-MiraSnmpText -Varbind $values['sysObjectID']
    if ($null -ne $sysObjectId -and ($values['sysObjectID'].Type -cne 'ObjectIdentifier' -or $sysObjectId -cnotmatch '\A[0-9]+(?:\.[0-9]+)+\z')) {
        Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'sysObjectID' -Value $sysObjectId
        $sysObjectId = $null
    }

    [hashtable] $upTimeRange = @{ Minimum = 0; Maximum = [System.UInt32]::MaxValue }
    [System.Nullable[long]] $upTime = ConvertFrom-MiraSnmpNumber -Varbind $values['sysUpTime'] -Column 'sysUpTime' @upTimeRange -DecodeError $decodeErrors

    [hashtable] $servicesRange = @{ Minimum = 0; Maximum = 127 }
    [System.Nullable[long]] $services = ConvertFrom-MiraSnmpNumber -Varbind $values['sysServices'] -Column 'sysServices' @servicesRange -DecodeError $decodeErrors
    # RFC 3418: layer L adds 2 to the power of L - 1.
    [string[]] $capabilities = @(
        if ($services -band 1) { 'Repeater' }
        if ($services -band 2) { 'Bridge' }
        if ($services -band 4) { 'Router' }
    )

    [hashtable] $forwardingRange = @{ Minimum = 1; Maximum = 2 }
    [System.Nullable[long]] $forwarding = ConvertFrom-MiraSnmpNumber -Varbind $values['ipForwarding'] -Column 'ipForwarding' @forwardingRange -DecodeError $decodeErrors

    # Untyped: $null means that the device has no bridge address.
    $baseMac = ConvertFrom-MiraSnmpMacAddress -Varbind $values['dot1dBaseBridgeAddress'] -Column 'dot1dBaseBridgeAddress' -DecodeError $decodeErrors

    [pscustomobject]@{
        Description    = ConvertFrom-MiraSnmpText -Varbind $values['sysDescr']
        SysObjectId    = $sysObjectId
        UptimeSeconds  = ($null -eq $upTime) ? $null : [long][math]::Floor($upTime / 100)
        Contact        = ConvertFrom-MiraSnmpText -Varbind $values['sysContact']
        Name           = ConvertFrom-MiraSnmpText -Varbind $values['sysName']
        Location       = ConvertFrom-MiraSnmpText -Varbind $values['sysLocation']
        Capabilities   = $capabilities
        IpForwarding   = ($null -eq $forwarding) ? $null : ($forwarding -eq 1)
        BaseMacAddress = $baseMac
        DecodeErrors   = [object[]]@($decodeErrors.Values)
    }
}
