function ConvertFrom-MiraLldpRemoteTable {
    <#
    .SYNOPSIS
        Reads the LLDP neighbors of a device, each with the local port that sees it.

    .DESCRIPTION
        A pure parser of the SNMP provider (plan sections 5.3 and 5.6). Returns one object with:
        * Neighbors: one object per neighbor, sorted by local port number and index, with
          LocalPortNum, LocalPortIdSubtype, LocalPortId, LocalPortDescription, ChassisIdSubtype,
          ChassisId, PortIdSubtype, PortId, PortDescription, SysName and SysCapEnabled. A value that
          the device did not give, or that cannot be read, is $null, and SysCapEnabled is then empty;
        * DecodeErrors: one entry per column with values that cannot be read (Add-MiraSnmpDecodeError).

        The index of lldpRemTable is timeMark.localPortNum.index. A row with another index is left out
        and counted under lldpRemIndex. Rows that differ only in the time mark are the same neighbor,
        seen at different times: each value comes from the newest row that has it, and an id and its
        subtype always come from the same row.

        The local port comes from lldpLocPortTable (decision 2026-12-23). LocalPortNum is a number of
        LLDP, not an ifIndex (plan section 5.5). The MIB allows 1 to 4096, but some devices use their
        ifIndex, so a higher number is kept. A number of 0 becomes $null with a decode error, and the
        neighbor stays. Local ports without a neighbor are not read.

        The function keeps a neighbor without a usable chassis id: the topology code decides what it
        does with it.

    .PARAMETER Varbind
        The varbinds of one device. Those of other objects are ignored.

    .PARAMETER Oid
        The OIDs by name: the oids section of Data/vendors/generic.json.

    .EXAMPLE
        (ConvertFrom-MiraLldpRemoteTable -Varbind $result.Varbinds -Oid $oids).Neighbors

        Returns the neighbors of the device.

    .EXAMPLE
        $parsed = ConvertFrom-MiraLldpRemoteTable -Varbind $result.Varbinds -Oid $oids
        Write-MiraSnmpDecodeError -Address $result.Address -DecodeError $parsed.DecodeErrors

        Logs the columns that the device filled with values MIRA cannot use.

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

    [string[]] $remoteColumns = @(
        'lldpRemChassisIdSubtype', 'lldpRemChassisId', 'lldpRemPortIdSubtype', 'lldpRemPortId', 'lldpRemPortDesc', 'lldpRemSysName', 'lldpRemSysCapEnabled'
    )
    [string[]] $localColumns = @('lldpLocPortIdSubtype', 'lldpLocPortId', 'lldpLocPortDesc')
    [System.Collections.Generic.Dictionary[string, hashtable]] $remoteTable = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $remoteColumns
    [System.Collections.Generic.Dictionary[string, hashtable]] $localTable = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $localColumns
    [System.Collections.Specialized.OrderedDictionary] $decodeErrors = [ordered]@{}

    [System.Globalization.NumberStyles] $digits = [System.Globalization.NumberStyles]::None
    [System.Globalization.CultureInfo] $culture = [System.Globalization.CultureInfo]::InvariantCulture
    # TimeMark is a TimeTicks value, so it needs 32 bits without a sign.
    [System.UInt32] $timeMark = 0
    [int] $portNumber = 0
    [int] $remoteIndex = 0
    [object[]] $rows = @(
        foreach ($index in $remoteTable.Keys) {
            [string[]] $parts = $index.Split('.')
            [bool] $isValid = $parts.Count -eq 3 -and [System.UInt32]::TryParse($parts[0], $digits, $culture, [ref]$timeMark)
            $isValid = $isValid -and [int]::TryParse($parts[1], $digits, $culture, [ref]$portNumber)
            $isValid = $isValid -and [int]::TryParse($parts[2], $digits, $culture, [ref]$remoteIndex)
            if ($isValid) {
                [pscustomobject]@{ TimeMark = $timeMark; PortNumber = $portNumber; RemoteIndex = $remoteIndex; Values = $remoteTable[$index] }
            } else {
                Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'lldpRemIndex' -Value $index
            }
        }
    )

    # The rows of one neighbor follow each other from old to new, so a newer value replaces an older one.
    # An id takes its subtype along, also when that is missing: with the subtype of an older row, the
    # six letters of a name would read as a MAC address.
    [hashtable] $subtypeOfId = @{ lldpRemChassisId = 'lldpRemChassisIdSubtype'; lldpRemPortId = 'lldpRemPortIdSubtype' }
    [System.Collections.Specialized.OrderedDictionary] $neighbors = [ordered]@{}
    foreach ($row in ($rows | Sort-Object -Property PortNumber, RemoteIndex, TimeMark)) {
        [string] $key = "$($row.PortNumber).$($row.RemoteIndex)"
        if (-not $neighbors.Contains($key)) {
            $neighbors[$key] = [pscustomobject]@{ PortNumber = $row.PortNumber; Values = @{} }
        }
        [hashtable] $joined = $neighbors[$key].Values
        foreach ($column in $row.Values.Keys) {
            if ($column -cnotin $subtypeOfId.Values) {
                $joined[$column] = $row.Values[$column]
            }
        }
        foreach ($idColumn in $subtypeOfId.Keys) {
            if ($row.Values.ContainsKey($idColumn) -or -not $joined.ContainsKey($idColumn)) {
                $joined[$subtypeOfId[$idColumn]] = $row.Values[$subtypeOfId[$idColumn]]
            }
        }
    }

    # A port can have several neighbors. It is read once, so that a bad value counts once.
    $localPorts = [System.Collections.Generic.Dictionary[int, object]]::new()
    [object[]] $result = @(
        foreach ($neighbor in $neighbors.Values) {
            [hashtable] $values = $neighbor.Values
            [int] $number = $neighbor.PortNumber
            if ($number -eq 0) {
                Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'lldpRemLocalPortNum' -Value '0'
            }
            if (-not $localPorts.ContainsKey($number)) {
                [hashtable] $local = ($number -ne 0 -and $localTable.ContainsKey("$number")) ? $localTable["$number"] : @{}
                [hashtable] $localParameters = @{
                    Kind           = 'Port'
                    IdVarbind      = $local['lldpLocPortId']
                    IdColumn       = 'lldpLocPortId'
                    SubtypeVarbind = $local['lldpLocPortIdSubtype']
                    SubtypeColumn  = 'lldpLocPortIdSubtype'
                    DecodeError    = $decodeErrors
                }
                $localPorts[$number] = [pscustomobject]@{
                    Port        = ConvertFrom-MiraLldpId @localParameters
                    Description = ConvertFrom-MiraSnmpText -Varbind $local['lldpLocPortDesc']
                }
            }
            [pscustomobject] $localPort = $localPorts[$number]

            [hashtable] $chassisParameters = @{
                Kind           = 'Chassis'
                IdVarbind      = $values['lldpRemChassisId']
                IdColumn       = 'lldpRemChassisId'
                SubtypeVarbind = $values['lldpRemChassisIdSubtype']
                SubtypeColumn  = 'lldpRemChassisIdSubtype'
                DecodeError    = $decodeErrors
            }
            [pscustomobject] $chassis = ConvertFrom-MiraLldpId @chassisParameters
            [hashtable] $portParameters = @{
                Kind           = 'Port'
                IdVarbind      = $values['lldpRemPortId']
                IdColumn       = 'lldpRemPortId'
                SubtypeVarbind = $values['lldpRemPortIdSubtype']
                SubtypeColumn  = 'lldpRemPortIdSubtype'
                DecodeError    = $decodeErrors
            }
            [pscustomobject] $port = ConvertFrom-MiraLldpId @portParameters
            [string[]] $capabilities = @(
                ConvertFrom-MiraLldpCapability -Varbind $values['lldpRemSysCapEnabled'] -Column 'lldpRemSysCapEnabled' -DecodeError $decodeErrors
            )

            [pscustomobject]@{
                LocalPortNum         = ($number -eq 0) ? $null : $number
                LocalPortIdSubtype   = $localPort.Port.Subtype
                LocalPortId          = $localPort.Port.Id
                LocalPortDescription = $localPort.Description
                ChassisIdSubtype     = $chassis.Subtype
                ChassisId            = $chassis.Id
                PortIdSubtype        = $port.Subtype
                PortId               = $port.Id
                PortDescription      = ConvertFrom-MiraSnmpText -Varbind $values['lldpRemPortDesc']
                SysName              = ConvertFrom-MiraSnmpText -Varbind $values['lldpRemSysName']
                SysCapEnabled        = $capabilities
            }
        }
    )

    [pscustomobject]@{
        Neighbors    = $result
        DecodeErrors = [object[]]@($decodeErrors.Values)
    }
}
