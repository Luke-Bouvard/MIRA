# The log of the running scan, or $null outside a scan. Open-MiraLog sets it, Close-MiraLog clears
# it. Keys: ScanId, Level, Folder, Path, Queue, Writer (the open StreamWriter of the file, or $null)
# and WriteFailed.
[hashtable] $script:MiraLog = $null

function Open-MiraLog {
    <#
    .SYNOPSIS
        Opens the log of a scan and returns its queue.

    .DESCRIPTION
        Starts the structured log of one scan (plan section 5.10). From now on Write-MiraLog puts
        its entries in a ConcurrentQueue[hashtable], and Sync-MiraLog writes them to
        logs/<yyyyMMdd>/<ScanId>.jsonl in the data root. The date is the UTC date in the scan id.

        The function returns the queue itself. The scan puts it in the scan context and in every
        work item, so workers in other runspaces can enqueue their entries (plan section 5.6).

        Level is Logging.Level of the configuration: Sync-MiraLog leaves entries below that level
        out of the file. The streams still show them.

        The function creates no folder and no file: Sync-MiraLog creates them with the first
        entry and keeps the file open until Close-MiraLog ends the log. Only one log is open at a
        time.

    .PARAMETER ScanId
        The id of the scan, such as 20261124T101500Z-1a2b3c4d.

    .PARAMETER Level
        The lowest level written to the file: Debug, Information, Warning or Error.

    .EXAMPLE
        $queue = Open-MiraLog -ScanId $scanId -Level $config.Logging.Level

        Opens the log of the scan and keeps the queue for the scan context and the work items.

    .EXAMPLE
        $null = Open-MiraLog -ScanId '20261124T101500Z-1a2b3c4d' -Level 'Debug'
        try { Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' } finally { Close-MiraLog }

        Writes one entry to logs/20261124/20261124T101500Z-1a2b3c4d.jsonl and ends the log.

    .OUTPUTS
        System.Collections.Concurrent.ConcurrentQueue[hashtable]
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Concurrent.ConcurrentQueue[hashtable]])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId,

        [Parameter(Mandatory)]
        [ValidateSet('Debug', 'Information', 'Warning', 'Error', IgnoreCase = $false)]
        [string] $Level
    )

    if ($null -ne $script:MiraLog) {
        throw [System.Diagnostics.UnreachableException]::new("The log of scan '$($script:MiraLog.ScanId)' is still open. Close-MiraLog must end it before Open-MiraLog starts another.")
    }

    # The catch stops the function, so it never returns a queue that no log writes.
    # Join-Path only stops for a missing drive with -ErrorAction Stop.
    try {
        [hashtable] $folderParameters = @{
            Path                = Get-MiraDataRoot
            ChildPath           = 'logs'
            AdditionalChildPath = $ScanId.Substring(0, 8)
            ErrorAction         = 'Stop'
        }
        [string] $folder = Join-Path @folderParameters
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
    $script:MiraLog = @{
        ScanId      = $ScanId
        Level       = $Level
        Folder      = $folder
        Path        = Join-Path -Path $folder -ChildPath "$ScanId.jsonl"
        Queue       = $queue
        Writer      = $null
        WriteFailed = $false
    }
    Write-Output -InputObject $queue -NoEnumerate
}
