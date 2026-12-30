function Remove-MiraExpiredSnapshot {
    <#
    .SYNOPSIS
        Removes the oldest snapshots, and keeps as many as the retention says.

    .DESCRIPTION
        Snapshot retention (plan section 5.7), run after a scan was saved, with
        Storage.SnapshotRetention. The function keeps that many of the newest snapshots, whatever
        their scope, and removes the older ones. It never removes the two latest scans of a scope
        (Get-MiraScopeKey), so a scan keeps the scan that it is compared with when the user scans
        several subnets in turn. More snapshots than the retention can therefore stay. With 0 it
        keeps all.

        It works with every storage backend, and only with the scans that the backend lists: a
        snapshot that is not valid is never removed and does not count. Reports and logs stay.

        One SNAPSHOT_PRUNED entry in the log says how many snapshots were removed, with their ids.
        A snapshot that cannot be removed gives a SNAPSHOT_PRUNED warning, and the function goes on
        with the next. When the backend refuses the whole folder with STORAGE_FOLDER_UNSAFE, it stops
        after one warning.

        The function returns nothing. A scan calls it with -Confirm:$false, because the user has
        already approved the scan.

    .PARAMETER Backend
        The name of the storage backend: Storage.Backend of the configuration.

    .PARAMETER SnapshotRetention
        How many snapshots to keep, from 0 to 100000: Storage.SnapshotRetention of the configuration.

    .EXAMPLE
        Remove-MiraExpiredSnapshot -Backend $config.Storage.Backend -SnapshotRetention $config.Storage.SnapshotRetention

        Removes the snapshots beyond the configured retention. By default it keeps all.

    .EXAMPLE
        Remove-MiraExpiredSnapshot -Backend 'Json' -SnapshotRetention 30 -WhatIf

        Lists the snapshots that a retention of 30 would remove, and removes none.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Backend,

        [Parameter(Mandatory)]
        [ValidateRange(0, 100000)]
        [int] $SnapshotRetention
    )

    if ($SnapshotRetention -eq 0) {
        return
    }
    # The catch stops the function, so it never goes on with a part of the list.
    try {
        [pscustomobject] $storage = Get-MiraStorage -Name $Backend
        [object[]] $scans = @(& $storage.List)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $removed = [System.Collections.Generic.List[string]]::new()
    $scopeCounts = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    for ([int] $index = 0; $index -lt $scans.Count; $index++) {
        [pscustomobject] $scan = $scans[$index]
        [string] $scopeKey = Get-MiraScopeKey -Subnet $scan.Subnets -Exclude $scan.Exclude
        [int] $newerOfScope = 0
        $null = $scopeCounts.TryGetValue($scopeKey, [ref]$newerOfScope)
        $scopeCounts[$scopeKey] = $newerOfScope + 1
        if ($index -lt $SnapshotRetention -or $newerOfScope -lt 2) {
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($scan.ScanId, (Get-MiraString -Key 'TEXT_ACTION_REMOVE_SNAPSHOT'))) {
            continue
        }
        try {
            & $storage.Remove -ScanId $scan.ScanId -Confirm:$false
            $removed.Add($scan.ScanId)
        } catch {
            # Every type: which one depends on the backend, and one snapshot must not stop the rest.
            [hashtable] $logParameters = @{
                ArgumentList = @($scan.ScanId, $_.Exception.GetBaseException().Message)
                Level        = 'Warning'
            }
            Write-MiraLog -EventCode 'SNAPSHOT_PRUNED' -Case 'Failed' @logParameters
            # The folder is refused for every snapshot, so one warning is enough.
            if ($_.FullyQualifiedErrorId.StartsWith('STORAGE_FOLDER_UNSAFE,', [System.StringComparison]::Ordinal)) {
                break
            }
        }
    }
    if ($removed.Count -gt 0) {
        Write-MiraLog -EventCode 'SNAPSHOT_PRUNED' -ArgumentList $removed.Count, $SnapshotRetention -Data @{ ScanIds = $removed.ToArray() }
    }
}
