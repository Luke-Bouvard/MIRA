function Unlock-MiraDataStore {
    <#
    .SYNOPSIS
        Releases the lock of the data store that Lock-MiraDataStore took.

    .DESCRIPTION
        Closes mira.lock, so the next scan can take the lock (plan section 5.7). The file itself
        stays: deleting it would let a scan that opened the old file and a scan that creates a new
        one both hold a lock at the same time.

        The function has no -WhatIf or -Confirm, because this clean-up must always run (plan
        section 4.2). Without a lock it does nothing.

    .EXAMPLE
        Lock-MiraDataStore
        try { Invoke-MiraScanPhase } finally { Unlock-MiraDataStore }

        Releases the data store however the scan ends.

    .EXAMPLE
        Unlock-MiraDataStore

        Does nothing when this session holds no lock.
    #>
    [CmdletBinding()]
    param()

    [hashtable] $held = $script:MiraDataStoreLock
    if ($null -eq $held) {
        return
    }
    $script:MiraDataStoreLock = $null
    $held.Stream.Dispose()
}
