function Write-MiraFileAtomic {
    <#
    .SYNOPSIS
        Writes text to a file so that the file is either the old one or the complete new one.

    .DESCRIPTION
        The atomic write of plan section 5.7, for snapshots and reports. The function creates a temp
        file in the folder of the target, writes the text to it as UTF-8, flushes it to the disk and
        then moves it over the target with Move-MiraFile. A crash or a failure never leaves a
        half-written target.

        The temp file is named <file name>.<random>.tmp and opened with FileMode.CreateNew, so a
        file or link that is already there under that name fails the write instead of being
        followed. On Linux and macOS it is created with mode 600, set at creation and never changed:
        File.WriteAllText would create it as 0644 under umask 0022 and leave it open to other users
        during the write. The new file keeps that mode after the move, also when the old file had
        another one. On Windows it inherits the ACL of its folder.

        When the write or the move fails, the function deletes the temp file and throws the original
        error. The old file stays as it was. If the temp file cannot be deleted either, that is
        written to the verbose stream and the temp file stays behind; it never has the name of the
        target, so readers of the target never see it.

        The folder must exist: create it first with New-MiraDirectory. The function has no -WhatIf
        or -Confirm, because it runs only inside a command the user has already approved, such as
        saving a scan (plan section 4.2).

    .PARAMETER Path
        The full path of the file to write.

    .PARAMETER Content
        The text to write, as it is. An empty string writes an empty file.

    .PARAMETER ByteOrderMark
        Starts the file with the UTF-8 byte order mark, which Excel needs to show accents in a CSV
        file (plan section 5.9).

    .EXAMPLE
        Write-MiraFileAtomic -Path (Join-Path -Path $scans -ChildPath "$scanId.json") -Content $json

        Saves the snapshot of a scan without ever leaving half a file.

    .EXAMPLE
        Write-MiraFileAtomic -Path $csvPath -Content ($rows -join "`r`n") -ByteOrderMark

        Writes a CSV report that Excel opens with the right accents.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ [System.IO.Path]::IsPathFullyQualified($_) }, ErrorMessage = 'Path "{0}" is not a full path. Pass a full path, for example (Join-Path -Path (Get-MiraDataRoot) -ChildPath ''scans/scan.json'').')]
        [ValidateScript({ -not [string]::IsNullOrEmpty([System.IO.Path]::GetFileName($_)) }, ErrorMessage = 'Path "{0}" does not name a file. Pass the full path of a file, for example (Join-Path -Path (Get-MiraDataRoot) -ChildPath ''scans/scan.json'').')]
        [string] $Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Content,

        [Parameter()]
        [switch] $ByteOrderMark
    )

    [string] $fullPath = [System.IO.Path]::GetFullPath($Path)
    [string] $folder = [System.IO.Path]::GetDirectoryName($fullPath)
    [string] $tempName = '{0}.{1}.tmp' -f [System.IO.Path]::GetFileName($fullPath), [System.IO.Path]::GetRandomFileName().Replace('.', '')
    [string] $tempPath = [System.IO.Path]::Join($folder, $tempName)

    $options = [System.IO.FileStreamOptions]::new()
    $options.Mode = [System.IO.FileMode]::CreateNew
    $options.Access = [System.IO.FileAccess]::Write
    $options.Share = [System.IO.FileShare]::None
    if (-not $IsWindows) {
        $options.UnixCreateMode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite
    }
    $encoding = [System.Text.UTF8Encoding]::new($ByteOrderMark.IsPresent)

    [bool] $created = $false
    [bool] $moved = $false
    try {
        $stream = [System.IO.FileStream]::new($tempPath, $options)
        $created = $true
        try {
            [byte[]] $preamble = $encoding.GetPreamble()
            $stream.Write($preamble, 0, $preamble.Length)
            [byte[]] $bytes = $encoding.GetBytes($Content)
            $stream.Write($bytes, 0, $bytes.Length)
            # On the disk before the move, so a power cut cannot leave an empty file under the target name.
            $stream.Flush($true)
        } finally {
            $stream.Dispose()
        }
        Move-MiraFile -Path $tempPath -Destination $fullPath
        $moved = $true
    } finally {
        # Also runs on Ctrl+C. The error of the write or the move goes on to the caller.
        if ($created -and -not $moved) {
            try {
                [System.IO.File]::Delete($tempPath)
            } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
                Write-Verbose -Message "Deleting the temp file '$tempPath' after the failed write failed too: $($_.Exception.Message)"
            }
        }
    }
}
