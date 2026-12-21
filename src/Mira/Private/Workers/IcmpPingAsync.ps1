# The ICMP worker for Icmp.Method = 'PingAsync', the default (plan section 5.6, PoC 3).
#
# An all-items worker: Invoke-MiraWorker calls it once, in the runspace of the caller, with every
# item. It keeps up to ThrottleLimit SendPingAsync calls in flight and starts the next as soon as
# one ends, a sliding window. Batches would wait for their slowest ping, and parallel runspaces pay
# a dispatch cost per item (PoC 3).
#
# Each item holds Address, TimeoutMs and LogQueue. Each item gives one result with Address, Alive,
# RoundTripMs and Error, in the order the pings end. A ping that fails with an error queues
# ICMP_ERROR with the address and the message of the error, counts as no answer, and carries that
# message in Error, which is $null otherwise. The provider counts these errors (decision
# 2026-12-21).
Register-MiraWorker -Name 'IcmpPingAsync' -AllItems -ScriptBlock {
    param([hashtable[]] $Item, [int] $ThrottleLimit)

    $tasks = [System.Collections.Generic.List[System.Threading.Tasks.Task]]::new()
    $pending = [System.Collections.Generic.List[object]]::new()
    [int] $next = 0
    try {
        while ($next -lt $Item.Count -or $tasks.Count -gt 0) {
            while ($next -lt $Item.Count -and $tasks.Count -lt $ThrottleLimit) {
                [hashtable] $entry = $Item[$next]
                $next++
                $ping = [System.Net.NetworkInformation.Ping]::new()
                try {
                    [System.Threading.Tasks.Task[System.Net.NetworkInformation.PingReply]] $task = $ping.SendPingAsync([System.Net.IPAddress]$entry.Address, [int]$entry.TimeoutMs)
                } catch {
                    $ping.Dispose()
                    [string] $reason = $_.Exception.GetBaseException().Message
                    $entry.LogQueue.Enqueue(@{ EventCode = 'ICMP_ERROR'; Provider = 'Icmp'; Target = $entry.Address; Arguments = @($entry.Address, $reason) })
                    [pscustomobject]@{ Address = $entry.Address; Alive = $false; RoundTripMs = $null; Error = $reason }
                    continue
                }
                $tasks.Add($task)
                $pending.Add([pscustomobject]@{ Item = $entry; Ping = $ping })
            }
            if ($tasks.Count -eq 0) {
                continue
            }

            # WaitAny returns the index of a task that ended and does not throw for a faulted one.
            # It waits in short steps, so Ctrl+C stops the sweep without waiting for Icmp.TimeoutMs.
            [int] $index = -1
            while ($index -lt 0) {
                $index = [System.Threading.Tasks.Task]::WaitAny($tasks.ToArray(), 250)
            }
            $task = $tasks[$index]
            [hashtable] $entry = $pending[$index].Item
            if ($task.IsCompletedSuccessfully) {
                [System.Net.NetworkInformation.PingReply] $reply = $task.Result
                [bool] $alive = $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success
                [pscustomobject]@{
                    Address     = $entry.Address
                    Alive       = $alive
                    RoundTripMs = if ($alive) { [int]$reply.RoundtripTime } else { $null }
                    Error       = $null
                }
            } else {
                # A faulted task holds the error. A cancelled one has none, so its status stands in.
                [string] $reason = if ($null -ne $task.Exception) { $task.Exception.GetBaseException().Message } else { [string]$task.Status }
                $entry.LogQueue.Enqueue(@{ EventCode = 'ICMP_ERROR'; Provider = 'Icmp'; Target = $entry.Address; Arguments = @($entry.Address, $reason) })
                [pscustomobject]@{ Address = $entry.Address; Alive = $false; RoundTripMs = $null; Error = $reason }
            }
            $pending[$index].Ping.Dispose()
            $tasks.RemoveAt($index)
            $pending.RemoveAt($index)
        }
    } finally {
        # Pings still in flight when the scan stops, for example after Ctrl+C.
        foreach ($left in $pending) {
            $left.Ping.Dispose()
        }
    }
}
