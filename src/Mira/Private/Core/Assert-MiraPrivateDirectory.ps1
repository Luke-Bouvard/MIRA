function Assert-MiraPrivateDirectory {
    <#
    .SYNOPSIS
        Fails unless a folder MIRA just created is private to the current user.

    .DESCRIPTION
        New-MiraDirectory checks whether a folder exists and then creates it. In that gap another
        user can create the folder, or a symbolic link with its name, in a shared parent such as
        /tmp. [System.IO.Directory]::CreateDirectory then succeeds without error. This check
        reads the item without following links and changes nothing (plan section 5.7). The item
        must be a real folder, not a link, owned by the current user, with no group or other
        permission bits. Otherwise the function throws a terminating STORAGE_FOLDER_UNSAFE error
        that names the path.

        Use it on Linux and macOS only, right after a folder is created.

    .PARAMETER Path
        The full path of the folder to check.

    .EXAMPLE
        Assert-MiraPrivateDirectory -Path '/home/user/.local/share/MIRA'

        Returns nothing when the folder is a real folder of the current user with mode 700.

    .EXAMPLE
        try { Assert-MiraPrivateDirectory -Path $folder } catch { $_.Exception.Message }

        Shows why the folder is not private, for example that another user owns it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Path
    )

    $stat = (Get-Item -LiteralPath $Path -Force -ErrorAction Stop).UnixStat
    $issues = [System.Collections.Generic.List[string]]::new()
    if ("$($stat.ItemType)" -ne 'Directory') {
        $issues.Add("it is a $($stat.ItemType), not a folder")
    } else {
        if ($stat.UserId -ne (Get-MiraCurrentUserId)) {
            $issues.Add("it belongs to $(Format-MiraUnixOwner -Stat $stat)")
        }
        $mode = [System.IO.UnixFileMode]($stat.Mode -band 0x1FF)
        $othersBits = [System.IO.UnixFileMode]'GroupRead, GroupWrite, GroupExecute, OtherRead, OtherWrite, OtherExecute'
        if (($mode -band $othersBits) -ne 0) {
            $issues.Add("it has mode $([System.Convert]::ToString([int]$mode, 8)) instead of 700")
        }
    }
    if ($issues.Count -gt 0) {
        $message = "MIRA created the folder '$Path', but it is not private: $($issues -join '; '). Another user may have created it first. Remove it, check who can write to its parent folder, and run the command again."
        $exception = [System.UnauthorizedAccessException]::new($message)
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'STORAGE_FOLDER_UNSAFE', [System.Management.Automation.ErrorCategory]::SecurityError, $Path))
    }
}
