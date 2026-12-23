# Contract fixture of the dummy provider (P2.1): proves that the suite in
# tests/Contract/Provider.Contract.Tests.ps1 runs before any real provider exists.
#
# Every provider has one fixture file here. The suite dot-sources it and reads:
# * Name: the registered provider name, also the source its devices carry.
# * Sources (optional): the sources its devices may carry, when there are more than its name. The SNMP
#   provider also returns the hosts of router ARP tables, with only RouterArp (decision 2026-12-23).
# * SnmpCredential (optional): a script block that returns the credentials for the scan context.
# * Setup (optional): runs in the module scope before the suite. Only the dummy needs it, because
#   the module does not register it. Real providers are registered by Initialize-MiraModule.
# * Config: settings merged over the defaults for the scan context, so the suite can see that the
#   provider uses them.
# * ThrottleLimit and TimeoutMs: the values that every Invoke-MiraWorker call and every work item
#   with a TimeoutMs may carry, taken from Config.
# * Worker (optional): the fake transport behind the Invoke-MiraWorker mock. It returns the plain
#   data the real worker would, and enqueues the log entries the real worker would. Without it the
#   provider must run no worker.
# * LocalNeighbor (optional): the fake transport behind the Get-MiraLocalNeighborRaw mock, for a
#   provider that reads the neighbor table of this machine. Without it the provider must not read
#   the table.
# * FailingAddress: an in-scope address for which the fake transport reports a failure.
# * FailingDevice: $true when the provider still returns a device for FailingAddress, which must
#   then carry an event code in Errors. $false when a failed target gives no device, as a host that
#   does not answer a ping gives none.
#
# The dummy is named Lldp: New-MiraDevice accepts it as a source, and no provider will ever use
# that name, because LLDP data comes from the SNMP provider.
@{
    Name           = 'Lldp'
    Setup          = {
        function script:Invoke-MiraLldpProvider {
            [CmdletBinding()]
            [OutputType('Mira.Device')]
            param(
                [Parameter(Mandatory)]
                [AllowEmptyCollection()]
                [PSTypeName('Mira.Target')]
                [pscustomobject[]] $Target,

                [Parameter(Mandatory)]
                [PSTypeName('Mira.ScanContext')]
                [pscustomobject] $Context
            )

            [hashtable] $settings = $Context.Config['Lldp']
            [hashtable[]] $items = @(
                foreach ($entry in $Target) {
                    if (Test-MiraTargetInScope -Address $entry.Address -Scope $Context.Scope) {
                        @{ Address = $entry.Address; TimeoutMs = $settings.TimeoutMs; LogQueue = $Context.LogQueue }
                    }
                }
            )
            [hashtable] $workerParameters = @{
                Name          = 'ContractDummy'
                InputObject   = $items
                ThrottleLimit = $settings.ThrottleLimit
                Parallel      = $Context.Config.Parallel
            }
            foreach ($result in @(Invoke-MiraWorker @workerParameters)) {
                [string[]] $codes = if ($result.Failed) { @('TEST_TARGET_FAILED') } else { @() }
                New-MiraDevice -Alias "ip:$($result.Address)" -Source 'Lldp' -PrimaryIp $result.Address -IpAddress $result.Address -EventCode $codes
            }
        }

        Register-MiraWorker -Name 'ContractDummy' -ScriptBlock { param([hashtable] $Item) [pscustomobject]@{ Address = $Item.Address; Failed = $false } }
        Register-MiraProvider -Name 'Lldp' -Phase 'Discovery' -Order 999 -Command 'Invoke-MiraLldpProvider'
    }
    Config         = @{ Lldp = @{ ThrottleLimit = 7; TimeoutMs = 345 } }
    ThrottleLimit  = @(7)
    TimeoutMs      = @(345)
    Worker         = {
        param([string] $Name, [hashtable[]] $InputObject, [int] $ThrottleLimit)
        foreach ($item in $InputObject) {
            [bool] $failed = $item.Address -eq '198.18.10.3'
            if ($failed) {
                $item.LogQueue.Enqueue(@{ EventCode = 'TEST_TARGET_FAILED'; Level = 'Debug'; Target = $item.Address; Arguments = @($Name, $ThrottleLimit) })
            }
            [pscustomobject]@{ Address = $item.Address; Failed = $failed }
        }
    }
    FailingAddress = '198.18.10.3'
    FailingDevice  = $true
}
