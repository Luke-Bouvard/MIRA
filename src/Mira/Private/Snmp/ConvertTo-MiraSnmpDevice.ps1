function ConvertTo-MiraSnmpDevice {
    <#
    .SYNOPSIS
        Builds the partial device of one SNMP agent from everything it answered.

    .DESCRIPTION
        Runs every SNMP parser on the varbinds and joins the results (plan sections 5.3, 5.4 and
        5.6). Returns one object with:
        * Device: the Mira.Device, with the source Snmp and the contacted address as PrimaryIp;
        * Neighbors: the hosts in scope from its ARP table (ConvertFrom-MiraRouterArp).

        Aliases are the identifiers that belong to this device alone: the LLDP chassis id, the bridge
        address, the MAC addresses of the interfaces and the addresses in scope. A shared address,
        such as that of a VRRP group, gives no alias. ChassisId and Interfaces still show it. A
        chassis id that is a network address must be a readable one, because MIRA cannot tell
        whether another one is shared.

        IpAddresses lists every real address of the device, also outside the scope: loopback,
        unspecified, multicast and broadcast addresses are left out. MIRA contacts none of them
        because of this list. MacAddresses lists the addresses that may identify the device.

        A device lists at most 4096 LLDP neighbors. The rest is left out and logged as
        SNMP_DATA_LIMIT_EXCEEDED, unless the device already has that code.

        The function also logs the values that cannot be read (SNMP_DECODE_ERROR) and the number of
        ARP entries outside the scope (TARGET_OUT_OF_SCOPE).

    .PARAMETER Address
        The address that MIRA contacted.

    .PARAMETER SnmpVersion
        The version of the credential that worked: V2c or V3. Empty when none did, and the device
        then counts as not reachable over SNMP.

    .PARAMETER Varbind
        Everything the device returned.

    .PARAMETER EventCode
        The event codes that the probe and the walks gave this device.

    .PARAMETER VendorProfile
        The profile of Select-MiraVendorProfile, or $null for a device that was not walked.

    .PARAMETER Scope
        The Mira.Scope of the scan.

    .PARAMETER IdentityOnly
        For a device that MIRA reads in full on another address: Varbind holds only the system group
        and the identity. The device then has no Interfaces, because only their MAC addresses are
        known, and Merge-MiraDevice takes them from the full result. MacAddresses lists them.

    .EXAMPLE
        $converted = ConvertTo-MiraSnmpDevice -Address '198.18.1.11' -SnmpVersion 'V2c' -Varbind $varbinds -EventCode @() -VendorProfile $vendorProfile -Scope $scope
        $converted.Device

        Returns the partial device.

    .EXAMPLE
        ConvertTo-MiraSnmpDevice -Address '198.18.1.11' -SnmpVersion '' -Varbind @() -EventCode 'SNMP_AUTH_FAILED' -VendorProfile $null -Scope $scope

        Builds the device of an SNMPv3 agent that refused every credential.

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
        [AllowEmptyString()]
        [string] $SnmpVersion,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Varbind,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $EventCode,

        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject] $VendorProfile,

        # [object]: Test-MiraTargetInScope answers $false for anything that is not a Mira.Scope.
        [Parameter(Mandatory)]
        [AllowNull()]
        [object] $Scope,

        [switch] $IdentityOnly
    )

    # Fixed, not a setting (plan section 5.6). Each neighbor repeats the text of its local port.
    [int] $maximumNeighbors = 4096

    [System.Collections.IDictionary] $oids = ($VendorProfile ?? (Select-MiraVendorProfile -SysObjectId $null)).Oids
    [hashtable] $source = @{ Varbind = $Varbind; Oid = $oids }
    [pscustomobject] $system = ConvertFrom-MiraSnmpSystem @source
    [pscustomobject] $lldp = ConvertFrom-MiraLldpLocalSystem @source
    [pscustomobject] $addresses = ConvertFrom-MiraSnmpIpAddress @source
    [pscustomobject] $chassis = ConvertFrom-MiraSnmpChassis @source
    [pscustomobject] $interfaces = ConvertFrom-MiraSnmpInterface @source
    [pscustomobject] $remote = ConvertFrom-MiraLldpRemoteTable @source
    [pscustomobject] $arp = ConvertFrom-MiraRouterArp @source -Scope $Scope

    $codes = [System.Collections.Generic.SortedSet[string]]::new([string[]]$EventCode, [System.StringComparer]::Ordinal)
    [object[]] $decodeErrors = @(foreach ($parsed in @($system, $lldp, $addresses, $chassis, $interfaces, $remote, $arp)) { $parsed.DecodeErrors })
    Write-MiraSnmpDecodeError -Address $Address -DecodeError $decodeErrors
    if ($decodeErrors.Count -gt 0) {
        $null = $codes.Add('SNMP_DECODE_ERROR')
    }
    Write-MiraSnmpOutOfScope -Address $Address -Count $arp.OutOfScopeCount

    [object[]] $neighbors = $remote.Neighbors
    if ($neighbors.Count -gt $maximumNeighbors) {
        if ($codes.Add('SNMP_DATA_LIMIT_EXCEEDED')) {
            [object[]] $limitArguments = @($Address, $maximumNeighbors, ($neighbors.Count - $maximumNeighbors))
            Write-MiraLog -EventCode 'SNMP_DATA_LIMIT_EXCEEDED' -Case 'LldpNeighbors' -ArgumentList $limitArguments -Target $Address -Provider 'Snmp'
        }
        $neighbors = $neighbors[0..($maximumNeighbors - 1)]
    }

    # Sorted by number, with the contacted address in it, also when the device does not list that.
    $ownAddresses = [System.Collections.Generic.SortedDictionary[long, string]]::new()
    $ownAddresses[(ConvertFrom-MiraIpAddress -Value $Address)] = $Address
    $subnets = [System.Collections.Generic.List[string]]::new()
    # Sets, because a hostile device can send 100 000 different values: comparing each one with all
    # the others, as Select-Object -Unique does, would hold up the scan for minutes.
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($entry in $addresses.Addresses) {
        if (Test-MiraIdentityIpAddress -Value $entry.IpAddress) {
            $ownAddresses[(ConvertFrom-MiraIpAddress -Value $entry.IpAddress)] = $entry.IpAddress
            # Untyped: $null means that the netmask gives no subnet.
            $subnet = ConvertTo-MiraSubnet -Address $entry.IpAddress -Netmask $entry.Netmask
            if ($null -ne $subnet -and $seen.Add($subnet)) {
                $subnets.Add($subnet)
            }
        }
    }

    [string[]] $interfaceMacs = @(
        $interfaces.Interfaces | ForEach-Object -MemberName 'MacAddress' | Where-Object -FilterScript { Test-MiraIdentityMacAddress -Value $_ }
    )
    [string[]] $baseMac = @(if (Test-MiraIdentityMacAddress -Value $system.BaseMacAddress) { $system.BaseMacAddress })
    [string[]] $aliases = @(
        # The chassis id counts only with its subtype (plan section 5.4): 4 is a MAC address and 5 a
        # network address.
        if ($null -ne $lldp.ChassisId -and $null -ne $lldp.ChassisIdSubtype) {
            if ($lldp.ChassisIdSubtype -eq 4) {
                if (Test-MiraIdentityMacAddress -Value $lldp.ChassisId) { "mac:$($lldp.ChassisId)" }
            } elseif ($lldp.ChassisIdSubtype -ne 5 -or (Test-MiraIdentityIpAddress -Value $lldp.ChassisId)) {
                "chassis:$($lldp.ChassisIdSubtype):$($lldp.ChassisId)"
            }
        }
        foreach ($mac in $baseMac) { "basemac:$mac" }
        foreach ($mac in $interfaceMacs) { "mac:$mac" }
        foreach ($ownAddress in $ownAddresses.Values) {
            if (Test-MiraTargetInScope -Address $ownAddress -Scope $Scope) { "ip:$ownAddress" }
        }
    )
    $seen.Clear()
    $aliases = @(foreach ($alias in $aliases) { if ($seen.Add($alias)) { $alias } })
    [string[]] $capabilities = @(@($system.Capabilities) + @($lldp.Capabilities) | Sort-Object -Unique)

    [hashtable] $deviceParameters = @{
        Alias            = $aliases
        Source           = 'Snmp'
        Name             = $system.Name ? $system.Name : $lldp.Name
        PrimaryIp        = $Address
        IpAddress        = [string[]]@($ownAddresses.Values)
        Subnet           = $subnets.ToArray()
        MacAddress       = [string[]]@($baseMac + $interfaceMacs | Sort-Object -Unique)
        ChassisId        = $lldp.ChassisId
        ChassisIdSubtype = $lldp.ChassisIdSubtype
        SysObjectId      = $system.SysObjectId
        Description      = $system.Description
        Model            = Resolve-MiraDeviceModel -ChassisModel $chassis.Model -Description $system.Description -VendorProfile $VendorProfile
        SerialNumber     = $chassis.SerialNumber
        Location         = $system.Location
        Contact          = $system.Contact
        UptimeSeconds    = $system.UptimeSeconds
        Role             = Resolve-MiraDeviceRole -IpForwarding $system.IpForwarding -Capability $capabilities -HasServices $system.HasServices
        Capability       = $capabilities
        Interface        = $IdentityOnly ? @() : $interfaces.Interfaces
        LldpNeighbor     = $neighbors
        SnmpReachable    = [bool]$SnmpVersion
        SnmpVersion      = $SnmpVersion
        VendorProfile    = $VendorProfile ? $VendorProfile.Name : $null
    }
    $deviceParameters['EventCode'] = [string[]]@($codes)
    [pscustomobject]@{
        Device    = New-MiraDevice @deviceParameters
        Neighbors = $arp.Neighbors
    }
}
