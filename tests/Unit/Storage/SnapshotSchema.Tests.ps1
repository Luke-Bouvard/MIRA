# Tests of Data/schema/snapshot.v1.schema.json (plan sections 5.3 and 5.7): it accepts what the
# factories and the parsers make, and one invalid value gives exactly one error that points at it.

BeforeDiscovery {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    $fixtureFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'tests/Fixtures/snmp'
    $script:fixtureCases = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $fixtureFolder -Filter '*.json' -File)) {
            @{ Name = $file.BaseName }
        }
    )
}

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:schemaPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Data/schema/snapshot.v1.schema.json"
    $script:schemaText = Get-Content -LiteralPath $script:schemaPath -Raw

    function Get-TestSchemaError {
        # Checks a snapshot as Read does, and returns the messages of all schema errors.
        param([Parameter(Mandatory)] [object] $Snapshot)
        $json = ConvertTo-Json -InputObject $Snapshot -Depth 12
        $valid = Test-Json -Json $json -SchemaFile $script:schemaPath -ErrorVariable failures -ErrorAction SilentlyContinue
        $messages = [string[]]@($failures | ForEach-Object -Process { $_.Exception.Message })
        $valid | Should-Be ($messages.Count -eq 0)
        , $messages
    }

    function Get-TestSnapshotTable {
        # The test snapshot as nested tables, so a test can change any value in it.
        New-MiraTestSnapshot | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable -DateKind String
    }

    function Get-TestParent {
        # The table or list that holds the value of a JSON pointer, and the last part of the pointer.
        param([Parameter(Mandatory)] [object] $Root, [Parameter(Mandatory)] [string] $Pointer)
        $parts = $Pointer.Substring(1).Split('/')
        $node = $Root
        foreach ($part in @($parts | Select-Object -SkipLast 1)) {
            $node = $node -is [array] ? $node[[int]$part] : $node[$part]
        }
        @{ Node = $node; Key = $node -is [array] ? [int]$parts[-1] : $parts[-1] }
    }

    function Get-TestObjectSchema {
        # Every schema of an object, wherever it is in the file.
        param([object] $Node)
        if ($Node -is [System.Collections.IDictionary]) {
            if ($Node.Contains('properties')) { $Node }
            foreach ($value in $Node.Values) { Get-TestObjectSchema -Node $value }
        } elseif ($Node -is [array]) {
            foreach ($value in $Node) { Get-TestObjectSchema -Node $value }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Snapshot schema: valid snapshots' {
    It 'accepts a snapshot with every kind of device' {
        Assert-MiraTestSequence -Actual (Get-TestSchemaError -Snapshot (New-MiraTestSnapshot)) -Expected @()
    }

    It 'accepts a scan without SNMP that found nothing' {
        $snapshot = InModuleScope $MiraModuleName {
            $scan = @{
                ScanId       = '20261230T101500Z-1a2b3c4d'
                StartedAt    = '2026-12-30T10:15:00.0000000Z'
                FinishedAt   = '2026-12-30T10:15:01.0000000Z'
                Scope        = Resolve-MiraScope -Subnet '198.18.1.5' -MaxAddressCount 1
                WarningCount = 0
                ErrorCount   = 0
                TopologyMode = 'Free'
            }
            New-MiraSnapshot @scan
        }

        Assert-MiraTestSequence -Actual (Get-TestSchemaError -Snapshot $snapshot) -Expected @()
    }

    It 'accepts the merged device that the parsers make of the fixture <Name>' -ForEach $script:fixtureCases {
        $snapshot = InModuleScope $MiraModuleName -Parameters @{ Varbind = (Get-MiraTestSnmpFixture -Name $Name) } {
            param([object[]] $Varbind)
            Mock Write-MiraLog
            $deviceParameters = @{
                Address       = '198.18.1.11'
                SnmpVersion   = 'V2c'
                Varbind       = $Varbind
                EventCode     = @('SNMP_WALK_PARTIAL')
                VendorProfile = Select-MiraVendorProfile -SysObjectId $null
                Scope         = Resolve-MiraScope -Subnet '198.18.0.0/16' -MaxAddressCount 65536
            }
            $partial = (ConvertTo-MiraSnmpDevice @deviceParameters).Device
            $scan = @{
                ScanId         = '20261230T101500Z-1a2b3c4d'
                StartedAt      = '2026-12-30T10:15:00Z'
                FinishedAt     = '2026-12-30T10:16:00Z'
                Scope          = $deviceParameters.Scope
                SnmpEnabled    = $true
                SnmpCredential = [pscustomobject]@{ PSTypeName = 'Mira.SnmpCredential'; Name = 'V2c' }
                WarningCount   = 0
                ErrorCount     = 0
                TopologyMode   = 'Free'
                Device         = @(Merge-MiraDevice -Partial $partial -LastSeen '2026-12-30T10:15:00Z')
            }
            New-MiraSnapshot @scan
        }

        @($snapshot.Devices).Count | Should-Be 1
        Assert-MiraTestSequence -Actual (Get-TestSchemaError -Snapshot $snapshot) -Expected @()
    }

    It 'needs no more than the depth of 12 that a snapshot is written with' {
        $null = New-MiraTestSnapshot | ConvertTo-Json -Depth 12 -WarningVariable warnings -WarningAction SilentlyContinue

        @($warnings).Count | Should-Be 0
    }
}

Describe 'Snapshot schema: one invalid value' {
    It 'gives one error that points at <Pointer> for <Reason>' -ForEach @(
        @{ Pointer = '/SchemaVersion'; Reason = 'another version'; Value = 2 }
        @{ Pointer = '/ScanId'; Reason = 'upper case'; Value = '20261230T101500Z-1A2B3C4D' }
        @{ Pointer = '/ScanId'; Reason = 'a line feed at the end'; Value = "20261230T101500Z-1a2b3c4d`n" }
        @{ Pointer = '/MiraVersion'; Reason = 'text'; Value = 'latest' }
        @{ Pointer = '/StartedAt'; Reason = 'an object'; Value = @{} }
        @{ Pointer = '/StartedAt'; Reason = 'a time with an offset'; Value = '2026-12-30T10:15:00+01:00' }
        @{ Pointer = '/StartedAt'; Reason = 'a month that does not exist'; Value = '2026-13-01T10:15:00Z' }
        @{ Pointer = '/StartedAt'; Reason = 'an hour that does not exist'; Value = '2026-12-30T24:15:00Z' }
        @{ Pointer = '/FinishedAt'; Reason = 'a line feed at the end'; Value = "2026-12-30T10:15:00Z`n" }
        @{ Pointer = '/Parameters/Subnets/0'; Reason = 'a prefix above 32'; Value = '198.18.1.0/33' }
        @{ Pointer = '/Parameters/Exclude/0'; Reason = 'a number above 255'; Value = '198.18.1.256' }
        @{ Pointer = '/Parameters/SnmpEnabled'; Reason = 'text'; Value = 'true' }
        @{ Pointer = '/Parameters/CredentialNames/0'; Reason = 'an object'; Value = @{ Name = 'lab' } }
        @{ Pointer = '/Summary/AddressesInScope'; Reason = 'a negative number'; Value = -1 }
        @{ Pointer = '/Summary/DevicesFound'; Reason = 'text'; Value = '3' }
        @{ Pointer = '/Summary/WarningCount'; Reason = 'a fraction'; Value = 1.5 }
        @{ Pointer = '/Summary/ErrorCount'; Reason = 'null'; Value = $null }
        @{ Pointer = '/Summary/TopologyMode'; Reason = 'an unknown mode'; Value = 'Flat' }
        @{ Pointer = '/Devices/3/Id'; Reason = 'null'; Value = $null }
        @{ Pointer = '/Devices/3/Aliases/0'; Reason = 'an unknown kind of alias'; Value = 'name:x' }
        @{ Pointer = '/Devices/3/Aliases'; Reason = 'no alias'; Value = @() }
        @{ Pointer = '/Devices/3/Name'; Reason = 'a number'; Value = 7 }
        @{ Pointer = '/Devices/3/PrimaryIp'; Reason = 'an address that is none'; Value = '198.18.1' }
        @{ Pointer = '/Devices/3/IpAddresses'; Reason = 'text in place of a list'; Value = '198.18.1.1' }
        @{ Pointer = '/Devices/1/Subnets/0'; Reason = 'an address in place of a subnet'; Value = '198.18.1.1' }
        @{ Pointer = '/Devices/1/MacAddresses/0'; Reason = 'separators'; Value = '00:a0:c9:00:00:01' }
        @{ Pointer = '/Devices/3/ChassisIdSubtype'; Reason = 'an unknown subtype'; Value = 8 }
        @{ Pointer = '/Devices/3/SysObjectId'; Reason = 'a name'; Value = 'sysObjectID' }
        @{ Pointer = '/Devices/3/UptimeSeconds'; Reason = 'a negative number'; Value = -1 }
        @{ Pointer = '/Devices/3/Role'; Reason = 'an unknown role'; Value = 'Server' }
        @{ Pointer = '/Devices/3/Capabilities'; Reason = 'an unknown capability'; Value = @('Flying'); ErrorPointer = '/Devices/3/Capabilities/0' }
        @{ Pointer = '/Devices/3/Level'; Reason = 'a negative number'; Value = -1 }
        @{ Pointer = '/Devices/3/LevelName'; Reason = 'an unknown name'; Value = 'Spine' }
        @{ Pointer = '/Devices/3/Reachability/Icmp'; Reason = 'null'; Value = $null }
        @{ Pointer = '/Devices/3/Reachability/SnmpVersion'; Reason = 'a version MIRA does not use'; Value = 'V1' }
        @{ Pointer = '/Devices/3/Sources/0'; Reason = 'an unknown source'; Value = 'Dhcp' }
        @{ Pointer = '/Devices/1/Errors/0'; Reason = 'a message in place of a code'; Value = 'No answer' }
        @{ Pointer = '/Devices/3/LastSeen'; Reason = 'null'; Value = $null }
        @{ Pointer = '/Devices/1/Interfaces/1/IfIndex'; Reason = 'zero'; Value = 0 }
        @{ Pointer = '/Devices/1/Interfaces/1/MacAddress'; Reason = 'upper case'; Value = '00A0C9000001' }
        @{ Pointer = '/Devices/1/Interfaces/1/AdminStatus'; Reason = 'a status of the other list'; Value = 'Dormant' }
        @{ Pointer = '/Devices/2/LldpNeighbors/0/LocalPortNum'; Reason = 'zero'; Value = 0 }
        @{ Pointer = '/Devices/2/LldpNeighbors/0/SysCapEnabled/0'; Reason = 'an unknown capability'; Value = 'Flying' }
        @{ Pointer = '/Links/1/SourceId'; Reason = 'empty text'; Value = '' }
        @{ Pointer = '/Links/1/Kind'; Reason = 'an unknown kind'; Value = 'Cdp' }
    ) {
        $table = Get-TestSnapshotTable
        $parent = Get-TestParent -Root $table -Pointer $Pointer
        $parent.Node[$parent.Key] = $Value
        $expected = $_.ContainsKey('ErrorPointer') ? $ErrorPointer : $Pointer

        $messages = Get-TestSchemaError -Snapshot $table

        $messages.Count | Should-Be 1
        $messages[0] | Should-BeLikeString "*at '$expected'*"
    }

    It 'gives one error that names the missing property <Pointer>' -ForEach @(
        @{ Pointer = '/Links' }
        @{ Pointer = '/Summary/AddressesInScope' }
        @{ Pointer = '/Devices/3/Subnets' }
        @{ Pointer = '/Devices/2/LldpNeighbors/0/LocalPortId' }
    ) {
        $table = Get-TestSnapshotTable
        $parent = Get-TestParent -Root $table -Pointer $Pointer
        $parent.Node.Remove($parent.Key)

        $messages = Get-TestSchemaError -Snapshot $table

        $messages.Count | Should-Be 1
        $messages[0] | Should-BeLikeString "*$($parent.Key)*"
    }

    It 'refuses a property that MIRA does not know, such as a secret in <Pointer>' -ForEach @(
        @{ Pointer = '/Community' }
        @{ Pointer = '/Parameters/Community' }
        @{ Pointer = '/Devices/1/Community' }
    ) {
        $table = Get-TestSnapshotTable
        $parent = Get-TestParent -Root $table -Pointer $Pointer
        $parent.Node[$parent.Key] = 'MIRA-CANARY-schema'

        $messages = Get-TestSchemaError -Snapshot $table

        $messages.Count | Should-BeGreaterThan 0
        ($messages -join ' ') | Should-BeLikeString "*$Pointer*"
        ($messages -join ' ').Contains('MIRA-CANARY') | Should-BeFalse
    }
}

Describe 'Snapshot schema: the file itself' {
    BeforeAll {
        $script:schema = $script:schemaText | ConvertFrom-Json -AsHashtable
    }

    It 'has no <Keyword>, which would give an error for every branch' -ForEach @(
        @{ Keyword = 'anyOf' }
        @{ Keyword = 'oneOf' }
    ) {
        $script:schemaText.Contains("`"$Keyword`"") | Should-BeFalse
    }

    It 'requires every property of every object and allows no other' {
        $objects = @(Get-TestObjectSchema -Node $script:schema)

        # The snapshot, Parameters, Summary, device, Reachability, interface, LLDP neighbor and link.
        $objects.Count | Should-Be 8
        foreach ($object in $objects) {
            $object['additionalProperties'] | Should-BeFalse
            Assert-MiraTestSequence -Actual @($object['required']) -Expected @($object['properties'].Keys)
        }
    }

    It 'has the properties of the objects that MIRA makes, in the same order' {
        $snapshot = New-MiraTestSnapshot
        $defs = $script:schema['$defs']
        $pairs = @(
            @{ Schema = $script:schema; Object = $snapshot }
            @{ Schema = $script:schema['properties']['Parameters']; Object = $snapshot.Parameters }
            @{ Schema = $script:schema['properties']['Summary']; Object = $snapshot.Summary }
            @{ Schema = $defs['device']; Object = $snapshot.Devices[1] }
            @{ Schema = $defs['device']['properties']['Reachability']; Object = $snapshot.Devices[1].Reachability }
            @{ Schema = $defs['interface']; Object = $snapshot.Devices[1].Interfaces[0] }
            @{ Schema = $defs['lldpNeighbor']; Object = $snapshot.Devices[2].LldpNeighbors[0] }
            @{ Schema = $defs['link']; Object = $snapshot.Links[0] }
        )

        foreach ($pair in $pairs) {
            Assert-MiraTestSequence -Actual @($pair.Schema['properties'].Keys) -Expected @($pair.Object.PSObject.Properties.Name)
        }
    }
}
