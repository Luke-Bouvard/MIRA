function Move-MiraFile {
    <#
    .SYNOPSIS
        Moves a file to a new name in the same folder, replacing a file that is there.

    .DESCRIPTION
        The last step of Write-MiraFileAtomic (plan section 5.7): [System.IO.File]::Move with
        overwrite. In the same folder that is one rename, so other programs see the old file or the
        new one, never a part. A symbolic link at the destination is replaced itself; the file it
        pointed to is not touched.

        On Windows a file that another process holds open cannot be replaced, so the move is tried
        again, briefly, when it fails because the file is in use (Test-MiraFileInUseError) or access
        is denied. With the defaults that is 10 attempts over about half a second. Each retry is
        written to the verbose stream. Linux and macOS replace an open file, so there the first
        failure is final.

        The function returns nothing. When the last attempt fails, it throws the error of that
        attempt and the source stays where it was.

    .PARAMETER Path
        The full path of the file to move.

    .PARAMETER Destination
        The full path of the new name.

    .PARAMETER AttemptCount
        How many times to try the move on Windows. Default 10.

    .PARAMETER RetryDelayMs
        The pause between two attempts in milliseconds. Default 50.

    .EXAMPLE
        Move-MiraFile -Path $tempPath -Destination (Join-Path -Path $scans -ChildPath "$scanId.json")

        Puts the finished temp file in place of the snapshot.

    .EXAMPLE
        Move-MiraFile -Path $tempPath -Destination $reportPath -AttemptCount 3 -RetryDelayMs 200 -Verbose

        Tries three times on Windows while a browser holds the old report open, and shows each retry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ [System.IO.Path]::IsPathFullyQualified($_) }, ErrorMessage = 'Path "{0}" is not a full path. Pass a full path, for example (Join-Path -Path $scans -ChildPath ''scan.json.tmp'').')]
        [string] $Path,

        [Parameter(Mandatory)]
        [ValidateScript({ [System.IO.Path]::IsPathFullyQualified($_) }, ErrorMessage = 'Destination "{0}" is not a full path. Pass a full path, for example (Join-Path -Path $scans -ChildPath ''scan.json'').')]
        [string] $Destination,

        [Parameter()]
        [ValidateRange(1, 100)]
        [int] $AttemptCount = 10,

        [Parameter()]
        [ValidateRange(0, 10000)]
        [int] $RetryDelayMs = 50
    )

    for ([int] $attempt = 1; ; $attempt++) {
        try {
            [System.IO.File]::Move($Path, $Destination, $true)
            return
        } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            [System.Exception] $failure = $_.Exception
            if ($failure -is [System.Management.Automation.MethodInvocationException] -and $null -ne $failure.InnerException) {
                $failure = $failure.InnerException
            }
            [bool] $inUse = $failure -is [System.UnauthorizedAccessException] -or (Test-MiraFileInUseError -Exception $failure)
            if (-not ($IsWindows -and $inUse -and $attempt -lt $AttemptCount)) {
                throw
            }
            Write-Verbose -Message "Moving '$Path' to '$Destination' failed in attempt $attempt of ${AttemptCount}: $($failure.Message) Trying again in $RetryDelayMs ms."
            Start-Sleep -Milliseconds $RetryDelayMs
        }
    }
}
