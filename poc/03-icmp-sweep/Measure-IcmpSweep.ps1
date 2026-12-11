#Requires -Version 7.4
<#
.SYNOPSIS
    PoC 3 (task P0.6): one measured ICMP sweep of a lab range, printed as one line of JSON.

.DESCRIPTION
    Invoke-IcmpSweepPoc.ps1 starts this script in a fresh pwsh process for every run, so runspaces,
    JIT compilation, CPU time and peak memory start clean each time. It pings every host address
    of -Range once and compares the answers with the simulated alive hosts (host 1, then every
    -AliveEvery-th host).

    Methods (plan 5.6, Icmp.Method):

    * TestConnection: Test-Connection -Count 1 per address, in ForEach-Object -Parallel.
    * Ping: Ping.Send per address, in ForEach-Object -Parallel.
    * PingAsync: Ping.SendPingAsync in batches of -ThrottleLimit addresses in this runspace.
      Each batch waits for its slowest ping before the next batch starts.
    * PingAsyncWindow: Ping.SendPingAsync in this runspace with at most -ThrottleLimit pings in
      flight. A new ping starts as soon as one ends. Not in plan 5.6: measured for comparison.

    The parallel methods run their worker as plan 5.6 describes: the worker source text goes into
    each runspace with $using: and is rebuilt there with [scriptblock]::Create().

    Linux only, because it reads CPU time and peak memory from /proc. Sends ICMP only to 198.18.0.0/15.

.PARAMETER Method
    The ICMP method to measure.

.PARAMETER ThrottleLimit
    Runspaces for TestConnection and Ping, batch size for PingAsync, pings in flight for PingAsyncWindow.

.PARAMETER Range
    The lab range to sweep, as IPv4 CIDR inside 198.18.0.0/15.

.PARAMETER AliveEvery
    Spacing of the simulated alive hosts. Must match the addresses Invoke-IcmpSweepPoc.ps1 assigned.

.PARAMETER TimeoutMs
    Ping timeout. TestConnection rounds it up to whole seconds.

.EXAMPLE
    pwsh -NoProfile -File ./poc/03-icmp-sweep/Measure-IcmpSweep.ps1 -Method Ping -ThrottleLimit 64 -Range 198.18.40.0/24 -AliveEvery 4

    Sweeps the fast-fail /24 with Ping.Send in 64 runspaces.

.EXAMPLE
    pwsh -NoProfile -File ./poc/03-icmp-sweep/Measure-IcmpSweep.ps1 -Method PingAsync -ThrottleLimit 128 -Range 198.18.65.0/24 -AliveEvery 4

    Sweeps the timeout /24 with SendPingAsync in batches of 128.
#>
[CmdletBinding()]
[OutputType([string])]
param(
    [Parameter(Mandatory)]
    [ValidateSet('TestConnection', 'Ping', 'PingAsync', 'PingAsyncWindow')]
    [string] $Method,

    [Parameter(Mandatory)]
    [ValidateRange(1, 1024)]
    [int] $ThrottleLimit,

    [Parameter(Mandatory)]
    [ValidatePattern('^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$')]
    [string] $Range,

    [Parameter(Mandatory)]
    [ValidateRange(1, 256)]
    [int] $AliveEvery,

    [ValidateRange(100, 60000)]
    [int] $TimeoutMs = 1000
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

if (-not $IsLinux) { throw 'The ICMP sweep PoC runs on Linux only.' }
. (Join-Path -Path $PSScriptRoot -ChildPath 'IcmpSweepPoc.Common.ps1')

$workers = @{
    TestConnection = @'
param([hashtable] $Item)
try {
    $reply = Test-Connection -TargetName $Item.Address -Count 1 -TimeoutSeconds $Item.TimeoutSeconds -ErrorAction Stop
    [pscustomobject]@{ Address = $Item.Address; Status = [string]$reply.Status; Error = $null }
}
catch {
    [pscustomobject]@{ Address = $Item.Address; Status = 'Exception'; Error = $_.Exception.GetBaseException().Message }
}
'@
    Ping           = @'
param([hashtable] $Item)
$ping = [System.Net.NetworkInformation.Ping]::new()
try {
    $reply = $ping.Send($Item.Address, $Item.TimeoutMs)
    [pscustomobject]@{ Address = $Item.Address; Status = [string]$reply.Status; Error = $null }
}
catch {
    [pscustomobject]@{ Address = $Item.Address; Status = 'Exception'; Error = $_.Exception.GetBaseException().Message }
}
finally {
    $ping.Dispose()
}
'@
}

function Get-PocCpuTick {
    # utime + stime of this process and cutime + cstime of its waited-for children (the ping processes).
    $fields = (Get-Content -LiteralPath '/proc/self/stat' -Raw).Split(')')[-1].Trim().Split(' ')
    @{ Self = [long]$fields[11] + [long]$fields[12]; Children = [long]$fields[13] + [long]$fields[14] }
}

function Invoke-PocPingAsyncBatch {
    # SendPingAsync for every item of one batch, then waits for all of them. Never throws per item.
    param([hashtable[]] $Batch)
    $pings = [System.Collections.Generic.List[System.Net.NetworkInformation.Ping]]::new()
    $tasks = [System.Collections.Generic.List[System.Threading.Tasks.Task]]::new()
    try {
        foreach ($item in $Batch) {
            $ping = [System.Net.NetworkInformation.Ping]::new()
            $pings.Add($ping)
            $tasks.Add($ping.SendPingAsync([ipaddress]$item.Address, [int]$item.TimeoutMs))
        }
        # WhenAll plus the wait handle waits without throwing; each task is checked below.
        $all = [System.Threading.Tasks.Task]::WhenAll($tasks.ToArray())
        $null = ([System.IAsyncResult]$all).AsyncWaitHandle.WaitOne()
        for ($index = 0; $index -lt $Batch.Count; $index++) {
            $task = $tasks[$index]
            if ($task.IsCompletedSuccessfully) {
                [pscustomobject]@{ Address = $Batch[$index].Address; Status = [string]$task.Result.Status; Error = $null }
            } else {
                [pscustomobject]@{ Address = $Batch[$index].Address; Status = 'Exception'; Error = $task.Exception.GetBaseException().Message }
            }
        }
    } finally {
        foreach ($ping in $pings) { $ping.Dispose() }
    }
}

function Invoke-PocPingAsyncWindow {
    # SendPingAsync with at most $Limit pings in flight: a new ping starts as soon as one ends.
    param([hashtable[]] $Item, [int] $Limit)
    $tasks = [System.Collections.Generic.List[System.Threading.Tasks.Task]]::new()
    $pending = [System.Collections.Generic.List[object]]::new()
    $next = 0
    try {
        while ($next -lt $Item.Count -or $tasks.Count -gt 0) {
            while ($next -lt $Item.Count -and $tasks.Count -lt $Limit) {
                $ping = [System.Net.NetworkInformation.Ping]::new()
                $pending.Add([pscustomobject]@{ Address = $Item[$next].Address; Ping = $ping })
                $tasks.Add($ping.SendPingAsync([ipaddress]$Item[$next].Address, [int]$Item[$next].TimeoutMs))
                $next++
            }
            # WaitAny returns the index of a finished task and does not throw for a faulted one.
            $index = [System.Threading.Tasks.Task]::WaitAny($tasks.ToArray())
            $task = $tasks[$index]
            $entry = $pending[$index]
            if ($task.IsCompletedSuccessfully) {
                [pscustomobject]@{ Address = $entry.Address; Status = [string]$task.Result.Status; Error = $null }
            } else {
                [pscustomobject]@{ Address = $entry.Address; Status = 'Exception'; Error = $task.Exception.GetBaseException().Message }
            }
            $entry.Ping.Dispose()
            $tasks.RemoveAt($index)
            $pending.RemoveAt($index)
        }
    } finally {
        foreach ($entry in $pending) { $entry.Ping.Dispose() }
    }
}

$addresses = @(Get-PocHostAddress -Cidr $Range)
$expectedAlive = [System.Collections.Generic.HashSet[string]]::new([string[]]@(Get-PocAliveAddress -Cidr $Range -AliveEvery $AliveEvery))
$timeoutSeconds = [int][math]::Ceiling($TimeoutMs / 1000)
$items = [hashtable[]]@(foreach ($address in $addresses) {
        @{ Address = $address; TimeoutMs = $TimeoutMs; TimeoutSeconds = $timeoutSeconds }
    })

$cpuBefore = Get-PocCpuTick
$watch = [System.Diagnostics.Stopwatch]::StartNew()
if ($Method -eq 'PingAsyncWindow') {
    $results = @(Invoke-PocPingAsyncWindow -Item $items -Limit $ThrottleLimit)
} elseif ($Method -eq 'PingAsync') {
    $results = @(for ($offset = 0; $offset -lt $items.Count; $offset += $ThrottleLimit) {
            $last = [math]::Min($offset + $ThrottleLimit, $items.Count) - 1
            Invoke-PocPingAsyncBatch -Batch $items[$offset..$last]
        })
} else {
    $workerText = $workers[$Method]
    $results = @($items | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
            $worker = [scriptblock]::Create($using:workerText)
            & $worker -Item $_
        })
}
$watch.Stop()
$cpuAfter = Get-PocCpuTick

$ticksPerSecond = [double](& getconf CLK_TCK)
$peakKb = [long](((Get-Content -LiteralPath '/proc/self/status') -match '^VmHWM:' -replace '\D', '') | Select-Object -First 1)
$found = [System.Collections.Generic.HashSet[string]]::new([string[]]@($results | Where-Object { $_.Status -eq 'Success' } | ForEach-Object -MemberName Address))
$falseNegative = @($expectedAlive | Where-Object { -not $found.Contains($_) }).Count
$falsePositive = @($found | Where-Object { -not $expectedAlive.Contains($_) }).Count
$status = [ordered]@{}
foreach ($group in @($results | Group-Object -Property Status | Sort-Object -Property Name)) { $status[$group.Name] = $group.Count }

[ordered]@{
    Method             = $Method
    ThrottleLimit      = $ThrottleLimit
    Range              = $Range
    TimeoutMs          = $TimeoutMs
    Addresses          = $addresses.Count
    Results            = $results.Count
    ExpectedAlive      = $expectedAlive.Count
    AliveFound         = $found.Count
    FalseNegative      = $falseNegative
    FalsePositive      = $falsePositive
    Status             = $status
    Errors             = @($results | Where-Object { $_.Error } | ForEach-Object -MemberName Error | Sort-Object -Unique | Select-Object -First 3)
    ElapsedMs          = [math]::Round($watch.Elapsed.TotalMilliseconds, 0)
    CpuSelfSeconds     = [math]::Round(($cpuAfter.Self - $cpuBefore.Self) / $ticksPerSecond, 2)
    CpuChildrenSeconds = [math]::Round(($cpuAfter.Children - $cpuBefore.Children) / $ticksPerSecond, 2)
    PeakMemoryMB       = [math]::Round($peakKb / 1024, 0)
} | ConvertTo-Json -Compress -Depth 4
