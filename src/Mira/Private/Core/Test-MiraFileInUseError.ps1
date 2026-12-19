function Test-MiraFileInUseError {
    <#
    .SYNOPSIS
        Tells whether an exception means that another handle holds the file.

    .DESCRIPTION
        Opening a file with FileShare.None, or replacing a file on Windows, fails with a plain
        System.IO.IOException when another handle holds the file. Only its HResult tells it apart
        from other I/O errors, and the code depends on the platform:

        * Windows: ERROR_SHARING_VIOLATION (0x80070020) or ERROR_LOCK_VIOLATION (0x80070021).
        * Linux: EWOULDBLOCK (11), from the flock call .NET makes for FileShare.None.
        * macOS: EWOULDBLOCK (35).

        Derived types such as FileNotFoundException are never a file in use, whatever their code.
        Lock-MiraDataStore uses this check to report SCAN_LOCKED, and Move-MiraFile to retry a move
        on Windows.

    .PARAMETER Exception
        The exception to test, as .NET threw it, not the MethodInvocationException that PowerShell
        wraps around it.

    .EXAMPLE
        Test-MiraFileInUseError -Exception $_.Exception.InnerException

        Returns $true inside a catch block when the open failed because another handle holds the file.

    .EXAMPLE
        Test-MiraFileInUseError -Exception ([System.IO.FileNotFoundException]::new('missing'))

        Returns $false: a missing file is not a file in use.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNull()]
        [System.Exception] $Exception
    )

    if ($Exception.GetType() -ne [System.IO.IOException]) {
        return $false
    }
    [int[]] $codes = if ($IsWindows) {
        @([int]0x80070020, [int]0x80070021)
    } elseif ($IsMacOS) {
        @(35)
    } else {
        @(11)
    }
    $Exception.HResult -in $codes
}
