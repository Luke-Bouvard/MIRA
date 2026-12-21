# The ICMP worker for Icmp.Method = 'TestConnection' (plan section 5.6).
#
# A per-item worker: one Test-Connection per item, in parallel runspaces, or in a plain loop when
# the configuration turns Parallel off. Test-Connection takes whole seconds only, so the item holds
# TimeoutSeconds, which the provider rounds up from Icmp.TimeoutMs, next to Address, TimeoutMs and
# LogQueue. The result has Address, Alive, RoundTripMs and Error. A ping that fails with an error
# queues ICMP_ERROR with the address and the message of the error, counts as no answer, and
# carries that message in Error, which is $null otherwise. The provider counts these errors
# (decision 2026-12-21).
Register-MiraWorker -Name 'IcmpTestConnection' -ScriptBlock {
    param([hashtable] $Item)

    try {
        [Microsoft.PowerShell.Commands.TestConnectionCommand+PingStatus] $reply = @(Test-Connection -TargetName $Item.Address -Count 1 -TimeoutSeconds $Item.TimeoutSeconds -ErrorAction Stop)[0]
        [bool] $alive = $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success
        [pscustomobject]@{
            Address     = $Item.Address
            Alive       = $alive
            RoundTripMs = if ($alive) { [int]$reply.Latency } else { $null }
            Error       = $null
        }
    } catch {
        [string] $reason = $_.Exception.GetBaseException().Message
        $Item.LogQueue.Enqueue(@{ EventCode = 'ICMP_ERROR'; Provider = 'Icmp'; Target = $Item.Address; Arguments = @($Item.Address, $reason) })
        [pscustomobject]@{ Address = $Item.Address; Alive = $false; RoundTripMs = $null; Error = $reason }
    }
}
