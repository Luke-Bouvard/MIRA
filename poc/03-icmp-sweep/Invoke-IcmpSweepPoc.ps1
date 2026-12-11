#Requires -Version 7.4
<#
.SYNOPSIS
    PoC 3 (task P0.6): measures ICMP sweeps of a /24 and a /20 in the lab with up to four methods and four throttle limits.

.DESCRIPTION
    Sets up the lab network (dummy interface mira-lab0, blackhole route for 198.18.0.0/15) and
    assigns one /32 per simulated alive host: host 1, then every -AliveEvery-th host of each range.
    Then it runs Measure-IcmpSweep.ps1 in a fresh pwsh process for every combination of method,
    throttle limit, range and dead-host mode, -Repeat times, and reports the median.

    Dead-host modes:

    * FastFail: 198.18.40.0/24 and 198.18.48.0/20. Unassigned addresses hit the blackhole route
      and fail at once, as in the integration lab (plan 7.2).
    * Timeout: 198.18.65.0/24 and 198.18.80.0/20. Needs the route 198.18.64.0/18 dev mira-lab0,
      which the limited sudo cannot add: the human adds it as root (see PROGRESS.md, Decisions).
      Unassigned addresses there go into the dummy interface, get no answer and time out, as
      dead hosts in a real network do.

    Before measuring, the script records the platform and traces seven pings with strace to show
    which ICMP path .NET takes without raw-socket privilege: Ping.Send with four timeouts,
    SendPingAsync and Test-Connection to an alive address, and Ping.Send to an address on the
    blackhole route. It also times the blackhole ping without strace. Results go to
    <OutputPath>/results.json after every run, so an aborted run keeps what it measured.

    The measurement processes start in -WorkingDirectory. ForEach-Object -Parallel sets every
    task's location to the caller's, so a slow file system there slows the parallel methods.
    Linux only. Uses the limited sudo for the lab interface. Sends ICMP only to 198.18.0.0/15.

.PARAMETER Method
    ICMP methods to measure.

.PARAMETER ThrottleLimit
    Throttle limits to measure: runspaces for TestConnection and Ping, batch size for PingAsync,
    pings in flight for PingAsyncWindow.

.PARAMETER PrefixLength
    Range sizes to measure: 24 and 20.

.PARAMETER DeadHost
    Dead-host modes to measure: FastFail and Timeout.

.PARAMETER Repeat
    How often each combination runs. The summary uses the median.

.PARAMETER AliveEvery
    Spacing of the simulated alive hosts. 4 makes about a quarter of each range alive.

.PARAMETER TimeoutMs
    Ping timeout, the Icmp.TimeoutMs default from plan 5.11.

.PARAMETER OutputPath
    Folder for results.json and the strace output.

.PARAMETER WorkingDirectory
    Folder the measurement processes start in. Defaults to the home folder.

.PARAMETER KeepNetwork
    Leave mira-lab0, its addresses and the blackhole route in place after the run. Without it,
    the script removes them only if this run created mira-lab0. Removing mira-lab0 also removes
    the human's timeout route.

.EXAMPLE
    pwsh -NoProfile -File ./poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -DeadHost FastFail -KeepNetwork

    Measures every method and throttle limit on the fast-fail ranges and keeps the network.

.EXAMPLE
    pwsh -NoProfile -Command './poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -Method Ping, PingAsync -ThrottleLimit 64 -PrefixLength 24 -Repeat 1 -KeepNetwork'

    A quick check of two methods on both /24 ranges. -Command, because -File passes no lists.
#>
[CmdletBinding()]
param(
    [ValidateSet('TestConnection', 'Ping', 'PingAsync', 'PingAsyncWindow')]
    [string[]] $Method = @('TestConnection', 'Ping', 'PingAsync'),

    [ValidateRange(1, 1024)]
    [int[]] $ThrottleLimit = @(16, 32, 64, 128),

    [ValidateSet(24, 20)]
    [int[]] $PrefixLength = @(24, 20),

    [ValidateSet('FastFail', 'Timeout')]
    [string[]] $DeadHost = @('FastFail', 'Timeout'),

    [ValidateRange(1, 20)]
    [int] $Repeat = 3,

    [ValidateRange(2, 64)]
    [int] $AliveEvery = 4,

    [ValidateRange(100, 60000)]
    [int] $TimeoutMs = 1000,

    [ValidateNotNullOrEmpty()]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../out/poc03'),

    [ValidateNotNullOrEmpty()]
    [string] $WorkingDirectory = $HOME,

    [switch] $KeepNetwork
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

if (-not $IsLinux) { throw 'The ICMP sweep PoC runs on Linux only.' }
. (Join-Path -Path $PSScriptRoot -ChildPath 'IcmpSweepPoc.Common.ps1')

$measurePath = Join-Path -Path $PSScriptRoot -ChildPath 'Measure-IcmpSweep.ps1'
$outputRoot = [System.IO.Path]::GetFullPath($OutputPath)
$workingRoot = (Resolve-Path -LiteralPath $WorkingDirectory).ProviderPath
$pwshPath = [System.Environment]::ProcessPath
$timeoutRoute = '198.18.64.0/18'
$rangeMap = @{
    FastFail = @{ 24 = '198.18.40.0/24'; 20 = '198.18.48.0/20' }
    Timeout  = @{ 24 = '198.18.65.0/24'; 20 = '198.18.80.0/20' }
}

function Invoke-PocSudoIp {
    # Runs one of the ip commands the limited sudo allows for the lab interface.
    param([string[]] $ArgumentList)
    & sudo -n ip @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "sudo ip $($ArgumentList -join ' ') failed with exit code $LASTEXITCODE." }
}

function Initialize-PocNetwork {
    # mira-lab0, the blackhole route and one /32 per alive address. Existing addresses are kept.
    param([string[]] $Address)
    $null = & ip link show dev mira-lab0 2>&1
    if ($LASTEXITCODE -ne 0) {
        Invoke-PocSudoIp -ArgumentList @('link', 'add', 'mira-lab0', 'type', 'dummy')
    }
    Invoke-PocSudoIp -ArgumentList @('link', 'set', 'mira-lab0', 'up')
    if (-not (& ip route show '198.18.0.0/15' | Select-String -SimpleMatch -Pattern 'blackhole')) {
        Invoke-PocSudoIp -ArgumentList @('route', 'add', 'blackhole', '198.18.0.0/15')
    }
    $present = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($line in @(& ip -o -4 addr show dev mira-lab0)) {
        if ($line -match 'inet (\S+)/32 ') { $null = $present.Add($Matches[1]) }
    }
    $added = 0
    foreach ($item in $Address) {
        if ($present.Contains($item)) { continue }
        Invoke-PocSudoIp -ArgumentList @('addr', 'add', "$item/32", 'dev', 'mira-lab0')
        $added++
    }
    Write-Information -MessageData "Network: $(@($Address).Count) alive addresses, $added added." -InformationAction Continue
}

function Assert-PocTimeoutRoute {
    $route = (& ip route show $timeoutRoute) -join ' '
    if ($route -notmatch 'dev mira-lab0') {
        throw "Timeout mode needs the route $timeoutRoute dev mira-lab0. The limited sudo cannot add it: ask the human to run, as root in the container: ip route add $timeoutRoute dev mira-lab0"
    }
}

function Get-PocPlatform {
    param([int] $Timeout)
    # Versions and the ICMP privileges of this process, for the record.
    $status = Get-Content -LiteralPath '/proc/self/status'
    $pingPath = (Get-Command -Name ping -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    [ordered]@{
        PowerShell      = $PSVersionTable.PSVersion.ToString()
        DotNet          = [System.Runtime.InteropServices.RuntimeInformation]::FrameworkDescription
        Os              = ((Get-Content -LiteralPath '/etc/os-release') -match '^PRETTY_NAME=' -replace '^PRETTY_NAME="?|"$', '') | Select-Object -First 1
        Kernel          = (& uname -r)
        Cpu             = ((Get-Content -LiteralPath '/proc/cpuinfo') -match '^model name' | Select-Object -First 1) -replace '^model name\s*:\s*', ''
        LogicalCpus     = [System.Environment]::ProcessorCount
        User            = (& id -un)
        CapEff          = (($status -match '^CapEff:') -replace '^CapEff:\s*', '') | Select-Object -First 1
        WorkingDir      = $workingRoot
        WorkingDirFs    = (& stat -f -c '%T' $workingRoot) -join ''
        PingGroupRange  = (Get-Content -LiteralPath '/proc/sys/net/ipv4/ping_group_range' -Raw).Trim() -replace '\s+', ' '
        PingBinary      = $pingPath
        PingCapability  = if ($pingPath -and (Get-Command -Name getcap -ErrorAction SilentlyContinue)) { (& getcap $pingPath) -join ' ' } else { $null }
        IputilsVersion  = (& dpkg-query -W -f '${Version}' iputils-ping 2>$null)
        AliveEvery      = $AliveEvery
        TimeoutMs       = $Timeout
    }
}

function Get-PocPingPath {
    # Traces pings with strace and reports which ICMP path .NET took: Ping.Send with four timeouts,
    # SendPingAsync and Test-Connection to an alive address, then Ping.Send to a blackhole address.
    # The blackhole ping is timed again without strace, because strace slows every system call.
    param([string] $Address, [string] $DeadAddress)
    if (-not (Get-Command -Name strace -CommandType Application -ErrorAction SilentlyContinue)) { return $null }
    # Only the canonical dotted quads reach the command text below.
    $alive = Get-PocLabAddress -Address $Address
    $dead = Get-PocLabAddress -Address $DeadAddress
    $traceFile = Join-Path -Path $outputRoot -ChildPath 'ping-path.strace.txt'
    $probe = @(
        "foreach (`$t in 300, 1000, 1500, 2500) { `$p = [System.Net.NetworkInformation.Ping]::new(); [string]`$p.Send('$alive', `$t).Status; `$p.Dispose() }"
        "`$p = [System.Net.NetworkInformation.Ping]::new(); [string]`$p.SendPingAsync([ipaddress]'$alive', 1000).GetAwaiter().GetResult().Status; `$p.Dispose()"
        "[string](Test-Connection -TargetName '$alive' -Count 1 -TimeoutSeconds 1).Status"
        "`$p = [System.Net.NetworkInformation.Ping]::new(); [string]`$p.Send('$dead', 1000).Status; `$p.Dispose()"
    ) -join '; '
    $status = & strace -f -qq -e 'trace=socket,execve,connect' -o $traceFile $pwshPath -NoProfile -NonInteractive -Command $probe
    $all = @(Get-Content -LiteralPath $traceFile | Where-Object { $_ -notmatch 'AF_UNIX' })
    $lines = @($all | Where-Object { $_ -match 'IPPROTO_ICMP|execve\("[^"]*ping' })
    # Lines start with the process ID. ICMP sockets of the ping processes are not .NET's.
    $pingProcess = @($lines -match 'execve\(' | ForEach-Object { ($_ -split '\s+')[0] })
    $dotNet = @($lines | Where-Object { ($_ -split '\s+')[0] -notin $pingProcess })
    $timing = "foreach (`$i in 1..3) { `$p = [System.Net.NetworkInformation.Ping]::new(); `$w = [System.Diagnostics.Stopwatch]::StartNew(); `$s = `$p.Send('$dead', 1000).Status; '{0} {1}' -f `$s, `$w.ElapsedMilliseconds; `$p.Dispose() }"
    $timed = @(& $pwshPath -NoProfile -NonInteractive -Command $timing)
    [ordered]@{
        Status               = @($status)
        DotNetRawSocket      = @($dotNet -match 'SOCK_RAW' | ForEach-Object { $_ -replace '^\d+\s+', '' })
        DotNetDgramIcmp      = @($dotNet -match 'SOCK_DGRAM').Count
        PingUtilityProcesses = $pingProcess.Count
        PingUtilityCommand   = @($lines -match 'execve\(' | ForEach-Object { $_ -replace '^\d+\s+', '' -replace ', 0x[0-9a-f]+ /\*.*$', '' })
        DeadAddress          = $dead
        DeadConnect          = @($all | Where-Object { $_ -match "connect\(.*inet_addr\(`"$([regex]::Escape($dead))`"\)" } | ForEach-Object { $_ -replace '^\d+\s+', '' })
        DeadUntraced         = $timed
    }
}

function Invoke-PocMeasure {
    # One run in a fresh pwsh process. Returns the parsed JSON line.
    param([string] $RunMethod, [int] $RunThrottle, [string] $Range, [int] $Timeout)
    $null = Get-PocLabRange -Cidr $Range
    $arguments = @('-NoProfile', '-NonInteractive', '-File', $measurePath, '-Method', $RunMethod, '-ThrottleLimit', $RunThrottle, '-Range', $Range, '-AliveEvery', $AliveEvery, '-TimeoutMs', $Timeout)
    Push-Location -LiteralPath $workingRoot
    try {
        $output = @(& $pwshPath @arguments 2>&1 | ForEach-Object { [string]$_ })
    } finally {
        Pop-Location
    }
    $json = $output | Where-Object { $_.StartsWith('{') } | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0 -or -not $json) { throw "Measure-IcmpSweep.ps1 failed ($RunMethod, $RunThrottle, $Range): $($output -join ' ')" }
    $json | ConvertFrom-Json
}

function Get-PocSummary {
    # Median per combination, plus the worst detection result over all runs.
    param([object[]] $Run)
    foreach ($group in @($Run | Group-Object -Property DeadHost, PrefixLength, Method, ThrottleLimit)) {
        $first = $group.Group[0]
        [pscustomobject]@{
            DeadHost           = $first.DeadHost
            PrefixLength       = $first.PrefixLength
            Method             = $first.Method
            ThrottleLimit      = $first.ThrottleLimit
            Runs               = $group.Count
            MedianMs           = Get-PocMedian -Value @($group.Group | ForEach-Object -MemberName ElapsedMs)
            MinMs              = ($group.Group | Measure-Object -Property ElapsedMs -Minimum).Minimum
            MaxMs              = ($group.Group | Measure-Object -Property ElapsedMs -Maximum).Maximum
            MedianCpuSeconds   = Get-PocMedian -Value @($group.Group | ForEach-Object { $_.CpuSelfSeconds + $_.CpuChildrenSeconds })
            MaxPeakMemoryMB    = ($group.Group | Measure-Object -Property PeakMemoryMB -Maximum).Maximum
            Addresses          = $first.Addresses
            ExpectedAlive      = $first.ExpectedAlive
            MaxFalseNegative   = ($group.Group | Measure-Object -Property FalseNegative -Maximum).Maximum
            MaxFalsePositive   = ($group.Group | Measure-Object -Property FalsePositive -Maximum).Maximum
            Exceptions         = ($group.Group | ForEach-Object { if ($_.Status.PSObject.Properties['Exception']) { $_.Status.Exception } else { 0 } } | Measure-Object -Sum).Sum
        }
    }
}

$null = New-Item -ItemType Directory -Path $outputRoot -Force
if ($DeadHost -contains 'Timeout') { Assert-PocTimeoutRoute }

$ranges = [System.Collections.Generic.List[object]]::new()
foreach ($mode in $DeadHost) {
    foreach ($length in $PrefixLength) {
        $ranges.Add([pscustomobject]@{ DeadHost = $mode; PrefixLength = $length; Cidr = $rangeMap[$mode][$length] })
    }
}
$alive = @(foreach ($range in $ranges) { Get-PocAliveAddress -Cidr $range.Cidr -AliveEvery $AliveEvery })
# Host 2 of the fast-fail /24 is never alive (AliveEvery is at least 2) and lies outside the timeout route.
$deadProbe = ConvertFrom-PocNumber -Number ((Get-PocLabRange -Cidr $rangeMap.FastFail[24]).Network + 2)
$null = & ip link show dev mira-lab0 2>&1
$interfaceExisted = $LASTEXITCODE -eq 0

try {
    Initialize-PocNetwork -Address $alive
    if ($DeadHost -contains 'Timeout') { Assert-PocTimeoutRoute }
    $results = [ordered]@{
        Date     = (Get-Date).ToString('yyyy-MM-dd')
        Platform = Get-PocPlatform -Timeout $TimeoutMs
        PingPath = Get-PocPingPath -Address $alive[0] -DeadAddress $deadProbe
        Runs     = [System.Collections.Generic.List[object]]::new()
        Summary  = @()
    }
    $resultsPath = Join-Path -Path $outputRoot -ChildPath 'results.json'
    $total = $Repeat * $ranges.Count * @($Method).Count * @($ThrottleLimit).Count
    $done = 0
    # Repeats form the outer loop, so drift in machine load spreads over all combinations.
    for ($run = 1; $run -le $Repeat; $run++) {
        foreach ($range in $ranges) {
            foreach ($runMethod in $Method) {
                foreach ($throttle in $ThrottleLimit) {
                    $measured = Invoke-PocMeasure -RunMethod $runMethod -RunThrottle $throttle -Range $range.Cidr -Timeout $TimeoutMs
                    $measured | Add-Member -NotePropertyName DeadHost -NotePropertyValue $range.DeadHost
                    $measured | Add-Member -NotePropertyName PrefixLength -NotePropertyValue $range.PrefixLength
                    $measured | Add-Member -NotePropertyName Run -NotePropertyValue $run
                    $results.Runs.Add($measured)
                    $done++
                    Write-Information -MessageData ('[{0}/{1}] {2} /{3} {4} throttle {5}: {6} ms, {7}/{8} alive, {9} false positive' -f $done, $total, $range.DeadHost, $range.PrefixLength, $runMethod, $throttle, $measured.ElapsedMs, $measured.AliveFound, $measured.ExpectedAlive, $measured.FalsePositive) -InformationAction Continue
                    Set-Content -LiteralPath $resultsPath -Value ($results | ConvertTo-Json -Depth 6)
                }
            }
        }
    }
    $results.Summary = @(Get-PocSummary -Run $results.Runs.ToArray())
    Set-Content -LiteralPath $resultsPath -Value ($results | ConvertTo-Json -Depth 6)
    $results.Summary
} finally {
    if ($KeepNetwork) {
        Write-Information -MessageData 'Network kept (-KeepNetwork).' -InformationAction Continue
    } elseif ($interfaceExisted) {
        # Another lab may be using it, so nothing is removed, not even the /32 addresses this run added.
        Write-Information -MessageData 'Network kept: mira-lab0 existed before this run.' -InformationAction Continue
    } else {
        & (Join-Path -Path $PSScriptRoot -ChildPath '../02-snmpsim-lab/Remove-SnmpsimPocNetwork.ps1') -Confirm:$false
    }
}
