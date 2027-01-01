# The storage contract of plan section 5.7, run against every backend that has a fixture in Storage/
# (see Storage/Dummy.ps1 for its fields). Every test starts with an empty data root under TestDrive.
# Write-MiraLog is mocked to record what the backend logs.

BeforeDiscovery {
    $script:storageCases = @(
        foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'Storage') -Filter '*.ps1' -File | Sort-Object -Property Name)) {
            $fixture = & $file.FullName
            @{ Name = $fixture.Name; File = $file.FullName }
        }
    )
}

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Storage contract fixtures' {
    BeforeAll {
        $script:registered = [string[]]@(InModuleScope $MiraModuleName { Get-MiraStorage | ForEach-Object -Process { $_.Name } })
        $script:fixtures = @(
            foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'Storage') -Filter '*.ps1' -File)) {
                & $file.FullName
            }
        )
    }

    It 'has a fixture for every backend of the module' {
        [string[]] $names = @($script:fixtures | ForEach-Object -Process { $_.Name })

        Assert-MiraTestSequence -Actual @($script:registered | Where-Object -FilterScript { $_ -notin $names }) -Expected @()
    }

    It 'has no fixture of a backend that the module does not register, except test backends with a Setup' {
        [string[]] $orphans = @($script:fixtures | Where-Object -FilterScript { -not $_.ContainsKey('Setup') -and $_.Name -notin $script:registered } | ForEach-Object -Process { $_.Name })

        Assert-MiraTestSequence -Actual $orphans -Expected @()
    }
}

Describe 'Storage contract: <Name>' -ForEach $script:storageCases {
    BeforeAll {
        $script:fixture = & $File
        if ($script:fixture.ContainsKey('Setup')) {
            InModuleScope $MiraModuleName $script:fixture.Setup
        }

        # From old to new. The last two started in the same second.
        $script:scanIds = @('20261229T080000Z-ffffffff', '20261230T101500Z-0000000a', '20261230T101500Z-0000000b')

        function Invoke-TestStorage {
            # Runs one command of the backend: Save, Read, List or Remove. Returns its output, the error
            # that stopped it and what it logged.
            param([Parameter(Mandatory)] [string] $Operation, [hashtable] $Parameter = @{})
            InModuleScope $MiraModuleName -Parameters @{ Backend = $script:fixture.Name; Operation = $Operation; Parameter = $Parameter } {
                param($Backend, $Operation, $Parameter)
                $script:ContractLog = [System.Collections.Generic.List[hashtable]]::new()
                Mock Write-MiraLog { $script:ContractLog.Add([hashtable]$PesterBoundParameters) }
                $thrown = $null
                $output = @()
                try {
                    $output = @(& (Get-MiraStorage -Name $Backend).$Operation @Parameter)
                } catch {
                    $thrown = $_
                }
                [pscustomobject]@{ Output = $output; Thrown = $thrown; Log = $script:ContractLog.ToArray() }
            }
        }

        function Save-TestScan {
            # Saves one snapshot per scan id and returns the paths.
            param([Parameter(Mandatory)] [string[]] $ScanId)
            foreach ($id in $ScanId) {
                $result = Invoke-TestStorage -Operation 'Save' -Parameter @{ Snapshot = (New-MiraTestSnapshot -ScanId $id) }
                if ($result.Thrown) { throw $result.Thrown }
                $result.Output
            }
        }

        function Get-TestListedId {
            # The scan ids that List returns, in its order.
            , [string[]]@((Invoke-TestStorage -Operation 'List').Output | ForEach-Object -Process { $_.ScanId })
        }
    }

    BeforeEach {
        # A new folder for each test, because MIRA remembers which data roots it has checked.
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
    }

    It 'has the parameters of the contract' {
        $commands = InModuleScope $MiraModuleName -Parameters @{ Backend = $Name } {
            param($Backend)
            $storage = Get-MiraStorage -Name $Backend
            @{
                Save   = (Get-Command -Name $storage.Save).Parameters
                Read   = (Get-Command -Name $storage.Read).Parameters
                Remove = (Get-Command -Name $storage.Remove).Parameters
            }
        }

        $commands.Save.ContainsKey('Snapshot') | Should-BeTrue
        $commands.Read.ContainsKey('ScanId') | Should-BeTrue
        $commands.Remove.ContainsKey('ScanId') | Should-BeTrue
    }

    It 'Save returns the full path of a file under the data root' {
        $paths = @(Save-TestScan -ScanId $script:scanIds[0])

        $paths.Count | Should-Be 1
        Should-HaveType -Actual $paths[0] -Expected ([string])
        [System.IO.Path]::IsPathFullyQualified($paths[0]) | Should-BeTrue
        # GetFullPath: on Windows the temp folder can have a short name such as RUNNER~1.
        [string] $root = [System.IO.Path]::GetFullPath($env:MIRA_HOME) + [System.IO.Path]::DirectorySeparatorChar
        $paths[0].StartsWith($root, [System.StringComparison]::Ordinal) | Should-BeTrue
        Test-Path -LiteralPath $paths[0] -PathType Leaf | Should-BeTrue
    }

    It 'Save gives every folder mode 700 and every file mode 600' -Skip:$IsWindows {
        $null = Save-TestScan -ScanId $script:scanIds[0]

        $items = @(Get-Item -LiteralPath $env:MIRA_HOME) + @(Get-ChildItem -LiteralPath $env:MIRA_HOME -Recurse -Force)
        $modes = @($items | ForEach-Object -Process { '{0} {1}' -f ($_.PSIsContainer ? 'folder' : 'file'), [System.Convert]::ToString([int]$_.UnixFileMode, 8) } | Sort-Object -Unique)

        Assert-MiraTestSequence -Actual $modes -Expected @('file 600', 'folder 700')
    }

    It 'Read returns exactly the snapshot that was saved' {
        # The same JSON text: no value, no type of a list and no order may change. The times stay text.
        $saved = New-MiraTestSnapshot -ScanId $script:scanIds[0]
        $null = Save-TestScan -ScanId $script:scanIds[0]

        $result = Invoke-TestStorage -Operation 'Read' -Parameter @{ ScanId = $script:scanIds[0] }

        $result.Thrown | Should-BeNull
        $result.Output.Count | Should-Be 1
        $actual = ConvertTo-Json -InputObject $result.Output[0] -Depth 12
        [string]::Equals($actual, (ConvertTo-Json -InputObject $saved -Depth 12), [System.StringComparison]::Ordinal) | Should-BeTrue
        Should-HaveType -Actual $result.Output[0].StartedAt -Expected ([string])
        Should-HaveType -Actual $result.Output[0].Devices[0].LastSeen -Expected ([string])
    }

    It 'Read restores the type names' {
        $null = Save-TestScan -ScanId $script:scanIds[0]

        $snapshot = (Invoke-TestStorage -Operation 'Read' -Parameter @{ ScanId = $script:scanIds[0] }).Output[0]

        $snapshot.PSObject.TypeNames[0] | Should-Be 'Mira.Snapshot'
        foreach ($device in $snapshot.Devices) { $device.PSObject.TypeNames[0] | Should-Be 'Mira.Device' }
        foreach ($interface in $snapshot.Devices[1].Interfaces) { $interface.PSObject.TypeNames[0] | Should-Be 'Mira.Interface' }
        foreach ($link in $snapshot.Links) { $link.PSObject.TypeNames[0] | Should-Be 'Mira.Link' }
    }

    It 'Save replaces a snapshot with the same scan id' {
        $null = Save-TestScan -ScanId $script:scanIds[0]
        $changed = New-MiraTestSnapshot -ScanId $script:scanIds[0]
        $changed.Summary.WarningCount = 99

        $second = Invoke-TestStorage -Operation 'Save' -Parameter @{ Snapshot = $changed }
        $read = Invoke-TestStorage -Operation 'Read' -Parameter @{ ScanId = $script:scanIds[0] }

        $second.Thrown | Should-BeNull
        $read.Output[0].Summary.WarningCount | Should-Be 99
        Assert-MiraTestSequence -Actual (Get-TestListedId) -Expected @($script:scanIds[0])
    }

    It 'List returns nothing without snapshots' {
        $result = Invoke-TestStorage -Operation 'List'

        $result.Thrown | Should-BeNull
        $result.Output.Count | Should-Be 0
        $result.Log.Count | Should-Be 0
    }

    It 'List returns the scans newest first, whatever the order in which they were saved' {
        $null = Save-TestScan -ScanId $script:scanIds[1], $script:scanIds[2], $script:scanIds[0]

        Assert-MiraTestSequence -Actual (Get-TestListedId) -Expected @($script:scanIds[2], $script:scanIds[1], $script:scanIds[0])
    }

    It 'List returns the values of the snapshot, and $null for the comparison that it does not hold' {
        $path = @(Save-TestScan -ScanId $script:scanIds[0])[0]

        $summary = (Invoke-TestStorage -Operation 'List').Output[0]

        $summary.PSObject.TypeNames[0] | Should-Be 'Mira.ScanSummary'
        $summary.StartedAt | Should-Be '2026-12-29T08:00:00.0000000Z'
        $summary.FinishedAt | Should-Be '2026-12-29T08:01:42.5000000Z'
        $summary.DurationSeconds | Should-Be 102.5
        Assert-MiraTestSequence -Actual $summary.Subnets -Expected @('198.18.1.0/24', '198.18.2.7')
        Assert-MiraTestSequence -Actual $summary.Exclude -Expected @('198.18.1.128/25')
        $summary.AddressesInScope | Should-Be 128
        $summary.DevicesFound | Should-Be 3
        $summary.UnmanagedNeighbors | Should-Be 1
        $summary.SnmpDevices | Should-Be 2
        $summary.WarningCount | Should-Be 3
        $summary.ErrorCount | Should-Be 1
        $summary.TopologyMode | Should-Be 'Hierarchical'
        $summary.SnapshotPath | Should-Be $path
        $summary.Added | Should-BeNull
        $summary.Removed | Should-BeNull
        $summary.Changed | Should-BeNull
    }

    It 'Remove removes one snapshot, leaves the others and returns nothing' {
        $null = Save-TestScan -ScanId $script:scanIds

        $result = Invoke-TestStorage -Operation 'Remove' -Parameter @{ ScanId = $script:scanIds[1] }
        $read = Invoke-TestStorage -Operation 'Read' -Parameter @{ ScanId = $script:scanIds[1] }

        $result.Thrown | Should-BeNull
        $result.Output.Count | Should-Be 0
        $read.Thrown.FullyQualifiedErrorId | Should-BeLikeString 'SNAPSHOT_NOT_FOUND,*'
        Assert-MiraTestSequence -Actual (Get-TestListedId) -Expected @($script:scanIds[2], $script:scanIds[0])
    }

    It '<Operation> fails with SNAPSHOT_NOT_FOUND for a scan that does not exist' -ForEach @(
        @{ Operation = 'Read' }
        @{ Operation = 'Remove' }
    ) {
        $null = Save-TestScan -ScanId $script:scanIds[0]

        $result = Invoke-TestStorage -Operation $Operation -Parameter @{ ScanId = $script:scanIds[1] }

        $result.Thrown.FullyQualifiedErrorId | Should-BeLikeString 'SNAPSHOT_NOT_FOUND,*'
        Assert-MiraTestSequence -Actual (Get-TestListedId) -Expected @($script:scanIds[0])
    }

    It '<Operation> refuses <Reason> as a scan id' -ForEach @(
        foreach ($operation in @('Read', 'Remove')) {
            @{ Operation = $operation; Reason = 'a path'; ScanId = '../20261229T080000Z-ffffffff' }
            @{ Operation = $operation; Reason = 'an id with a line feed at the end'; ScanId = "20261229T080000Z-ffffffff`n" }
            @{ Operation = $operation; Reason = 'an id in upper case'; ScanId = '20261229T080000Z-FFFFFFFF' }
            @{ Operation = $operation; Reason = 'a wildcard'; ScanId = '*' }
        }
    ) {
        $null = Save-TestScan -ScanId $script:scanIds[0]

        $result = Invoke-TestStorage -Operation $Operation -Parameter @{ ScanId = $ScanId }

        $result.Thrown.Exception.Message | Should-BeLikeString '*is not a scan id*'
        Assert-MiraTestSequence -Actual (Get-TestListedId) -Expected @($script:scanIds[0])
    }

    It 'Read fails with SNAPSHOT_INVALID and the path when the stored data is damaged' {
        $path = @(Save-TestScan -ScanId $script:scanIds[0])[0]
        & $script:fixture.Damage -Path $path -ScanId $script:scanIds[0]

        $result = Invoke-TestStorage -Operation 'Read' -Parameter @{ ScanId = $script:scanIds[0] }

        $result.Output.Count | Should-Be 0
        $result.Thrown.FullyQualifiedErrorId | Should-BeLikeString 'SNAPSHOT_INVALID,*'
        $result.Thrown.Exception.Message.Contains($path) | Should-BeTrue
    }

    It 'Read fails with SNAPSHOT_VERSION_UNSUPPORTED and the path for a snapshot of a newer version' {
        $path = @(Save-TestScan -ScanId $script:scanIds[0])[0]
        & $script:fixture.RaiseVersion -Path $path -ScanId $script:scanIds[0]

        $result = Invoke-TestStorage -Operation 'Read' -Parameter @{ ScanId = $script:scanIds[0] }

        $result.Output.Count | Should-Be 0
        $result.Thrown.FullyQualifiedErrorId | Should-BeLikeString 'SNAPSHOT_VERSION_UNSUPPORTED,*'
        $result.Thrown.Exception.Message.Contains($path) | Should-BeTrue
    }

    It 'Save refuses a snapshot whose scan id was changed to <Reason>, and writes nothing' -ForEach @(
        @{ Reason = 'a path'; ScanId = '../20261229T080000Z-ffffffff' }
        @{ Reason = 'an id with a line feed at the end'; ScanId = "20261229T080000Z-ffffffff`n" }
        @{ Reason = 'an id in upper case'; ScanId = '20261229T080000Z-FFFFFFFF' }
    ) {
        $snapshot = New-MiraTestSnapshot -ScanId $script:scanIds[0]
        $snapshot.ScanId = $ScanId

        $result = Invoke-TestStorage -Operation 'Save' -Parameter @{ Snapshot = $snapshot }

        $result.Thrown.Exception.Message | Should-BeLikeString '*is not a scan id*'
        @(Get-ChildItem -LiteralPath $env:MIRA_HOME -Recurse -File -Force -ErrorAction Ignore).Count | Should-Be 0
    }

    It 'List skips a snapshot with <Reason>, with one SNAPSHOT_INVALID entry in the log, and returns the others' -ForEach @(
        @{ Reason = 'damaged data'; Field = 'Damage' }
        @{ Reason = 'a start time that does not exist'; Field = 'DamageStart' }
    ) {
        $paths = @(Save-TestScan -ScanId $script:scanIds)
        & $script:fixture[$Field] -Path $paths[1] -ScanId $script:scanIds[1]

        $result = Invoke-TestStorage -Operation 'List'

        $result.Thrown | Should-BeNull
        Assert-MiraTestSequence -Actual @($result.Output | ForEach-Object -Process { $_.ScanId }) -Expected @($script:scanIds[2], $script:scanIds[0])
        @($result.Log | Where-Object -FilterScript { $_['EventCode'] -ceq 'SNAPSHOT_INVALID' }).Count | Should-Be 1
    }
}
