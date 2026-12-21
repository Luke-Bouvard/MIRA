# Contract fixture of the ICMP provider (P2.2). Dummy.ps1 describes the fields.
#
# The fake transport answers like the three ICMP workers in Private/Workers: one result per item
# with Address, Alive, RoundTripMs and Error. Every second address answers. The failing address
# gets an ICMP_ERROR entry and an Error, as a worker reports a ping that throws, and counts as
# dead, so it gives no device.
@{
    Name           = 'Icmp'
    Config         = @{ Icmp = @{ ThrottleLimit = 7; TimeoutMs = 345 } }
    ThrottleLimit  = @(7)
    TimeoutMs      = @(345)
    Worker         = {
        param([string] $Name, [hashtable[]] $InputObject, [int] $ThrottleLimit)
        foreach ($item in $InputObject) {
            [int] $lastByte = [int]$item.Address.Split('.')[3]
            if ($item.Address -eq '198.18.10.3') {
                $item.LogQueue.Enqueue(@{ EventCode = 'ICMP_ERROR'; Provider = 'Icmp'; Target = $item.Address; Arguments = @($item.Address, "fake failure in $Name at $ThrottleLimit") })
                [pscustomobject]@{ Address = $item.Address; Alive = $false; RoundTripMs = $null; Error = 'fake failure' }
            } elseif ($lastByte % 2 -eq 0) {
                [pscustomobject]@{ Address = $item.Address; Alive = $true; RoundTripMs = $lastByte; Error = $null }
            } else {
                [pscustomobject]@{ Address = $item.Address; Alive = $false; RoundTripMs = $null; Error = $null }
            }
        }
    }
    FailingAddress = '198.18.10.3'
    FailingDevice  = $false
}
