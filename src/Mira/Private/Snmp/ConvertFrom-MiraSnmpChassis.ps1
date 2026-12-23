function ConvertFrom-MiraSnmpChassis {
    <#
    .SYNOPSIS
        Reads the model and serial number of the chassis from ENTITY-MIB.

    .DESCRIPTION
        A pure parser of the SNMP provider (plan sections 5.3 and 5.6). Returns one object with Model,
        SerialNumber and DecodeErrors.

        A switch stack can list several chassis (entPhysicalClass 3). The one with the lowest
        entPhysicalIndex that has a model or a serial number counts, and both values come from it, so
        they always belong together (decision 2026-12-23). Without such a chassis both are $null.

        A model or serial number that is empty, only spaces or only FF bytes counts as missing: that
        is what a device sends for a memory chip that was never filled. Spaces at the end are removed,
        because some devices fill the value up to a fixed length.

    .PARAMETER Varbind
        The varbinds of one device. Those of other objects are ignored.

    .PARAMETER Oid
        The OIDs by name: the oids section of Data/vendors/generic.json.

    .EXAMPLE
        $chassis = ConvertFrom-MiraSnmpChassis -Varbind $result.Varbinds -Oid $oids
        $chassis.SerialNumber

        Returns the serial number of the device.

    .EXAMPLE
        (ConvertFrom-MiraSnmpChassis -Varbind @() -Oid $oids).Model

        Returns $null: the device has no ENTITY-MIB. The vendor profile can still find a model.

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

    [string[]] $columns = @('entPhysicalClass', 'entPhysicalSerialNum', 'entPhysicalModelName')
    [System.Collections.Generic.Dictionary[string, hashtable]] $table = ConvertTo-MiraSnmpTable -Varbind $Varbind -Oid $Oid -Column $columns
    [System.Collections.Specialized.OrderedDictionary] $decodeErrors = [ordered]@{}

    # chassis(3) of PhysicalClass (RFC 6933).
    [int] $chassisClass = 3
    $chassis = [System.Collections.Generic.SortedDictionary[int, hashtable]]::new()
    [int] $entityIndex = 0
    foreach ($index in $table.Keys) {
        if (-not [int]::TryParse($index, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$entityIndex)) {
            Add-MiraSnmpDecodeError -DecodeError $decodeErrors -Column 'entPhysicalIndex' -Value $index
            continue
        }
        [hashtable] $classParameters = @{
            Varbind     = $table[$index]['entPhysicalClass']
            Column      = 'entPhysicalClass'
            Minimum     = 1
            Maximum     = [int]::MaxValue
            DecodeError = $decodeErrors
        }
        if ((ConvertFrom-MiraSnmpNumber @classParameters) -eq $chassisClass) {
            $chassis[$entityIndex] = $table[$index]
        }
    }

    [scriptblock] $readFilled = {
        param([object] $Varbind)
        # Untyped: $null means that the chassis has no value here.
        $text = ConvertFrom-MiraSnmpText -Varbind $Varbind
        if ([string]::IsNullOrWhiteSpace($text) -or $Varbind.Hex -cmatch '\A(?:FF)+(?:00)*\z') {
            return $null
        }
        $text = $text.TrimEnd([char]' ', [char]0)
        $text ? $text : $null
    }

    # Untyped: $null means that the device gave no model and no serial number.
    $model = $null
    # Untyped: the same.
    $serialNumber = $null
    foreach ($row in $chassis.Values) {
        $model = & $readFilled -Varbind $row['entPhysicalModelName']
        $serialNumber = & $readFilled -Varbind $row['entPhysicalSerialNum']
        if ($null -ne $model -or $null -ne $serialNumber) {
            break
        }
    }

    [pscustomobject]@{
        Model        = $model
        SerialNumber = $serialNumber
        DecodeErrors = [object[]]@($decodeErrors.Values)
    }
}
