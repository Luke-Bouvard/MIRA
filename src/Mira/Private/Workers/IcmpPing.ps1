# The ICMP worker for Icmp.Method = 'Ping' (plan section 5.6).
#
# A per-item worker: one Ping.Send per item, in parallel runspaces, or in a plain loop when the
# configuration turns Parallel off. The item holds Address, TimeoutMs and LogQueue. The result has
# Address, Alive and RoundTripMs. A ping that fails with an error queues ICMP_ERROR with the
# address and the message of the error, and counts as no answer.
Register-MiraWorker -Name 'IcmpPing' -ScriptBlock {
    param([hashtable] $Item)

    $ping = [System.Net.NetworkInformation.Ping]::new()
    try {
        [System.Net.NetworkInformation.PingReply] $reply = $ping.Send([System.Net.IPAddress]$Item.Address, [int]$Item.TimeoutMs)
        [bool] $alive = $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success
        [pscustomobject]@{
            Address     = $Item.Address
            Alive       = $alive
            RoundTripMs = if ($alive) { [int]$reply.RoundtripTime } else { $null }
        }
    } catch {
        $Item.LogQueue.Enqueue(@{ EventCode = 'ICMP_ERROR'; Target = $Item.Address; Arguments = @($Item.Address, $_.Exception.GetBaseException().Message) })
        [pscustomobject]@{ Address = $Item.Address; Alive = $false; RoundTripMs = $null }
    } finally {
        $ping.Dispose()
    }
}
