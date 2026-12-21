function Sync-MiraLog {
    <#
    .SYNOPSIS
        Writes the queued entries of the scan log to its file.

    .DESCRIPTION
        The one writer of the scan log (plan section 5.10). Write-MiraLog and the workers only
        enqueue; this function empties the queue of the log that Open-MiraLog started and appends
        one JSON line per entry to logs/<yyyyMMdd>/<ScanId>.jsonl in the data root, through one
        StreamWriter for the whole scan: UTF-8 without a byte order mark, LF line ends. The scan calls it between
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
        section 5.7). The file is opened once, with CreateNew, and stays open until Close-MiraLog:
        MIRA never follows a file or link that is already there under the name of the scan, and
        later lines go to the file it created, whatever happens to its name. Every sync flushes.
        Control characters and format characters are written as \uXXXX escapes.

        When the file cannot be opened or written, the function warns with LOG_WRITE_FAILED,
        drops the entries and returns: the scan goes on. The file is not opened again, so the rest
        of the scan only shows its entries in the streams.

        The function has no -WhatIf or -Confirm: it runs only inside a scan that the user has
        already approved, and it creates the folders with New-MiraDirectory -Confirm:$false, so
        a scan run with -Confirm does not ask again at every sync.

        A folder that is not private still stops the sync with STORAGE_FOLDER_UNSAFE. The entries
        of workers taken from the queue are shown in the streams first.
        After this, or any other error before the file is open, the file is not opened again in this
        scan: a later sync would find the refused folder in place and write in it.

        An entry with an event code that is not in the catalog, a level the log does not know, a
        case the strings file does not have, an argument that is an exception or a secret
        (Assert-MiraLogArgument), an EventCode, Level, Case, Target or Provider that is not text,
        or a DurationMs that is not a whole number is a MIRA bug and throws an
        UnreachableException that names the type of a wrong field, never its text. Nothing of
        that entry is written or shown. The lines taken from the queue before that entry are
        written and shown first. Without an open log the function does nothing.

    .EXAMPLE
        Sync-MiraLog

        Writes what the scan and its workers have logged since the last sync.

    .EXAMPLE
        $null = Open-MiraLog -ScanId $scanId -Level 'Information'
        Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo'
        Sync-MiraLog

        Creates the log file of the scan, writes the warning to it and keeps the file open.
    #>
    [CmdletBinding()]
    param()

    [hashtable] $log = $script:MiraLog
    if ($null -eq $log) {
        return
    }

    [hashtable] $ranks = @{ Debug = 0; Information = 1; Warning = 2; Error = 3 }
    [string[]] $levels = @('Debug', 'Information', 'Warning', 'Error')
    [int] $minimumRank = $ranks[$log.Level]
    [datetime] $now = [datetime]::UtcNow
    $lines = [System.Collections.Generic.List[string]]::new()
    $mirrors = [System.Collections.Generic.List[hashtable]]::new()

    # A MIRA bug in one entry stops the drain, but the lines taken before it are still written.
    [System.Exception] $bug = $null
    [hashtable] $entry = $null
    try {
        while ($log.Queue.TryDequeue([ref]$entry)) {
            # Plan section 5.10: the fields of an entry are text or numbers. A field of another type
            # is named by its type only: the text of an exception or an object can hold a stack
            # trace or a secret, so it never reaches the file, a stream or an error.
            foreach ($field in @('EventCode', 'Level', 'Case', 'Target', 'Provider')) {
                if ($null -ne $entry[$field] -and $entry[$field] -isnot [string]) {
                    throw [System.Diagnostics.UnreachableException]::new("A log entry has a $field of type $($entry[$field].GetType().FullName). Pass the $field as text, never an exception or an object.")
                }
            }
            [object] $eventCode = $entry['EventCode']
            if ($null -eq $eventCode -or -not $script:MiraEventCatalog.ContainsKey($eventCode)) {
                throw [System.Diagnostics.UnreachableException]::new("A log entry has the event code '$eventCode', which is not in Data/events.psd1.")
            }
            [object] $level = if ($null -ne $entry['Level']) { $entry['Level'] } else { $script:MiraEventCatalog[$eventCode] }
            if ($level -cnotin $levels) {
                throw [System.Diagnostics.UnreachableException]::new("The log entry of '$eventCode' has the level '$level'. Levels are Debug, Information, Warning and Error.")
            }
            [object[]] $arguments = if ($null -eq $entry['Arguments']) { [object[]]@() } else { [object[]]@($entry['Arguments']) }
            Assert-MiraLogArgument -ArgumentList $arguments -EventCode $eventCode
            [object] $duration = $entry['DurationMs']
            if ($null -ne $duration -and -not ($duration -is [int] -or $duration -is [long])) {
                throw [System.Diagnostics.UnreachableException]::new("The log entry of '$eventCode' has a DurationMs of type $($duration.GetType().FullName), not a whole number.")
            }

            [hashtable] $textParameters = @{ Key = $eventCode; ArgumentList = $arguments }
            if ($null -ne $entry['Case']) {
                $textParameters['Case'] = [string]$entry['Case']
            }
            [string] $message = Get-MiraString @textParameters

            if (-not $entry['Mirrored']) {
                [hashtable] $mirror = @{ Level = $level; EventCode = $eventCode; ArgumentList = $arguments }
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

            [object] $stamp = $entry['Timestamp']
            [datetime] $time = if ($null -eq $stamp) {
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
            if ($null -ne $duration) {
                if ($duration -lt 0) {
                    throw [System.Diagnostics.UnreachableException]::new("The log entry of '$eventCode' has DurationMs $duration, below 0.")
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
            [string] $json = ConvertTo-Json -InputObject $record -Compress -Depth 12
            $lines.Add([regex]::Replace($json, '[\p{Cc}\p{Cf}]', { param([System.Text.RegularExpressions.Match] $match) '\u{0:x4}' -f [int]$match.Value[0] }))
        }
    } catch [System.Diagnostics.UnreachableException] {
        $bug = $_.Exception
    }

    # The drained entries of workers are shown also when the write stops with an error.
    try {
        if ($lines.Count -gt 0 -and $log.WriteFailed) {
            Write-Verbose -Message "Dropped $($lines.Count) log entries: writing the scan log '$($log.Path)' failed earlier in this scan."
        } elseif ($lines.Count -gt 0) {
            [System.IO.FileStream] $stream = $null
            try {
                if ($null -eq $log.Writer) {
                    # Failed until the file is open. A later sync finds a refused folder in place and
                    # would not check it again, so it must not try to open the file there.
                    $log.WriteFailed = $true
                    if (-not [System.IO.Directory]::Exists($log.Folder)) {
                        # Plan section 5.7: create the root, then check it again before the first write.
                        # The scan that runs this sync has asked already: no second prompt under -Confirm.
                        New-MiraDirectory -Path (Get-MiraDataRoot) -Confirm:$false
                        $null = Get-MiraDataRoot
                        New-MiraDirectory -Path $log.Folder -Confirm:$false
                    }
                    # One writer for the whole scan, opened with CreateNew: a file or link planted under
                    # the name of the scan fails here instead of being followed, and later writes go to
                    # the file MIRA created, whatever happens to its name.
                    $options = [System.IO.FileStreamOptions]::new()
                    $options.Mode = [System.IO.FileMode]::CreateNew
                    $options.Access = [System.IO.FileAccess]::Write
                    $options.Share = [System.IO.FileShare]::Read
                    if (-not $IsWindows) {
                        $options.UnixCreateMode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite
                    }
                    $stream = [System.IO.FileStream]::new($log.Path, $options)
                    $writer = [System.IO.StreamWriter]::new($stream, [System.Text.UTF8Encoding]::new($false))
                    $writer.NewLine = "`n"
                    $log.Writer = $writer
                    $log.WriteFailed = $false
                    $stream = $null
                }
                foreach ($line in $lines) {
                    $log.Writer.WriteLine($line)
                }
                $log.Writer.Flush()
            } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
                # A folder that is not private is a security failure (plan section 5.7), not a write failure.
                if ($_.FullyQualifiedErrorId -like 'STORAGE_FOLDER_UNSAFE*') {
                    throw
                }
                # The file of this scan is not opened again: opening it by its name could follow a link
                # put in its place. The rest of the scan only shows its entries in the streams.
                $log.WriteFailed = $true
                [hashtable] $streamParameters = @{
                    Level        = 'Warning'
                    ArgumentList = @($lines.Count, $log.Path, $_.Exception.Message)
                    Target       = $log.Path
                }
                Write-MiraLogStream -EventCode 'LOG_WRITE_FAILED' @streamParameters
                if ($null -ne $stream) {
                    $stream.Dispose()
                }
                if ($null -ne $log.Writer) {
                    try {
                        $log.Writer.Dispose()
                    } catch [System.IO.IOException] {
                        Write-Verbose -Message "Closing the scan log '$($log.Path)' after the failed write failed too: $($_.Exception.Message)"
                    }
                    $log.Writer = $null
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
