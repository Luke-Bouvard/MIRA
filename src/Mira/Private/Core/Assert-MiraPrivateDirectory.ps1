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

    [object] $stat = (Get-Item -LiteralPath $Path -Force -ErrorAction Stop).UnixStat
    $issues = [System.Collections.Generic.List[string]]::new()
    if ("$($stat.ItemType)" -ne 'Directory') {
        $issues.Add((Get-MiraString -Key 'STORAGE_FOLDER_UNSAFE' -Case 'NotFolder' -ArgumentList "$($stat.ItemType)"))
    } else {
        # Stop when the current user is unknown. Outside a try, PowerShell would go on after the error
        # and skip the owner check.
        try {
            [long] $currentUserId = Get-MiraCurrentUserId
        } catch {
            # Every type: an error that no catch matches would let the function go on too.
            $PSCmdlet.ThrowTerminatingError($_)
        }
        if ($stat.UserId -ne $currentUserId) {
            $issues.Add((Get-MiraString -Key 'STORAGE_FOLDER_UNSAFE' -Case 'OtherOwner' -ArgumentList (Format-MiraUnixOwner -Stat $stat)))
        }
        $mode = [System.IO.UnixFileMode]($stat.Mode -band 0x1FF)
        $othersBits = [System.IO.UnixFileMode]'GroupRead, GroupWrite, GroupExecute, OtherRead, OtherWrite, OtherExecute'
        if (($mode -band $othersBits) -ne 0) {
            $issues.Add((Get-MiraString -Key 'STORAGE_FOLDER_UNSAFE' -Case 'OpenMode' -ArgumentList ([System.Convert]::ToString([int]$mode, 8))))
        }
    }
    if ($issues.Count -gt 0) {
        [hashtable] $errorParameters = @{
            ArgumentList  = @($Path, ($issues -join '; '))
            Category      = 'SecurityError'
            TargetObject  = $Path
            ExceptionType = [System.UnauthorizedAccessException]
        }
        [System.Management.Automation.ErrorRecord] $record = New-MiraErrorRecord -EventCode 'STORAGE_FOLDER_UNSAFE' @errorParameters
        $PSCmdlet.ThrowTerminatingError($record)
    }
}
