#Requires -Version 7.4
<#
.SYNOPSIS
    Removes the PoC 2 lab network: the mira-lab0 interface (with its addresses) and the blackhole route.

.DESCRIPTION
    Invoke-SnmpsimPoc.ps1 calls this at the end of a run. Run it by hand after an aborted run.
    Linux only. Uses the limited sudo for the lab interface.

.EXAMPLE
    pwsh -NoProfile -File ./poc/02-snmpsim-lab/Remove-SnmpsimPocNetwork.ps1

    Removes the interface and the route.

.EXAMPLE
    pwsh -NoProfile -File ./poc/02-snmpsim-lab/Remove-SnmpsimPocNetwork.ps1 -WhatIf

    Shows what would be removed.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

if (-not $IsLinux) { throw 'The snmpsim lab PoC runs on Linux only.' }

$null = & ip link show dev mira-lab0 2>&1
if ($LASTEXITCODE -eq 0 -and $PSCmdlet.ShouldProcess('mira-lab0', 'Remove interface')) {
    & sudo -n ip link del mira-lab0
    if ($LASTEXITCODE -ne 0) { throw "sudo ip link del mira-lab0 failed with exit code $LASTEXITCODE." }
}
if ((& ip route show '198.18.0.0/15' | Select-String -SimpleMatch -Pattern 'blackhole') -and $PSCmdlet.ShouldProcess('blackhole 198.18.0.0/15', 'Remove route')) {
    & sudo -n ip route del blackhole '198.18.0.0/15'
    if ($LASTEXITCODE -ne 0) { throw "sudo ip route del blackhole 198.18.0.0/15 failed with exit code $LASTEXITCODE." }
}
