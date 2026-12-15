# The effective user id of this process, read once per session.
$script:MiraCurrentUserId = $null
# Linux reports the user ids of the process here. Tests point it elsewhere to reach the macOS route.
$script:MiraProcStatusPath = '/proc/self/status'

function Get-MiraCurrentUserId {
    <#
    .SYNOPSIS
        Returns the effective Unix user id of the current process.

    .DESCRIPTION
        .NET has no public API for the user id, and user names are no substitute: a container user
        without a passwd entry has no name. On Linux the function reads the effective id, the
        second number of the Uid line in /proc/self/status. Where that file does not exist, as on
        macOS, it creates a temporary folder, reads its owner and deletes it: a new folder always
        belongs to the effective user id of the process that created it. The id is kept for the
        rest of the session.

        Use it on Linux and macOS only. On Windows it returns $null.

    .EXAMPLE
        (Get-Item -LiteralPath $path -Force).UnixStat.UserId -eq (Get-MiraCurrentUserId)

        Tests whether the current user owns the item at $path.

    .EXAMPLE
        Get-MiraCurrentUserId

        Returns 1000 for the first user account on most Linux systems.

    .OUTPUTS
        System.Int64
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param()

    if ($IsWindows) {
        return $null
    }
    if ($null -ne $script:MiraCurrentUserId) {
        return $script:MiraCurrentUserId
    }

    if ([System.IO.File]::Exists($script:MiraProcStatusPath)) {
        foreach ($line in [System.IO.File]::ReadAllLines($script:MiraProcStatusPath)) {
            if ($line -match '\AUid:\s+\d+\s+(\d+)') {
                $script:MiraCurrentUserId = [long]$Matches[1]
                return $script:MiraCurrentUserId
            }
        }
    }

    try {
        $probe = [System.IO.Directory]::CreateTempSubdirectory('mira-uid-')
    } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
        $message = "MIRA cannot find out the current user id: it could not create a folder in the temporary folder '$([System.IO.Path]::GetTempPath())'. Set TMPDIR to a folder you can write to."
        $exception = [System.InvalidOperationException]::new($message, $_.Exception)
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'CONFIG_INVALID', [System.Management.Automation.ErrorCategory]::ResourceUnavailable, $null))
    }
    try {
        $script:MiraCurrentUserId = [long](Get-Item -LiteralPath $probe.FullName -Force -ErrorAction Stop).UnixStat.UserId
    } finally {
        $probe.Delete()
    }
    $script:MiraCurrentUserId
}
