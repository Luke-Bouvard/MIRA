function Close-MiraLog {
    <#
    .SYNOPSIS
        Writes the last entries of the scan log and ends it.

    .DESCRIPTION
        Runs Sync-MiraLog once more and then ends the log that Open-MiraLog started. The scan calls
        it in its finally block (plan section 5.1), so the log is flushed after an error or Ctrl+C
        too. The log ends also when that last sync fails. Afterwards Write-MiraLog only mirrors to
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
        $script:MiraLog = $null
    }
}
