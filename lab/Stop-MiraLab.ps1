#Requires -Version 7.6
<#
.SYNOPSIS
    Stops the simulated lab network of Start-MiraLab.ps1.
.DESCRIPTION
    Ends the snmpsim processes of this lab folder, deletes their logs and index caches from lab/out,
    because file names and messages in them hold communities, and removes the interface mira-lab0 with
    all its addresses and the blackhole route for 198.18.0.0/15 (plan section 7.2).

    The generated data stays: lab.manifest.json, expected.json and the folder snmpsim.

    What is already gone is skipped, so the script also cleans up after a start that failed. It runs
    only on Linux, and uses sudo only for the ip commands of the lab.
.PARAMETER KeepNetwork
    Leaves the interface, its addresses and the route in place. Start-MiraLab.ps1 uses this before it
    starts the lab again.
.EXAMPLE
    ./lab/Stop-MiraLab.ps1

    Stops the lab and removes its network.
.EXAMPLE
    ./lab/Stop-MiraLab.ps1 -KeepNetwork

    Ends only snmpsim. The addresses of the lab still answer ping.
#>
[CmdletBinding()]
param(
    [switch] $KeepNetwork
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

if (-not $IsLinux) {
    throw 'The lab runs only on Linux, because it needs a dummy network interface.'
}

[string] $outputFolder = Join-Path -Path $PSScriptRoot -ChildPath 'out'

function Get-MiraLabResponder {
    # The running snmpsim processes of this lab folder. The cache folder in their arguments tells them
    # from any other snmpsim, and also finds those of a start that was interrupted.
    [OutputType([System.Diagnostics.Process])]
    param()
    [string[]] $programs = @('snmpsim-command-responder', 'snmpsim-command-responder-lite')
    [string[]] $caches = @("--cache-dir=$outputFolder/cache-v2c", "--cache-dir=$outputFolder/cache-v3")
    foreach ($process in (Get-Process)) {
        # The arguments one by one: a shell or an editor can hold the same text in a single argument.
        # Read here, not with CommandLine, which gives $null when the process ends in the meantime.
        try {
            [string[]] $arguments = [System.IO.File]::ReadAllText("/proc/$($process.Id)/cmdline").Split([char]0)
        } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            # The process ended in the meantime, or belongs to another user on a system that hides those.
            continue
        }
        # The program comes first, or second after the Python that runs it.
        [string[]] $names = @($arguments | Select-Object -First 2 | ForEach-Object -Process { [System.IO.Path]::GetFileName($_) })
        if (@($names | Where-Object -FilterScript { $_ -cin $programs }).Count -gt 0 -and @($arguments | Where-Object -FilterScript { $_ -cin $caches }).Count -gt 0) {
            $process
        }
    }
}

function Invoke-MiraLabIp {
    # One of the ip commands that the limited sudo of the dev container allows.
    [OutputType([System.Void])]
    param([Parameter(Mandatory)] [string[]] $ArgumentList)
    & sudo -n ip @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "sudo ip $($ArgumentList -join ' ') failed with exit code $LASTEXITCODE." }
}

Get-MiraLabResponder | ForEach-Object -Process {
    Write-Verbose -Message "Ending snmpsim, process $($_.Id)."
    $_.Kill()
}
[System.Diagnostics.Stopwatch] $clock = [System.Diagnostics.Stopwatch]::StartNew()
while (@(Get-MiraLabResponder).Count -gt 0) {
    if ($clock.Elapsed.TotalSeconds -gt 10) { throw 'snmpsim did not end within 10 seconds.' }
    Start-Sleep -Milliseconds 50
}

foreach ($process in @('v2c', 'v3')) {
    foreach ($name in @("$process.log", "$process.output.txt", "cache-$process")) {
        [string] $path = Join-Path -Path $outputFolder -ChildPath $name
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
}

if (-not $KeepNetwork) {
    [string[]] $showRoute = @('route', 'show', '198.18.0.0/15')
    if ((& ip @showRoute) -match '\Ablackhole ') {
        Invoke-MiraLabIp -ArgumentList @('route', 'del', 'blackhole', '198.18.0.0/15')
    }
    # The addresses go with the interface.
    [string[]] $showAddress = @('-j', 'addr', 'show')
    if (@(& ip @showAddress | ConvertFrom-Json | ForEach-Object -Process { $_.ifname }) -ccontains 'mira-lab0') {
        Invoke-MiraLabIp -ArgumentList @('link', 'del', 'mira-lab0')
    }
}
