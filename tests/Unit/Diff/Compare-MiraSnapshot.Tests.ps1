BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Get-TestDiff {
        # Compares two scans. Each device is a table with the parameters of New-MiraDevice, and each
        # link one with those of New-MiraLink. A device answers SNMP and has its Id as only alias,
        # unless its table says otherwise.
        param(
            [hashtable[]] $Reference = @(),
            [hashtable[]] $Difference = @(),
            [hashtable[]] $ReferenceLink = @(),
            [hashtable[]] $DifferenceLink = @(),
            [string[]] $Property
        )
        InModuleScope $MiraModuleName -Parameters @{ Table = $PSBoundParameters } {
            param($Table)
            $snapshots = @{}
            foreach ($side in @('Reference', 'Difference')) {
                $devices = @(
                    foreach ($item in $Table[$side]) {
                        $device = @{ Alias = $item.Id; Source = 'Snmp'; SnmpReachable = $true }
                        foreach ($key in $item.Keys) { $device[$key] = $item[$key] }
                        New-MiraDevice @device
                    }
                )
                $links = @(
                    foreach ($item in $Table["${side}Link"]) {
                        $link = @{ Id = 'not compared'; Kind = 'Lldp' }
                        foreach ($key in $item.Keys) { $link[$key] = $item[$key] }
                        New-MiraLink @link
                    }
                )
                $scan = @{
                    ScanId       = $side -eq 'Reference' ? '20261229T101500Z-1a2b3c4d' : '20261230T101500Z-1a2b3c4d'
                    StartedAt    = '2026-12-30T10:15:00Z'
                    FinishedAt   = '2026-12-30T10:16:00Z'
                    Scope        = Resolve-MiraScope -Subnet '198.18.1.0/24' -MaxAddressCount 256
                    WarningCount = 0
                    ErrorCount   = 0
                    TopologyMode = 'Hierarchical'
                }
                $snapshots[$side] = New-MiraSnapshot @scan -Device $devices -Link $links
            }
            $names = $Table.ContainsKey('Property') ? $Table.Property : (Get-MiraConfiguration).Diff.Properties
            Compare-MiraSnapshot -Reference $snapshots.Reference -Difference $snapshots.Difference -Property $names
        }
    }

    function Get-ChangeText {
        # The changes of a comparison as short text, such as "Changed mac:00a0c9000001 (Model)".
        param([Parameter(Mandatory)] [object] $Diff)
        foreach ($change in @($Diff.Added) + @($Diff.Removed) + @($Diff.Changed)) {
            $names = @(foreach ($property in $change.Properties) { $property.Name })
            $names.Count -gt 0 ? "$($change.ChangeType) $($change.DeviceId) ($($names -join ', '))" : "$($change.ChangeType) $($change.DeviceId)"
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Compare-MiraSnapshot' {
    BeforeEach {
        Mock -ModuleName $MiraModuleName Write-MiraLog
    }

    Context 'the result' {
        It 'finds nothing between a scan and the same scan read back from JSON' {
            $reference = New-MiraTestSnapshot -ScanId '20261229T101500Z-1a2b3c4d'
            $difference = New-MiraTestSnapshot | ConvertTo-Json -Depth 12 | ConvertFrom-Json -DateKind String
            $difference.PSObject.TypeNames.Insert(0, 'Mira.Snapshot')
            foreach ($device in $difference.Devices) { $device.PSObject.TypeNames.Insert(0, 'Mira.Device') }
            foreach ($link in $difference.Links) { $link.PSObject.TypeNames.Insert(0, 'Mira.Link') }

            $diff = InModuleScope $MiraModuleName -Parameters @{ Reference = $reference; Difference = $difference } {
                param($Reference, $Difference)
                Compare-MiraSnapshot -Reference $Reference -Difference $Difference -Property (Get-MiraConfiguration).Diff.Properties
            }

            $diff.PSObject.TypeNames[0] | Should-Be 'Mira.ScanDiff'
            $diff.ReferenceScanId | Should-Be '20261229T101500Z-1a2b3c4d'
            $diff.DifferenceScanId | Should-Be '20261230T101500Z-1a2b3c4d'
            foreach ($name in @('Added', 'Removed', 'Changed', 'LinksAdded', 'LinksRemoved')) {
                $diff.$name.Length | Should-Be 0
            }
        }

        It 'lists added and removed devices with their id and name, without properties' {
            $diff = Get-TestDiff -Reference @{ Id = 'mac:00a0c9000001'; Name = 'old' } -Difference @{ Id = 'mac:00a0c9000002'; Name = 'new' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Added mac:00a0c9000002', 'Removed mac:00a0c9000001')
            $diff.Added[0].DisplayName | Should-Be 'new'
            $diff.Removed[0].DisplayName | Should-Be 'old'
        }

        It 'compares with a scan that has no devices' {
            $device = @{ Id = 'mac:00a0c9000001' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Difference $device)) -Expected @('Added mac:00a0c9000001')
            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $device)) -Expected @('Removed mac:00a0c9000001')
            @(Get-ChangeText -Diff (Get-TestDiff)).Count | Should-Be 0
        }

        It 'refuses the property <Name>, which is never compared' -ForEach @(
            @{ Name = 'LastSeen' }
            @{ Name = 'UptimeSeconds' }
            @{ Name = 'RoundTripMs' }
        ) {
            $message = Get-MiraTestErrorMessage -ScriptBlock { Get-TestDiff -Property 'Name', $Name }

            $message | Should-BeLikeString '*Property*'
        }
    }

    Context 'which devices belong together' {
        It 'reports a host with a new address and the same MAC address as changed' {
            $old = @{ Id = 'mac:00a0c9000001'; Alias = 'ip:198.18.1.5', 'mac:00a0c9000001'; IpAddress = '198.18.1.5'; MacAddress = '00a0c9000001' }
            $new = @{ Id = 'mac:00a0c9000001'; Alias = 'ip:198.18.1.9', 'mac:00a0c9000001'; IpAddress = '198.18.1.9'; MacAddress = '00a0c9000001'; PrimaryIp = '198.18.1.9' }

            $diff = Get-TestDiff -Reference $old -Difference $new

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Changed mac:00a0c9000001 (IpAddresses)')
            $diff.Changed[0].DisplayName | Should-Be '198.18.1.9'
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].Old -Expected @('198.18.1.5')
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].New -Expected @('198.18.1.9')
        }

        It 'recognizes a device with a new id by <Reason>' -ForEach @(
            @{ Reason = 'a shared MAC address'; Old = 'mac:00a0c9000001'; New = 'mac:00a0c9000002', 'mac:00a0c9000001' }
            @{ Reason = 'its bridge address, that was a MAC address before'; Old = 'mac:00a0c9000001'; New = , 'basemac:00a0c9000001' }
            @{ Reason = 'a chassis id'; Old = 'chassis:7:rack 4'; New = 'mac:00a0c9000001', 'chassis:7:rack 4' }
        ) {
            $diff = Get-TestDiff -Reference @{ Id = $Old; Model = 'EX-1' } -Difference @{ Id = $New[0]; Alias = $New; Model = 'EX-2' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @("Changed $($New[0]) (Model)")
        }

        It 'does not match a device on a chassis id when the MAC addresses contradict it' {
            $old = @{ Id = 'mac:00a0c9000001'; Alias = 'chassis:7:eth0', 'mac:00a0c9000001'; MacAddress = '00a0c9000001' }
            $new = @{ Id = 'mac:00a0c9000002'; Alias = 'chassis:7:eth0', 'mac:00a0c9000002'; MacAddress = '00a0c9000002' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)) -Expected @('Added mac:00a0c9000002', 'Removed mac:00a0c9000001')
        }

        It 'does not match two devices with the same chassis id as Id when their addresses contradict it' {
            $old = @{ Id = 'chassis:7:eth0'; IpAddress = '198.18.1.5' }
            $new = @{ Id = 'chassis:7:eth0'; IpAddress = '198.18.1.9' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)) -Expected @('Added chassis:7:eth0', 'Removed chassis:7:eth0')
        }

        It 'compares the evidence once for two devices that share several chassis ids' {
            Mock -ModuleName $MiraModuleName Test-MiraIdentityConflict { $false }
            $old = @{ Id = 'chassis:7:a'; Alias = 'chassis:7:a', 'chassis:7:b', 'chassis:7:c' }
            $new = @{ Id = 'mac:00a0c9000001'; Alias = 'chassis:7:a', 'chassis:7:b', 'chassis:7:c', 'mac:00a0c9000001' }

            @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)).Count | Should-Be 0
            # A hostile device can list many chassis ids and 100 000 addresses.
            Should -Invoke -ModuleName $MiraModuleName Test-MiraIdentityConflict -Times 1 -Exactly
        }

        It 'ignores a chassis id that several devices of one scan have' {
            # In the reference scan the name belongs to two devices, so it identifies neither.
            $old = @(
                @{ Id = 'mac:00a0c9000001'; Alias = 'chassis:7:eth0', 'mac:00a0c9000001' }
                @{ Id = 'mac:00a0c9000002'; Alias = 'chassis:7:eth0', 'mac:00a0c9000002' }
            )
            $new = @{ Id = 'mac:00a0c9000003'; Alias = 'chassis:7:eth0', 'mac:00a0c9000003' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)) -Expected @(
                'Added mac:00a0c9000003', 'Removed mac:00a0c9000001', 'Removed mac:00a0c9000002'
            )
        }

        It 'keeps chassis ids apart that differ only in case or in an invisible character: <New>' -ForEach @(
            @{ New = 'chassis:7:Rack' }
            @{ New = "chassis:7:ra$([char]0x200B)ck" }
        ) {
            $diff = Get-TestDiff -Reference @{ Id = 'chassis:7:rack' } -Difference @{ Id = $New }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @("Added $New", 'Removed chassis:7:rack')
        }

        It 'matches hosts without strong aliases on a shared address' {
            $old = @{ Id = 'ip:198.18.1.5'; Alias = 'ip:198.18.1.5', 'ip:198.18.1.6'; Source = 'Icmp'; IpAddress = '198.18.1.5', '198.18.1.6' }
            $new = @{ Id = 'ip:198.18.1.6'; Alias = 'ip:198.18.1.6'; Source = 'Icmp'; IpAddress = '198.18.1.6' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)) -Expected @('Changed ip:198.18.1.6 (IpAddresses)')
        }

        It 'does not match a shared address when <Reason>' -ForEach @(
            @{ Reason = 'the newer device has a MAC address'; Old = , 'ip:198.18.1.5'; New = 'mac:00a0c9000001', 'ip:198.18.1.5' }
            @{ Reason = 'the older device has a MAC address'; Old = 'mac:00a0c9000001', 'ip:198.18.1.5'; New = , 'ip:198.18.1.5' }
            @{ Reason = 'both have a different MAC address'; Old = 'mac:00a0c9000001', 'ip:198.18.1.5'; New = 'mac:00a0c9000002', 'ip:198.18.1.5' }
        ) {
            $diff = Get-TestDiff -Reference @{ Id = $Old[0]; Alias = $Old } -Difference @{ Id = $New[0]; Alias = $New }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @("Added $($New[0])", "Removed $($Old[0])")
        }

        It 'takes the candidate with the most shared aliases and logs that there were several' {
            $old = @(
                @{ Id = 'mac:00a0c9000001' }
                @{ Id = 'mac:00a0c9000002'; Alias = 'ip:198.18.1.5', 'mac:00a0c9000002' }
            )
            $new = @{ Id = 'mac:00a0c9000000'; Alias = 'ip:198.18.1.5', 'mac:00a0c9000000', 'mac:00a0c9000001', 'mac:00a0c9000002'; Model = 'EX-2' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)) -Expected @(
                'Removed mac:00a0c9000001', 'Changed mac:00a0c9000000 (Model)'
            )
            Should -Invoke -ModuleName $MiraModuleName Write-MiraLog -Times 1 -Exactly
            Should -Invoke -ModuleName $MiraModuleName Write-MiraLog -Times 1 -Exactly -ParameterFilter {
                $EventCode -ceq 'DIFF_AMBIGUOUS_MATCH' -and $Target -ceq 'mac:00a0c9000000' -and $ArgumentList[1] -eq 2 -and $ArgumentList[2] -ceq 'mac:00a0c9000002, mac:00a0c9000001'
            }
        }

        It 'prefers the same id over more shared aliases, without a warning' {
            $old = @(
                @{ Id = 'mac:00a0c9000001' }
                @{ Id = 'mac:00a0c9000002'; Alias = 'mac:00a0c9000002', 'mac:00a0c9000003' }
            )
            $new = @{ Id = 'mac:00a0c9000001'; Alias = 'mac:00a0c9000001', 'mac:00a0c9000002', 'mac:00a0c9000003' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)) -Expected @('Removed mac:00a0c9000002')
            Should -Invoke -ModuleName $MiraModuleName Write-MiraLog -Times 0 -Exactly
        }

        It 'gives a device of the reference scan to only one device: the one that shares the most' {
            $old = @{ Id = 'mac:00a0c9000009'; Alias = 'mac:00a0c9000001', 'mac:00a0c9000002', 'mac:00a0c9000003', 'mac:00a0c9000009' }
            $new = @(
                @{ Id = 'mac:00a0c9000001' }
                @{ Id = 'mac:00a0c9000002'; Alias = 'mac:00a0c9000002', 'mac:00a0c9000003'; Model = 'EX-2' }
            )

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $old -Difference $new)) -Expected @(
                'Added mac:00a0c9000001', 'Changed mac:00a0c9000002 (Model)'
            )
        }
    }

    Context 'which properties are compared' {
        It 'reports a new <Name>' -ForEach @(
            @{ Name = 'Name'; Old = @{ Name = 'sw-1' }; New = @{ Name = 'SW-1' }; OldValue = 'sw-1'; NewValue = 'SW-1' }
            @{ Name = 'Model'; Old = @{ Model = 'EX-1' }; New = @{ Model = 'EX-2' }; OldValue = 'EX-1'; NewValue = 'EX-2' }
            @{ Name = 'Description'; Old = @{ Description = 'Firmware 2.1.0' }; New = @{ Description = 'Firmware 2.2.0' }; OldValue = 'Firmware 2.1.0'; NewValue = 'Firmware 2.2.0' }
            @{ Name = 'SerialNumber'; Old = @{ SerialNumber = 'SN-1' }; New = @{}; OldValue = 'SN-1'; NewValue = $null }
            @{ Name = 'Level'; Old = @{}; New = @{ Level = 0 }; OldValue = $null; NewValue = 0 }
        ) {
            $id = @{ Id = 'mac:00a0c9000001' }

            $diff = Get-TestDiff -Reference ($id + $Old) -Difference ($id + $New)

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @("Changed mac:00a0c9000001 ($Name)")
            Assert-MiraTestSequence -Actual @($diff.Changed[0].Properties[0].PSObject.Properties.Name) -Expected @('Name', 'Old', 'New')
            $diff.Changed[0].Properties[0].Old | Should-Be $OldValue
            $diff.Changed[0].Properties[0].New | Should-Be $NewValue
        }

        It 'reports the lists before and after: <Name>' -ForEach @(
            @{ Name = 'IpAddresses'; Parameter = 'IpAddress'; Old = '198.18.1.5'; New = '198.18.1.5', '198.18.1.20' }
            @{ Name = 'MacAddresses'; Parameter = 'MacAddress'; Old = '00a0c9000001', '00a0c9000002'; New = , '00a0c9000001' }
        ) {
            $diff = Get-TestDiff -Reference @{ Id = 'mac:00a0c9000001'; $Parameter = $Old } -Difference @{ Id = 'mac:00a0c9000001'; $Parameter = $New }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @("Changed mac:00a0c9000001 ($Name)")
            Should-HaveType -Actual $diff.Changed[0].Properties[0].Old -Expected ([string[]])
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].Old -Expected @($Old)
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].New -Expected @($New)
        }

        It 'compares lists without their order' {
            $old = @{ Id = 'mac:00a0c9000001'; IpAddress = '198.18.1.5', '198.18.1.6'; MacAddress = '00a0c9000001', '00a0c9000002' }
            $new = @{ Id = 'mac:00a0c9000001'; IpAddress = '198.18.1.6', '198.18.1.5'; MacAddress = '00a0c9000002', '00a0c9000001' }

            (Get-TestDiff -Reference $old -Difference $new).Changed.Length | Should-Be 0
        }

        It 'ignores locally administered MAC addresses' {
            $old = @{ Id = 'mac:00a0c9000001'; MacAddress = '00a0c9000001', '0242ac110001' }
            $new = @{ Id = 'mac:00a0c9000001'; MacAddress = '00a0c9000001', '0242ac110002' }

            (Get-TestDiff -Reference $old -Difference $new).Changed.Length | Should-Be 0
        }

        It 'compares interfaces only by their names' {
            $interfaces = InModuleScope $MiraModuleName {
                @{
                    Old     = @((New-MiraInterface -IfIndex 1 -Name 'Gi1' -OperStatus 'Up'), (New-MiraInterface -IfIndex 2 -Name 'Gi2'))
                    Same    = @((New-MiraInterface -IfIndex 7 -Name 'Gi2'), (New-MiraInterface -IfIndex 8 -Name 'Gi1' -OperStatus 'Down'), (New-MiraInterface -IfIndex 9))
                    Changed = @((New-MiraInterface -IfIndex 1 -Name 'Gi1'), (New-MiraInterface -IfIndex 3 -Name 'Gi3'))
                }
            }
            $id = 'mac:00a0c9000001'

            (Get-TestDiff -Reference @{ Id = $id; Interface = $interfaces.Old } -Difference @{ Id = $id; Interface = $interfaces.Same }).Changed.Length | Should-Be 0
            $diff = Get-TestDiff -Reference @{ Id = $id; Interface = $interfaces.Old } -Difference @{ Id = $id; Interface = $interfaces.Changed }
            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @("Changed $id (Interfaces)")
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].Old -Expected @('Gi1', 'Gi2')
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].New -Expected @('Gi1', 'Gi3')
        }

        It 'compares only the properties that the configuration names, in that order' {
            $old = @{ Id = 'mac:00a0c9000001'; Name = 'a'; Model = 'a'; Description = 'a' }
            $new = @{ Id = 'mac:00a0c9000001'; Name = 'b'; Model = 'b'; Description = 'b' }

            $diff = Get-TestDiff -Reference $old -Difference $new -Property 'Model', 'Name'

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Changed mac:00a0c9000001 (Model, Name)')
        }

        It 'accepts the names in any case, as the configuration does, and reports them as MIRA spells them' {
            $old = @{ Id = 'mac:00a0c9000001'; Model = 'a'; IpAddress = '198.18.1.5' }
            $new = @{ Id = 'mac:00a0c9000001'; Model = 'b'; IpAddress = '198.18.1.6' }

            $diff = Get-TestDiff -Reference $old -Difference $new -Property 'model', 'IPADDRESSES'

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Changed mac:00a0c9000001 (Model, IpAddresses)')
        }

        It 'never reports what changes in every scan' {
            $old = @{ Id = 'mac:00a0c9000001'; UptimeSeconds = 100; RoundTripMs = 1; LastSeen = '2026-12-29T10:15:00Z' }
            $new = @{ Id = 'mac:00a0c9000001'; UptimeSeconds = 86500; RoundTripMs = 9; LastSeen = '2026-12-30T10:15:00Z' }

            (Get-TestDiff -Reference $old -Difference $new).Changed.Length | Should-Be 0
        }

        It 'reports a reboot when the uptime is lower, with both uptimes' {
            $old = @{ Id = 'mac:00a0c9000001'; UptimeSeconds = 8640000 }
            $new = @{ Id = 'mac:00a0c9000001'; UptimeSeconds = 3600 }

            $diff = Get-TestDiff -Reference $old -Difference $new -Property 'Name'

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Changed mac:00a0c9000001 (Rebooted)')
            $diff.Changed[0].Properties[0].Old | Should-Be 8640000
            $diff.Changed[0].Properties[0].New | Should-Be 3600
        }

        It 'reports no reboot when one of the uptimes is unknown' {
            $known = @{ Id = 'mac:00a0c9000001'; UptimeSeconds = 100 }
            $unknown = @{ Id = 'mac:00a0c9000001' }

            (Get-TestDiff -Reference $known -Difference $unknown).Changed.Length | Should-Be 0
            (Get-TestDiff -Reference $unknown -Difference $known).Changed.Length | Should-Be 0
        }
    }

    Context 'a device that answers SNMP in only one of the scans' {
        BeforeAll {
            $script:answered = InModuleScope $MiraModuleName {
                @{
                    Id           = 'mac:00a0c9000001'
                    Name         = 'sw-1'
                    Model        = 'EX-1'
                    Description  = 'Example Switch'
                    SerialNumber = 'SN-1'
                    Level        = 2
                    IpAddress    = '198.18.1.5'
                    MacAddress   = '00a0c9000001'
                    Interface    = New-MiraInterface -IfIndex 1 -Name 'Gi1'
                }
            }
            $script:silent = @{ Id = 'mac:00a0c9000001'; Source = 'Arp'; SnmpReachable = $false; IpAddress = '198.18.1.5'; MacAddress = '00a0c9000001' }
            $script:link = @{ SourceId = 'mac:00a0c9000001'; SourcePort = 'Gi1'; TargetId = 'mac:00a0c9000002'; TargetPort = 'Gi1' }
        }

        It 'reports only SnmpReachable when it <Reason>' -ForEach @(
            @{ Reason = 'stopped answering'; Stopped = $true }
            @{ Reason = 'started to answer'; Stopped = $false }
        ) {
            $diff = if ($Stopped) {
                Get-TestDiff -Reference $answered -ReferenceLink $link -Difference $silent
            } else {
                Get-TestDiff -Reference $silent -Difference $answered -DifferenceLink $link
            }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Changed mac:00a0c9000001 (SnmpReachable)')
            $diff.Changed[0].Properties[0].Old | Should-Be $Stopped
            $diff.Changed[0].Properties[0].New | Should-Be (-not $Stopped)
        }

        It 'still reports a property that has another value' {
            $moved = $silent.Clone()
            $moved.IpAddress = '198.18.1.9'

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $answered -Difference $moved)) -Expected @('Changed mac:00a0c9000001 (IpAddresses, SnmpReachable)')
        }

        It 'reports only SnmpReachable when <List> <Reason>' -ForEach @(
            foreach ($list in @('IpAddresses', 'MacAddresses', 'Neighbors')) {
                @{ List = $list; Reason = 'got shorter without SNMP'; Stopped = $true }
                @{ List = $list; Reason = 'got longer with SNMP'; Stopped = $false }
            }
        ) {
            $full = @{ Id = 'mac:00a0c9000001'; IpAddress = '198.18.1.5'; MacAddress = '00a0c9000001' }
            $links = @($link)
            switch ($List) {
                'IpAddresses' { $full.IpAddress = '198.18.1.5', '198.18.1.6', '198.18.1.7' }
                'MacAddresses' { $full.MacAddress = '00a0c9000001', '00a0c9000002', '00a0c9000003' }
                'Neighbors' { $links = @($link, @{ SourceId = 'mac:00a0c9000001'; SourcePort = 'Gi2'; TargetId = 'mac:00a0c9000003' }) }
            }

            $diff = if ($Stopped) {
                Get-TestDiff -Reference $full -ReferenceLink $links -Difference $silent -DifferenceLink $link
            } else {
                Get-TestDiff -Reference $silent -ReferenceLink $link -Difference $full -DifferenceLink $links
            }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Changed mac:00a0c9000001 (SnmpReachable)')
            # The links themselves are compared as they are.
            $diff.LinksAdded.Length + $diff.LinksRemoved.Length | Should-Be ($List -eq 'Neighbors' ? 1 : 0)
        }

        It 'reports a list with a new item, also when other items are missing' {
            $full = @{ Id = 'mac:00a0c9000001'; IpAddress = '198.18.1.5', '198.18.1.6'; MacAddress = '00a0c9000001' }
            $moved = $silent.Clone()
            $moved.IpAddress = '198.18.1.5', '198.18.1.9'

            $diff = Get-TestDiff -Reference $full -Difference $moved

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @('Changed mac:00a0c9000001 (IpAddresses, SnmpReachable)')
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].Old -Expected @('198.18.1.5', '198.18.1.6')
            Assert-MiraTestSequence -Actual $diff.Changed[0].Properties[0].New -Expected @('198.18.1.5', '198.18.1.9')
        }

        It 'reports a shorter list when the device answers in both scans, also when its data is incomplete' {
            $full = @{ Id = 'mac:00a0c9000001'; IpAddress = '198.18.1.5', '198.18.1.6'; MacAddress = '00a0c9000001', '00a0c9000002' }
            $partial = @{ Id = 'mac:00a0c9000001'; IpAddress = '198.18.1.5'; MacAddress = '00a0c9000001'; EventCode = 'SNMP_WALK_PARTIAL' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $full -Difference $partial)) -Expected @('Changed mac:00a0c9000001 (IpAddresses, MacAddresses)')
        }

        It 'reports a shorter list when the device answers in neither scan' {
            $full = $silent.Clone()
            $full.IpAddress = '198.18.1.5', '198.18.1.6'

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $full -Difference $silent)) -Expected @('Changed mac:00a0c9000001 (IpAddresses)')
        }

        It 'reports a property that the device no longer gives when it answers in both scans' {
            $empty = @{ Id = 'mac:00a0c9000001'; IpAddress = '198.18.1.5'; MacAddress = '00a0c9000001' }

            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff (Get-TestDiff -Reference $answered -Difference $empty)) -Expected @(
                'Changed mac:00a0c9000001 (Name, Model, Description, SerialNumber, Interfaces, Level)'
            )
        }
    }

    Context 'links' {
        BeforeAll {
            $script:devices = @(
                @{ Id = 'mac:00a0c9000001' }
                @{ Id = 'mac:00a0c9000002' }
                @{ Id = 'mac:00a0c9000003' }
            )
        }

        It 'reports a switch that moved to another one' {
            $old = @{ SourceId = 'mac:00a0c9000001'; SourcePort = 'Gi1'; TargetId = 'mac:00a0c9000003'; TargetPort = 'Te1' }
            $new = @{ SourceId = 'mac:00a0c9000002'; SourcePort = 'Gi5'; TargetId = 'mac:00a0c9000003'; TargetPort = 'Te1' }

            $diff = Get-TestDiff -Reference $devices -Difference $devices -ReferenceLink $old -DifferenceLink $new

            $diff.LinksRemoved.Length | Should-Be 1
            $diff.LinksRemoved[0].SourceId | Should-Be 'mac:00a0c9000001'
            $diff.LinksAdded.Length | Should-Be 1
            $diff.LinksAdded[0].SourceId | Should-Be 'mac:00a0c9000002'
            Assert-MiraTestSequence -Actual @(Get-ChangeText -Diff $diff) -Expected @(
                'Changed mac:00a0c9000001 (Neighbors)', 'Changed mac:00a0c9000002 (Neighbors)', 'Changed mac:00a0c9000003 (Neighbors)'
            )
            Assert-MiraTestSequence -Actual $diff.Changed[2].Properties[0].Old -Expected @('mac:00a0c9000001')
            Assert-MiraTestSequence -Actual $diff.Changed[2].Properties[0].New -Expected @('mac:00a0c9000002')
        }

        It 'reports a link on another port, while the neighbors stay the same' {
            $old = @{ SourceId = 'mac:00a0c9000001'; SourcePort = 'Gi1'; TargetId = 'mac:00a0c9000002'; TargetPort = 'Te1' }
            $new = @{ SourceId = 'mac:00a0c9000001'; SourcePort = 'Gi2'; TargetId = 'mac:00a0c9000002'; TargetPort = 'Te1' }

            $diff = Get-TestDiff -Reference $devices -Difference $devices -ReferenceLink $old -DifferenceLink $new

            $diff.LinksAdded[0].SourcePort | Should-Be 'Gi2'
            $diff.LinksRemoved[0].SourcePort | Should-Be 'Gi1'
            $diff.Changed.Length | Should-Be 0
        }

        It 'finds the same link when it was read from the other end' {
            $old = @{ SourceId = 'mac:00a0c9000001'; SourcePort = 'Gi1'; TargetId = 'mac:00a0c9000002'; TargetPort = 'Te1' }
            $new = @{ SourceId = 'mac:00a0c9000002'; SourcePort = 'Te1'; TargetId = 'mac:00a0c9000001'; TargetPort = 'Gi1' }

            $diff = Get-TestDiff -Reference $devices -Difference $devices -ReferenceLink $old -DifferenceLink $new

            $diff.LinksAdded.Length + $diff.LinksRemoved.Length + $diff.Changed.Length | Should-Be 0
        }

        It 'finds the links of a device that got a new id' {
            $old = @(
                @{ Id = 'basemac:00a0c9000001' }
                @{ Id = 'mac:00a0c9000002' }
            )
            $oldLinks = @(
                @{ SourceId = 'basemac:00a0c9000001'; SourcePort = 'Gi1'; TargetId = 'mac:00a0c9000002'; TargetPort = 'Te1' }
                @{ SourceId = 'basemac:00a0c9000001'; TargetId = 'subnet:198.18.1.0/24'; Kind = 'Subnet' }
            )
            $newLinks = @(
                @{ SourceId = 'mac:00a0c9000001'; SourcePort = 'Gi1'; TargetId = 'mac:00a0c9000002'; TargetPort = 'Te1' }
                @{ SourceId = 'mac:00a0c9000001'; TargetId = 'subnet:198.18.1.0/24'; Kind = 'Subnet' }
            )

            $diff = Get-TestDiff -Reference $old -Difference $devices[0, 1] -ReferenceLink $oldLinks -DifferenceLink $newLinks

            $diff.LinksAdded.Length + $diff.LinksRemoved.Length + $diff.Changed.Length + $diff.Added.Length + $diff.Removed.Length | Should-Be 0
        }

        It 'keeps the ids of the reference scan in a removed link' {
            $old = @{ SourceId = 'basemac:00a0c9000001'; TargetId = 'mac:00a0c9000002' }

            $diff = Get-TestDiff -Reference @{ Id = 'basemac:00a0c9000001' }, $devices[1] -Difference $devices[0, 1] -ReferenceLink $old

            $diff.LinksRemoved[0].SourceId | Should-Be 'basemac:00a0c9000001'
            # The neighbor itself has its new id, as in the newer scan.
            Assert-MiraTestSequence -Actual $diff.Changed[1].Properties[0].Old -Expected @('mac:00a0c9000001')
        }
    }
}
