# The factory functions of plan sections 4.3 and 5.3. Every Mira.* object is made here, so every
# property always exists: strict mode 3.0 throws on a property that does not. An unknown value is
# $null, and an unknown list is an empty array.
#
# Two PowerShell traps shape the code below:
# * A [string] parameter turns $null into '', so empty text is stored as $null.
# * An if statement or a function that returns one item hands over the item, not an array (PoC 5).
#   Array parameters turn it back into an array, and [string[]]@(...) and [object[]]@(...) keep it
#   one. The foreach inside copies the items and drops $null and empty ones.

function New-MiraDevice {
    <#
    .SYNOPSIS
        Builds a Mira.Device object with every property of plan section 5.3.

    .DESCRIPTION
        Providers build partial devices with what they know, and Merge-MiraDevice builds the merged
        device. Values that are not given, $null or empty text are stored as $null, and lists that
        are not given as empty arrays.

        DisplayName is the name, or the primary IP when there is no name.

        The function does not sort, deduplicate or derive anything else: the identity code does
        that (plan section 5.4).

    .PARAMETER Alias
        The typed identifiers of the device: chassis:<subtype>:<value>, basemac:<mac>, mac:<mac> or
        ip:<address>. At least one.

    .PARAMETER Source
        What found the device: Icmp, Arp, Snmp, RouterArp or Lldp. At least one.

    .PARAMETER Id
        The stable identity key. Partial devices have none: Merge-MiraDevice chooses it.

    .PARAMETER Name
        The sysName, or the name an LLDP neighbor reports.

    .PARAMETER PrimaryIp
        The address that stands for the device.

    .PARAMETER IpAddress
        Every address of the device.

    .PARAMETER Subnet
        The IPv4 subnets on the interfaces of the device, such as 198.18.10.0/24.

    .PARAMETER MacAddress
        Every MAC address of the device, as 12 lowercase hexadecimal characters.

    .PARAMETER ChassisId
        The normalized LLDP chassis id.

    .PARAMETER ChassisIdSubtype
        The LLDP subtype of the chassis id, such as 4 for a MAC address.

    .PARAMETER SysObjectId
        The sysObjectID.

    .PARAMETER Description
        The sysDescr.

    .PARAMETER Model
        The model of the chassis.

    .PARAMETER SerialNumber
        The serial number of the chassis.

    .PARAMETER Location
        The sysLocation.

    .PARAMETER Contact
        The sysContact.

    .PARAMETER UptimeSeconds
        The sysUpTime in seconds.

    .PARAMETER Role
        Router, Switch, Host, Unmanaged or Unknown. The default is Unknown.

    .PARAMETER Capability
        The capabilities from sysServices and LLDP.

    .PARAMETER Interface
        The interfaces, as Mira.Interface objects.

    .PARAMETER LldpNeighbor
        The raw LLDP neighbor entries.

    .PARAMETER Level
        The topology level, 0 for the core.

    .PARAMETER LevelName
        Core, Distribution, Access or Endpoint.

    .PARAMETER IcmpReachable
        The device answered a ping.

    .PARAMETER SnmpReachable
        The device answered SNMP.

    .PARAMETER SnmpVersion
        The SNMP version that worked: V2c or V3.

    .PARAMETER RoundTripMs
        The round trip time of the ping in milliseconds.

    .PARAMETER VendorProfile
        The name of the vendor profile used.

    .PARAMETER EventCode
        The event codes that hit this device in this scan, for the Errors property.

    .PARAMETER LastSeen
        When the device was seen, in ISO 8601 UTC.

    .EXAMPLE
        New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' -PrimaryIp '198.18.10.5' -IpAddress '198.18.10.5' -IcmpReachable -RoundTripMs 2

        Builds the partial device of a host that answered a ping.

    .EXAMPLE
        New-MiraDevice -Alias 'ip:198.18.10.5', 'mac:00a0c9123456' -Source 'Arp' -IpAddress '198.18.10.5' -MacAddress '00a0c9123456'

        Builds the partial device of an ARP entry.

    .OUTPUTS
        Mira.Device
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.Device')]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A(?:chassis:[0-9]+:(?s:.+)|(?:base)?mac:[0-9a-f]{12}|ip:[0-9]{1,3}(?:\.[0-9]{1,3}){3})\z', Options = 'None', ErrorMessage = 'Alias "{0}" is not a typed alias such as ip:198.18.10.5 or mac:00a0c9123456.')]
        [string[]] $Alias,

        [Parameter(Mandatory)]
        [ValidateSet('Icmp', 'Arp', 'Snmp', 'RouterArp', 'Lldp', IgnoreCase = $false)]
        [string[]] $Source,

        [Parameter()]
        [string] $Id,

        [Parameter()]
        [string] $Name,

        [Parameter()]
        [ValidatePattern('\A(?:[0-9]{1,3}(?:\.[0-9]{1,3}){3})?\z', Options = 'None', ErrorMessage = 'PrimaryIp "{0}" is not an IPv4 address such as 198.18.10.5.')]
        [string] $PrimaryIp,

        [Parameter()]
        [string[]] $IpAddress,

        [Parameter()]
        [string[]] $Subnet,

        [Parameter()]
        [string[]] $MacAddress,

        [Parameter()]
        [string] $ChassisId,

        [Parameter()]
        [System.Nullable[int]] $ChassisIdSubtype,

        [Parameter()]
        [string] $SysObjectId,

        [Parameter()]
        [string] $Description,

        [Parameter()]
        [string] $Model,

        [Parameter()]
        [string] $SerialNumber,

        [Parameter()]
        [string] $Location,

        [Parameter()]
        [string] $Contact,

        [Parameter()]
        [System.Nullable[long]] $UptimeSeconds,

        [Parameter()]
        [ValidateSet('Router', 'Switch', 'Host', 'Unmanaged', 'Unknown', IgnoreCase = $false)]
        [string] $Role = 'Unknown',

        [Parameter()]
        [string[]] $Capability,

        [Parameter()]
        [PSTypeName('Mira.Interface')]
        [object[]] $Interface,

        [Parameter()]
        [object[]] $LldpNeighbor,

        [Parameter()]
        [System.Nullable[int]] $Level,

        [Parameter()]
        [ValidateSet('Core', 'Distribution', 'Access', 'Endpoint', '', IgnoreCase = $false)]
        [string] $LevelName,

        [Parameter()]
        [switch] $IcmpReachable,

        [Parameter()]
        [switch] $SnmpReachable,

        [Parameter()]
        [ValidateSet('V2c', 'V3', '', IgnoreCase = $false)]
        [string] $SnmpVersion,

        [Parameter()]
        [System.Nullable[int]] $RoundTripMs,

        [Parameter()]
        [string] $VendorProfile,

        [Parameter()]
        [string[]] $EventCode,

        [Parameter()]
        [ValidatePattern('\A(?:[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z)?\z', Options = 'None', ErrorMessage = 'LastSeen "{0}" is not an ISO 8601 UTC time such as 2026-11-24T10:15:00.0000000Z.')]
        [string] $LastSeen
    )

    # Not validation attributes: those refuse $null, and an empty list that an if statement hands
    # over is $null.
    foreach ($item in $IpAddress) {
        if ($item -and $item -cnotmatch '\A[0-9]{1,3}(?:\.[0-9]{1,3}){3}\z') {
            throw [System.Diagnostics.UnreachableException]::new("IpAddress '$item' is not an IPv4 address such as 198.18.10.5.")
        }
    }
    foreach ($item in $Subnet) {
        if ($item -and $item -cnotmatch '\A[0-9]{1,3}(?:\.[0-9]{1,3}){3}/(?:[0-9]|[12][0-9]|3[0-2])\z') {
            throw [System.Diagnostics.UnreachableException]::new("Subnet '$item' is not an IPv4 subnet such as 198.18.10.0/24.")
        }
    }
    foreach ($item in $MacAddress) {
        if ($item -and $item -cnotmatch '\A[0-9a-f]{12}\z') {
            throw [System.Diagnostics.UnreachableException]::new("MacAddress '$item' is not a normalized MAC address such as 00a0c9123456.")
        }
    }
    foreach ($item in $EventCode) {
        if ($item -and $item -cnotmatch '\A[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\z') {
            throw [System.Diagnostics.UnreachableException]::new("EventCode '$item' is not an event code in UPPER_SNAKE_CASE.")
        }
    }

    if ($null -ne $UptimeSeconds -and $UptimeSeconds -lt 0) {
        throw [System.Diagnostics.UnreachableException]::new("UptimeSeconds $UptimeSeconds is negative.")
    }
    if ($null -ne $RoundTripMs -and $RoundTripMs -lt 0) {
        throw [System.Diagnostics.UnreachableException]::new("RoundTripMs $RoundTripMs is negative.")
    }

    # Untyped: $null means there is no name, and [string] would turn it into empty text.
    $displayName = if ($Name) { $Name } elseif ($PrimaryIp) { $PrimaryIp } else { $null }
    [pscustomobject]@{
        PSTypeName       = 'Mira.Device'
        Id               = $Id ? $Id : $null
        Aliases          = [string[]]@($Alias)
        DisplayName      = $displayName
        Name             = $Name ? $Name : $null
        PrimaryIp        = $PrimaryIp ? $PrimaryIp : $null
        IpAddresses      = [string[]]@(foreach ($item in $IpAddress) { if ($item) { $item } })
        Subnets          = [string[]]@(foreach ($item in $Subnet) { if ($item) { $item } })
        MacAddresses     = [string[]]@(foreach ($item in $MacAddress) { if ($item) { $item } })
        ChassisId        = $ChassisId ? $ChassisId : $null
        ChassisIdSubtype = $ChassisIdSubtype
        SysObjectId      = $SysObjectId ? $SysObjectId : $null
        Description      = $Description ? $Description : $null
        Model            = $Model ? $Model : $null
        SerialNumber     = $SerialNumber ? $SerialNumber : $null
        Location         = $Location ? $Location : $null
        Contact          = $Contact ? $Contact : $null
        UptimeSeconds    = $UptimeSeconds
        Role             = $Role
        Capabilities     = [string[]]@(foreach ($item in $Capability) { if ($item) { $item } })
        Interfaces       = [object[]]@(foreach ($item in $Interface) { if ($null -ne $item) { $item } })
        LldpNeighbors    = [object[]]@(foreach ($item in $LldpNeighbor) { if ($null -ne $item) { $item } })
        Level            = $Level
        LevelName        = $LevelName ? $LevelName : $null
        Reachability     = [pscustomobject]@{
            Icmp        = [bool]$IcmpReachable
            Snmp        = [bool]$SnmpReachable
            SnmpVersion = $SnmpVersion ? $SnmpVersion : $null
            RoundTripMs = $RoundTripMs
        }
        VendorProfile    = $VendorProfile ? $VendorProfile : $null
        Sources          = [string[]]@($Source)
        Errors           = [string[]]@(foreach ($item in $EventCode) { if ($item) { $item } })
        LastSeen         = $LastSeen ? $LastSeen : $null
    }
}

function New-MiraInterface {
    <#
    .SYNOPSIS
        Builds a Mira.Interface object with every property of plan section 5.3.

    .DESCRIPTION
        Values that are not given, $null or empty text are stored as $null.

    .PARAMETER IfIndex
        The ifIndex.

    .PARAMETER Name
        The ifName.

    .PARAMETER Description
        The ifDescr.

    .PARAMETER Alias
        The ifAlias.

    .PARAMETER Type
        The ifType number, such as 6 for Ethernet. A number and not a name, because IANA keeps adding
        types. An unfamiliar number is stored as it is.

    .PARAMETER MacAddress
        The MAC address, as 12 lowercase hexadecimal characters.

    .PARAMETER SpeedMbps
        The ifHighSpeed.

    .PARAMETER AdminStatus
        The name of the ifAdminStatus: Up, Down or Testing.

    .PARAMETER OperStatus
        The name of the ifOperStatus: Up, Down, Testing, Unknown, Dormant, NotPresent or
        LowerLayerDown.

    .EXAMPLE
        New-MiraInterface -IfIndex 3 -Name 'Gi1/0/3' -Type 6 -SpeedMbps 1000 -AdminStatus 'Up' -OperStatus 'Down'

        Builds an Ethernet port that is enabled and has no link.

    .EXAMPLE
        New-MiraInterface -IfIndex 1

        Builds an interface of which only the index is known.

    .OUTPUTS
        Mira.Interface
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.Interface')]
    param(
        [Parameter(Mandatory)]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $IfIndex,

        [Parameter()]
        [string] $Name,

        [Parameter()]
        [string] $Description,

        [Parameter()]
        [string] $Alias,

        [Parameter()]
        [System.Nullable[int]] $Type,

        [Parameter()]
        [ValidatePattern('\A(?:[0-9a-f]{12})?\z', Options = 'None', ErrorMessage = 'MacAddress "{0}" is not a normalized MAC address such as 00a0c9123456.')]
        [string] $MacAddress,

        [Parameter()]
        [System.Nullable[long]] $SpeedMbps,

        [Parameter()]
        [ValidateSet('Up', 'Down', 'Testing', '', IgnoreCase = $false)]
        [string] $AdminStatus,

        [Parameter()]
        [ValidateSet('Up', 'Down', 'Testing', 'Unknown', 'Dormant', 'NotPresent', 'LowerLayerDown', '', IgnoreCase = $false)]
        [string] $OperStatus
    )

    # Not ValidateRange: it refuses an explicit $null, which means unknown.
    if ($null -ne $Type -and $Type -lt 1) {
        throw [System.Diagnostics.UnreachableException]::new("Type $Type is below 1, so it is no ifType.")
    }
    if ($null -ne $SpeedMbps -and $SpeedMbps -lt 0) {
        throw [System.Diagnostics.UnreachableException]::new("SpeedMbps $SpeedMbps is negative.")
    }

    [pscustomobject]@{
        PSTypeName  = 'Mira.Interface'
        IfIndex     = $IfIndex
        Name        = $Name ? $Name : $null
        Description = $Description ? $Description : $null
        Alias       = $Alias ? $Alias : $null
        Type        = $Type
        MacAddress  = $MacAddress ? $MacAddress : $null
        SpeedMbps   = $SpeedMbps
        AdminStatus = $AdminStatus ? $AdminStatus : $null
        OperStatus  = $OperStatus ? $OperStatus : $null
    }
}

function New-MiraLink {
    <#
    .SYNOPSIS
        Builds a Mira.Link object with every property of plan section 5.3.

    .DESCRIPTION
        The function does not order the two ends or derive the id: New-MiraTopology does that (plan
        section 5.5). A port that is not given or empty is stored as $null.

    .PARAMETER Id
        The link key.

    .PARAMETER SourceId
        The id of the device at one end.

    .PARAMETER SourcePort
        The port at that end.

    .PARAMETER TargetId
        The id of the device or subnet at the other end.

    .PARAMETER TargetPort
        The port at the other end.

    .PARAMETER Kind
        Lldp for a link between two devices, Subnet for a link to a subnet node.

    .PARAMETER Discovered
        What the link was learned from.

    .EXAMPLE
        New-MiraLink -Id $key -SourceId $core.Id -SourcePort 'Gi1/0/1' -TargetId $access.Id -TargetPort 'Te1/1/1' -Kind 'Lldp' -Discovered 'Lldp'

        Builds the link between two switches.

    .EXAMPLE
        New-MiraLink -Id $key -SourceId $router.Id -TargetId 'subnet:198.18.10.0/24' -Kind 'Subnet'

        Builds the link between a router and a subnet it owns.

    .OUTPUTS
        Mira.Link
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.Link')]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Id,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $SourceId,

        [Parameter()]
        [string] $SourcePort,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $TargetId,

        [Parameter()]
        [string] $TargetPort,

        [Parameter(Mandatory)]
        [ValidateSet('Lldp', 'Subnet', IgnoreCase = $false)]
        [string] $Kind,

        [Parameter()]
        [string] $Discovered
    )

    [pscustomobject]@{
        PSTypeName = 'Mira.Link'
        Id         = $Id
        SourceId   = $SourceId
        SourcePort = $SourcePort ? $SourcePort : $null
        TargetId   = $TargetId
        TargetPort = $TargetPort ? $TargetPort : $null
        Kind       = $Kind
        Discovered = $Discovered ? $Discovered : $null
    }
}

function New-MiraScanContext {
    <#
    .SYNOPSIS
        Builds the Mira.ScanContext object that a scan passes to every provider.

    .DESCRIPTION
        The context holds what providers need (plan section 5.6): ScanId, Config, Credentials,
        LogQueue and Scope. The function only builds the object: the scan makes the id with
        New-MiraScanId and opens the log with Open-MiraLog (decision 2026-12-19).

        The context lives in memory for one scan. It is never written to a file, because it holds
        the credentials.

    .PARAMETER ScanId
        The id of the scan, such as 20261124T101500Z-1a2b3c4d.

    .PARAMETER Config
        The effective configuration from Get-MiraConfiguration.

    .PARAMETER LogQueue
        The queue that Open-MiraLog returned. Providers put it in every work item.

    .PARAMETER SnmpCredential
        The Mira.SnmpCredential objects, in the order of the user. The SNMP provider tries SNMPv3
        before SNMPv2c. Without them the scan has no SNMP.

    .PARAMETER Scope
        The resolved scope for Test-MiraTargetInScope. The scan resolves it after it builds the
        context, so it usually sets the Scope property later. Until then it is $null.

    .EXAMPLE
        $context = New-MiraScanContext -ScanId $scanId -Config $config -LogQueue $queue -SnmpCredential $SnmpCredential

        Builds the context of a scan with SNMP. The scan sets $context.Scope once it is resolved.

    .EXAMPLE
        New-MiraScanContext -ScanId '20261124T101500Z-1a2b3c4d' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())

        Builds a context without credentials, for example for a provider test.

    .OUTPUTS
        Mira.ScanContext
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.ScanContext')]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId,

        [Parameter(Mandatory)]
        [hashtable] $Config,

        # A new queue is empty, and a mandatory parameter refuses an empty collection without this.
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Concurrent.ConcurrentQueue[hashtable]] $LogQueue,

        [Parameter()]
        [PSTypeName('Mira.SnmpCredential')]
        [pscustomobject[]] $SnmpCredential,

        [Parameter()]
        [object] $Scope
    )

    [pscustomobject]@{
        PSTypeName  = 'Mira.ScanContext'
        ScanId      = $ScanId
        Config      = $Config
        Credentials = [object[]]@(foreach ($item in $SnmpCredential) { if ($null -ne $item) { $item } })
        LogQueue    = $LogQueue
        Scope       = $Scope
    }
}

function New-MiraScope {
    <#
    .SYNOPSIS
        Builds the Mira.Scope object: the addresses that a scan may contact.

    .DESCRIPTION
        Only Resolve-MiraScope calls it: it checks the subnets, applies the exclusions and enforces
        the size limit (plan section 5.12). Test-MiraTargetInScope relies on ranges that are sorted
        and do not overlap.

    .PARAMETER Subnet
        The subnets as the user gave them.

    .PARAMETER Exclude
        The exclusions as the user gave them.

    .PARAMETER Range
        Objects with First and Last, the numbers of the first and last address, sorted and without
        overlap. May be empty.

    .PARAMETER AddressCount
        The number of addresses in the ranges.

    .EXAMPLE
        New-MiraScope -Subnet '198.18.1.5' -Exclude @() -Range ([pscustomobject]@{ First = 3323068677; Last = 3323068677 }) -AddressCount 1

        Builds a scope of one address.

    .EXAMPLE
        New-MiraScope -Subnet $Subnet -Exclude $Exclude -Range $ranges.ToArray() -AddressCount $addressCount

        Builds the scope at the end of Resolve-MiraScope.

    .OUTPUTS
        Mira.Scope
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.Scope')]
    param(
        [Parameter(Mandatory)]
        [string[]] $Subnet,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Exclude,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [pscustomobject[]] $Range,

        [Parameter(Mandatory)]
        [ValidateRange(0, 4294967296)]
        [long] $AddressCount
    )

    [pscustomobject]@{
        PSTypeName   = 'Mira.Scope'
        Subnets      = [string[]]@($Subnet)
        Exclude      = [string[]]@($Exclude)
        Ranges       = [object[]]@($Range)
        AddressCount = $AddressCount
    }
}

function New-MiraTarget {
    <#
    .SYNOPSIS
        Builds Mira.Target objects: an address that a provider may contact, and how it was found.

    .DESCRIPTION
        Providers take their input as Mira.Target objects (plan section 5.6). Source tells how the
        address was found: Scope for an address listed from the subnets of the scan
        (Get-MiraScopeAddress), Icmp for an address that answered a ping, Arp for an entry of the
        local neighbor table and RouterArp for an entry of the ARP table of a router (decision
        2026-12-21).

        The function builds one target per address, in the given order. It does not check the
        scope: every provider does that with Test-MiraTargetInScope before it contacts an address
        (plan section 5.12).

    .PARAMETER Address
        One or more IPv4 addresses as text, such as 198.18.10.5: four numbers from 0 to 255,
        without leading zeros.

    .PARAMETER Source
        Scope, Icmp, Arp or RouterArp.

    .EXAMPLE
        New-MiraTarget -Address @(Get-MiraScopeAddress -Scope $context.Scope) -Source 'Scope'

        Builds the targets of the ICMP sweep from the resolved scope.

    .EXAMPLE
        New-MiraTarget -Address '198.18.10.5' -Source 'Arp'

        Builds the target of an address that the local ARP table knows.

    .OUTPUTS
        Mira.Target
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.Target')]
    param(
        [Parameter(Mandatory)]
        # The rule of ConvertFrom-MiraIpAddress: four numbers from 0 to 255 without leading zeros.
        [ValidatePattern('\A(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3}\z', Options = 'None', ErrorMessage = 'Address "{0}" is not an IPv4 address such as 198.18.10.5.')]
        [string[]] $Address,

        [Parameter(Mandatory)]
        [ValidateSet('Scope', 'Icmp', 'Arp', 'RouterArp', IgnoreCase = $false)]
        [string] $Source
    )

    foreach ($item in $Address) {
        [pscustomobject]@{
            PSTypeName = 'Mira.Target'
            Address    = $item
            Source     = $Source
        }
    }
}

function New-MiraSnapshot {
    <#
    .SYNOPSIS
        Builds a Mira.Snapshot object: everything that MIRA stores of one scan.

    .DESCRIPTION
        The object has the shape of Data/schema/snapshot.v1.schema.json (plan section 5.7), with the
        properties in the order of the JSON file. A storage backend saves it as it is.

        The function counts the devices for the Summary itself: DevicesFound without the unmanaged
        neighbors, UnmanagedNeighbors, and SnmpDevices, the devices that answered SNMP. It does not
        sort: the caller passes sorted devices and links, so the same scan gives the same snapshot.

        A snapshot never holds a credential, only the names of those that were used.

    .PARAMETER ScanId
        The id of the scan, such as 20261124T101500Z-1a2b3c4d.

    .PARAMETER MiraVersion
        The version of MIRA. The default is the version of this module.

    .PARAMETER StartedAt
        The start of the scan, in ISO 8601 UTC.

    .PARAMETER FinishedAt
        The time of the save, in ISO 8601 UTC.

    .PARAMETER Scope
        The Mira.Scope of the scan. It gives the subnets, the exclusions and the number of addresses.

    .PARAMETER SnmpEnabled
        The scan used SNMP.

    .PARAMETER SnmpCredential
        The Mira.SnmpCredential objects of the scan. Only their names go into the snapshot.

    .PARAMETER WarningCount
        The number of warnings up to the save. Later ones are only in the log.

    .PARAMETER ErrorCount
        The number of errors up to the save.

    .PARAMETER TopologyMode
        Hierarchical when the devices have levels, Free when they have none.

    .PARAMETER Device
        The merged devices, sorted by id.

    .PARAMETER Link
        The links, sorted by id.

    .EXAMPLE
        New-MiraSnapshot @scan -Scope $context.Scope -SnmpEnabled -SnmpCredential $context.Credentials -Device $devices -Link $links

        Builds the snapshot of a scan with SNMP. The table $scan holds the id, the times, the counts
        and the topology mode.

    .EXAMPLE
        New-MiraSnapshot @scan -Scope $context.Scope

        Builds the snapshot of a scan without SNMP that found nothing.

    .OUTPUTS
        Mira.Snapshot
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.Snapshot')]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId,

        [Parameter()]
        [ValidatePattern('\A[0-9]+(?:\.[0-9]+){1,3}\z', Options = 'None', ErrorMessage = 'MiraVersion "{0}" is not a version such as 1.0.0.')]
        [string] $MiraVersion = $ExecutionContext.SessionState.Module.Version.ToString(),

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z', Options = 'None', ErrorMessage = 'StartedAt "{0}" is not an ISO 8601 UTC time such as 2026-11-24T10:15:00.0000000Z.')]
        [string] $StartedAt,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z', Options = 'None', ErrorMessage = 'FinishedAt "{0}" is not an ISO 8601 UTC time such as 2026-11-24T10:15:00.0000000Z.')]
        [string] $FinishedAt,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.Scope')]
        [pscustomobject] $Scope,

        [Parameter()]
        [switch] $SnmpEnabled,

        [Parameter()]
        [PSTypeName('Mira.SnmpCredential')]
        [pscustomobject[]] $SnmpCredential,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $WarningCount,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $ErrorCount,

        [Parameter(Mandatory)]
        [ValidateSet('Hierarchical', 'Free', IgnoreCase = $false)]
        [string] $TopologyMode,

        [Parameter()]
        [PSTypeName('Mira.Device')]
        [object[]] $Device,

        [Parameter()]
        [PSTypeName('Mira.Link')]
        [object[]] $Link
    )

    [int] $deviceCount = 0
    [int] $unmanagedCount = 0
    [int] $snmpCount = 0
    [object[]] $devices = @(
        foreach ($item in $Device) {
            if ($null -eq $item) { continue }
            if ($item.Role -ceq 'Unmanaged') { $unmanagedCount++ } else { $deviceCount++ }
            if ($item.Reachability.Snmp) { $snmpCount++ }
            $item
        }
    )

    [pscustomobject]@{
        PSTypeName    = 'Mira.Snapshot'
        SchemaVersion = 1
        ScanId        = $ScanId
        MiraVersion   = $MiraVersion
        StartedAt     = $StartedAt
        FinishedAt    = $FinishedAt
        Parameters    = [pscustomobject]@{
            Subnets         = [string[]]@($Scope.Subnets)
            Exclude         = [string[]]@($Scope.Exclude)
            SnmpEnabled     = [bool]$SnmpEnabled
            CredentialNames = [string[]]@(foreach ($item in $SnmpCredential) { if ($null -ne $item) { $item.Name } })
        }
        Summary       = [pscustomobject]@{
            AddressesInScope   = $Scope.AddressCount
            DevicesFound       = $deviceCount
            UnmanagedNeighbors = $unmanagedCount
            SnmpDevices        = $snmpCount
            WarningCount       = $WarningCount
            ErrorCount         = $ErrorCount
            TopologyMode       = $TopologyMode
        }
        Devices       = $devices
        Links         = [object[]]@(foreach ($item in $Link) { if ($null -ne $item) { $item } })
    }
}

function New-MiraScanSummary {
    <#
    .SYNOPSIS
        Builds a Mira.ScanSummary object with every property of plan section 5.3.

    .DESCRIPTION
        A storage backend builds one per stored scan, from the header, the Parameters and the Summary
        of its snapshot. A scan builds one for its result.

        Added, Removed and Changed are $null when they are not given: a snapshot does not hold them,
        because the comparison runs after the save (decision 2026-12-30). The same goes for the paths.

        DurationSeconds is computed from the two times, in thousandths of a second.

    .PARAMETER ScanId
        The id of the scan, such as 20261124T101500Z-1a2b3c4d.

    .PARAMETER StartedAt
        The start of the scan, in ISO 8601 UTC.

    .PARAMETER FinishedAt
        The end of the scan, in ISO 8601 UTC.

    .PARAMETER Subnet
        The subnets as the user gave them.

    .PARAMETER Exclude
        The exclusions as the user gave them.

    .PARAMETER AddressesInScope
        The number of addresses in the scope.

    .PARAMETER DevicesFound
        The number of devices, without the unmanaged neighbors.

    .PARAMETER UnmanagedNeighbors
        The number of LLDP neighbors that MIRA did not scan.

    .PARAMETER SnmpDevices
        The number of devices that answered SNMP.

    .PARAMETER Added
        The number of devices that the reference scan does not have.

    .PARAMETER Removed
        The number of devices that only the reference scan has.

    .PARAMETER Changed
        The number of devices that differ from the reference scan.

    .PARAMETER WarningCount
        The number of warnings.

    .PARAMETER ErrorCount
        The number of errors.

    .PARAMETER TopologyMode
        Hierarchical or Free.

    .PARAMETER SnapshotPath
        The path of the snapshot.

    .PARAMETER ReportPath
        The path of the HTML report.

    .PARAMETER CsvPath
        The path of the CSV file.

    .PARAMETER LogPath
        The path of the log file.

    .EXAMPLE
        New-MiraScanSummary @header @counts -SnapshotPath $path

        Builds the summary of a stored scan, without the numbers of a comparison.

    .EXAMPLE
        New-MiraScanSummary @header @counts -Added 2 -Removed 0 -Changed 5 -SnapshotPath $path -ReportPath $reportPath

        Builds the result of a scan that was compared with an earlier one.

    .OUTPUTS
        Mira.ScanSummary
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.ScanSummary')]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z', Options = 'None', ErrorMessage = 'StartedAt "{0}" is not an ISO 8601 UTC time such as 2026-11-24T10:15:00.0000000Z.')]
        [string] $StartedAt,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z', Options = 'None', ErrorMessage = 'FinishedAt "{0}" is not an ISO 8601 UTC time such as 2026-11-24T10:15:00.0000000Z.')]
        [string] $FinishedAt,

        [Parameter(Mandatory)]
        [string[]] $Subnet,

        [Parameter()]
        [string[]] $Exclude,

        [Parameter(Mandatory)]
        [ValidateRange(0, [long]::MaxValue)]
        [long] $AddressesInScope,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $DevicesFound,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $UnmanagedNeighbors,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $SnmpDevices,

        [Parameter()]
        [System.Nullable[int]] $Added,

        [Parameter()]
        [System.Nullable[int]] $Removed,

        [Parameter()]
        [System.Nullable[int]] $Changed,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $WarningCount,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $ErrorCount,

        [Parameter(Mandatory)]
        [ValidateSet('Hierarchical', 'Free', IgnoreCase = $false)]
        [string] $TopologyMode,

        [Parameter()]
        [string] $SnapshotPath,

        [Parameter()]
        [string] $ReportPath,

        [Parameter()]
        [string] $CsvPath,

        [Parameter()]
        [string] $LogPath
    )

    # Not ValidateRange: it refuses an explicit $null, which means that nothing was compared.
    foreach ($count in @($Added, $Removed, $Changed)) {
        if ($null -ne $count -and $count -lt 0) {
            throw [System.Diagnostics.UnreachableException]::new("Added, Removed or Changed is $count, and a count is never negative.")
        }
    }

    [System.Globalization.CultureInfo] $culture = [System.Globalization.CultureInfo]::InvariantCulture
    [timespan] $duration = [datetimeoffset]::Parse($FinishedAt, $culture) - [datetimeoffset]::Parse($StartedAt, $culture)

    [pscustomobject]@{
        PSTypeName         = 'Mira.ScanSummary'
        ScanId             = $ScanId
        StartedAt          = $StartedAt
        FinishedAt         = $FinishedAt
        DurationSeconds    = [math]::Round($duration.TotalSeconds, 3)
        Subnets            = [string[]]@($Subnet)
        Exclude            = [string[]]@(foreach ($item in $Exclude) { if ($item) { $item } })
        AddressesInScope   = $AddressesInScope
        DevicesFound       = $DevicesFound
        UnmanagedNeighbors = $UnmanagedNeighbors
        SnmpDevices        = $SnmpDevices
        Added              = $Added
        Removed            = $Removed
        Changed            = $Changed
        WarningCount       = $WarningCount
        ErrorCount         = $ErrorCount
        TopologyMode       = $TopologyMode
        SnapshotPath       = $SnapshotPath ? $SnapshotPath : $null
        ReportPath         = $ReportPath ? $ReportPath : $null
        CsvPath            = $CsvPath ? $CsvPath : $null
        LogPath            = $LogPath ? $LogPath : $null
    }
}

function New-MiraDeviceChange {
    <#
    .SYNOPSIS
        Builds a Mira.DeviceChange object: a device that differs between two scans.

    .DESCRIPTION
        A name that is not given or empty is stored as $null, and properties that are not given as an
        empty list.

    .PARAMETER ChangeType
        Added, Removed or Changed.

    .PARAMETER DeviceId
        The id of the device: of a removed device in the reference scan, of any other in the newer one.

    .PARAMETER DisplayName
        The display name of the device.

    .PARAMETER Property
        What changed: Mira.PropertyChange objects. Only a changed device has them.

    .EXAMPLE
        New-MiraDeviceChange -ChangeType 'Added' -DeviceId $device.Id -DisplayName $device.DisplayName

        Builds the change of a device that the reference scan does not have.

    .EXAMPLE
        New-MiraDeviceChange -ChangeType 'Changed' -DeviceId $device.Id -DisplayName $device.DisplayName -Property $properties

        Builds the change of a device with, for example, another model.

    .OUTPUTS
        Mira.DeviceChange
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.DeviceChange')]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Added', 'Removed', 'Changed', IgnoreCase = $false)]
        [string] $ChangeType,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $DeviceId,

        [Parameter()]
        [string] $DisplayName,

        [Parameter()]
        [pscustomobject[]] $Property
    )

    [pscustomobject]@{
        PSTypeName  = 'Mira.DeviceChange'
        ChangeType  = $ChangeType
        DeviceId    = $DeviceId
        DisplayName = $DisplayName ? $DisplayName : $null
        Properties  = [object[]]@(foreach ($item in $Property) { if ($null -ne $item) { $item } })
    }
}

function New-MiraPropertyChange {
    <#
    .SYNOPSIS
        Builds a Mira.PropertyChange object: one property of a device that differs between two scans.

    .DESCRIPTION
        An entry of Properties of a Mira.DeviceChange. The values are stored as they are, so a list stays
        a list. The type name gives them a table view that shows control characters as \uXXXX (decision
        2026-12-30).

    .PARAMETER Name
        The name of the property, such as Model.

    .PARAMETER Old
        The value in the reference scan. $null means unknown.

    .PARAMETER New
        The value in the newer scan.

    .EXAMPLE
        New-MiraPropertyChange -Name 'Model' -Old 'EX-1' -New 'EX-2'

        Builds the change of a device that was replaced.

    .EXAMPLE
        New-MiraPropertyChange -Name 'IpAddresses' -Old $old.IpAddresses -New $new.IpAddresses

        Builds the change of a list.

    .OUTPUTS
        Mira.PropertyChange
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.PropertyChange')]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Name,

        # Text, a list of texts, a number or a Boolean.
        [Parameter()]
        [object] $Old,

        [Parameter()]
        [object] $New
    )

    [pscustomobject]@{
        PSTypeName = 'Mira.PropertyChange'
        Name       = $Name
        Old        = $Old
        New        = $New
    }
}

function New-MiraScanDiff {
    <#
    .SYNOPSIS
        Builds a Mira.ScanDiff object: everything that differs between two scans.

    .DESCRIPTION
        Lists that are not given are stored as empty lists. The function does not compare anything:
        Compare-MiraSnapshot does that.

    .PARAMETER ReferenceScanId
        The id of the scan that the other one is compared with, normally the older one.

    .PARAMETER DifferenceScanId
        The id of the other scan, normally the newer one.

    .PARAMETER Added
        The devices that only the newer scan has, as Mira.DeviceChange objects.

    .PARAMETER Removed
        The devices that only the reference scan has.

    .PARAMETER Changed
        The devices that both scans have and that differ.

    .PARAMETER LinkAdded
        The links that only the newer scan has, as Mira.Link objects.

    .PARAMETER LinkRemoved
        The links that only the reference scan has.

    .EXAMPLE
        New-MiraScanDiff -ReferenceScanId $Reference.ScanId -DifferenceScanId $Difference.ScanId

        Builds the result for two scans without any difference.

    .EXAMPLE
        New-MiraScanDiff -ReferenceScanId $Reference.ScanId -DifferenceScanId $Difference.ScanId @lists

        Builds the result at the end of Compare-MiraSnapshot. The table $lists holds the five lists.

    .OUTPUTS
        Mira.ScanDiff
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.ScanDiff')]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ReferenceScanId,

        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $DifferenceScanId,

        [Parameter()]
        [PSTypeName('Mira.DeviceChange')]
        [object[]] $Added,

        [Parameter()]
        [PSTypeName('Mira.DeviceChange')]
        [object[]] $Removed,

        [Parameter()]
        [PSTypeName('Mira.DeviceChange')]
        [object[]] $Changed,

        [Parameter()]
        [PSTypeName('Mira.Link')]
        [object[]] $LinkAdded,

        [Parameter()]
        [PSTypeName('Mira.Link')]
        [object[]] $LinkRemoved
    )

    [pscustomobject]@{
        PSTypeName       = 'Mira.ScanDiff'
        ReferenceScanId  = $ReferenceScanId
        DifferenceScanId = $DifferenceScanId
        Added            = [object[]]@(foreach ($item in $Added) { if ($null -ne $item) { $item } })
        Removed          = [object[]]@(foreach ($item in $Removed) { if ($null -ne $item) { $item } })
        Changed          = [object[]]@(foreach ($item in $Changed) { if ($null -ne $item) { $item } })
        LinksAdded       = [object[]]@(foreach ($item in $LinkAdded) { if ($null -ne $item) { $item } })
        LinksRemoved     = [object[]]@(foreach ($item in $LinkRemoved) { if ($null -ne $item) { $item } })
    }
}
