# The lock this session holds on the data store, or $null. Lock-MiraDataStore sets it,
# Unlock-MiraDataStore clears it. Keys: Path (of mira.lock) and Stream (the open FileStream).
[hashtable] $script:MiraDataStoreLock = $null

function Lock-MiraDataStore {
    <#
    .SYNOPSIS
        Takes the lock of the data store, so that only one scan at a time writes to it.

    .DESCRIPTION
        Opens mira.lock in the data root with FileShare.None and keeps it open until
        Unlock-MiraDataStore (plan section 5.7). Windows enforces the share mode; on Linux and macOS
        .NET takes an exclusive flock on the file. A second scan, in this session or in another
        process, fails fast with SCAN_LOCKED. The operating system releases the lock when the
        process ends, so a crashed scan never leaves the store locked.

        The function first creates the data root with New-MiraDirectory and then resolves it again,
        so a root that another user created in between is reported before the first write (plan
        section 5.7). On Linux and macOS mira.lock is created with mode 600, set at creation. An
        existing mira.lock is opened as it is: its content and mode stay unchanged. It is opened for
        reading only, because the lock needs no data.

        Other failures, such as a folder named mira.lock, are thrown as the file system reports them.

        The function has no -WhatIf or -Confirm, because it runs only inside a scan the user has
        already approved, and creates the data root with -Confirm:$false (plan section 4.2).

    .EXAMPLE
        Lock-MiraDataStore
        try { Invoke-MiraScanPhase } finally { Unlock-MiraDataStore }

        Holds the data store for the length of a scan and always releases it.

    .EXAMPLE
        try { Lock-MiraDataStore } catch { ($_.FullyQualifiedErrorId -split ',')[0] }

        Returns SCAN_LOCKED while another scan uses the same data root.
    #>
    [CmdletBinding()]
    param()

    if ($null -ne $script:MiraDataStoreLock) {
        [string] $held = $script:MiraDataStoreLock.Path
        [hashtable] $errorParameters = @{
            ArgumentList  = $held
            Category      = 'ResourceBusy'
            TargetObject  = $held
            ExceptionType = [System.IO.IOException]
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SCAN_LOCKED' @errorParameters))
    }

    # Plan section 5.7: create the root, then check it again before the first write.
    # The catch stops the function, so it never takes the lock in a folder that was refused.
    try {
        New-MiraDirectory -Path (Get-MiraDataRoot) -Confirm:$false
        [string] $path = [System.IO.Path]::Join((Get-MiraDataRoot), 'mira.lock')
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $options = [System.IO.FileStreamOptions]::new()
    $options.Mode = [System.IO.FileMode]::OpenOrCreate
    $options.Access = [System.IO.FileAccess]::Read
    $options.Share = [System.IO.FileShare]::None
    if (-not $IsWindows) {
        $options.UnixCreateMode = [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite
    }
    try {
        $stream = [System.IO.FileStream]::new($path, $options)
    } catch [System.IO.IOException] {
        [System.Exception] $failure = $_.Exception
        if ($failure -is [System.Management.Automation.MethodInvocationException] -and $null -ne $failure.InnerException) {
            $failure = $failure.InnerException
        }
        if (-not (Test-MiraFileInUseError -Exception $failure)) {
            throw
        }
        [hashtable] $errorParameters = @{
            ArgumentList   = $path
            Category       = 'ResourceBusy'
            TargetObject   = $path
            ExceptionType  = [System.IO.IOException]
            InnerException = $failure
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SCAN_LOCKED' @errorParameters))
    }
    $script:MiraDataStoreLock = @{ Path = $path; Stream = $stream }
}
