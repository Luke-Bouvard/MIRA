function Invoke-MiraWorker {
    <#
    .SYNOPSIS
        Runs a registered worker over work items and streams its results.

    .DESCRIPTION
        The one function that runs workers, and the mock boundary of every provider (plan section
        5.6): unit and contract tests mock it and return fixture data.

        A per-item worker runs once per item. By default the stored worker runs in a plain loop
        in the runspace of the caller, which helps debugging. With -Parallel the items run in
        parallel runspaces, at most ThrottleLimit at once, and each runspace rebuilds the worker
        from its source text, so it cannot call module functions. Providers pass
        -Parallel:$Context.Config.Parallel (decision 2026-12-21).

        An all-items worker runs once, in the runspace of the caller, with every item and the
        throttle limit, in both modes. It keeps at most ThrottleLimit requests in flight itself.

        Results stream out as the worker returns them. Progress (id 2 under the scan progress
        with id 1) is updated every 32 results and at the last one, and the log entries that the
        workers enqueue are written with Sync-MiraLog at least every 500 ms and at the end.

        A worker reports the errors of a target as data and log entries. A worker that throws is
        a MIRA bug: the function throws an UnreachableException that names the worker and the
        type of its error, in both modes. It leaves out the message of the error, because a
        conversion error quotes the value, which can be a secret. Workers run with
        $ErrorActionPreference 'Stop', and their error stream goes to the same check, so an error
        a worker writes without throwing, such as a Write-Error, a cmdlet without -ErrorAction
        Stop or one with -ErrorAction Continue, ends the same way instead of reaching the error
        stream with its message.

        PowerShell keeps every error it raises in $Error, also one that is caught, with its full
        message. At the end of a run, also a failed one, the function removes from $Error every
        record added during the run, so no message of a worker stays in the session. Results
        stream to the caller during the run, so records that the caller's own pipeline adds in
        that time are removed as well. Records from before the run stay. An error that reaches
        the caller is recorded again where it is caught.

    .PARAMETER Name
        The name of a worker that Register-MiraWorker registered.

    .PARAMETER InputObject
        The work items. Each one is a hashtable with everything the worker needs: address,
        timeouts, port, credential and the log queue. Without items nothing runs.

    .PARAMETER ThrottleLimit
        The most workers or requests at once, 1 to 1024, the range of Icmp.ThrottleLimit (plan
        section 5.11).

    .PARAMETER Parallel
        Runs a per-item worker in parallel runspaces instead of a plain loop. An all-items worker
        ignores it.

    .PARAMETER Activity
        The progress activity. The default is the worker name.

    .EXAMPLE
        Invoke-MiraWorker -Name 'IcmpPing' -InputObject $items -ThrottleLimit 128 -Parallel:$Context.Config.Parallel

        Pings every item in parallel runspaces, unless the configuration turns Parallel off.

    .EXAMPLE
        Invoke-MiraWorker -Name 'IcmpPingAsync' -InputObject $items -ThrottleLimit 128 -Activity 'ICMP sweep'

        Runs the all-items ping worker once with every item.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ $script:MiraWorkers.ContainsKey($_) }, ErrorMessage = 'Unknown worker "{0}".')]
        [string] $Name,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable[]] $InputObject,

        [Parameter(Mandatory)]
        [ValidateRange(1, 1024)]
        [int] $ThrottleLimit,

        [Parameter()]
        [switch] $Parallel,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string] $Activity = $Name
    )

    [int] $total = $InputObject.Count
    if ($total -eq 0) {
        return
    }

    [scriptblock] $block = $script:MiraWorkers[$Name].ScriptBlock
    [string] $mode = $script:MiraWorkers[$Name].Mode
    # Runs the worker with every error terminating, also a Write-Error or a cmdlet without
    # -ErrorAction Stop, so each one ends in the UnreachableException below. An error written with
    # -ErrorAction Continue still goes to the error stream, so 2>&1 sends it to the same check. A
    # child scope, so the preference does not reach the progress and log calls of this function.
    [scriptblock] $invokeWorker = {
        param([hashtable] $Parameters)
        $ErrorActionPreference = 'Stop'
        & $block @Parameters 2>&1
    }
    # The newest error record from before the run. PowerShell keeps every caught error in $Error,
    # with a message that can quote a secret, so the run removes the records it added (see the end).
    [object] $newestError = if ($global:Error.Count -gt 0) { $global:Error[0] } else { $null }
    # Counts results as they stream in, so progress and log syncs happen during the run.
    [hashtable] $state = @{ Done = 0; SinceSync = [System.Diagnostics.Stopwatch]::StartNew() }
    [scriptblock] $track = {
        process {
            # Every mode hands an error of the worker over as an ErrorRecord, so all fail alike. Only
            # the type is named: PowerShell quotes the value in conversion errors, and in a worker
            # that value can be a secret it has just converted to plain text.
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                throw [System.Diagnostics.UnreachableException]::new("The worker '$Name' threw $($_.Exception.GetType().FullName). Workers report the errors of a target as data and log entries (plan section 5.6).")
            }
            $state.Done++
            if ($state.Done % 32 -eq 0 -or $state.Done -eq $total) {
                # An all-items worker may return more results than items.
                [hashtable] $progressParameters = @{
                    Id              = 2
                    ParentId        = 1
                    Activity        = $Activity
                    Status          = "$($state.Done) / $total"
                    PercentComplete = [math]::Min(100, [int]($state.Done * 100 / $total))
                }
                Write-Progress @progressParameters
            }
            if ($state.SinceSync.ElapsedMilliseconds -ge 500) {
                Sync-MiraLog
                $state.SinceSync.Restart()
            }
            $_
        }
    }

    try {
        if ($mode -eq 'AllItems') {
            & {
                try {
                    & $invokeWorker -Parameters @{ Item = $InputObject; ThrottleLimit = $ThrottleLimit }
                } catch {
                    $_
                }
            } | & $track
        } elseif (-not $Parallel) {
            $InputObject | ForEach-Object -Process {
                try {
                    & $invokeWorker -Parameters @{ Item = $_ }
                } catch {
                    $_
                }
            } | & $track
        } else {
            # A script block cannot cross into another runspace with $using: (plan section 5.6).
            [string] $workerText = $block.ToString()
            $InputObject | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                # Each runspace is new, so the preference stays in it.
                $ErrorActionPreference = 'Stop'
                [scriptblock] $parallelBlock = [scriptblock]::Create($using:workerText)
                try {
                    & $parallelBlock -Item $_ 2>&1
                } catch {
                    $_
                }
            } | & $track
        }
    } finally {
        Write-Progress -Id 2 -ParentId 1 -Activity $Activity -Completed
        # Removes every record the run added to $Error of the session, newest first, down to the
        # newest one from before. An error that reaches the caller is recorded again where it is
        # caught, and the UnreachableException names only a type.
        while ($global:Error.Count -gt 0 -and -not [object]::ReferenceEquals($global:Error[0], $newestError)) {
            $global:Error.RemoveAt(0)
        }
    }
    # Not in the finally block: after a worker bug the scan stops, and Close-MiraLog writes what is
    # left. A sync there could throw over the error of the worker.
    Sync-MiraLog
}
