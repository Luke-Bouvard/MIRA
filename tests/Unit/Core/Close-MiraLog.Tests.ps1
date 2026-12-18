BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Close-MiraLog' {
    It 'writes the entries still in the queue' {
        $path = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath '20261218', '20261218T101500Z-000000a1.jsonl'

        InModuleScope $MiraModuleName {
            $null = Open-MiraLog -ScanId '20261218T101500Z-000000a1' -Level 'Debug'
            Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Debug'
            Close-MiraLog
        }

        @(Get-Content -LiteralPath $path).Count | Should-Be 1
    }

    It 'ends the log: later entries only go to the streams' {
        $queue = InModuleScope $MiraModuleName {
            $queue = Open-MiraLog -ScanId '20261218T101500Z-000000a2' -Level 'Debug'
            Close-MiraLog
            Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Debug'
            Write-Output -InputObject $queue -NoEnumerate
        }

        $queue.Count | Should-Be 0
        InModuleScope $MiraModuleName { $script:MiraLog } | Should-BeNull
    }

    It 'lets the next scan open a log' {
        $path = InModuleScope $MiraModuleName {
            $null = Open-MiraLog -ScanId '20261218T101500Z-000000a3' -Level 'Information'
            Close-MiraLog
            $null = Open-MiraLog -ScanId '20261218T101500Z-000000a4' -Level 'Information'
            $script:MiraLog.Path
            Close-MiraLog
        }

        $path | Should-BeLikeString '*20261218T101500Z-000000a4.jsonl'
    }

    It 'closes the log file, so another program can open it alone' {
        $path = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath '20261218', '20261218T101500Z-000000a6.jsonl'

        InModuleScope $MiraModuleName {
            $null = Open-MiraLog -ScanId '20261218T101500Z-000000a6' -Level 'Debug'
            Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Debug'
            Sync-MiraLog
            Close-MiraLog
        }

        $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $stream.Dispose()
        @(Get-Content -LiteralPath $path).Count | Should-Be 1
    }

    It 'does nothing when no log is open' {
        $result = InModuleScope $MiraModuleName { Close-MiraLog }

        $result | Should-BeNull
    }

    It 'ends the log also when the last sync fails' {
        $state = InModuleScope $MiraModuleName {
            $queue = Open-MiraLog -ScanId '20261218T101500Z-000000a5' -Level 'Information'
            # A first sync opens the file, so the failing last sync has a writer to close.
            $queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Warning'; Arguments = @('x') })
            Sync-MiraLog -WarningAction SilentlyContinue
            $writer = $script:MiraLog.Writer
            # An entry with a code that is not in the catalog is a MIRA bug, and Sync-MiraLog throws.
            $queue.Enqueue(@{ EventCode = 'NOT_A_CODE' })
            try {
                Close-MiraLog
            } catch [System.Diagnostics.UnreachableException] {
                Write-Verbose -Message 'expected failure'
            }
            @{ Log = $script:MiraLog; Closed = $null -eq $writer.BaseStream -or -not $writer.BaseStream.CanWrite }
        }

        $state.Log | Should-BeNull
        $state.Closed | Should-BeTrue
    }
}
