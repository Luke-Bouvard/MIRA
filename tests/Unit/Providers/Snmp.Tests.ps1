# Unit tests of the SNMP provider (plan section 5.6). Invoke-MiraWorker is mocked with a small fake
# network, so no test sends a request (plan section 7.3). tests/Integration/SnmpWalk.Tests.ps1 checks
# the worker itself against the lab, with every usmStats reason.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Runs the provider with a scope of 198.18.10.0/27. Network describes the agents by address:
    # * Varbinds: what a walk of a root returns, filtered by that root;
    # * Accepts: the names of the credentials that work. Without it all of them do;
    # * Probe: the answer to a credential that does not work: Responded and Errors. Without it the
    #   agent stays silent, as after a wrong community;
    # * Walk: per walk item of the device, in order: Errors, ElapsedMs, ByteCount and Varbinds that
    #   replace the normal answer.
    # An address that is not in Network never answers. Returns the devices, the worker calls, what the
    # provider logs, and the order of the results.
    function Invoke-TestSnmpProvider {
        param(
            [hashtable] $Network = @{},
            [string[]] $Address = @('198.18.10.1'),
            [pscustomobject[]] $SnmpCredential = @(New-MiraSnmpCredential -Name 'main' -Community (ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-community')),
            [hashtable] $Snmp = @{},
            [bool] $Parallel = $true
        )
        [hashtable] $parameters = @{ Network = $Network; Address = $Address; SnmpCredential = $SnmpCredential; Snmp = $Snmp; Parallel = $Parallel }
        InModuleScope $MiraModuleName -Parameters $parameters {
            param([hashtable] $Network, [string[]] $Address, [pscustomobject[]] $SnmpCredential, [hashtable] $Snmp, [bool] $Parallel)

            $script:TestNetwork = $Network
            $script:TestCalls = [System.Collections.Generic.List[hashtable]]::new()
            $script:TestWalkCount = @{}
            $script:TestLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:TestLog.Add([hashtable]$PesterBoundParameters) }
            Mock Invoke-MiraWorker {
                $script:TestCalls.Add(@{ Name = $Name; Items = @($InputObject); ThrottleLimit = $ThrottleLimit; Parallel = [bool]$Parallel; Activity = $Activity })
                foreach ($item in $InputObject) {
                    [hashtable] $result = @{ Address = $item.Address; Mode = $item.Mode; Responded = $true; Varbinds = @(); Errors = @(); IncompleteRoots = @(); ElapsedMs = 100; ByteCount = 50 }
                    $agent = $script:TestNetwork[$item.Address]
                    if ($null -eq $agent) {
                        $result.Responded = $false
                        $result.Errors = @('SNMP_TIMEOUT')
                    } elseif ($item.Mode -eq 'Probe') {
                        if ($agent.ContainsKey('Accepts') -and $item.Credential.Name -notin $agent.Accepts) {
                            $probe = $agent.ContainsKey('Probe') ? $agent.Probe : @{ Responded = $false; Errors = @('SNMP_TIMEOUT') }
                            $result.Responded = $probe.Responded
                            $result.Errors = $probe.Errors
                        } else {
                            $result.Varbinds = @($agent['Varbinds'] | Where-Object { $null -ne $_ -and $_.Oid -eq '1.3.6.1.2.1.1.2.0' })
                        }
                    } else {
                        [int] $number = [int]$script:TestWalkCount[$item.Address]
                        $script:TestWalkCount[$item.Address] = $number + 1
                        $result.Varbinds = @(
                            foreach ($varbind in $agent['Varbinds']) {
                                foreach ($root in $item.Root) {
                                    if ($null -ne $varbind -and $varbind.Oid.StartsWith("$root.")) { $varbind; break }
                                }
                            }
                        )
                        if ($agent.ContainsKey('Walk') -and $number -lt @($agent.Walk).Count) {
                            foreach ($key in @($agent.Walk)[$number].Keys) { $result[$key] = @($agent.Walk)[$number][$key] }
                        }
                    }
                    [pscustomobject]$result
                }
            }

            $config = Get-MiraConfiguration
            foreach ($key in $Snmp.Keys) { $config['Snmp'][$key] = $Snmp[$key] }
            $config['Parallel'] = $Parallel
            [hashtable] $contextParameters = @{
                ScanId         = '20261223T120000Z-c0ffee00'
                Config         = $config
                LogQueue       = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
                SnmpCredential = $SnmpCredential
                Scope          = Resolve-MiraScope -Subnet '198.18.10.0/27' -MaxAddressCount 256
            }
            [object[]] $targets = @(if ($Address.Count -gt 0) { New-MiraTarget -Address $Address -Source 'Icmp' })
            [object[]] $devices = @(Invoke-MiraSnmpProvider -Target $targets -Context (New-MiraScanContext @contextParameters))
            [pscustomobject]@{
                Devices = $devices
                Snmp    = @($devices | Where-Object { 'Snmp' -cin $_.Sources })
                Arp     = @($devices | Where-Object { 'RouterArp' -cin $_.Sources })
                Probes  = @($script:TestCalls | Where-Object { $_.Items[0].Mode -eq 'Probe' })
                Walks   = @($script:TestCalls | Where-Object { $_.Items[0].Mode -eq 'Walk' })
                Calls   = $script:TestCalls.ToArray()
                Log     = $script:TestLog.ToArray()
            }
        }
    }

    # The varbinds of an agent: sysObjectID, sysName and, for a router, ipForwarding and the hosts
    # of its ARP table as address and MAC address in hexadecimal.
    function Get-TestAgent {
        param([string] $Name = 'agent', [string] $SysObjectId = '1.3.6.1.4.1.32473.1.1', [object[]] $Arp, [switch] $OldArpTable)
        New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.2.0' -Type 'ObjectIdentifier' -Text $SysObjectId
        New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.5.0' -Text $Name
        if ($null -ne $Arp) {
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.1.0' -Type 'Integer32' -Text '1'
            # Each entry has an interface of its own, so an address can be in the table twice.
            [int] $ifIndex = 0
            foreach ($entry in $Arp) {
                $ifIndex++
                [string] $row = $OldArpTable ? "1.3.6.1.2.1.4.22.1.2.$ifIndex" : "1.3.6.1.2.1.4.35.1.4.$ifIndex.1.4"
                New-MiraTestVarbind -Oid "$row.$($entry[0])" -Hex $entry[1]
            }
        }
    }

    function Get-TestCredential {
        param([string] $Name, [switch] $V3)
        $secret = ConvertTo-MiraTestSecureString -Text "MIRA-CANARY-$Name"
        if ($V3) {
            [hashtable] $parameters = @{
                Name            = $Name
                UserName        = 'mira'
                AuthProtocol    = 'SHA256'
                AuthPassword    = $secret
                PrivacyProtocol = 'AES128'
                PrivacyPassword = $secret
            }
            New-MiraSnmpCredential @parameters
        } else {
            New-MiraSnmpCredential -Name $Name -Community $secret
        }
    }

    # The value of one key of every work item. An array has a method named Address, so $items.Address
    # does not give the addresses.
    function Get-TestItemValue {
        param([object[]] $Call, [string] $Key)
        , @(foreach ($entry in $Call) { foreach ($item in $entry.Items) { $item[$Key] } })
    }

    function Get-TestLogEntry {
        param([object] $Run, [string] $EventCode)
        , @($Run.Log | Where-Object { $_.EventCode -ceq $EventCode })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Invoke-MiraSnmpProvider' {
    It 'is registered as the third discovery provider' {
        $provider = InModuleScope $MiraModuleName { @(Get-MiraProvider)[2] }

        $provider.Name | Should-Be 'Snmp'
        $provider.Phase | Should-Be 'Discovery'
        $provider.Command | Should-Be 'Invoke-MiraSnmpProvider'
    }

    It 'does nothing without a credential' {
        $run = Invoke-TestSnmpProvider -SnmpCredential @()

        $run.Devices.Count | Should-Be 0
        $run.Calls.Count | Should-Be 0
        $run.Log.Count | Should-Be 0
    }

    It 'contacts each address in scope once and no other' {
        $run = Invoke-TestSnmpProvider -Address '198.18.10.1', '198.18.10.2', '198.18.10.1', '198.18.20.1', '198.18.10.31'

        Assert-MiraTestSequence -Actual (Get-TestItemValue -Call $run.Calls -Key 'Address') -Expected @('198.18.10.1', '198.18.10.2')
    }

    It 'runs nothing when no address is in scope, and does not warn' {
        $run = Invoke-TestSnmpProvider -Address '198.18.20.1'

        $run.Calls.Count | Should-Be 0
        Assert-MiraTestSequence -Actual @($run.Log.EventCode) -Expected @('SNMP_STARTED', 'SNMP_COMPLETED')
    }

    It 'uses the probe settings for the probe and the walk settings for the walks, with Parallel <Parallel>' -ForEach @(
        @{ Parallel = $true }
        @{ Parallel = $false }
    ) {
        [hashtable] $settings = @{ ProbeThrottleLimit = 9; ProbeTimeoutMs = 111; ThrottleLimit = 3; TimeoutMs = 222 }

        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent } } -Snmp $settings -Parallel $Parallel

        $run.Probes.Count | Should-Be 1
        $run.Probes[0].Name | Should-Be 'SnmpWalk'
        $run.Probes[0].ThrottleLimit | Should-Be 9
        $run.Probes[0].Items[0].TimeoutMs | Should-Be 111
        $run.Probes[0].Items[0].Retries | Should-Be 0
        $run.Walks.Count | Should-Be 3
        foreach ($call in $run.Walks) {
            $call.ThrottleLimit | Should-Be 3
            $call.Items[0].TimeoutMs | Should-Be 222
        }
        foreach ($call in $run.Calls) { $call.Parallel | Should-Be $Parallel }
    }

    It 'logs the start, the use of SNMPv2c once and the number of addresses that answered' {
        [hashtable] $runParameters = @{
            Network        = @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent } }
            Address        = '198.18.10.1', '198.18.10.2'
            SnmpCredential = (Get-TestCredential -Name 'one'), (Get-TestCredential -Name 'two')
        }
        $run = Invoke-TestSnmpProvider @runParameters

        Assert-MiraTestSequence -Actual (Get-TestLogEntry -Run $run -EventCode 'SNMP_STARTED')[0].ArgumentList -Expected @(2, 2)
        (Get-TestLogEntry -Run $run -EventCode 'SNMP_V2C_IN_USE').Count | Should-Be 1
        $completed = Get-TestLogEntry -Run $run -EventCode 'SNMP_COMPLETED'
        $completed.Count | Should-Be 1
        Assert-MiraTestSequence -Actual $completed[0].ArgumentList -Expected @(1, 2)
        $completed[0].DurationMs -ge 0 | Should-BeTrue
    }

    It 'does not log the use of SNMPv2c with only SNMPv3 credentials' {
        $run = Invoke-TestSnmpProvider -SnmpCredential (Get-TestCredential -Name 'v3' -V3)

        (Get-TestLogEntry -Run $run -EventCode 'SNMP_V2C_IN_USE').Count | Should-Be 0
    }

    It 'stops when a worker returns a result for an address it was not given' {
        $network = @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent; Walk = @(@{ Address = '198.18.20.1' }) } }

        { Invoke-TestSnmpProvider -Network $network } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
    }
}

Describe 'Invoke-MiraSnmpProvider with the probe' {
    It 'gives no device for a target that never answered, and warns once when none did' {
        $run = Invoke-TestSnmpProvider -Address '198.18.10.1', '198.18.10.2', '198.18.10.3'

        $run.Devices.Count | Should-Be 0
        $run.Walks.Count | Should-Be 0
        $warnings = Get-TestLogEntry -Run $run -EventCode 'SNMP_TIMEOUT'
        $warnings.Count | Should-Be 1
        $warnings[0].Case | Should-Be 'NoAnswer'
        $warnings[0].Level | Should-Be 'Warning'
        Assert-MiraTestSequence -Actual $warnings[0].ArgumentList -Expected @(3)
    }

    It 'does not warn about silent addresses when another one answered' {
        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.2' = @{ Varbinds = Get-TestAgent } } -Address '198.18.10.1', '198.18.10.2'

        (Get-TestLogEntry -Run $run -EventCode 'SNMP_TIMEOUT').Count | Should-Be 0
        Assert-MiraTestSequence -Actual @($run.Devices.PrimaryIp) -Expected @('198.18.10.2')
    }

    It 'gives no device for an unreachable address, and tries no further credential on it' {
        [hashtable] $runParameters = @{
            Network        = @{ '198.18.10.1' = @{ Accepts = @(); Probe = @{ Responded = $false; Errors = @('SNMP_UNREACHABLE') } } }
            SnmpCredential = (Get-TestCredential -Name 'one'), (Get-TestCredential -Name 'two')
        }
        $run = Invoke-TestSnmpProvider @runParameters

        $run.Devices.Count | Should-Be 0
        $run.Calls.Count | Should-Be 1
    }

    It 'tries the credentials in order and uses the first that works, for that device only' {
        [hashtable] $runParameters = @{
            Network        = @{
                '198.18.10.1' = @{ Varbinds = Get-TestAgent; Accepts = @('two', 'three') }
                '198.18.10.2' = @{ Varbinds = Get-TestAgent; Accepts = @('one') }
            }
            Address        = '198.18.10.1', '198.18.10.2'
            SnmpCredential = (Get-TestCredential -Name 'one'), (Get-TestCredential -Name 'two' -V3), (Get-TestCredential -Name 'three')
        }
        $run = Invoke-TestSnmpProvider @runParameters

        # The SNMPv3 credential goes first, and the address that accepts it never gets a community.
        $run.Probes.Count | Should-Be 2
        Assert-MiraTestSequence -Actual (Get-TestItemValue -Call $run.Probes[1] -Key 'Address') -Expected @('198.18.10.2')
        foreach ($item in $run.Walks | ForEach-Object { $_.Items }) {
            $item.Credential.Name | Should-Be ($item.Address -eq '198.18.10.1' ? 'two' : 'one')
        }
        [hashtable] $versions = @{}
        foreach ($device in $run.Devices) { $versions[$device.PrimaryIp] = $device.Reachability.SnmpVersion }
        $versions['198.18.10.1'] | Should-Be 'V3'
        $versions['198.18.10.2'] | Should-Be 'V2c'
        # The first credential got no answer, which is no error of the device.
        foreach ($device in $run.Devices) { Assert-MiraTestSequence -Actual $device.Errors -Expected @() }
    }

    It 'tries every SNMPv3 credential before the first SNMPv2c one, each kind in the given order' {
        [pscustomobject[]] $credentials = @(
            Get-TestCredential -Name 'c1'
            Get-TestCredential -Name 'u1' -V3
            Get-TestCredential -Name 'c2'
            Get-TestCredential -Name 'u2' -V3
        )
        $run = Invoke-TestSnmpProvider -SnmpCredential $credentials

        [string[]] $names = @(foreach ($call in $run.Probes) { foreach ($item in $call.Items) { $item.Credential.Name } })
        Assert-MiraTestSequence -Actual $names -Expected @('u1', 'u2', 'c1', 'c2')
    }

    It 'gives a device with <Code> in Errors when the agent answered and no credential worked' -ForEach @(
        @{ Code = 'SNMP_AUTH_FAILED' }
        # The engine discovery got an answer and the GET did not: evidence of a host.
        @{ Code = 'SNMP_TIMEOUT' }
        @{ Code = 'SNMP_DECODE_ERROR' }
    ) {
        [hashtable] $runParameters = @{
            Network        = @{ '198.18.10.1' = @{ Accepts = @(); Probe = @{ Responded = $true; Errors = @($Code) } } }
            SnmpCredential = Get-TestCredential -Name 'v3' -V3
        }
        $run = Invoke-TestSnmpProvider @runParameters

        $run.Walks.Count | Should-Be 0
        $run.Devices.Count | Should-Be 1
        Assert-MiraTestSequence -Actual $run.Devices[0].Aliases -Expected @('ip:198.18.10.1')
        Assert-MiraTestSequence -Actual $run.Devices[0].Errors -Expected @($Code)
        $run.Devices[0].Reachability.Snmp | Should-BeFalse
        # The agent answered, so the warning about a silent network would be wrong.
        (Get-TestLogEntry -Run $run -EventCode 'SNMP_TIMEOUT').Count | Should-Be 0
    }

    It 'puts no secret in a device, a log entry or $Error, also when credentials are refused' {
        [hashtable] $refused = @{ Accepts = @(); Probe = @{ Responded = $true; Errors = @('SNMP_AUTH_FAILED') } }
        [hashtable] $runParameters = @{
            Network        = @{ '198.18.10.1' = $refused; '198.18.10.3' = @{ Varbinds = Get-TestAgent } }
            Address        = '198.18.10.1', '198.18.10.2', '198.18.10.3'
            SnmpCredential = (Get-TestCredential -Name 'one' -V3), (Get-TestCredential -Name 'two')
        }
        $run = Invoke-TestSnmpProvider @runParameters
        $broken = @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent; Walk = @(@{ Address = '198.18.20.1' }) } }
        $message = Get-MiraTestErrorMessage -ScriptBlock { Invoke-TestSnmpProvider -Network $broken }

        $run.Devices.Count | Should-Be 2
        $message | Should-MatchString '198\.18\.20\.1'
        [string[]] $texts = @(
            $run.Devices | ConvertTo-Json -Depth 8
            $run.Log | ConvertTo-Json -Depth 8
            $message
            $global:Error | ForEach-Object { $_ | Format-List -Property * -Force | Out-String }
        )
        @($texts | Where-Object { $_ -like '*MIRA-CANARY*' }).Count | Should-Be 0
    }

    It 'keeps SNMP_AUTH_FAILED of an earlier credential on a device that a later one can read' {
        [hashtable] $runParameters = @{
            Network        = @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent; Accepts = @('two'); Probe = @{ Responded = $true; Errors = @('SNMP_AUTH_FAILED') } } }
            SnmpCredential = (Get-TestCredential -Name 'one' -V3), (Get-TestCredential -Name 'two')
        }
        $run = Invoke-TestSnmpProvider @runParameters

        $run.Devices.Count | Should-Be 1
        $run.Devices[0].Name | Should-Be 'agent'
        $run.Devices[0].Reachability.Snmp | Should-BeTrue
        Assert-MiraTestSequence -Actual $run.Devices[0].Errors -Expected @('SNMP_AUTH_FAILED')
    }
}

Describe 'Invoke-MiraSnmpProvider with the walks' {
    It 'reads the system group first, then selects the vendor profile and logs it' {
        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent -SysObjectId '1.3.6.1.4.1.8072.3.2.10' } }

        Assert-MiraTestSequence -Actual $run.Walks[0].Items[0].Root -Expected @('1.3.6.1.2.1.1', '1.3.6.1.2.1.4.1')
        $run.Devices[0].VendorProfile | Should-Be 'netsnmp'
        $selected = Get-TestLogEntry -Run $run -EventCode 'VENDOR_PROFILE_SELECTED'
        $selected.Count | Should-Be 1
        Assert-MiraTestSequence -Actual $selected[0].ArgumentList -Expected @('198.18.10.1', 'netsnmp', '1.3.6.1.4.1.8072.3.2.10')
        $selected[0].Target | Should-Be '198.18.10.1'
    }

    It 'selects the profile by the sysObjectID of the probe when the walk of the system group failed' {
        $agent = @{ Varbinds = Get-TestAgent -SysObjectId '1.3.6.1.4.1.8072.3.2.10'; Walk = @(@{ Varbinds = @(); Errors = @('SNMP_WALK_PARTIAL') }) }

        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = $agent }

        $run.Devices[0].VendorProfile | Should-Be 'netsnmp'
        $run.Devices[0].SysObjectId | Should-Be '1.3.6.1.4.1.8072.3.2.10'
        Assert-MiraTestSequence -Actual $run.Devices[0].Errors -Expected @('SNMP_WALK_PARTIAL')
        $run.Walks.Count | Should-Be 3
    }

    It 'uses the generic profile for a device without a sysObjectID' {
        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = @{ Varbinds = @() } }

        $run.Devices[0].VendorProfile | Should-Be 'generic'
    }

    It 'gives each walk the time, the number of varbinds and the bytes that the earlier ones used' {
        [hashtable[]] $walks = @(@{ ElapsedMs = 1500; ByteCount = 4000 }, @{ ElapsedMs = 700; ByteCount = 300 })
        $agent = @{ Varbinds = Get-TestAgent -Arp @(, @('198.18.10.5', '00005E005305')) -OldArpTable; Walk = $walks }

        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = $agent }

        # The fourth walk is that of the old ARP table, because the new one is empty.
        # The second pass of the host in the table comes after these four and gets no walk.
        Assert-MiraTestSequence -Actual (Get-TestItemValue -Call $run.Walks -Key 'ElapsedMs') -Expected @(0, 1500, 2200, 2300)
        Assert-MiraTestSequence -Actual (Get-TestItemValue -Call $run.Walks -Key 'VarbindCount') -Expected @(0, 3, 3, 3)
        Assert-MiraTestSequence -Actual (Get-TestItemValue -Call $run.Walks -Key 'ByteCount') -Expected @(0, 4000, 4300, 4350)
        Assert-MiraTestSequence -Actual @($run.Arp.PrimaryIp) -Expected @('198.18.10.5')
    }

    It 'goes on after <Code>: <GoesOn>' -ForEach @(
        @{ Code = 'SNMP_WALK_PARTIAL'; GoesOn = $true }
        @{ Code = 'SNMP_DEVICE_BUDGET_EXCEEDED'; GoesOn = $false }
        @{ Code = 'SNMP_DATA_LIMIT_EXCEEDED'; GoesOn = $false }
        @{ Code = 'SNMP_AUTH_FAILED'; GoesOn = $false }
        @{ Code = 'SNMP_TIMEOUT'; GoesOn = $false }
        @{ Code = 'SNMP_DECODE_ERROR'; GoesOn = $false }
    ) {
        $agent = @{ Varbinds = Get-TestAgent -Name 'kept'; Walk = @(@{ Errors = @($Code) }) }

        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = $agent }

        $run.Walks.Count | Should-Be ($GoesOn ? 3 : 1)
        $run.Devices.Count | Should-Be 1
        Assert-MiraTestSequence -Actual $run.Devices[0].Errors -Expected @($Code)
        # The data of before the failure stays.
        $run.Devices[0].Name | Should-Be 'kept'
    }
}

Describe 'Invoke-MiraSnmpProvider with a device on several addresses' {
    BeforeAll {
        # A router that lists Own as its addresses, with one interface that has the MAC address Mac.
        function Get-TestRouter {
            param([string[]] $Own, [string] $Mac = '00005E005301', [object[]] $Arp = @(, @('198.18.10.9', '00005E005309')))
            Get-TestAgent -Name 'r1' -Arp $Arp
            foreach ($entry in $Own) { New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.20.1.1.$entry" -Type 'IPAddress' -Text $entry }
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.6.1' -Hex $Mac
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.31.1.1.1.1.1' -Text 'Gi0/1'
        }

        # The addresses that were read in full, in order: only that step walks ifName.
        function Get-TestFullRead {
            param([object] $Run)
            , @(foreach ($call in $Run.Walks) { foreach ($item in $call.Items) { if ('1.3.6.1.2.1.31.1.1.1.1' -cin $item.Root) { $item['Address'] } } })
        }

        $script:own = @('198.18.10.1', '198.18.10.2', '198.18.10.3')
    }

    It 'reads a router in full on its first address only, and keeps the identity of the others' {
        $varbinds = Get-TestRouter -Own $own
        [hashtable] $network = @{ '198.18.10.1' = @{ Varbinds = $varbinds }; '198.18.10.2' = @{ Varbinds = $varbinds }; '198.18.10.3' = @{ Varbinds = $varbinds } }

        $run = Invoke-TestSnmpProvider -Network $network -Address $own -Snmp @{ DiscoveryPasses = 1 }

        Assert-MiraTestSequence -Actual (Get-TestFullRead -Run $run) -Expected @('198.18.10.1')
        Assert-MiraTestSequence -Actual @($run.Snmp.PrimaryIp | Sort-Object) -Expected $own
        [string[]] $expected = @('ip:198.18.10.1', 'ip:198.18.10.2', 'ip:198.18.10.3', 'mac:00005e005301')
        foreach ($device in $run.Snmp) {
            Assert-MiraTestSequence -Actual @($device.Aliases | Sort-Object) -Expected $expected
            Assert-MiraTestSequence -Actual $device.Errors -Expected @()
            $device.Name | Should-Be 'r1'
            @($device.Interfaces).Count | Should-Be ($device.PrimaryIp -eq '198.18.10.1' ? 1 : 0)
        }
        $run.Arp.Count | Should-Be 1
        $same = Get-TestLogEntry -Run $run -EventCode 'SNMP_SAME_DEVICE'
        $same.Count | Should-Be 2
        Assert-MiraTestSequence -Actual $same[0].ArgumentList -Expected @('198.18.10.2', '198.18.10.1')
        $same[0].Target | Should-Be '198.18.10.2'
    }

    It 'recognizes the router again in the next pass' {
        # The router lists its second address in its own ARP table, as routers do.
        $varbinds = Get-TestRouter -Own '198.18.10.1', '198.18.10.2' -Arp @(, @('198.18.10.2', '00005E005301'))

        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = @{ Varbinds = $varbinds }; '198.18.10.2' = @{ Varbinds = $varbinds } }

        $run.Probes.Count | Should-Be 2
        Assert-MiraTestSequence -Actual @($run.Snmp.PrimaryIp) -Expected @('198.18.10.1', '198.18.10.2')
        Assert-MiraTestSequence -Actual (Get-TestFullRead -Run $run) -Expected @('198.18.10.1')
    }

    It 'reads a router in full when a fake device on one of its addresses answers another credential first' {
        # The fake one answers any SNMPv2c community and copies the identity of the router.
        [hashtable] $runParameters = @{
            Network        = @{
                '198.18.10.1' = @{ Varbinds = Get-TestRouter -Own $own -Arp @(); Accepts = @('open') }
                '198.18.10.2' = @{ Varbinds = Get-TestRouter -Own $own; Accepts = @('secure') }
            }
            Address        = '198.18.10.1', '198.18.10.2'
            SnmpCredential = (Get-TestCredential -Name 'open'), (Get-TestCredential -Name 'secure' -V3)
            Snmp           = @{ DiscoveryPasses = 1 }
        }
        $run = Invoke-TestSnmpProvider @runParameters

        # The router is read over SNMPv3, so it comes first.
        Assert-MiraTestSequence -Actual (Get-TestFullRead -Run $run) -Expected @('198.18.10.2', '198.18.10.1')
        Assert-MiraTestSequence -Actual @($run.Arp.PrimaryIp) -Expected @('198.18.10.9')
    }

    It 'gives each address of a router the same role, also when only its LLDP capabilities show that it routes' {
        # Layers 4 and 7 in sysServices, as Net-SNMP sends, and the capabilities Bridge and Router.
        $varbinds = @(
            Get-TestRouter -Own $own
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.7.0' -Type 'Integer32' -Text '72'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.6.0' -Hex '2800'
        )
        [hashtable] $network = @{ '198.18.10.1' = @{ Varbinds = $varbinds }; '198.18.10.2' = @{ Varbinds = $varbinds } }

        $run = Invoke-TestSnmpProvider -Network $network -Address '198.18.10.1', '198.18.10.2' -Snmp @{ DiscoveryPasses = 1 }

        Assert-MiraTestSequence -Actual (Get-TestFullRead -Run $run) -Expected @('198.18.10.1')
        Assert-MiraTestSequence -Actual @($run.Snmp.Role) -Expected @('Router', 'Router')
    }

    It 'reads both devices in full when they share addresses but no MAC address, as two firewalls do' {
        [hashtable] $network = @{
            '198.18.10.1' = @{ Varbinds = Get-TestRouter -Own $own }
            '198.18.10.2' = @{ Varbinds = Get-TestRouter -Own $own -Mac '00005E005302' }
        }
        $run = Invoke-TestSnmpProvider -Network $network -Address '198.18.10.1', '198.18.10.2' -Snmp @{ DiscoveryPasses = 1 }

        Assert-MiraTestSequence -Actual (Get-TestFullRead -Run $run) -Expected @('198.18.10.1', '198.18.10.2')
        (Get-TestLogEntry -Run $run -EventCode 'SNMP_SAME_DEVICE').Count | Should-Be 0
    }

    It 'reads <Expected> when the full read ends with <Code> on <Failing>' -ForEach @(
        @{ Code = 'SNMP_WALK_PARTIAL'; Failing = @('198.18.10.1'); Expected = @('198.18.10.1', '198.18.10.2') }
        @{ Code = 'SNMP_DEVICE_BUDGET_EXCEEDED'; Failing = @('198.18.10.1'); Expected = @('198.18.10.1', '198.18.10.2') }
        # A device that fails on two addresses will fail on the others too.
        @{ Code = 'SNMP_DEVICE_BUDGET_EXCEEDED'; Failing = @('198.18.10.1', '198.18.10.2'); Expected = @('198.18.10.1', '198.18.10.2') }
        # Every address of the device gives as much data.
        @{ Code = 'SNMP_DATA_LIMIT_EXCEEDED'; Failing = @('198.18.10.1'); Expected = @('198.18.10.1') }
    ) {
        $varbinds = Get-TestRouter -Own $own
        [hashtable] $network = @{}
        foreach ($entry in $own) {
            $network[$entry] = @{ Varbinds = $varbinds; Walk = @(@{}, @{}, @{ Errors = @(if ($entry -in $Failing) { $Code }) }) }
        }

        $run = Invoke-TestSnmpProvider -Network $network -Address $own -Snmp @{ DiscoveryPasses = 1 }

        Assert-MiraTestSequence -Actual (Get-TestFullRead -Run $run) -Expected $Expected
        $run.Snmp.Count | Should-Be 3
        foreach ($device in $run.Snmp) {
            Assert-MiraTestSequence -Actual $device.Errors -Expected @(if ($device.PrimaryIp -in $Failing) { $Code })
        }
    }
}

Describe 'Invoke-MiraSnmpProvider with the ARP tables of routers' {
    It 'returns the hosts of a router with only RouterArp as source' {
        $arp = @(@('198.18.10.5', '00005E005305'), @('198.18.10.6', '00005E00010A'), @('198.18.20.9', '00005E005309'))

        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent -Arp $arp } } -Snmp @{ DiscoveryPasses = 1 }

        $run.Snmp.Count | Should-Be 1
        Assert-MiraTestSequence -Actual @($run.Arp.PrimaryIp) -Expected @('198.18.10.5', '198.18.10.6')
        foreach ($device in $run.Arp) { Assert-MiraTestSequence -Actual $device.Sources -Expected @('RouterArp') }
        Assert-MiraTestSequence -Actual $run.Arp[0].Aliases -Expected @('ip:198.18.10.5', 'mac:00005e005305')
        # A MAC address that several routers share identifies no host, so only the address counts.
        Assert-MiraTestSequence -Actual $run.Arp[1].Aliases -Expected @('ip:198.18.10.6')
        Assert-MiraTestSequence -Actual $run.Arp[1].MacAddresses -Expected @()
        (Get-TestLogEntry -Run $run -EventCode 'TARGET_OUT_OF_SCOPE').Count | Should-Be 1
    }

    It 'gives a host whose link-layer address is not a MAC address SNMP_DECODE_ERROR' {
        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = @{ Varbinds = Get-TestAgent -Arp @(, @('198.18.10.5', '0A0B0C0D')) } } -Snmp @{ DiscoveryPasses = 1 }

        Assert-MiraTestSequence -Actual $run.Arp[0].Aliases -Expected @('ip:198.18.10.5')
        Assert-MiraTestSequence -Actual $run.Arp[0].Errors -Expected @('SNMP_DECODE_ERROR')
    }

    It 'starts pass 2 after pass 1 finished on every device, and probes each new address once' {
        # Both routers list .5, the second with another MAC address, and .1 was probed in pass 1.
        [hashtable] $network = @{
            '198.18.10.1' = @{ Varbinds = Get-TestAgent -Name 'r1' -Arp @(@('198.18.10.5', '00005E005305'), @('198.18.10.5', '00005E005315')) }
            '198.18.10.2' = @{ Varbinds = Get-TestAgent -Name 'r2' -Arp @(@('198.18.10.1', '00005E005301'), @('198.18.10.5', '00005E005325'), @('198.18.10.6', '00005E005306')) }
            '198.18.10.5' = @{ Varbinds = Get-TestAgent -Name 'behind' }
        }
        $run = Invoke-TestSnmpProvider -Network $network -Address '198.18.10.1', '198.18.10.2'

        $run.Probes.Count | Should-Be 2
        Assert-MiraTestSequence -Actual (Get-TestItemValue -Call $run.Probes[1] -Key 'Address') -Expected @('198.18.10.5', '198.18.10.6')
        $started = Get-TestLogEntry -Run $run -EventCode 'SNMP_STARTED'
        $started.Count | Should-Be 2
        $started[1].Case | Should-Be 'NextPass'
        # Two addresses in pass 2: the text names them in this order.
        [string]::Join(' ', $started[1].ArgumentList) | Should-Be '2 2'
        # No walk of pass 1 comes after the second probe.
        [int] $secondProbe = [array]::IndexOf($run.Calls, $run.Probes[1])
        [object[]] $later = $run.Calls[($secondProbe + 1)..($run.Calls.Count - 1)]
        Assert-MiraTestSequence -Actual @(Get-TestItemValue -Call $later -Key 'Address' | ForEach-Object { $_ } | Select-Object -Unique) -Expected @('198.18.10.5')
        Assert-MiraTestSequence -Actual @($run.Snmp.Name) -Expected @('r1', 'r2', 'behind')
        # The three hosts that the tables name, .5 with each of its MAC addresses.
        $run.Arp.Count | Should-Be 5
        Assert-MiraTestSequence -Actual (Get-TestLogEntry -Run $run -EventCode 'SNMP_COMPLETED')[0].ArgumentList -Expected @(3, 4)
    }

    It 'returns a host once when two routers list it with the same MAC address' {
        $varbinds = Get-TestAgent -Arp @(, @('198.18.10.5', '00005E005305'))

        $run = Invoke-TestSnmpProvider -Network @{ '198.18.10.1' = @{ Varbinds = $varbinds }; '198.18.10.2' = @{ Varbinds = $varbinds } } -Address '198.18.10.1', '198.18.10.2'

        $run.Arp.Count | Should-Be 1
    }

    It 'runs at most <Passes> passes, and stops when no address is left' -ForEach @(
        @{ Passes = 1; Probed = @('198.18.10.1') }
        @{ Passes = 2; Probed = @('198.18.10.1', '198.18.10.2') }
        @{ Passes = 5; Probed = @('198.18.10.1', '198.18.10.2', '198.18.10.3') }
    ) {
        # Each router knows the next one, and the last knows the first.
        [hashtable] $network = @{
            '198.18.10.1' = @{ Varbinds = Get-TestAgent -Arp @(, @('198.18.10.2', '00005E005302')) }
            '198.18.10.2' = @{ Varbinds = Get-TestAgent -Arp @(, @('198.18.10.3', '00005E005303')) }
            '198.18.10.3' = @{ Varbinds = Get-TestAgent -Arp @(, @('198.18.10.1', '00005E005301')) }
        }
        $run = Invoke-TestSnmpProvider -Network $network -Snmp @{ DiscoveryPasses = $Passes }

        Assert-MiraTestSequence -Actual (Get-TestItemValue -Call $run.Probes -Key 'Address') -Expected $Probed
    }
}
