function Remove-MiraExpiredLog {
    <#
    .SYNOPSIS
        Removes the log folders that are older than the retention.

    .DESCRIPTION
        Log retention (plan section 5.10), run after a scan with Logging.RetentionDays. Every scan
        logs to logs/<yyyyMMdd>/<ScanId>.jsonl in the data root. The function removes each folder
        under logs/ whose name is a valid date in that form and lies more than RetentionDays days
        before today, in UTC. With 30, a scan of 30 days ago keeps its log and one of 31 days ago
        loses it.

        The age comes from the name, not from the time stamps of the folder, which copies and
        backups change. A name that is not a date, a file, and a symbolic link under logs/ stay as
        they are. Removing a folder removes the links in it, never what they point to.

        Retention never deletes outside the data root. When logs itself is a symbolic link, or on
        Linux and macOS belongs to another user, nothing is removed and the function warns with
        LOG_PRUNE_FAILED. A folder that cannot be removed gives the same warning, through
        Write-MiraLog, and the function goes on with the next. Nothing happens when logs/ does not
        exist.

    .PARAMETER RetentionDays
        How many days of logs to keep, from 1 to 3650: Logging.RetentionDays of the configuration.

    .EXAMPLE
        Remove-MiraExpiredLog -RetentionDays $config.Logging.RetentionDays

        Removes the logs older than the configured retention, 30 days by default.

    .EXAMPLE
        Remove-MiraExpiredLog -RetentionDays 7 -WhatIf

        Lists the log folders older than a week without removing them.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateRange(1, 3650)]
        [int] $RetentionDays
    )

    # The catch stops the function, so it never goes on without a data root.
    # Join-Path only stops for a missing drive with -ErrorAction Stop.
    try {
        [string] $logsFolder = Join-Path -Path (Get-MiraDataRoot) -ChildPath 'logs' -ErrorAction Stop
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if (-not [System.IO.Directory]::Exists($logsFolder)) {
        return
    }
    # Read without following a link: Get-Item returns the link itself.
    [System.IO.DirectoryInfo] $logsItem = Get-Item -LiteralPath $logsFolder -Force -ErrorAction Stop
    # Stop when the current user is unknown. Outside a try, PowerShell would go on after the error
    # and remove folders that may belong to another user.
    try {
        [bool] $foreign = -not $IsWindows -and $logsItem.UnixStat.UserId -ne (Get-MiraCurrentUserId)
    } catch {
        # Every type: an error that no catch matches would let the function go on too.
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if ($null -ne $logsItem.LinkTarget -or $logsItem.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint) -or $foreign) {
        [hashtable] $logParameters = @{
            ArgumentList = $logsFolder
            Target       = $logsFolder
        }
        Write-MiraLog -EventCode 'LOG_PRUNE_FAILED' -Case 'LogsFolderNotOwn' @logParameters
        return
    }

    [datetime] $oldestKept = [datetime]::UtcNow.Date.AddDays(-$RetentionDays)
    [System.IO.DirectoryInfo[]] $folders = $logsItem.GetDirectories() | Sort-Object -Property Name
    foreach ($folder in $folders) {
        [datetime] $day = [datetime]::MinValue
        if ($folder.Name -cnotmatch '\A[0-9]{8}\z' -or
            -not [datetime]::TryParseExact($folder.Name, 'yyyyMMdd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$day)) {
            continue
        }
        if ($day -ge $oldestKept) {
            continue
        }
        if ($null -ne $folder.LinkTarget -or $folder.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint)) {
            Write-Verbose -Message "Kept the log folder '$($folder.FullName)': it is a link."
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($folder.FullName, (Get-MiraString -Key 'TEXT_ACTION_REMOVE_LOG_FOLDER'))) {
            continue
        }
        try {
            # Removes links inside the folder, not what they point to.
            $folder.Delete($true)
            Write-Verbose -Message "Removed the log folder '$($folder.FullName)'."
        } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            Write-MiraLog -EventCode 'LOG_PRUNE_FAILED' -ArgumentList $folder.FullName, $_.Exception.Message -Target $folder.FullName
        }
    }
}
