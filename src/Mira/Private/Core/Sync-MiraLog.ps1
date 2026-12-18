function Sync-MiraLog {
    <#
    .SYNOPSIS
        Writes the queued entries of the scan log to its file.

    .DESCRIPTION
        The one writer of the scan log (plan section 5.10). Write-MiraLog and the workers only
        enqueue; this function empties the queue of the log that Open-MiraLog started and appends
        one JSON line per entry to logs/<yyyyMMdd>/<ScanId>.jsonl in the data root, through a single
        StreamWriter: UTF-8 without a byte order mark, LF line ends. The scan calls it between
        phases, every 500 ms inside long phases, and Close-MiraLog calls it at the end.

        A line holds ts (ISO 8601 UTC), level, scanId, event and message, then target, provider,
        durationMs and data when the entry has them. The message is built here, in the main
        runspace, from the event code, case and arguments of the entry (Get-MiraString). Data is
        redacted with Protect-MiraLogData. An entry without a Timestamp gets the time of the sync.

        An entry below the level of the log is not written. Entries that workers enqueued are
        shown in the streams here (Write-MiraLogStream), whatever their level. Entries of
        Write-MiraLog were shown already.

        The folders and the file are created with the first line: on Linux and macOS the folders
        with mode 700 (New-MiraDirectory) and the file with mode 600, both set at creation (plan
        section 5.7). The first write of a scan opens the file with CreateNew, so it never follows
        a file or link that is already there under the name of the scan. Later writes append.
        Control characters and format characters are written as \uXXXX escapes. When the file cannot be written, the function warns once per scan with
        LOG_WRITE_FAILED, drops the entries and returns: the scan goes on.

        A folder that is not private still stops the sync with STORAGE_FOLDER_UNSAFE. The entries
        of workers taken from the queue are shown in the streams first.

        An entry with an event code that is not in the catalog, a level the log does not know, a
        case the strings file does not have, or an argument that is an exception or a secret
        (Assert-MiraLogArgument) is a MIRA bug and throws an UnreachableException. The lines taken
        from the queue before that entry are written and shown first. Without an open log the
        function does nothing.

    .EXAMPLE
        Sync-MiraLog

        Writes what the scan and its workers have logged since the last sync.

    .EXAMPLE
        Sync-MiraLog -WhatIf

        Empties the queue and shows the entries of workers in the streams, but writes no file.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $log = $script:MiraLog
    if ($null -eq $log) {
        return
    }

    $ranks = @{ Debug = 0; Information = 1; Warning = 2; Error = 3 }
    $levels = @('Debug', 'Information', 'Warning', 'Error')
    $minimumRank = $ranks[$log.Level]
    $now = [datetime]::UtcNow
    $lines = [System.Collections.Generic.List[string]]::new()
    $mirrors = [System.Collections.Generic.List[hashtable]]::new()

    # A MIRA bug in one entry stops the drain, but the lines taken before it are still written.
    $bug = $null
    $entry = $null
    try {
        while ($log.Queue.TryDequeue([ref]$entry)) {
            $eventCode = $entry['EventCode']
            if ($eventCode -isnot [string] -or -not $script:MiraEventCatalog.ContainsKey($eventCode)) {
                throw [System.Diagnostics.UnreachableException]::new("A log entry has the event code '$eventCode', which is not in Data/events.psd1.")
            }
            $level = if ($null -ne $entry['Level']) { $entry['Level'] } else { $script:MiraEventCatalog[$eventCode] }
            if ($level -cnotin $levels) {
                throw [System.Diagnostics.UnreachableException]::new("The log entry of '$eventCode' has the level '$level'. Levels are Debug, Information, Warning and Error.")
            }
            $arguments = if ($null -eq $entry['Arguments']) { [object[]]@() } else { [object[]]@($entry['Arguments']) }
            Assert-MiraLogArgument -ArgumentList $arguments -EventCode $eventCode

            $textParameters = @{ Key = $eventCode; ArgumentList = $arguments }
            if ($null -ne $entry['Case']) {
                $textParameters['Case'] = [string]$entry['Case']
            }
            $message = Get-MiraString @textParameters

            if (-not $entry['Mirrored']) {
                $mirror = @{ Level = $level; EventCode = $eventCode; ArgumentList = $arguments }
                if ($null -ne $entry['Case']) {
                    $mirror['Case'] = [string]$entry['Case']
                }
                if ($null -ne $entry['Target']) {
                    $mirror['Target'] = [string]$entry['Target']
                }
                $mirrors.Add($mirror)
            }

            if ($ranks[$level] -lt $minimumRank) {
                continue
            }

            $stamp = $entry['Timestamp']
            $time = if ($null -eq $stamp) {
                $now
            } elseif ($stamp -is [datetimeoffset]) {
                $stamp.UtcDateTime
            } elseif ($stamp -is [datetime]) {
                if ($stamp.Kind -eq [System.DateTimeKind]::Local) { $stamp.ToUniversalTime() } else { [datetime]::SpecifyKind($stamp, [System.DateTimeKind]::Utc) }
            } else {
                throw [System.Diagnostics.UnreachableException]::new("The log entry of '$eventCode' has a Timestamp of type $($stamp.GetType().FullName), not DateTime or DateTimeOffset.")
            }

            $record = [ordered]@{
                ts      = $time.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
                level   = $level
                scanId  = $log.ScanId
                event   = $eventCode
                message = $message
            }
            if ($null -ne $entry['Target']) {
                $record['target'] = [string]$entry['Target']
            }
            if ($null -ne $entry['Provider']) {
                $record['provider'] = [string]$entry['Provider']
            }
            if ($null -ne $entry['DurationMs']) {
                $duration = $entry['DurationMs']
                if (-not ($duration -is [int] -or $duration -is [long]) -or $duration -lt 0) {
                    throw [System.Diagnostics.UnreachableException]::new("The log entry of '$eventCode' has DurationMs '$duration', not a whole number of 0 or more.")
                }
                $record['durationMs'] = [long]$duration
            }
            if ($null -ne $entry['Data']) {
                if ($entry['Data'] -isnot [System.Collections.IDictionary]) {
                    throw [System.Diagnostics.UnreachableException]::new("The log entry of '$eventCode' has Data of type $($entry['Data'].GetType().FullName), not a hashtable.")
                }
                $record['data'] = Protect-MiraLogData -Data $entry['Data']
            }
            # Compressed JSON escapes line breaks and the other controls below U+0020, so every entry
            # stays one line. DEL, the C1 controls and format characters such as U+202E are escaped
            # here, so cat or tail on the file shows them as text. Outside strings JSON has none.
            $json = ConvertTo-Json -InputObject $record -Compress -Depth 12
            $lines.Add([regex]::Replace($json, '[\p{Cc}\p{Cf}]', { param($match) '\u{0:x4}' -f [int]$match.Value[0] }))
        }
    } catch [System.Diagnostics.UnreachableException] {
        $bug = $_.Exception
    }

    # The drained entries of workers are shown also when the write stops with an error.
    try {
        if ($lines.Count -gt 0 -and $PSCmdlet.ShouldProcess($log.Path, (Get-MiraString -Key 'TEXT_ACTION_WRITE_LOG'))) {
            $writer = $null
            $stream = $null
            try {
                if (-not [System.IO.Directory]::Exists($log.Folder)) {
                    # Plan section 5.7: create the root, then check it again before the first write.
                    New-MiraDirectory -Path (Get-MiraDataRoot)
                    $null = Get-MiraDataRoot
                    New-MiraDirectory -Path $log.Folder
                }
                $options = [System.IO.FileStreamOptions]::new()
                # The first write of a scan creates the file and never opens one that exists: a file
                # or link planted under the name of the scan fails here instead of being followed.
                $options.Mode = if ($log.FileCreated) { [System.IO.FileMode]::Append } else { [System.IO.FileMode]::CreateNew }
                $options.Access = [System.IO.FileAccess]::Write
                $options.Share = [System.IO.FileShare]::Read
                if (-not $IsWindows) {
                    $options.UnixCreateMode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite
                }
                $stream = [System.IO.FileStream]::new($log.Path, $options)
                $log.FileCreated = $true
                $writer = [System.IO.StreamWriter]::new($stream, [System.Text.UTF8Encoding]::new($false))
                $writer.NewLine = "`n"
                foreach ($line in $lines) {
                    $writer.WriteLine($line)
                }
                $writer.Flush()
            } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
                # A folder that is not private is a security failure (plan section 5.7), not a write failure.
                if ($_.FullyQualifiedErrorId -like 'STORAGE_FOLDER_UNSAFE*') {
                    throw
                }
                if (-not $log.WriteFailed) {
                    $log.WriteFailed = $true
                    Write-MiraLogStream -Level 'Warning' -EventCode 'LOG_WRITE_FAILED' -ArgumentList @($lines.Count, $log.Path, $_.Exception.Message) -Target $log.Path
                } else {
                    Write-Verbose -Message "Dropped $($lines.Count) log entries that could not be written to '$($log.Path)': $($_.Exception.Message)"
                }
            } finally {
                if ($null -ne $writer) {
                    $writer.Dispose()
                } elseif ($null -ne $stream) {
                    $stream.Dispose()
                }
            }
        }
    } finally {
        foreach ($mirror in $mirrors) {
            Write-MiraLogStream @mirror
        }
    }
    if ($null -ne $bug) {
        throw $bug
    }
}
