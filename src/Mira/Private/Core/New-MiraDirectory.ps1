function New-MiraDirectory {
    <#
    .SYNOPSIS
        Creates a folder and its missing parents, with mode 700 on Unix.

    .DESCRIPTION
        Every folder MIRA creates is private to the user (plan section 5.7). On Linux and macOS each
        missing folder, parents included, is created with mode 700 by
        [System.IO.Directory]::CreateDirectory with a UnixFileMode. The mode is set at creation and
        never afterwards, so no folder is open to other users for a moment. .NET applies that mode
        only to the last folder of the path, which is why the function creates each missing level
        on its own, from the top down.

        Folders that already exist keep their mode. On Windows the per-user LocalApplicationData
        ACL already restricts access, so the folders inherit the ACL of their parent.

        On Unix each new folder is checked with Assert-MiraPrivateDirectory right after it is
        created. That catches a folder or link that another user created between the existence
        check and the create: the function then fails with STORAGE_FOLDER_UNSAFE.

        The function returns nothing. A file or a dangling link in the way makes it fail.

    .PARAMETER Path
        The full path of the folder to create.

    .EXAMPLE
        New-MiraDirectory -Path (Join-Path -Path (Get-MiraDataRoot) -ChildPath 'scans')

        Creates the data root, if missing, and its scans folder, both with mode 700 on Unix.

    .EXAMPLE
        New-MiraDirectory -Path (Join-Path -Path (Get-MiraDataRoot) -ChildPath 'logs/20261215') -WhatIf

        Describes the folders it would create and creates none.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ [System.IO.Path]::IsPathFullyQualified($_) }, ErrorMessage = 'Path "{0}" is not a full path. Pass a full path, for example (Join-Path -Path (Get-MiraDataRoot) -ChildPath ''scans'').')]
        [string] $Path
    )

    [string] $fullPath = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($Path))

    # Collect the missing folders from the deepest up, then create them from the top down.
    $missing = [System.Collections.Generic.Stack[string]]::new()
    [string] $current = $fullPath
    while (-not [string]::IsNullOrEmpty($current) -and -not [System.IO.Directory]::Exists($current)) {
        $missing.Push($current)
        $current = [System.IO.Path]::GetDirectoryName($current)
    }
    if ($missing.Count -eq 0) {
        return
    }
    if (-not $PSCmdlet.ShouldProcess($fullPath, (Get-MiraString -Key 'TEXT_ACTION_CREATE_DIRECTORY'))) {
        return
    }

    [System.IO.UnixFileMode] $privateMode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite -bor [System.IO.UnixFileMode]::UserExecute
    while ($missing.Count -gt 0) {
        [string] $folder = $missing.Pop()
        # Without this try, and without one in the caller, PowerShell would show the error and go on
        # with the next level, inside a folder that was just refused.
        try {
            if ($IsWindows) {
                $null = [System.IO.Directory]::CreateDirectory($folder)
            } else {
                $null = [System.IO.Directory]::CreateDirectory($folder, $privateMode)
                # CreateDirectory also succeeds when another user created the folder or a link first.
                Assert-MiraPrivateDirectory -Path $folder
            }
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }
}
