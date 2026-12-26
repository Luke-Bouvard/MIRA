@{
    SchemaVersion = 1
    Parallel      = $true
    Scope         = @{ MaxAddresses = 65536 }
    Icmp          = @{ Method = 'PingAsync'; TimeoutMs = 1000; ThrottleLimit = 128 }
    Arp           = @{ Enabled = $true }
    Snmp          = @{
        Port                    = 161
        ProbeTimeoutMs          = 1000
        ProbeThrottleLimit      = 64
        TimeoutMs               = 2000
        Retries                 = 2
        BackoffBaseMs           = 250
        MaxRepetitions          = 25
        ThrottleLimit           = 16
        DeviceTimeBudgetSeconds = 60
        MaxVarbindsPerDevice    = 100000
        DiscoveryPasses         = 2
    }
    Topology      = @{ CoreDevices = @() }
    Storage       = @{ Backend = 'Json'; SnapshotRetention = 0 }
    Logging       = @{ Level = 'Information'; RetentionDays = 30 }
    Report        = @{ Formats = @('Html', 'Csv') }
    Diff          = @{ Properties = @('Name', 'Model', 'Description', 'SerialNumber', 'IpAddresses', 'MacAddresses', 'Interfaces', 'Level', 'Neighbors', 'SnmpReachable') }
}
