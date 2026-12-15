# The effective user id of this process, read once per session.
$script:MiraCurrentUserId = $null

function Get-MiraCurrentUserId {
    <#
    .SYNOPSIS
        Returns the effective Unix user id of the current process.

    .DESCRIPTION
        .NET has no public API for the user id, and user names can differ from it: a container
        user without a passwd entry has no name. The function therefore creates a temporary folder,
        reads its owner, deletes it and keeps the id for the rest of the session. A new folder
        always belongs to the effective user id of the process that created it.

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
    if ($null -eq $script:MiraCurrentUserId) {
        $probe = [System.IO.Directory]::CreateTempSubdirectory('mira-uid-')
        try {
            $script:MiraCurrentUserId = [long](Get-Item -LiteralPath $probe.FullName -Force -ErrorAction Stop).UnixStat.UserId
        } finally {
            $probe.Delete()
        }
    }
    $script:MiraCurrentUserId
}
