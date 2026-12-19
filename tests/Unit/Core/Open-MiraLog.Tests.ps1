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

Describe 'Open-MiraLog' {
    AfterEach {
        InModuleScope $MiraModuleName { Close-MiraLog }
    }

    It 'returns the queue itself, not its items' {
        $queue = InModuleScope $MiraModuleName { Open-MiraLog -ScanId '20261218T101500Z-0000000a' -Level 'Information' }

        Should-HaveType -Actual $queue -Expected ([System.Collections.Concurrent.ConcurrentQueue[hashtable]])
        $queue.Count | Should-Be 0
    }

    It 'returns the queue that Write-MiraLog fills' {
        $queue = InModuleScope $MiraModuleName {
            $queue = Open-MiraLog -ScanId '20261218T101500Z-0000000b' -Level 'Debug'
            Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Debug'
            Write-Output -InputObject $queue -NoEnumerate
        }

        $queue.Count | Should-Be 1
    }

    It 'creates no folder and no file' {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira-open'
        try {
            InModuleScope $MiraModuleName { $null = Open-MiraLog -ScanId '20261218T101500Z-0000000c' -Level 'Information' }

            Test-Path -LiteralPath $env:MIRA_HOME | Should-BeFalse
        } finally {
            $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
        }
    }

    It 'opens no log when MIRA_HOME <Cause>, also without a try around the call' -ForEach @(
        @{ Cause = 'is refused'; Setup = ''; ErrorId = 'CONFIG_INVALID*' }
        @{ Cause = 'is on a missing drive'; Setup = 'function script:Get-MiraDataRoot { "nodrive:/mira" }; '; ErrorId = 'DriveNotFound*' }
    ) {
        $env:MIRA_HOME = 'relative/mira'
        try {
            $result = Invoke-MiraInNewProcess -Command ($Setup + '$queue = Open-MiraLog -ScanId "20261218T101500Z-00000011" -Level "Information"; "queue: $($null -ne $queue), log: $($null -ne $script:MiraLog)"')

            $result.ErrorId | Should-BeLikeString $ErrorId
            $result.Output | Should-Be 'queue: False, log: False'
        } finally {
            $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
        }
    }

    It 'places the log under logs, in a folder named after the date of the scan id' {
        $path = InModuleScope $MiraModuleName {
            $null = Open-MiraLog -ScanId '20261218T101500Z-0000000d' -Level 'Information'
            $script:MiraLog.Path
        }

        $path | Should-Be (Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath '20261218', '20261218T101500Z-0000000d.jsonl')
    }

    It 'rejects the scan id <ScanId>' -ForEach @(
        @{ ScanId = '20261218T101500Z-0000000A' }
        @{ ScanId = "20261218T101500Z-0000000a`n" }
        @{ ScanId = '20261218T101500Z-0000000' }
        @{ ScanId = '../../etc/passwd' }
    ) {
        { InModuleScope $MiraModuleName -Parameters @{ ScanId = $ScanId } { param($ScanId) Open-MiraLog -ScanId $ScanId -Level 'Information' } } |
            Should-Throw -ExceptionMessage '*is not a scan id*'
    }

    It 'rejects a level that the log does not know' {
        { InModuleScope $MiraModuleName { Open-MiraLog -ScanId '20261218T101500Z-0000000e' -Level 'Verbose' } } | Should-Throw
    }

    It 'fails when a log is already open, and keeps the open one' {
        $path = InModuleScope $MiraModuleName {
            $null = Open-MiraLog -ScanId '20261218T101500Z-0000000f' -Level 'Information'
            try {
                $null = Open-MiraLog -ScanId '20261218T101500Z-00000010' -Level 'Information'
            } catch [System.Diagnostics.UnreachableException] {
                Write-Verbose -Message 'expected failure'
            }
            $script:MiraLog.Path
        }

        $path | Should-BeLikeString '*20261218T101500Z-0000000f.jsonl'
    }
}
