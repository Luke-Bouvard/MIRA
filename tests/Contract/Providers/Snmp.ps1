# Contract fixture of the SNMP provider (P3.6). Dummy.ps1 describes the fields.
#
# The fake transport answers like the SnmpWalk worker in Private/Workers. 198.18.10.1 is a router. It
# also has an address outside the scope and a loopback address, and its ARP table names the network
# and broadcast addresses of the subnet, a neighbor subnet and another network. No device may come
# from those, and none may be contacted. 198.18.10.2 answers too, the failing address answers the
# probe but not every walk, so it gives a device with SNMP_WALK_PARTIAL, and the others are silent.
@{
    Name           = 'Snmp'
    Sources        = @('Snmp', 'RouterArp')
    SnmpCredential = { New-MiraSnmpCredential -Name 'contract' -Community (ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-contract') }
    Config         = @{ Snmp = @{ ProbeThrottleLimit = 7; ProbeTimeoutMs = 345; ThrottleLimit = 5; TimeoutMs = 456 } }
    ThrottleLimit  = @(7, 5)
    TimeoutMs      = @(345, 456)
    Worker         = {
        param([string] $Name, [hashtable[]] $InputObject, [int] $ThrottleLimit)
        [object[]] $common = @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.2.0' -Type 'ObjectIdentifier' -Text '1.3.6.1.4.1.32473.1.1'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.5.0' -Text "$Name at $ThrottleLimit"
        )
        [object[]] $router = @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.1.0' -Type 'Integer32' -Text '1'
            foreach ($address in @('198.18.10.1', '198.18.20.1', '127.0.0.1')) {
                New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.20.1.1.$address" -Type 'IPAddress' -Text $address
            }
            [int] $number = 10
            foreach ($address in @('198.18.10.0', '198.18.10.4', '198.18.10.5', '198.18.10.7', '198.18.20.5', '10.0.0.1')) {
                $number++
                New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.35.1.4.1.1.4.$address" -Hex "00005E0053$number"
            }
            # The addresses of a VRRP group: one on an interface of the router, one in its ARP table.
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.6.1' -Hex '00005E00010A'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.35.1.4.1.1.4.198.18.10.6' -Hex '00005E00010B'
        )
        foreach ($item in $InputObject) {
            [bool] $isAgent = $item.Address -in @('198.18.10.1', '198.18.10.2', '198.18.10.3')
            [bool] $fails = $item.Address -eq '198.18.10.3' -and $item.Mode -eq 'Walk'
            if (-not $isAgent) {
                $item.LogQueue.Enqueue(@{ EventCode = 'SNMP_TIMEOUT'; Provider = 'Snmp'; Target = $item.Address; Arguments = @($item.Address, $item.TimeoutMs, 'contract', 161, 1) })
            } elseif ($fails) {
                $item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'Timeout'; Provider = 'Snmp'; Target = $item.Address; Arguments = @($item.Address, $item.Root[0], $item.TimeoutMs, 3) })
            }
            [object[]] $known = @(if ($isAgent) { $common }; if ($item.Address -eq '198.18.10.1') { $router })
            [string[]] $roots = ($item.Mode -eq 'Probe') ? @('1.3.6.1.2.1.1.2') : $item.Root
            [pscustomobject]@{
                Address         = $item.Address
                Mode            = $item.Mode
                Responded       = $isAgent
                Varbinds        = @(foreach ($varbind in $known) { if (@($roots | Where-Object { $varbind.Oid.StartsWith("$_.") }).Count -gt 0) { $varbind } })
                Errors          = @(if ($fails) { 'SNMP_WALK_PARTIAL' } elseif (-not $isAgent) { 'SNMP_TIMEOUT' })
                IncompleteRoots = @(if ($fails) { $item.Root[0] })
                ElapsedMs       = 1
                ByteCount       = 1
            }
        }
    }
    FailingAddress = '198.18.10.3'
    FailingDevice  = $true
}
