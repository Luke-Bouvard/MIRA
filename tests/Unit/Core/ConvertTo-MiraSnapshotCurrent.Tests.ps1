# Tests of the snapshot migration (plan section 5.8). Version 1 is the first one, so the older versions
# here, and the migrations for them, exist only in the tests.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Invoke-TestMigration {
        # Upgrades a snapshot with the given registry and highest version, and a mocked log. Returns
        # the result, the error and the log entries.
        param([hashtable] $Snapshot, [hashtable] $Migration = @{}, [int] $CurrentVersion = 1)
        InModuleScope $MiraModuleName -Parameters @{ Snapshot = $Snapshot; Migration = $Migration; CurrentVersion = $CurrentVersion } {
            param($Snapshot, $Migration, $CurrentVersion)

            function Edit-TestSnapshotV0 { param($Snapshot) $Snapshot['Steps'] = @($Snapshot['Steps']) + "0 at $($Snapshot['SchemaVersion'])"; 'output of a step' }
            function Edit-TestSnapshotV1 { param($Snapshot) $Snapshot['Steps'] = @($Snapshot['Steps']) + "1 at $($Snapshot['SchemaVersion'])" }
            function Edit-TestSnapshotBroken { throw "No $([char]0x1B)[2J here." }

            $script:MigrationLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:MigrationLog.Add([hashtable]$PesterBoundParameters) }
            $savedMigrations = $script:MiraSnapshotMigrations
            $savedVersion = $script:MiraSnapshotVersion
            $script:MiraSnapshotMigrations = $Migration
            $script:MiraSnapshotVersion = $CurrentVersion
            $result = @()
            $failure = $null
            try {
                $result = @(ConvertTo-MiraSnapshotCurrent -InputObject $Snapshot -Path '/data/scan.json')
            } catch {
                $failure = $_
            } finally {
                $script:MiraSnapshotMigrations = $savedMigrations
                $script:MiraSnapshotVersion = $savedVersion
            }
            [pscustomobject]@{ Result = $result; Failure = $failure; Log = $script:MigrationLog.ToArray() }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertTo-MiraSnapshotCurrent' {
    It 'runs every step from the version of the snapshot, in order, and returns only the snapshot' {
        $migration = @{ 1 = 'Edit-TestSnapshotV1'; 0 = 'Edit-TestSnapshotV0' }

        $run = Invoke-TestMigration -Snapshot @{ SchemaVersion = 0; Steps = @() } -Migration $migration -CurrentVersion 2

        $run.Failure | Should-BeNull
        $run.Result.Count | Should-Be 1
        $run.Result[0]['SchemaVersion'] | Should-Be 2
        Assert-MiraTestSequence -Actual $run.Result[0]['Steps'] -Expected @('0 at 0', '1 at 1')
    }

    It 'logs one SNAPSHOT_MIGRATED entry with the path and both versions' {
        $migration = @{ 0 = 'Edit-TestSnapshotV0'; 1 = 'Edit-TestSnapshotV1' }

        $run = Invoke-TestMigration -Snapshot @{ SchemaVersion = 0; Steps = @() } -Migration $migration -CurrentVersion 2

        $run.Log.Count | Should-Be 1
        $run.Log[0].EventCode | Should-Be 'SNAPSHOT_MIGRATED'
        Assert-MiraTestSequence -Actual $run.Log[0].ArgumentList -Expected @('/data/scan.json', 0, 2)
    }

    It 'skips the steps before the version of the snapshot' {
        $migration = @{ 0 = 'Edit-TestSnapshotV0'; 1 = 'Edit-TestSnapshotV1' }

        $run = Invoke-TestMigration -Snapshot @{ SchemaVersion = 1; Steps = @() } -Migration $migration -CurrentVersion 2

        Assert-MiraTestSequence -Actual $run.Result[0]['Steps'] -Expected @('1 at 1')
    }

    It 'returns a snapshot of the current version as it is, without a log entry' {
        $run = Invoke-TestMigration -Snapshot @{ SchemaVersion = 1; ScanId = 'x' }

        $run.Result[0]['ScanId'] | Should-Be 'x'
        $run.Result[0].Count | Should-Be 2
        $run.Log.Count | Should-Be 0
    }

    It 'fails with SNAPSHOT_VERSION_UNSUPPORTED for version <Version>, and says to update MIRA' -ForEach @(
        @{ Version = 2 }
        @{ Version = 99 }
        @{ Version = [long]::MaxValue }
    ) {
        $run = Invoke-TestMigration -Snapshot @{ SchemaVersion = $Version }

        $run.Failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_VERSION_UNSUPPORTED,ConvertTo-MiraSnapshotCurrent'
        $run.Failure.Exception.Message.Contains('/data/scan.json') | Should-BeTrue
        $run.Failure.Exception.Message.Contains("$Version") | Should-BeTrue
        $run.Failure.ErrorDetails.RecommendedAction | Should-BeLikeString '*Update MIRA*'
        $run.Failure.TargetObject | Should-Be '/data/scan.json'
        $run.Log.Count | Should-Be 0
    }

    It 'fails with SNAPSHOT_INVALID for an older version without a migration' {
        $run = Invoke-TestMigration -Snapshot @{ SchemaVersion = 0 }

        $run.Failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,ConvertTo-MiraSnapshotCurrent'
        $run.Failure.Exception.Message | Should-BeLikeString '*/data/scan.json*version 0*'
    }

    It 'fails with SNAPSHOT_INVALID and the reason, as visible text, when a step fails' {
        $run = Invoke-TestMigration -Snapshot @{ SchemaVersion = 0 } -Migration @{ 0 = 'Edit-TestSnapshotBroken' }

        $run.Failure.FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,ConvertTo-MiraSnapshotCurrent'
        $run.Failure.Exception.Message | Should-BeLikeString '*version 0*No \u001B*here.*'
        $run.Failure.Exception.Message.Contains([char]0x1B) | Should-BeFalse
        $run.Log.Count | Should-Be 0
    }
}

Describe 'The migrations of the module' {
    It 'has a command for every version from 1 up to the one before the current version' {
        $registry = InModuleScope $MiraModuleName {
            @{
                Version  = $script:MiraSnapshotVersion
                Keys     = @($script:MiraSnapshotMigrations.Keys | Sort-Object)
                Expected = @(for ($version = 1; $version -lt $script:MiraSnapshotVersion; $version++) { $version })
                Missing  = @($script:MiraSnapshotMigrations.Values | Where-Object -FilterScript { $null -eq (Get-Command -Name $_ -CommandType Function -ErrorAction Ignore) })
            }
        }

        ($registry.Keys -join ' ') | Should-Be ($registry.Expected -join ' ')
        $registry.Missing.Count | Should-Be 0
    }

    It 'upgrades to the version that a new snapshot and the schema have' {
        $current = InModuleScope $MiraModuleName { @{ Version = $script:MiraSnapshotVersion; SchemaPath = $script:MiraSnapshotSchemaPath } }
        $schema = Get-Content -LiteralPath $current.SchemaPath -Raw | ConvertFrom-Json

        (New-MiraTestSnapshot).SchemaVersion | Should-Be $current.Version
        $schema.properties.SchemaVersion.const | Should-Be $current.Version
    }
}
