function Invoke-MiraIcmpProvider {
    <#
    .SYNOPSIS
        Pings the targets of a scan and returns a partial device for every address that answers.

    .DESCRIPTION
        The ICMP provider, the first discovery step of a scan (plan sections 5.1 and 5.6).
        Initialize-MiraModule registers it with the name Icmp.

        The function keeps the targets that Test-MiraTargetInScope allows and drops the others
        without contacting them. Each address is pinged once, in the order of the targets, also
        when it is given more than once. Without a scope in the context nothing is in scope, so
        nothing is pinged.

        Icmp.Method of the configuration picks the worker (plan section 5.6):
        * PingAsync, the default: IcmpPingAsync keeps up to Icmp.ThrottleLimit pings in flight in
          the runspace of the scan, a sliding window (PoC 3).
        * Ping: IcmpPing sends one Ping.Send per address.
        * TestConnection: IcmpTestConnection runs one Test-Connection per address. It only takes
          whole seconds, so Icmp.TimeoutMs is rounded up: 300 ms waits 1 second.
        The two per-item workers run in up to Icmp.ThrottleLimit parallel runspaces, or in a plain
        loop when Parallel is $false in the configuration. Every ping waits at most Icmp.TimeoutMs.
        Invoke-MiraWorker shows the progress of the sweep.

        An address that answers gives a Mira.Device with the alias ip:<address>, the source Icmp,
        the address as PrimaryIp and in IpAddresses, Reachability.Icmp $true and the round trip
        time. An address that does not answer gives no device. A ping that fails with an error is
        logged by the worker as ICMP_ERROR (Debug) and counts as no answer, so one failing address
        never stops the sweep.

        A ping that throws is a failure of the tool, not a host that does not answer, so the
        function also warns once per sweep when any ping failed with an error: ICMP_ERROR with
        the case AllFailed when every ping failed, else SomeFailed, with the number of errors, the
        number of addresses and the message of the first error. Without that warning a sweep on a
        machine where ping does not work would look like a network without hosts.

        The function logs ICMP_STARTED with the number of addresses and the settings, and
        ICMP_COMPLETED with the number of answers and the duration. It writes no file and returns
        nothing but Mira.Device objects.

        A worker result for an address that the function did not hand to the worker is a MIRA bug:
        the function throws an UnreachableException, so no device is made for an address outside
        the scope.

    .PARAMETER Target
        The Mira.Target objects to ping, usually every address of the scope (New-MiraTarget with
        the source Scope). May be empty.

    .PARAMETER Context
        The Mira.ScanContext of the scan: its Config, Scope and LogQueue are used.

    .EXAMPLE
        $targets = @(New-MiraTarget -Address @(Get-MiraScopeAddress -Scope $context.Scope) -Source 'Scope')
        $devices = @(Invoke-MiraIcmpProvider -Target $targets -Context $context)

        Pings every address of the scope and keeps the devices of the hosts that answered.

    .EXAMPLE
        $context.Config['Icmp']['Method'] = 'Ping'
        Invoke-MiraIcmpProvider -Target (New-MiraTarget -Address '198.18.10.5' -Source 'Scope') -Context $context

        Pings one lab address with Ping.Send instead of the default sliding window.

    .OUTPUTS
        Mira.Device
    #>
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

    [hashtable] $settings = $Context.Config['Icmp']
    [hashtable] $workers = @{ PingAsync = 'IcmpPingAsync'; Ping = 'IcmpPing'; TestConnection = 'IcmpTestConnection' }
    if (-not $workers.ContainsKey([string]$settings['Method'])) {
        # The type only, never the value: a wrong value can be a secret in the wrong place (plan section 5.11).
        [string] $methodType = if ($null -eq $settings['Method']) { 'null' } else { $settings['Method'].GetType().FullName }
        throw [System.Diagnostics.UnreachableException]::new("Icmp.Method of type $methodType names no ICMP worker. Test-MiraConfiguration accepts only PingAsync, Ping and TestConnection.")
    }
    [string] $workerName = $workers[[string]$settings['Method']]
    [int] $timeoutMs = $settings['TimeoutMs']
    # Test-Connection takes whole seconds only (plan section 5.6).
    [int] $timeoutSeconds = [math]::Ceiling($timeoutMs / 1000)

    # The single scope check (plan section 5.12), and each address once.
    $requested = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $items = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($entry in $Target) {
        # Read once: the address that is checked is the address that is pinged.
        [object] $address = $entry.Address
        if ((Test-MiraTargetInScope -Address $address -Scope $Context.Scope) -and $requested.Add($address)) {
            $items.Add(@{
                    Address        = $address
                    TimeoutMs      = $timeoutMs
                    TimeoutSeconds = $timeoutSeconds
                    LogQueue       = $Context.LogQueue
                })
        }
    }

    [System.Diagnostics.Stopwatch] $watch = [System.Diagnostics.Stopwatch]::StartNew()
    # The event code stays constant text in the call, so the strings test can find it.
    [object[]] $startedArguments = @($items.Count, $settings['Method'], $settings['ThrottleLimit'], $timeoutMs)
    Write-MiraLog -EventCode 'ICMP_STARTED' -ArgumentList $startedArguments -Provider 'Icmp'

    [int] $aliveCount = 0
    # The pings that failed with an error, and the message of the first one.
    [hashtable] $failures = @{ Count = 0; First = $null }
    if ($items.Count -gt 0) {
        [hashtable] $workerParameters = @{
            Name          = $workerName
            InputObject   = $items.ToArray()
            ThrottleLimit = $settings['ThrottleLimit']
            Parallel      = [bool]$Context.Config['Parallel']
            Activity      = Get-MiraString -Key 'TEXT_PROGRESS_ICMP'
        }
        # A pipeline, not foreach: devices stream out while the sweep runs.
        Invoke-MiraWorker @workerParameters | ForEach-Object -Process {
            [string] $address = $_.Address
            if (-not $requested.Contains($address)) {
                throw [System.Diagnostics.UnreachableException]::new("The worker '$workerName' returned a result for '$address', an address it was not given.")
            }
            if ($null -ne $_.Error) {
                $failures.Count++
                if ($failures.Count -eq 1) {
                    $failures.First = [string]$_.Error
                }
            }
            if ($_.Alive) {
                $aliveCount++
                [hashtable] $deviceParameters = @{
                    Alias         = ConvertTo-MiraIdentityAlias -Address $address
                    Source        = 'Icmp'
                    PrimaryIp     = $address
                    IpAddress     = $address
                    IcmpReachable = $true
                    RoundTripMs   = $_.RoundTripMs
                }
                New-MiraDevice @deviceParameters
            }
        }
    }

    # One summary per sweep at Warning (decision 2026-12-21): a ping that throws is a failure of the
    # tool, not a host that does not answer. Each address is logged at Debug by its worker.
    [object[]] $failureArguments = @($failures.Count, $items.Count, $failures.First)
    if ($failures.Count -gt 0 -and $failures.Count -eq $items.Count) {
        Write-MiraLog -EventCode 'ICMP_ERROR' -Case 'AllFailed' -Level 'Warning' -ArgumentList $failureArguments -Provider 'Icmp'
    } elseif ($failures.Count -gt 0) {
        Write-MiraLog -EventCode 'ICMP_ERROR' -Case 'SomeFailed' -Level 'Warning' -ArgumentList $failureArguments -Provider 'Icmp'
    }

    [long] $durationMs = $watch.ElapsedMilliseconds
    Write-MiraLog -EventCode 'ICMP_COMPLETED' -ArgumentList $aliveCount, $items.Count -Provider 'Icmp' -DurationMs $durationMs
}
