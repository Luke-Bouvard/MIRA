function Get-MiraSnmpWalkRoot {
    <#
    .SYNOPSIS
        Returns the OIDs to walk next on a device, or nothing when all is read.

    .DESCRIPTION
        The SNMP provider reads a device in steps, because what to read depends on what the device
        already said (plan section 5.6):
        1. the system group and ipForwarding, with the OIDs of generic.json;
        2. the identity: its addresses, MAC addresses, bridge address and LLDP chassis id, with the
           OIDs of its vendor profile. They tell whether MIRA already reads the device on another
           address (Find-MiraSnmpKnownDevice). The LLDP capabilities come along, so that each
           address of the device gets the same Role;
        3. every other object of the vendor profile, and its extra walks. The order is the most
           important first and the ARP table last, so a device that reaches a limit loses the least
           important data. Only a device that forwards has its ARP table read;
        4. the old ARP table (ipNetToMediaTable), when the new one (ipNetToPhysicalTable) has no
           IPv4 entry (decision 2026-12-23).

        An OID that an earlier walk covers is left out. A walk returns what comes after its root, so
        a scalar is walked from its OID without the closing .0.

    .PARAMETER Oid
        The OIDs by name: those of the vendor profile, which start as those of generic.json.

    .PARAMETER ExtraWalk
        The extra walks of the vendor profile.

    .PARAMETER Varbind
        What the device gave so far.

    .PARAMETER Walked
        The roots that are already walked.

    .EXAMPLE
        Get-MiraSnmpWalkRoot -Oid $vendorProfile.Oids -ExtraWalk @() -Varbind @() -Walked @()

        Returns 1.3.6.1.2.1.1 and 1.3.6.1.2.1.4.1.

    .EXAMPLE
        Get-MiraSnmpWalkRoot -Oid $vendorProfile.Oids -ExtraWalk $vendorProfile.ExtraWalks -Varbind $varbinds -Walked $walked

        Returns the next OIDs to walk.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Oid,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $ExtraWalk,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Varbind,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Walked
    )

    if ($Walked.Count -eq 0) {
        return '1.3.6.1.2.1.1', '1.3.6.1.2.1.4.1'
    }

    # A walk of an OID also reads everything below it.
    [scriptblock] $testCovered = {
        param([string] $Root, [string[]] $Earlier)
        foreach ($item in $Earlier) {
            if ("$Root.".StartsWith("$item.", [System.StringComparison]::Ordinal)) {
                return $true
            }
        }
        $false
    }

    [string[]] $identityNames = @(
        'dot1dBaseBridgeAddress', 'lldpLocChassisIdSubtype', 'lldpLocChassisId', 'lldpLocSysCapEnabled', 'ipAdEntAddr', 'ifPhysAddress'
    )
    [string[]] $identity = @(
        foreach ($name in $identityNames) {
            [string] $root = $Oid[$name] -creplace '\.0\z'
            if (-not (& $testCovered -Root $root -Earlier $Walked)) { $root }
        }
    )
    if ($identity.Count -gt 0) {
        return $identity
    }

    [string[]] $physical = @('ipNetToPhysicalPhysAddress', 'ipNetToPhysicalType', 'ipNetToPhysicalState')
    [string[]] $media = @('ipNetToMediaPhysAddress', 'ipNetToMediaNetAddress', 'ipNetToMediaType')
    # The most important objects first. A name that is not in a group is walked after these groups.
    [string[]] $groups = @('sys', 'ipForwarding', 'dot1d', 'lldpLocChassis', 'lldpLocSys', 'ipAdEnt', 'entPhysical', 'if', 'lldpLocPort', 'lldpRem')
    [string[]] $names = @($Oid.Keys | Sort-Object | Where-Object -FilterScript { $_ -cnotin $physical -and $_ -cnotin $media })
    [string[]] $wanted = @(
        foreach ($group in $groups) { $names | Where-Object -FilterScript { $_.StartsWith($group, [System.StringComparison]::Ordinal) } }
        $names
    ) | Select-Object -Unique

    # Untyped: $true, $false or $null, which a device gives when it has no ipForwarding.
    $forwards = (ConvertFrom-MiraSnmpSystem -Varbind $Varbind -Oid $Oid).IpForwarding
    [string[]] $roots = @(
        foreach ($name in $wanted) { $Oid[$name] -creplace '\.0\z' }
        $ExtraWalk
        if ($forwards) {
            foreach ($name in $physical) { $Oid[$name] }
            # The index is ifIndex, the address type (1 for IPv4), the length and the address.
            [string[]] $physicalRoots = @(foreach ($name in $physical) { $Oid[$name] })
            if (@($physicalRoots | Where-Object -FilterScript { & $testCovered -Root $_ -Earlier $Walked }).Count -gt 0) {
                [string] $pattern = '\A(?:{0})\.[0-9]+\.1\.4\.' -f (@($physicalRoots | ForEach-Object -Process { [regex]::Escape($_) }) -join '|')
                [bool] $hasIpv4Entry = $false
                # Stops at the first entry: a large router has tens of thousands.
                foreach ($item in $Varbind) {
                    if ($item.Oid -cmatch $pattern) {
                        $hasIpv4Entry = $true
                        break
                    }
                }
                if (-not $hasIpv4Entry) {
                    foreach ($name in $media) { $Oid[$name] }
                }
            }
        }
    )

    [System.Collections.Generic.List[string]] $covered = [System.Collections.Generic.List[string]]::new([string[]]$Walked)
    foreach ($root in $roots) {
        if (-not (& $testCovered -Root $root -Earlier $covered)) {
            $covered.Add($root)
            $root
        }
    }
}
