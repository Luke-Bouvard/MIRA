BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Opens a log for a new scan id and returns the id, the queue and the path of the log file.
    function Open-TestLog {
        param([string] $Level = 'Debug')
        $scanId = '20261218T101500Z-{0:x8}' -f (Get-Random)
        $queue = InModuleScope $MiraModuleName -Parameters @{ ScanId = $scanId; Level = $Level } {
            param($ScanId, $Level)
            $queue = Open-MiraLog -ScanId $ScanId -Level $Level
            Write-Output -InputObject $queue -NoEnumerate
        }
        [pscustomobject]@{
            ScanId = $scanId
            Queue  = $queue
            Path   = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath '20261218', "$scanId.jsonl"
        }
    }

    function Read-TestLog {
        param([string] $Path)
        @(Get-Content -LiteralPath $Path | ForEach-Object -Process { $_ | ConvertFrom-Json -DateKind String })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Sync-MiraLog' {
    AfterEach {
        InModuleScope $MiraModuleName { Close-MiraLog -WarningAction SilentlyContinue }
    }

    It 'writes one JSON line per entry with ts, level, scanId, event and message, in that order' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('Snmp.Typo'); Timestamp = [datetime]::new(2026, 12, 18, 10, 15, 0, [System.DateTimeKind]::Utc) })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        $lines = @(Get-Content -LiteralPath $log.Path)
        $lines.Count | Should-Be 1
        $lines[0] | Should-Be ('{"ts":"2026-12-18T10:15:00.0000000Z","level":"Debug","scanId":"' + $log.ScanId + '","event":"CONFIG_UNKNOWN_KEY","message":"Unknown configuration key Snmp.Typo is ignored."}')
    }

    It 'builds the message from the case of the entry' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Case = 'InFile'; Level = 'Debug'; Arguments = @('Snmp.Typo', '/data/mira.config.psd1') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        (Read-TestLog -Path $log.Path)[0].message | Should-Be "Unknown configuration key Snmp.Typo in '/data/mira.config.psd1' is ignored."
    }

    It 'writes target, provider, durationMs and data when the entry has them' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x'); Target = '198.18.1.1'; Provider = 'Snmp'; DurationMs = 1234; Data = @{ Walk = 'system'; Rows = 3 } })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        $entry = (Read-TestLog -Path $log.Path)[0]
        $entry.target | Should-Be '198.18.1.1'
        $entry.provider | Should-Be 'Snmp'
        $entry.durationMs | Should-Be 1234
        $entry.data.Walk | Should-Be 'system'
        $entry.data.Rows | Should-Be 3
    }

    It 'takes the level of the catalog when the entry has none' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Arguments = @('Snmp.Typo') })

        InModuleScope $MiraModuleName { Sync-MiraLog -WarningAction SilentlyContinue }

        (Read-TestLog -Path $log.Path)[0].level | Should-Be 'Warning'
    }

    It 'stamps an entry without a time with the time of the sync, in UTC' {
        $log = Open-TestLog
        $before = [datetime]::UtcNow
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        $ts = (Read-TestLog -Path $log.Path)[0].ts
        $ts | Should-MatchString '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z\z'
        $parsed = [datetime]::Parse($ts, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
        $parsed -ge $before | Should-BeTrue
    }

    It 'writes a time with an offset in UTC' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x'); Timestamp = [datetimeoffset]::new(2026, 12, 18, 11, 15, 0, [timespan]::FromHours(1)) })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        (Read-TestLog -Path $log.Path)[0].ts | Should-Be '2026-12-18T10:15:00.0000000Z'
    }

    It 'appends to the file on every sync' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('first') })
        InModuleScope $MiraModuleName { Sync-MiraLog }
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('second') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        $messages = @(Read-TestLog -Path $log.Path | ForEach-Object -Process { $_.message })
        Assert-MiraTestSequence -Actual $messages -Expected @('Unknown configuration key first is ignored.', 'Unknown configuration key second is ignored.')
    }

    It 'writes UTF-8 without a byte order mark and ends every line with LF only' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @("Z$([char]0x00FC)rich") })
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @("two`r`nlines") })

        # Closed first: on Windows the open log file can only be read with a reader that shares writes.
        InModuleScope $MiraModuleName { Close-MiraLog }

        $bytes = [System.IO.File]::ReadAllBytes($log.Path)
        $bytes[0] | Should-Be ([byte][char]'{')
        $bytes[-1] | Should-Be ([byte]10)
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        $text.Contains("`r") | Should-BeFalse
        @($text.TrimEnd("`n").Split("`n")).Count | Should-Be 2
        (Read-TestLog -Path $log.Path)[0].message | Should-Be "Unknown configuration key Z$([char]0x00FC)rich is ignored."
    }

    It 'writes DEL, C1 controls and format characters as escapes, and the line stays valid JSON' {
        $log = Open-TestLog
        $name = "a$([char]0x7F)b$([char]0x9B)c$([char]0x202E)d$([char]0x1b)e"
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @($name) })

        InModuleScope $MiraModuleName { Close-MiraLog }

        $text = [System.IO.File]::ReadAllText($log.Path)
        [regex]::IsMatch($text.TrimEnd("`n"), '[\p{Cc}\p{Cf}]') | Should-BeFalse
        (Read-TestLog -Path $log.Path)[0].message | Should-Be "Unknown configuration key $name is ignored."
    }

    It 'redacts data keys that look like secrets' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x'); Data = @{ Community = 'MIRA-CANARY-sync'; Inner = @{ AuthPassword = 'MIRA-CANARY-inner' } } })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        $content = Get-Content -LiteralPath $log.Path -Raw
        $content | Should-NotBeLikeString '*MIRA-CANARY*'
        $entry = (Read-TestLog -Path $log.Path)[0]
        $entry.data.Community | Should-Be '[redacted]'
        $entry.data.Inner.AuthPassword | Should-Be '[redacted]'
    }

    It 'leaves entries below Logging.Level out of the file' {
        $log = Open-TestLog -Level 'Warning'
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Information'; Arguments = @('info') })
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Warning'; Arguments = @('warning') })
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Error'; Arguments = @('error') })

        InModuleScope $MiraModuleName { Sync-MiraLog -WarningAction SilentlyContinue -ErrorAction SilentlyContinue }

        $levels = @(Read-TestLog -Path $log.Path | ForEach-Object -Process { $_.level })
        Assert-MiraTestSequence -Actual $levels -Expected @('Warning', 'Error')
    }

    It 'mirrors worker entries to the streams, also those below Logging.Level' {
        $log = Open-TestLog -Level 'Warning'
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Information'; Arguments = @('info') })
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Warning'; Arguments = @('warning') })

        $output = InModuleScope $MiraModuleName { Sync-MiraLog -Verbose 4>&1 3>&1 }

        # -Verbose also shows the ShouldProcess line of the write.
        $mirrored = @($output | Where-Object { $_.Message -like 'Unknown configuration key*' })
        Assert-MiraTestSequence -Actual @($mirrored | ForEach-Object -Process { $_.GetType().Name }) -Expected @('VerboseRecord', 'WarningRecord')
        $mirrored[0].Message | Should-Be 'Unknown configuration key info is ignored.'
    }

    It 'does not mirror an entry of Write-MiraLog a second time' {
        $null = Open-TestLog

        $output = InModuleScope $MiraModuleName {
            $null = Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'x' -Level 'Information'
            Sync-MiraLog -Verbose 4>&1
        }

        @($output | Where-Object { $_.Message -like 'Unknown configuration key*' }).Count | Should-Be 0
    }

    It 'writes an entry of Write-MiraLog to the file' {
        $log = Open-TestLog

        InModuleScope $MiraModuleName {
            Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -Case 'InFile' -ArgumentList 'Snmp.Typo', '/data/a.psd1' -Level 'Information' -Target 'Snmp.Typo'
            Sync-MiraLog
        }

        $entry = (Read-TestLog -Path $log.Path)[0]
        $entry.event | Should-Be 'CONFIG_UNKNOWN_KEY'
        $entry.level | Should-Be 'Information'
        $entry.message | Should-Be "Unknown configuration key Snmp.Typo in '/data/a.psd1' is ignored."
        $entry.target | Should-Be 'Snmp.Typo'
    }

    It 'empties the queue' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        $log.Queue.Count | Should-Be 0
    }

    It 'creates no file when every entry is below Logging.Level' {
        $log = Open-TestLog -Level 'Error'
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        Test-Path -LiteralPath $log.Path | Should-BeFalse
    }

    It 'has no -WhatIf or -Confirm: the scan that calls it asks once' {
        $parameters = InModuleScope $MiraModuleName { (Get-Command -Name 'Sync-MiraLog').Parameters }

        $parameters.ContainsKey('WhatIf') | Should-BeFalse
        $parameters.ContainsKey('Confirm') | Should-BeFalse
    }

    It 'creates the folders with -Confirm:$false, so a scan run with -Confirm does not ask again' {
        # A data root of its own, so the folders do not exist yet.
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ('mira-confirm-{0:x8}' -f (Get-Random))
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x') })

        InModuleScope $MiraModuleName {
            # Counts the calls and checks their -Confirm; the folders are still created.
            Mock New-MiraDirectory { $null = [System.IO.Directory]::CreateDirectory($Path) }
            Sync-MiraLog
            Should -Invoke New-MiraDirectory -Times 2 -Exactly
            Should -Invoke New-MiraDirectory -Times 2 -Exactly -ParameterFilter { $PesterBoundParameters.ContainsKey('Confirm') -and -not $PesterBoundParameters['Confirm'] }
        }

        @(Read-TestLog -Path $log.Path).Count | Should-Be 1
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    }

    It 'opens the file once and keeps it open for the next syncs' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('first') })

        $writers = InModuleScope $MiraModuleName -Parameters @{ Queue = $log.Queue } {
            param($Queue)
            Sync-MiraLog
            $first = $script:MiraLog.Writer
            $Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('second') })
            Sync-MiraLog
            $first
            $script:MiraLog.Writer
        }

        $null -ne $writers[0] | Should-BeTrue
        [object]::ReferenceEquals($writers[0], $writers[1]) | Should-BeTrue
        @(Read-TestLog -Path $log.Path).Count | Should-Be 2
    }

    It 'does nothing when no log is open' {
        $result = InModuleScope $MiraModuleName { Sync-MiraLog }

        $result | Should-BeNull
    }

    It 'fails on an entry with a level that the log does not know' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Verbose'; Arguments = @('x') })

        { InModuleScope $MiraModuleName { Sync-MiraLog } } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
    }

    It 'writes the entries before an entry with a MIRA bug, then fails' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('before') })
        $log.Queue.Enqueue(@{ EventCode = 'NOT_A_CODE' })

        { InModuleScope $MiraModuleName { Sync-MiraLog } } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])

        $messages = @(Read-TestLog -Path $log.Path | ForEach-Object -Process { $_.message })
        Assert-MiraTestSequence -Actual $messages -Expected @('Unknown configuration key before is ignored.')
    }

    It 'writes the entries before a worker entry with a DurationMs that is not a number, then fails' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('before') })
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('bad'); DurationMs = 'abc' })

        { InModuleScope $MiraModuleName { Sync-MiraLog } } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])

        @(Read-TestLog -Path $log.Path).Count | Should-Be 1
    }

    It 'refuses an entry of a worker with an exception as an argument' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @([System.InvalidOperationException]::new('MIRA-CANARY-worker')) })

        { InModuleScope $MiraModuleName { Sync-MiraLog } } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])

        Test-Path -LiteralPath $log.Path | Should-BeFalse
    }

    It 'refuses a worker entry with <Reason> as <Field>, and none of its text reaches the log or the streams' -ForEach @(
        @{ Field = 'Target'; Reason = 'an exception'; Value = [System.InvalidOperationException]::new('MIRA-CANARY-target') }
        @{ Field = 'Provider'; Reason = 'an exception'; Value = [System.InvalidOperationException]::new('MIRA-CANARY-provider') }
        @{ Field = 'Target'; Reason = 'an object'; Value = [pscustomobject]@{ Secret = 'MIRA-CANARY-object' } }
        @{ Field = 'Target'; Reason = 'an address object'; Value = [System.Net.IPAddress]::Parse('198.18.1.1') }
    ) {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Warning'; Arguments = @('before') })
        $bad = @{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Warning'; Arguments = @('bad') }
        $bad[$Field] = $Value
        $log.Queue.Enqueue($bad)

        $result = InModuleScope $MiraModuleName {
            $DebugPreference = 'Continue'
            $VerbosePreference = 'Continue'
            $streams = [System.Collections.Generic.List[string]]::new()
            $thrown = $null
            try {
                Sync-MiraLog *>&1 | ForEach-Object -Process { $streams.Add([string]$_) }
            } catch {
                $thrown = $_.Exception
            }
            [pscustomobject]@{ Streams = $streams.ToArray(); Thrown = $thrown }
        }

        $result.Thrown | Should-HaveType ([System.Diagnostics.UnreachableException])
        $result.Thrown.Message | Should-BeLikeString "*$Field*"
        $result.Thrown.Message.Contains('MIRA-CANARY') | Should-BeFalse
        @($result.Streams | Where-Object -FilterScript { $_ -like 'Unknown configuration key before is ignored.*' }).Count | Should-Be 1
        @($result.Streams | Where-Object -FilterScript { $_ -like '*key bad*' }).Count | Should-Be 0
        ($result.Streams -join "`n").Contains('MIRA-CANARY') | Should-BeFalse
        $messages = @(Read-TestLog -Path $log.Path | ForEach-Object -Process { $_.message })
        Assert-MiraTestSequence -Actual $messages -Expected @('Unknown configuration key before is ignored.')
        (Get-Content -LiteralPath $log.Path -Raw).Contains('MIRA-CANARY') | Should-BeFalse
    }

    It 'refuses a worker entry with an exception as <Field>, and names only its type' -ForEach @(
        @{ Field = 'EventCode' }
        @{ Field = 'Level' }
        @{ Field = 'Case' }
        @{ Field = 'DurationMs' }
    ) {
        $log = Open-TestLog
        $bad = @{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Warning'; Arguments = @('bad') }
        $bad[$Field] = [System.InvalidOperationException]::new("MIRA-CANARY-$Field")
        $log.Queue.Enqueue($bad)

        $result = InModuleScope $MiraModuleName {
            $DebugPreference = 'Continue'
            $VerbosePreference = 'Continue'
            $streams = [System.Collections.Generic.List[string]]::new()
            $thrown = $null
            try {
                Sync-MiraLog *>&1 | ForEach-Object -Process { $streams.Add([string]$_) }
            } catch {
                $thrown = $_.Exception
            }
            [pscustomobject]@{ Streams = $streams.ToArray(); Thrown = $thrown }
        }

        $result.Thrown | Should-HaveType ([System.Diagnostics.UnreachableException])
        $result.Thrown.Message | Should-BeLikeString '*System.InvalidOperationException*'
        $result.Thrown.Message.Contains('MIRA-CANARY') | Should-BeFalse
        ($result.Streams -join "`n").Contains('MIRA-CANARY') | Should-BeFalse
        Test-Path -LiteralPath $log.Path | Should-BeFalse
    }

    It 'fails on an entry with an event code that is not in the catalog' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'NOT_A_CODE' })

        { InModuleScope $MiraModuleName { Sync-MiraLog } } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
    }
}

Describe 'Sync-MiraLog when the file cannot be written' {
    AfterEach {
        InModuleScope $MiraModuleName { Close-MiraLog -WarningAction SilentlyContinue }
    }

    It 'warns once with LOG_WRITE_FAILED, drops the entries and goes on' {
        $log = Open-TestLog
        # A folder with the name of the log file makes every write fail.
        InModuleScope $MiraModuleName -Parameters @{ Path = $log.Path } {
            param($Path)
            New-MiraDirectory -Path (Get-MiraDataRoot)
            New-MiraDirectory -Path $Path
        }
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('a') })
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('b') })

        $warnings = InModuleScope $MiraModuleName -Parameters @{ Queue = $log.Queue } {
            param($Queue)
            Sync-MiraLog 3>&1
            $Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('c') })
            Sync-MiraLog 3>&1
        }

        @($warnings).Count | Should-Be 1
        $warnings[0].Message | Should-BeLikeString "MIRA could not write 2 entries to the scan log '$($log.Path)':*"
        $log.Queue.Count | Should-Be 0
    }

    It 'warns once with LOG_WRITE_FAILED and goes on when the log folder cannot be created' {
        $sharedHome = $env:MIRA_HOME
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ('blocked-{0:x8}' -f (Get-Random))
        try {
            $log = Open-TestLog
            InModuleScope $MiraModuleName { New-MiraDirectory -Path (Get-MiraDataRoot) }
            Set-Content -LiteralPath (Join-Path -Path $env:MIRA_HOME -ChildPath 'logs') -Value 'a file in the way'

            $warnings = InModuleScope $MiraModuleName -Parameters @{ Queue = $log.Queue } {
                param($Queue)
                $Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('first') })
                Sync-MiraLog 3>&1
                $Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('second') })
                Sync-MiraLog 3>&1
            }
        } finally {
            $env:MIRA_HOME = $sharedHome
        }

        @($warnings).Count | Should-Be 1
        $warnings[0].Message | Should-BeLikeString "MIRA could not write 1 entries to the scan log '$($log.Path)':*"
    }

    It 'writes nothing more for the rest of the scan after a failed write, also when the cause is gone' {
        $log = Open-TestLog
        InModuleScope $MiraModuleName -Parameters @{ Path = $log.Path } {
            param($Path)
            New-MiraDirectory -Path (Get-MiraDataRoot)
            New-MiraDirectory -Path $Path
        }
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('a') })
        InModuleScope $MiraModuleName { Sync-MiraLog -WarningAction SilentlyContinue }
        Remove-Item -LiteralPath $log.Path
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('b') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        Test-Path -LiteralPath $log.Path | Should-BeFalse
    }
}

Describe 'Sync-MiraLog when the log file already exists' {
    AfterEach {
        InModuleScope $MiraModuleName { Close-MiraLog -WarningAction SilentlyContinue }
    }

    It 'does not write into a file that was there before the first write of the scan' {
        $log = Open-TestLog
        InModuleScope $MiraModuleName -Parameters @{ Folder = (Split-Path -Path $log.Path -Parent) } {
            param($Folder)
            New-MiraDirectory -Path (Get-MiraDataRoot)
            New-MiraDirectory -Path $Folder
        }
        Set-Content -LiteralPath $log.Path -Value 'planted'
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x') })

        $warnings = InModuleScope $MiraModuleName { Sync-MiraLog 3>&1 }

        Get-Content -LiteralPath $log.Path -Raw | Should-Be "planted$([System.Environment]::NewLine)"
        @($warnings).Count | Should-Be 1
        $warnings[0].Message | Should-BeLikeString 'MIRA could not write 1 entries to the scan log*'
    }
}

Describe 'Sync-MiraLog with 8 runspaces' {
    It 'writes 8 000 whole JSON lines when 8 runspaces fill the queue during the syncs' {
        $log = Open-TestLog

        InModuleScope $MiraModuleName -Parameters @{ Queue = $log.Queue } {
            param($Queue)
            try {
                # Each runspace enqueues like a worker (plan section 5.6): code, level and plain values.
                $job = 1..8 | ForEach-Object -ThrottleLimit 8 -AsJob -Parallel {
                    $target = $using:Queue
                    $runspace = $_
                    for ($sequence = 0; $sequence -lt 1000; $sequence++) {
                        $target.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @("runspace $runspace entry $sequence"); Data = @{ Runspace = $runspace; Sequence = $sequence } })
                    }
                }
                while ($job.State -in @('NotStarted', 'Running')) {
                    Sync-MiraLog
                }
                $null = Receive-Job -Job $job -Wait -ErrorAction Stop
                Remove-Job -Job $job
                Sync-MiraLog
            } finally {
                Close-MiraLog
            }
        }

        $lines = @(Get-Content -LiteralPath $log.Path)
        $lines.Count | Should-Be 8000
        $entries = @($lines | ForEach-Object -Process { $_ | ConvertFrom-Json -DateKind String -ErrorAction Stop })
        $entries.Count | Should-Be 8000
        $keys = [System.Collections.Generic.HashSet[string]]::new()
        $lastSequence = @{}
        $outOfOrder = 0
        foreach ($entry in $entries) {
            $null = $keys.Add("$($entry.data.Runspace)/$($entry.data.Sequence)")
            $runspace = [int]$entry.data.Runspace
            if ($lastSequence.ContainsKey($runspace) -and $entry.data.Sequence -le $lastSequence[$runspace]) {
                $outOfOrder++
            }
            $lastSequence[$runspace] = [int]$entry.data.Sequence
            if ($entry.message -ne "Unknown configuration key runspace $($entry.data.Runspace) entry $($entry.data.Sequence) is ignored.") {
                $outOfOrder++
            }
        }
        $keys.Count | Should-Be 8000
        $outOfOrder | Should-Be 0
    }
}

Describe 'Sync-MiraLog on Unix' -Skip:$IsWindows {
    AfterEach {
        InModuleScope $MiraModuleName { Close-MiraLog -ErrorAction SilentlyContinue }
    }

    It 'stops with STORAGE_FOLDER_UNSAFE, not LOG_WRITE_FAILED, when a new log folder is not private' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Warning'; Arguments = @('x') })

        $result = InModuleScope $MiraModuleName {
            # Another user cannot be simulated here, so the check after create reports what it would.
            Mock Assert-MiraPrivateDirectory {
                $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'STORAGE_FOLDER_UNSAFE' -ArgumentList $Path, 'test' -Category SecurityError -TargetObject $Path -ExceptionType ([System.UnauthorizedAccessException])))
            }
            $warnings = $null
            try {
                Sync-MiraLog -WarningVariable warnings -WarningAction SilentlyContinue
                'no error'
            } catch {
                $_.FullyQualifiedErrorId
            }
            # Only the entry of the worker, shown although the write stopped: no LOG_WRITE_FAILED.
            @($warnings | ForEach-Object -Process { "$_" })
        }

        $result[0] | Should-BeLikeString 'STORAGE_FOLDER_UNSAFE*'
        @($result).Count | Should-Be 2
        $result[1] | Should-BeLikeString 'Unknown configuration key x is ignored.*'
        Test-Path -LiteralPath $log.Path | Should-BeFalse
    }

    It 'never writes the log in a folder that it refused, also not in a later sync' {
        $log = Open-TestLog
        InModuleScope $MiraModuleName -Parameters @{ Logs = (Split-Path -Path (Split-Path -Path $log.Path -Parent) -Parent) } {
            param($Logs)
            New-MiraDirectory -Path (Get-MiraDataRoot)
            New-MiraDirectory -Path $Logs
        }
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('first') })

        $errorId = InModuleScope $MiraModuleName {
            # Another id for the current user, so the new date folder seems to belong to someone else.
            Mock Get-MiraCurrentUserId { [long]2147480000 }
            try { Sync-MiraLog 3>$null } catch { $_.FullyQualifiedErrorId }
        }
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('second') })
        InModuleScope $MiraModuleName { Close-MiraLog }

        $errorId | Should-BeLikeString 'STORAGE_FOLDER_UNSAFE*'
        Test-Path -LiteralPath (Split-Path -Path $log.Path -Parent) | Should-BeTrue
        Test-Path -LiteralPath $log.Path | Should-BeFalse
    }

    It 'keeps writing to the file it created when another file takes its name' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('first') })
        InModuleScope $MiraModuleName { Sync-MiraLog }
        $moved = "$($log.Path).moved"
        Move-Item -LiteralPath $log.Path -Destination $moved
        $target = Join-Path -Path $TestDrive -ChildPath ('swap-{0:x8}.txt' -f (Get-Random))
        Set-Content -LiteralPath $target -Value 'kept'
        $null = New-Item -ItemType SymbolicLink -Path $log.Path -Target $target
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('second') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        Get-Content -LiteralPath $target -Raw | Should-Be "kept`n"
        @(Read-TestLog -Path $moved).Count | Should-Be 2
    }

    It 'does not follow a symbolic link that was there under the name of the log file' {
        $log = Open-TestLog
        InModuleScope $MiraModuleName -Parameters @{ Folder = (Split-Path -Path $log.Path -Parent) } {
            param($Folder)
            New-MiraDirectory -Path (Get-MiraDataRoot)
            New-MiraDirectory -Path $Folder
        }
        $target = Join-Path -Path $TestDrive -ChildPath ('target-{0:x8}.txt' -f (Get-Random))
        Set-Content -LiteralPath $target -Value 'kept'
        $null = New-Item -ItemType SymbolicLink -Path $log.Path -Target $target
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x') })

        $null = InModuleScope $MiraModuleName { Sync-MiraLog 3>&1 }

        Get-Content -LiteralPath $target -Raw | Should-Be "kept`n"
    }

    It 'creates a new log file with mode 600 and its folders with mode 700' {
        $log = Open-TestLog
        $log.Queue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Arguments = @('x') })

        InModuleScope $MiraModuleName { Sync-MiraLog }

        (Get-Item -LiteralPath $log.Path).UnixFileMode | Should-Be ([System.IO.UnixFileMode]'UserRead, UserWrite')
        $dateFolder = Split-Path -Path $log.Path -Parent
        foreach ($folder in @($dateFolder, (Split-Path -Path $dateFolder -Parent), $env:MIRA_HOME)) {
            (Get-Item -LiteralPath $folder).UnixFileMode | Should-Be ([System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
        }
    }
}
