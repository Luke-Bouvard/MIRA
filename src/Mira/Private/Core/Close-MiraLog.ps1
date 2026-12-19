function Close-MiraLog {
    <#
    .SYNOPSIS
        Writes the last entries of the scan log and ends it.

    .DESCRIPTION
        Runs Sync-MiraLog once more, closes the log file that Sync-MiraLog keeps open, and ends the
        log that Open-MiraLog started. The scan calls it in its finally block (plan section 5.1),
        so the log is flushed and closed after an error or Ctrl+C too. The file is closed and the
        log ends also when that last sync fails. The function has no -WhatIf or -Confirm, because
        this clean-up must always run. Afterwards Write-MiraLog only mirrors to
        the streams, and the next scan can open its own log.

        Without an open log the function does nothing.

    .EXAMPLE
        try { Invoke-MiraScanPhase } finally { Close-MiraLog }

        Writes the remaining entries and ends the log, however the scan ends.

    .EXAMPLE
        $null = Open-MiraLog -ScanId $scanId -Level 'Information'
        Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo'
        Close-MiraLog

        Writes the warning to the log file of the scan and ends the log.
    #>
    [CmdletBinding()]
    param()

    if ($null -eq $script:MiraLog) {
        return
    }
    try {
        Sync-MiraLog
    } finally {
        # Always runs, so the file is closed and the next scan can open its own log.
        [System.IO.StreamWriter] $writer = $script:MiraLog.Writer
        [string] $path = $script:MiraLog.Path
        $script:MiraLog = $null
        if ($null -ne $writer) {
            try {
                $writer.Dispose()
            } catch [System.IO.IOException] {
                Write-Verbose -Message "Closing the scan log '$path' failed: $($_.Exception.Message)"
            }
        }
    }
}
