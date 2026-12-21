# The ICMP worker for Icmp.Method = 'TestConnection' (plan section 5.6).
#
# A per-item worker: one Test-Connection per item, in parallel runspaces, or in a plain loop when
# the configuration turns Parallel off. Test-Connection takes whole seconds only, so the item holds
# TimeoutSeconds, which the provider rounds up from Icmp.TimeoutMs, next to Address, TimeoutMs and
# LogQueue. The result has Address, Alive and RoundTripMs. A ping that fails with an error queues
# ICMP_ERROR with the address and the message of the error, and counts as no answer.
Register-MiraWorker -Name 'IcmpTestConnection' -ScriptBlock {
    param([hashtable] $Item)

    try {
        [Microsoft.PowerShell.Commands.TestConnectionCommand+PingStatus] $reply = @(Test-Connection -TargetName $Item.Address -Count 1 -TimeoutSeconds $Item.TimeoutSeconds -ErrorAction Stop)[0]
        [bool] $alive = $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success
        [pscustomobject]@{
            Address     = $Item.Address
            Alive       = $alive
            RoundTripMs = if ($alive) { [int]$reply.Latency } else { $null }
        }
    } catch {
        $Item.LogQueue.Enqueue(@{ EventCode = 'ICMP_ERROR'; Target = $Item.Address; Arguments = @($Item.Address, $_.Exception.GetBaseException().Message) })
        [pscustomobject]@{ Address = $Item.Address; Alive = $false; RoundTripMs = $null }
    }
}
