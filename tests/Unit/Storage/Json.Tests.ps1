# Tests of the JSON storage backend that go further than the storage contract (plan section 5.7).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $script:scanId = '20261230T101500Z-1a2b3c4d'

    function Save-TestSnapshot {
        # Saves a snapshot and returns its path. The default is the test snapshot.
        param([object] $Snapshot = (New-MiraTestSnapshot -ScanId $script:scanId))
        InModuleScope $MiraModuleName -Parameters @{ Snapshot = $Snapshot } {
            param($Snapshot)
            Save-MiraJsonSnapshot -Snapshot $Snapshot
        }
    }

    function Read-TestSnapshot {
        param([string] $ScanId = $script:scanId)
        InModuleScope $MiraModuleName -Parameters @{ ScanId = $ScanId } {
            param($ScanId)
            Read-MiraJsonSnapshot -ScanId $ScanId
        }
    }

    function Get-TestReadError {
        # The error that stops Read.
        param([string] $ScanId = $script:scanId)
        try {
            $null = Read-TestSnapshot -ScanId $ScanId
        } catch {
            return $_
        }
        throw "Read accepted the snapshot $ScanId."
    }

    function Invoke-TestList {
        # Runs List with a mocked log. Returns the summaries and the log entries.
        InModuleScope $MiraModuleName {
            $script:ListLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:ListLog.Add([hashtable]$PesterBoundParameters) }
            $scans = @(Get-MiraJsonScanSummary)
            [pscustomobject]@{ Scans = $scans; Log = $script:ListLog.ToArray() }
        }
    }

    function Edit-TestText {
        # Replaces one text in a file, and fails when it is not there.
        param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [string] $Find, [string] $Replace)
        $text = [System.IO.File]::ReadAllText($Path)
        if (-not $text.Contains($Find)) { throw "'$Find' is not in $Path." }
        [System.IO.File]::WriteAllText($Path, $text.Replace($Find, $Replace))
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Save-MiraJsonSnapshot' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
    }

    It 'writes scans/<ScanId>.json and leaves no other file' {
        $path = Save-TestSnapshot

        $path | Should-Be ([System.IO.Path]::GetFullPath((Join-Path -Path $env:MIRA_HOME -ChildPath 'scans' -AdditionalChildPath "$script:scanId.json")))
        @(Get-ChildItem -LiteralPath $env:MIRA_HOME -Recurse -File -Force).Count | Should-Be 1
    }

    It 'writes exactly the golden file, without a warning about the depth' {
        $golden = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'tests/Fixtures/snapshots/snapshot.v1.json'

        $output = @(Save-TestSnapshot 3>&1)

        $output.Count | Should-Be 1
        Assert-MiraTestGoldenText -Actual ([System.IO.File]::ReadAllText($output[0])) -GoldenPath $golden
    }

    It 'sorts devices and links by id, case-sensitive, and does not change the snapshot that it got' {
        $snapshot = New-MiraTestSnapshot -ScanId $script:scanId
        $snapshot.Devices[0].Id = 'chassis:7:b'
        $snapshot.Devices[1].Id = 'chassis:7:B'
        $snapshot.Devices[2].Id = 'chassis:7:a'
        $snapshot.Links = @($snapshot.Links[1], $snapshot.Links[0])

        $null = Save-TestSnapshot -Snapshot $snapshot
        $stored = Read-TestSnapshot

        Assert-MiraTestSequence -Actual $stored.Devices.Id -Expected @('chassis:7:B', 'chassis:7:a', 'chassis:7:b', 'mac:00a0c9000099')
        Assert-MiraTestSequence -Actual $stored.Links.Id -Expected @('link-1', 'link-2')
        Assert-MiraTestSequence -Actual $snapshot.Devices.Id -Expected @('chassis:7:b', 'chassis:7:B', 'chassis:7:a', 'mac:00a0c9000099')
        Assert-MiraTestSequence -Actual $snapshot.Links.Id -Expected @('link-2', 'link-1')
    }

    It 'gives the same bytes when a snapshot is read and saved again' {
        $path = Save-TestSnapshot
        $before = [System.IO.File]::ReadAllBytes($path)
        $snapshot = Read-TestSnapshot
        Remove-Item -LiteralPath $path

        $null = Save-TestSnapshot -Snapshot $snapshot

        [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($path)) | Should-Be ([System.Convert]::ToBase64String($before))
    }

    It 'keeps the lists of a scan that found nothing' {
        $snapshot = New-MiraTestSnapshot -ScanId $script:scanId
        $snapshot.Devices = @()
        $snapshot.Links = @()

        $null = Save-TestSnapshot -Snapshot $snapshot
        $stored = Read-TestSnapshot

        Should-HaveType -Actual $stored.Devices -Expected ([object[]])
        $stored.Devices.Count | Should-Be 0
        $stored.Links.Count | Should-Be 0
    }

    It 'logs SNAPSHOT_SAVED with the path and the number of devices' {
        $result = InModuleScope $MiraModuleName -Parameters @{ Snapshot = (New-MiraTestSnapshot) } {
            param($Snapshot)
            $script:SaveLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:SaveLog.Add([hashtable]$PesterBoundParameters) }
            $path = Save-MiraJsonSnapshot -Snapshot $Snapshot
            @{ Path = $path; Log = $script:SaveLog }
        }

        $result.Log.Count | Should-Be 1
        $result.Log[0].EventCode | Should-Be 'SNAPSHOT_SAVED'
        Assert-MiraTestSequence -Actual $result.Log[0].ArgumentList -Expected @($result.Path, 4)
    }

    It 'stops and returns no path when the data root is refused, also without a try around the call' {
        $env:MIRA_HOME = 'relative/mira'

        $result = Invoke-MiraInNewProcess -Command "Import-Module -Name '$PSScriptRoot/../../Helpers/TestHelpers.psm1'; Save-MiraJsonSnapshot -Snapshot (New-MiraTestSnapshot); `"succeeded: `$?`""

        $result.ErrorId | Should-BeLikeString 'CONFIG_INVALID,*'
        $result.Output | Should-Be 'succeeded: False'
    }
}

Describe 'Save-MiraJsonSnapshot in a scans/ folder that exists' -Skip:$IsWindows {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        $script:scans = Split-Path -Path (Save-TestSnapshot) -Parent
        $script:newSnapshot = New-MiraTestSnapshot -ScanId '20261231T101500Z-1a2b3c4d'
    }

    It 'writes nothing when scans/ is a symbolic link' {
        $target = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        Move-Item -LiteralPath $script:scans -Destination $target
        $null = New-Item -ItemType SymbolicLink -Path $script:scans -Target $target

        $thrown = $null
        try { $null = Save-TestSnapshot -Snapshot $script:newSnapshot } catch { $thrown = $_ }

        $thrown.FullyQualifiedErrorId | Should-Be 'STORAGE_FOLDER_UNSAFE,Save-MiraJsonSnapshot'
        $thrown.Exception.Message | Should-BeLikeString "*$($script:scans)*"
        Assert-MiraTestSequence -Actual @((Get-ChildItem -LiteralPath $target -Force).Name) -Expected @("$script:scanId.json")
    }

    It 'writes nothing when scans/ belongs to another user' {
        $thrown = InModuleScope $MiraModuleName -Parameters @{ Snapshot = $script:newSnapshot } {
            param($Snapshot)
            # Another current user, because a test cannot give the folder to another one.
            [long] $otherId = (Get-MiraCurrentUserId) + 1
            Mock Get-MiraCurrentUserId { $otherId }
            # The data root then belongs to another user too, which MIRA warns about.
            Mock Write-MiraLog
            try { $null = Save-MiraJsonSnapshot -Snapshot $Snapshot 3>$null } catch { $_ }
        }

        $thrown.FullyQualifiedErrorId | Should-Be 'STORAGE_FOLDER_UNSAFE,Save-MiraJsonSnapshot'
        Assert-MiraTestSequence -Actual @((Get-ChildItem -LiteralPath $script:scans -Force).Name) -Expected @("$script:scanId.json")
    }

    It 'writes nothing when the current user is unknown' {
        $thrown = InModuleScope $MiraModuleName -Parameters @{ Snapshot = $script:newSnapshot } {
            param($Snapshot)
            # The data root asks for the user too. Only the check of scans/ is tested here.
            Mock Get-MiraDataRoot { $env:MIRA_HOME }
            Mock Get-MiraCurrentUserId { throw 'The current user is unknown.' }
            try { $null = Save-MiraJsonSnapshot -Snapshot $Snapshot } catch { $_ }
        }

        "$thrown" | Should-BeLikeString '*The current user is unknown.*'
        Assert-MiraTestSequence -Actual @((Get-ChildItem -LiteralPath $script:scans -Force).Name) -Expected @("$script:scanId.json")
    }
}

Describe 'Read-MiraJsonSnapshot' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        $script:path = Save-TestSnapshot
    }

    It 'reads the golden file, so files of earlier versions stay readable' {
        Copy-Item -LiteralPath (Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'tests/Fixtures/snapshots/snapshot.v1.json') -Destination $script:path

        (Read-TestSnapshot).Devices.Count | Should-Be 4
    }

    It 'names the scan and the folder when the scan does not exist' {
        $failure = Get-TestReadError -ScanId '20261230T101500Z-00000000'

        $failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_NOT_FOUND,Read-MiraJsonSnapshot'
        $failure.Exception.Message.Contains('20261230T101500Z-00000000') | Should-BeTrue
        $failure.Exception.Message.Contains((Split-Path -Path $script:path -Parent)) | Should-BeTrue
    }

    It 'fails with SNAPSHOT_NOT_FOUND when nothing was ever saved' {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'never-used'

        (Get-TestReadError).FullyQualifiedErrorId | Should-Be 'SNAPSHOT_NOT_FOUND,Read-MiraJsonSnapshot'
        Test-Path -LiteralPath $env:MIRA_HOME | Should-BeFalse
    }

    It 'fails with SNAPSHOT_INVALID, the path and the reason for <Reason>' -ForEach @(
        @{ Reason = 'a value that the schema refuses'; Find = '"Role": "Router"'; Replace = '"Role": "Server"'; Expected = "*'/Devices/1/Role'*" }
        @{ Reason = 'a missing property'; Find = '"ErrorCount": 1,'; Replace = ''; Expected = '*"ErrorCount"*' }
        @{ Reason = 'the scan id of another scan'; Find = '20261230T101500Z-1a2b3c4d'; Replace = '20261230T101500Z-ffffffff'; Expected = '*20261230T101500Z-ffffffff*' }
    ) {
        Edit-TestText -Path $script:path -Find $Find -Replace $Replace

        $failure = Get-TestReadError

        $failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Read-MiraJsonSnapshot'
        $failure.Exception.Message.Contains($script:path) | Should-BeTrue
        $failure.Exception.Message | Should-BeLikeString $Expected
        $failure.TargetObject | Should-Be $script:path
    }

    It 'fails with SNAPSHOT_INVALID for an empty file' {
        [System.IO.File]::WriteAllText($script:path, '')

        (Get-TestReadError).FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Read-MiraJsonSnapshot'
    }

    It 'shows control characters of the file as text in the message' {
        Edit-TestText -Path $script:path -Find '"MiraVersion": "1.0.0",' -Replace '"MiraVersion": "1.0.0", "\u001b[2J": 1,'

        $message = (Get-TestReadError).Exception.Message

        $message.Contains([char]0x1B) | Should-BeFalse
    }

    It 'upgrades a snapshot of version 0 to version 1, and does not change the file' {
        $fixture = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'tests/Fixtures/snapshots/snapshot.v0.json'
        Copy-Item -LiteralPath $fixture -Destination $script:path

        $run = InModuleScope $MiraModuleName -Parameters @{ ScanId = $script:scanId } {
            param($ScanId)
            function Edit-TestSnapshotV0 {
                param($Snapshot)
                foreach ($device in $Snapshot['Devices']) {
                    $device['PrimaryIp'] = $device['Ip']
                    $device.Remove('Ip')
                }
                $Snapshot['Links'] = @()
            }
            $script:ReadLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:ReadLog.Add([hashtable]$PesterBoundParameters) }
            $saved = $script:MiraSnapshotMigrations
            $script:MiraSnapshotMigrations = @{ 0 = 'Edit-TestSnapshotV0' }
            try {
                @{ Snapshot = Read-MiraJsonSnapshot -ScanId $ScanId; Log = $script:ReadLog.ToArray() }
            } finally {
                $script:MiraSnapshotMigrations = $saved
            }
        }

        $snapshot = $run.Snapshot
        $snapshot.SchemaVersion | Should-Be 1
        $snapshot.StartedAt | Should-Be '2026-12-30T10:15:00.0000000Z'
        Assert-MiraTestSequence -Actual $snapshot.Parameters.Subnets -Expected @('198.18.1.0/24')
        $snapshot.PSTypeNames[0] | Should-Be 'Mira.Snapshot'
        $snapshot.Devices.Count | Should-Be 1
        $snapshot.Devices[0].PSTypeNames[0] | Should-Be 'Mira.Device'
        $snapshot.Devices[0].PrimaryIp | Should-Be '198.18.1.1'
        $snapshot.Links.Count | Should-Be 0
        $run.Log.Count | Should-Be 1
        $run.Log[0].EventCode | Should-Be 'SNAPSHOT_MIGRATED'
        $run.Log[0].ArgumentList[0] | Should-Be $script:path
        [System.IO.File]::ReadAllText($script:path) | Should-Be ([System.IO.File]::ReadAllText($fixture))
    }

    It 'checks an upgraded snapshot against the schema' {
        Edit-TestText -Path $script:path -Find '"SchemaVersion": 1,' -Replace '"SchemaVersion": 0, "Old": 1,'

        $failure = InModuleScope $MiraModuleName -Parameters @{ ScanId = $script:scanId } {
            param($ScanId)
            function Edit-TestSnapshotNothing { param($Snapshot) $null = $Snapshot }
            $saved = $script:MiraSnapshotMigrations
            $script:MiraSnapshotMigrations = @{ 0 = 'Edit-TestSnapshotNothing' }
            try {
                Read-MiraJsonSnapshot -ScanId $ScanId
            } catch {
                $_
            } finally {
                $script:MiraSnapshotMigrations = $saved
            }
        }

        $failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Read-MiraJsonSnapshot'
        $failure.Exception.Message | Should-BeLikeString "*'/Old'*"
    }

    It 'fails with SNAPSHOT_VERSION_UNSUPPORTED for a snapshot of version 99, whatever else is in it' {
        Edit-TestText -Path $script:path -Find '"SchemaVersion": 1,' -Replace '"SchemaVersion": 99, "New": 1, "new": 2,'

        $failure = Get-TestReadError

        $failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_VERSION_UNSUPPORTED,Read-MiraJsonSnapshot'
        $failure.Exception.Message.Contains($script:path) | Should-BeTrue
        $failure.Exception.Message.Contains('99') | Should-BeTrue
        $failure.ErrorDetails.RecommendedAction | Should-BeLikeString '*Update MIRA*'
    }

    It 'fails with SNAPSHOT_INVALID and the path when the data of another version cannot be parsed' {
        Edit-TestText -Path $script:path -Find '"SchemaVersion": 1,' -Replace "`"SchemaVersion`": 0, `"Old`": $('1' * 400),"

        $failure = Get-TestReadError

        $failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Read-MiraJsonSnapshot'
        $failure.Exception.Message.Contains($script:path) | Should-BeTrue
    }

    It 'fails with SNAPSHOT_INVALID for <Value> as SchemaVersion' -ForEach @(
        @{ Value = '0' }
        @{ Value = '-1' }
        @{ Value = '1.5' }
        @{ Value = '"99"' }
        @{ Value = 'null' }
    ) {
        Edit-TestText -Path $script:path -Find '"SchemaVersion": 1,' -Replace "`"SchemaVersion`": $Value,"

        (Get-TestReadError).FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Read-MiraJsonSnapshot'
    }

    It 'fails with SNAPSHOT_INVALID when another program holds the file' -Skip:(-not $IsWindows) {
        $stream = [System.IO.File]::Open($script:path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            (Get-TestReadError).FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Read-MiraJsonSnapshot'
        } finally {
            $stream.Dispose()
        }
    }

    It 'fails with SNAPSHOT_INVALID when the schema is <Reason>, because Test-Json then accepts every file' -ForEach @(
        @{ Reason = 'missing'; Schema = $null }
        @{ Reason = 'damaged'; Schema = '{ "type":' }
        @{ Reason = 'empty'; Schema = '' }
    ) {
        $schemaPath = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        if ($null -ne $Schema) { [System.IO.File]::WriteAllText($schemaPath, $Schema) }

        $failure = InModuleScope $MiraModuleName -Parameters @{ ScanId = $script:scanId; SchemaPath = $schemaPath } {
            param($ScanId, $SchemaPath)
            $saved = $script:MiraSnapshotSchemaPath
            $script:MiraSnapshotSchemaPath = $SchemaPath
            try {
                Read-MiraJsonSnapshot -ScanId $ScanId
            } catch {
                $_
            } finally {
                $script:MiraSnapshotSchemaPath = $saved
            }
        }

        $failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Read-MiraJsonSnapshot'
        $failure.Exception.Message.Contains($schemaPath) | Should-BeTrue
    }
}

Describe 'Get-MiraJsonScanSummary' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        $script:otherId = '20261229T080000Z-0000000a'
        $null = Save-TestSnapshot -Snapshot (New-MiraTestSnapshot -ScanId $script:otherId)
        $script:path = Save-TestSnapshot
    }

    It 'skips a file with <Reason>, and warns with the path and the reason' -ForEach @(
        @{ Reason = 'a header ScanId that differs from its name'; Find = '"ScanId": "20261230T101500Z-1a2b3c4d"'; Replace = '"ScanId": "../../20261230T101500Z-1a2b3c4d"'; Expected = '*../../20261230T101500Z-1a2b3c4d*' }
        @{ Reason = 'an object as StartedAt'; Find = '"StartedAt": "2026-12-30T10:15:00.0000000Z"'; Replace = '"StartedAt": {}'; Expected = "*'StartedAt'*" }
        @{ Reason = 'text as SchemaVersion'; Find = '"SchemaVersion": 1'; Replace = '"SchemaVersion": "1"'; Expected = "*'SchemaVersion'*" }
        @{ Reason = 'no MiraVersion'; Find = '"MiraVersion": "1.0.0",'; Replace = ''; Expected = "*'MiraVersion'*" }
        @{ Reason = 'text as Parameters'; Find = '"Parameters": {'; Replace = '"Parameters": "x", "Old": {'; Expected = "*'Parameters.Subnets'*" }
        @{ Reason = 'a number as an exclusion'; Find = '"198.18.1.128/25"'; Replace = '7'; Expected = "*'Parameters.Exclude'*" }
        @{ Reason = 'an escape sequence as a subnet'; Find = '"198.18.1.0/24",'; Replace = '"\u001b[2J",'; Expected = "*'Parameters.Subnets'*" }
        @{ Reason = 'a fraction as DevicesFound'; Find = '"DevicesFound": 3'; Replace = '"DevicesFound": 3.5'; Expected = "*'Summary.DevicesFound'*" }
        @{ Reason = 'null as TopologyMode'; Find = '"TopologyMode": "Hierarchical"'; Replace = '"TopologyMode": null'; Expected = "*'Summary.TopologyMode'*" }
        @{ Reason = 'a negative count'; Find = '"SnmpDevices": 2'; Replace = '"SnmpDevices": -2'; Expected = "*'Summary.SnmpDevices'*" }
        @{ Reason = 'an unknown TopologyMode'; Find = '"TopologyMode": "Hierarchical"'; Replace = '"TopologyMode": "Flat"'; Expected = '*Flat*' }
    ) {
        Edit-TestText -Path $script:path -Find $Find -Replace $Replace

        $result = Invoke-TestList

        Assert-MiraTestSequence -Actual @($result.Scans | ForEach-Object -Process { $_.ScanId }) -Expected @($script:otherId)
        $result.Log.Count | Should-Be 1
        $result.Log[0].EventCode | Should-Be 'SNAPSHOT_INVALID'
        $result.Log[0].Case | Should-Be 'Skipped'
        $result.Log[0].ArgumentList[0] | Should-Be $script:path
        $result.Log[0].ArgumentList[1] | Should-BeLikeString $Expected
    }

    It 'skips a list in place of an object at the top of the file' {
        [System.IO.File]::WriteAllText($script:path, '[]')

        $result = Invoke-TestList

        Assert-MiraTestSequence -Actual @($result.Scans | ForEach-Object -Process { $_.ScanId }) -Expected @($script:otherId)
        $result.Log.Count | Should-Be 1
    }

    It 'ignores <Reason> without a warning' -ForEach @(
        @{ Reason = 'a name in upper case'; Name = '20261230T101500Z-FFFFFFFF.json' }
        @{ Reason = 'an extension in upper case'; Name = '20261230T101500Z-ffffffff.JSON' }
        @{ Reason = 'a temp file of a save'; Name = '20261230T101500Z-ffffffff.json.abcdefgh.tmp' }
        @{ Reason = 'a file without an extension'; Name = '20261230T101500Z-ffffffff' }
        @{ Reason = 'another file'; Name = 'notes.json' }
    ) {
        Copy-Item -LiteralPath $script:path -Destination (Join-Path -Path (Split-Path -Path $script:path -Parent) -ChildPath $Name)

        $result = Invoke-TestList

        $result.Scans.Count | Should-Be 2
        $result.Log.Count | Should-Be 0
    }

    It 'ignores a name with a line feed at the end of the id' -Skip:$IsWindows {
        Copy-Item -LiteralPath $script:path -Destination (Join-Path -Path (Split-Path -Path $script:path -Parent) -ChildPath "20261230T101500Z-ffffffff`n.json")

        $result = Invoke-TestList

        $result.Scans.Count | Should-Be 2
        $result.Log.Count | Should-Be 0
    }

    It 'shows control characters in the name of an ignored file as text with -Verbose' -Skip:$IsWindows {
        Copy-Item -LiteralPath $script:path -Destination (Join-Path -Path (Split-Path -Path $script:path -Parent) -ChildPath "$([char]0x1B)[2J.json")

        $output = InModuleScope $MiraModuleName { Get-MiraJsonScanSummary -Verbose 4>&1 }

        $message = @($output | Where-Object -FilterScript { $_ -is [System.Management.Automation.VerboseRecord] }).Message -join ' '
        $message | Should-BeLikeString '*Ignored*\u001B*2J.json*'
        $message.Contains([char]0x1B) | Should-BeFalse
    }

    It 'ignores a folder with the name of a snapshot' {
        $null = New-Item -ItemType Directory -Path (Join-Path -Path (Split-Path -Path $script:path -Parent) -ChildPath '20261230T101500Z-ffffffff.json')

        $result = Invoke-TestList

        $result.Scans.Count | Should-Be 2
        $result.Log.Count | Should-Be 0
    }

    It 'lists a snapshot of a newer version whose header is readable' {
        Edit-TestText -Path $script:path -Find '"SchemaVersion": 1,' -Replace '"SchemaVersion": 99, "New": [],'

        $result = Invoke-TestList

        $result.Scans[0].ScanId | Should-Be $script:scanId
        $result.Log.Count | Should-Be 0
    }

    It 'lists a snapshot whose devices are not valid, because it reads only the header' {
        Edit-TestText -Path $script:path -Find '"Role": "Router"' -Replace '"Role": "Server"'

        (Invoke-TestList).Scans.Count | Should-Be 2
    }

    It 'gives lists for one subnet and no exclusion' {
        $snapshot = New-MiraTestSnapshot -ScanId $script:scanId
        $snapshot.Parameters.Subnets = @('198.18.1.0/24')
        $snapshot.Parameters.Exclude = @()
        $null = Save-TestSnapshot -Snapshot $snapshot

        $scan = (Invoke-TestList).Scans[0]

        Should-HaveType -Actual $scan.Subnets -Expected ([string[]])
        Assert-MiraTestSequence -Actual $scan.Subnets -Expected @('198.18.1.0/24')
        Should-HaveType -Actual $scan.Exclude -Expected ([string[]])
        $scan.Exclude.Count | Should-Be 0
    }

    It 'leaves no file open, so a snapshot can be removed while the list runs' {
        $removed = InModuleScope $MiraModuleName {
            Get-MiraJsonScanSummary | ForEach-Object -Process {
                Remove-MiraJsonSnapshot -ScanId $_.ScanId
                $_.ScanId
            }
        }

        $removed.Count | Should-Be 2
        @(Get-ChildItem -LiteralPath (Split-Path -Path $script:path -Parent)).Count | Should-Be 0
    }
}

Describe 'Remove-MiraJsonSnapshot' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        $script:path = Save-TestSnapshot
    }

    It 'removes nothing with -WhatIf' {
        InModuleScope $MiraModuleName -Parameters @{ ScanId = $script:scanId } {
            param($ScanId)
            Remove-MiraJsonSnapshot -ScanId $ScanId -WhatIf
        }

        Test-Path -LiteralPath $script:path | Should-BeTrue
    }

    It 'removes a link itself, not the file that it points to' -Skip:$IsWindows {
        $target = Join-Path -Path $env:MIRA_HOME -ChildPath 'target.json'
        Move-Item -LiteralPath $script:path -Destination $target
        $null = New-Item -ItemType SymbolicLink -Path $script:path -Target $target

        InModuleScope $MiraModuleName -Parameters @{ ScanId = $script:scanId } {
            param($ScanId)
            Remove-MiraJsonSnapshot -ScanId $ScanId
        }

        Test-Path -LiteralPath $script:path | Should-BeFalse
        Test-Path -LiteralPath $target | Should-BeTrue
    }

    It 'removes nothing when scans/ belongs to another user' -Skip:$IsWindows {
        $thrown = InModuleScope $MiraModuleName -Parameters @{ ScanId = $script:scanId } {
            param($ScanId)
            # Another current user, because a test cannot give the folder to another one.
            [long] $otherId = (Get-MiraCurrentUserId) + 1
            Mock Get-MiraCurrentUserId { $otherId }
            try {
                Remove-MiraJsonSnapshot -ScanId $ScanId
            } catch {
                $_
            }
        }

        $thrown.FullyQualifiedErrorId | Should-Be 'STORAGE_FOLDER_UNSAFE,Remove-MiraJsonSnapshot'
        Test-Path -LiteralPath $script:path | Should-BeTrue
    }

    It 'stops at a path outside scans/, also when the check of the id would let it pass' {
        $outside = Join-Path -Path $env:MIRA_HOME -ChildPath 'outside.json'
        Set-Content -LiteralPath $outside -Value '{}'

        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Mock Assert-MiraScanId { $true }
                Remove-MiraJsonSnapshot -ScanId '../outside'
            }
        }

        $thrown | Should-BeLikeString '*outside*scans*'
        Test-Path -LiteralPath $outside | Should-BeTrue
    }
}

Describe 'ConvertFrom-MiraSnapshot' {
    It 'gives the type names to a snapshot without devices, links and interfaces, and returns the same object' {
        $result = InModuleScope $MiraModuleName {
            $parsed = '{ "ScanId": "x", "Devices": [], "Links": [] }' | ConvertFrom-Json
            $snapshot = ConvertFrom-MiraSnapshot -InputObject $parsed
            @{ Same = [object]::ReferenceEquals($parsed, $snapshot); Name = $snapshot.PSObject.TypeNames[0] }
        }

        $result.Same | Should-BeTrue
        $result.Name | Should-Be 'Mira.Snapshot'
    }
}
