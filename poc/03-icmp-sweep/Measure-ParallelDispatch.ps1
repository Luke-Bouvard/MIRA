#Requires -Version 7.4
<#
.SYNOPSIS
    PoC 3 (task P0.6): measures what ForEach-Object -Parallel costs per item, without any network traffic.

.DESCRIPTION
    Runs -Count work items through ForEach-Object -Parallel at each throttle limit, once with a
    trivial body and once with the worker pattern of plan 5.6 (worker text passed with $using:
    and rebuilt with [scriptblock]::Create() per item). The worker returns a plain object and
    sends nothing. A plain loop with the same worker is the baseline.

    ForEach-Object -Parallel sets the location of every task to the caller's current location
    (PSTaskBase.Start in PowerShell's PSTask.cs). So the cost per item depends on the folder the
    caller stands in. Start the script from each folder to compare: the process working directory
    counts as well. -Location only moves the PowerShell location (Push-Location) and leaves the
    process working directory where it was. Each case runs -Repeat times and the median is reported.

.PARAMETER Count
    Work items per run. 4094 matches the host addresses of a /20.

.PARAMETER ThrottleLimit
    Throttle limits to measure.

.PARAMETER Location
    Folders to Push-Location to before the parallel cases. Defaults to the current folder.

.PARAMETER Repeat
    How often each case runs. The report uses the median.

.EXAMPLE
    pwsh -NoProfile -File ./poc/03-icmp-sweep/Measure-ParallelDispatch.ps1

    4094 items at throttle 16, 32, 64 and 128 from the current folder, three runs each.

.EXAMPLE
    cd ~ && pwsh -NoProfile -File /workspaces/MIRA/poc/03-icmp-sweep/Measure-ParallelDispatch.ps1 -ThrottleLimit 64

    Measures from the home folder at throttle 64.

.EXAMPLE
    pwsh -NoProfile -Command './poc/03-icmp-sweep/Measure-ParallelDispatch.ps1 -Location $HOME'

    Stays in the current folder as process working directory, but moves the PowerShell location to the home folder.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 65536)]
    [int] $Count = 4094,

    [ValidateRange(1, 1024)]
    [int[]] $ThrottleLimit = @(16, 32, 64, 128),

    [ValidateNotNullOrEmpty()]
    [string[]] $Location = @((Get-Location -PSProvider FileSystem).ProviderPath),

    [ValidateRange(1, 20)]
    [int] $Repeat = 3
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path -Path $PSScriptRoot -ChildPath 'IcmpSweepPoc.Common.ps1')

$items = [hashtable[]]@(foreach ($index in 1..$Count) { @{ Address = "item$index"; TimeoutMs = 1000 } })
$workerText = 'param([hashtable] $Item) [pscustomobject]@{ Address = $Item.Address; Status = ''Success''; Error = $null }'

function Get-PocFileSystemType {
    param([string] $Path)
    if ($IsLinux) { (& stat -f -c '%T' $Path) -join '' } else { $null }
}

function Measure-PocCase {
    param([string] $Case, [string] $Folder, [int] $Throttle, [int] $Runs, [scriptblock] $Action)
    $times = @(for ($run = 1; $run -le $Runs; $run++) {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $null = & $Action
            $watch.Elapsed.TotalMilliseconds
        })
    $median = Get-PocMedian -Value $times
    [pscustomobject]@{
        Case          = $Case
        ProcessDir    = [System.Environment]::CurrentDirectory
        Location      = $Folder
        FileSystem    = Get-PocFileSystemType -Path $Folder
        ThrottleLimit = $Throttle
        Items         = $Count
        MedianMs      = [math]::Round($median, 0)
        MsPerItem     = [math]::Round($median / $Count, 2)
    }
}

$here = (Get-Location -PSProvider FileSystem).ProviderPath
Measure-PocCase -Case 'Plain loop, worker rebuilt per item' -Folder $here -Throttle 1 -Runs $Repeat -Action {
    @(foreach ($item in $items) { & ([scriptblock]::Create($workerText)) -Item $item })
}
foreach ($folder in $Location) {
    Push-Location -LiteralPath $folder
    try {
        foreach ($throttle in $ThrottleLimit) {
            Measure-PocCase -Case 'Parallel, trivial body' -Folder $folder -Throttle $throttle -Runs $Repeat -Action {
                @($items | ForEach-Object -ThrottleLimit $throttle -Parallel { $_.Address })
            }
            Measure-PocCase -Case 'Parallel, worker rebuilt per item' -Folder $folder -Throttle $throttle -Runs $Repeat -Action {
                @($items | ForEach-Object -ThrottleLimit $throttle -Parallel {
                        $worker = [scriptblock]::Create($using:workerText)
                        & $worker -Item $_
                    })
            }
        }
    } finally {
        Pop-Location
    }
}
