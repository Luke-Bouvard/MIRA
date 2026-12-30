# Integration test of the merge against the generated lab (plan sections 5.1, 5.4 and 7.2). The ICMP, local
# ARP and SNMP providers run one after the other, as in a scan, and Merge-MiraDevice turns their partial
# devices into exactly the devices of lab/out/expected.json. The oracle uses no MIRA code.
#
# Linux only. Needs a running lab: ./lab/Start-MiraLab.ps1 -Topology small. It reads the lab in lab/out,
# whichever topology runs, and changes nothing in it. Sends ping and SNMP only to the subnets of the lab.
#
# Run it with ./build/build.ps1 -Task IntegrationTest, or alone:
#   Invoke-Pester -Path ./tests/Integration/Identity.Tests.ps1 -Output Detailed

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'The merged devices of the running lab' -Skip:(-not $IsLinux) {
    BeforeAll {
        $labFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab'
        $manifestPath = Join-Path -Path $labFolder -ChildPath 'out/lab.manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            throw 'The lab was never started. Run: ./lab/Start-MiraLab.ps1 -Topology small'
        }
        $manifest = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
        $script:expected = [System.IO.File]::ReadAllText((Join-Path -Path $labFolder -ChildPath 'out/expected.json')) | ConvertFrom-Json
        # The files stay after Stop-MiraLab.ps1, so they do not show that the lab runs.
        [string[]] $present = @(& ip -j addr show | ConvertFrom-Json | Where-Object -Property ifname -CEQ -Value 'mira-lab0' | ForEach-Object -Process { $_.addr_info.local })
        if (@($manifest.addresses | Where-Object -FilterScript { $_ -cnotin $present }).Count -gt 0) {
            throw 'The lab does not run. Run: ./lab/Start-MiraLab.ps1 -Topology small'
        }
        # The ping sweep also sends to unassigned addresses. Only the blackhole route keeps those on this
        # machine, and a route to a part of the range, for example of a VPN, would win over it.
        [string[]] $routes = @(& ip route show root '198.18.0.0/15' | ForEach-Object -Process { $_.Trim() })
        if ($routes.Count -ne 1 -or $routes[0] -cnotmatch '\Ablackhole 198\.18\.0\.0/15( |\z)') {
            throw "The blackhole route must be the only route for 198.18.0.0/15, but found: $($routes -join ', '). Start the lab again."
        }
        [string[]] $subnets = @($expected.subnets.cidr)
        foreach ($subnet in $subnets) {
            if ($subnet -cnotmatch '\A198\.1[89]\.') { throw "$subnet is outside the lab range 198.18.0.0/15." }
        }

        # Checked before the scan: with another secret, the canary search below would find nothing.
        $scanSet = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $labFolder -ChildPath 'credentials.psd1'))['scan']
        $v3 = $scanSet['v3']
        $v2c = $scanSet['v2c']
        foreach ($secret in @($v3['AuthPassword'], $v3['PrivacyPassword'], $v2c['Community'])) {
            if (-not "$secret".StartsWith('MIRA-CANARY-', [System.StringComparison]::Ordinal)) {
                throw 'A credential in lab/credentials.psd1 does not start with MIRA-CANARY-.'
            }
        }
        [hashtable] $v3Parameters = @{
            Name            = $v3['Name']
            UserName        = $v3['UserName']
            AuthProtocol    = $v3['AuthProtocol']
            AuthPassword    = ConvertTo-MiraTestSecureString -Text $v3['AuthPassword']
            PrivacyProtocol = $v3['PrivacyProtocol']
            PrivacyPassword = ConvertTo-MiraTestSecureString -Text $v3['PrivacyPassword']
        }
        [pscustomobject[]] $credentials = @(
            New-MiraSnmpCredential @v3Parameters
            New-MiraSnmpCredential -Name $v2c['Name'] -Community (ConvertTo-MiraTestSecureString -Text $v2c['Community'])
        )

        # Not the time of this run, so a merge that reads the clock fails.
        $script:lastSeen = '2026-11-24T10:15:00.0000000Z'
        $script:run = @{}
        [hashtable] $scanParameters = @{
            Subnet         = $subnets
            SnmpCredential = $credentials
            Port           = [int]$manifest.port
            LastSeen       = $lastSeen
            Run            = $run
        }
        # Steps 0 to 5 of the scan pipeline (plan section 5.1), until Start-MiraScan runs them.
        $script:streams = @(InModuleScope $MiraModuleName -Parameters $scanParameters {
                param([string[]] $Subnet, [pscustomobject[]] $SnmpCredential, [int] $Port, [string] $LastSeen, [hashtable] $Run)
                # Without these the canary search would not see what -Verbose and -Debug show.
                $VerbosePreference = 'Continue'
                $DebugPreference = 'Continue'
                [hashtable] $config = Get-MiraConfiguration
                $config['Snmp']['Port'] = $Port
                [string] $scanId = New-MiraScanId
                [hashtable] $contextParameters = @{
                    ScanId         = $scanId
                    Config         = $config
                    LogQueue       = Open-MiraLog -ScanId $scanId -Level 'Debug'
                    SnmpCredential = $SnmpCredential
                    Scope          = Resolve-MiraScope -Subnet $Subnet -MaxAddressCount 65536
                }
                try {
                    [pscustomobject] $context = New-MiraScanContext @contextParameters
                    [object[]] $inScope = @(New-MiraTarget -Address @(Get-MiraScopeAddress -Scope $context.Scope) -Source 'Scope')
                    [object[]] $alive = @(Invoke-MiraIcmpProvider -Target $inScope -Context $context)
                    [object[]] $local = @(Invoke-MiraArpProvider -Target $inScope -Context $context)
                    # The first SNMP pass gets the addresses that answered ping or have a local ARP entry.
                    [string[]] $aliveAddresses = @($alive.PrimaryIp)
                    [string[]] $localAddresses = @($local | ForEach-Object -Process { $_.PrimaryIp } | Where-Object -FilterScript { $_ -cnotin $aliveAddresses } | Sort-Object -Unique)
                    [object[]] $known = @(
                        New-MiraTarget -Address $aliveAddresses -Source 'Icmp'
                        if ($localAddresses.Count -gt 0) { New-MiraTarget -Address $localAddresses -Source 'Arp' }
                    )
                    [object[]] $answers = @(Invoke-MiraSnmpProvider -Target $known -Context $context)
                    $Run['Partials'] = [object[]]@($alive + $local + $answers)
                    $Run['Devices'] = [object[]]@(Merge-MiraDevice -Partial $Run['Partials'] -LastSeen $LastSeen)
                } finally {
                    Close-MiraLog
                }
            } *>&1)
        $script:devices = $run['Devices']
        [string] $logPath = @(Get-ChildItem -LiteralPath $env:MIRA_HOME -Filter '*.jsonl' -File -Recurse)[0].FullName
        $script:logText = [System.IO.File]::ReadAllText($logPath)
        $script:entries = @($logText.Split("`n", [System.StringSplitOptions]::RemoveEmptyEntries) | ForEach-Object -Process { $_ | ConvertFrom-Json })

        function Get-TestExpectedId {
            # The primary id of a device in the oracle, by the order of plan section 5.4: the chassis id, which
            # is a MAC address on every lab device that has one, then the bridge address, which only a switch
            # that MIRA can read gives, then the lowest interface MAC address, or the one of the ARP entry.
            param([pscustomobject] $Oracle)
            $data = $null -eq $Oracle.snmp ? $null : $Oracle.snmp.data
            if ($null -ne $data -and $data.chassisId) { return "mac:$($data.chassisId)" }
            if ($null -ne $data -and $Oracle.kind -clike '*Switch') { return "basemac:$($Oracle.mac)" }
            [string[]] $macs = @($Oracle.macAddresses)
            [array]::Sort($macs, [System.StringComparer]::Ordinal)
            "mac:$($macs[0])"
        }

        # The devices of the oracle by Id, in the order that the merge must give.
        $script:oracles = [System.Collections.Generic.SortedDictionary[string, object]]::new([System.StringComparer]::Ordinal)
        foreach ($oracle in $expected.devices) { $oracles.Add((Get-TestExpectedId -Oracle $oracle), $oracle) }
    }

    It 'are exactly the expected devices, sorted by Id' {
        $oracles.Count | Should-Be $expected.counts.devices
        Assert-MiraTestSequence -Actual @($devices.Id) -Expected @($oracles.Keys)
    }

    It 'have exactly the expected MAC addresses, IP addresses and primary address' {
        # The first address in the oracle is also the lowest one on which the device answers.
        [string[]] $wanted = @(foreach ($id in $oracles.Keys) { "$id|$($oracles[$id].macAddresses)|$($oracles[$id].ipAddresses)|$($oracles[$id].ipAddresses[0])" })
        [string[]] $found = @(foreach ($device in $devices) { "$($device.Id)|$($device.MacAddresses)|$($device.IpAddresses)|$($device.PrimaryIp)" })

        Assert-MiraTestSequence -Actual $found -Expected $wanted
    }

    It 'join what ping, SNMP and the ARP table of the router know of a device' {
        [string[]] $wanted = @(foreach ($id in $oracles.Keys) {
                $oracle = $oracles[$id]
                [bool] $answered = $null -ne $oracle.snmp -and $oracle.snmp.eventCodes -cnotcontains 'SNMP_TIMEOUT'
                [bool] $isRead = $answered -and $null -ne $oracle.snmp.data
                [string[]] $sources = @(
                    if ($oracle.ping) { 'Icmp' }
                    # The ARP table of the router holds every other device, and an address of the router
                    # itself with a VRRP MAC address, which must not show in its MacAddresses.
                    'RouterArp'
                    if ($answered) { 'Snmp' }
                )
                [string] $name = $isRead ? $oracle.snmp.data.sysName : ''
                [string] $version = $isRead ? $oracle.snmp.version : ''
                [string] $errors = $answered ? "$($oracle.snmp.errors)" : ''
                "$id|$sources|$name|$($oracle.ping)|$isRead|$version|$errors"
            })
        [string[]] $found = @(foreach ($device in $devices) {
                $reachability = $device.Reachability
                "$($device.Id)|$($device.Sources)|$($device.Name)|$($reachability.Icmp)|$($reachability.Snmp)|$($reachability.SnmpVersion)|$($device.Errors)"
            })

        Assert-MiraTestSequence -Actual $found -Expected $wanted
    }

    It 'hold the router, which answers on two addresses, once and with every detail' {
        $router = @($expected.devices | Where-Object -Property kind -CEQ -Value 'Router')
        $router.Count | Should-Be 1
        $data = $router[0].snmp.data
        # The scan did find the router more than once, so the merge had something to join.
        @($run['Partials'] | Where-Object -FilterScript { 'Snmp' -cin $_.Sources -and $_.Name -ceq $data.sysName }).Count | Should-Be 2
        [object[]] $device = @($devices | Where-Object -Property Name -CEQ -Value $data.sysName)
        $device.Count | Should-Be 1

        $wanted = [ordered]@{
            SysObjectId  = $data.sysObjectId
            Description  = $data.sysDescr
            Location     = $data.location
            Contact      = $data.contact
            Uptime       = $data.uptimeSeconds
            Model        = $data.model
            SerialNumber = $data.serialNumber
            ChassisId    = $data.chassisId
            Role         = $data.role
            Capabilities = @($data.capabilities)
            Subnets      = @($data.subnets)
            Interfaces   = @($data.interfaces | ForEach-Object -Process {
                    "$($_.ifIndex)|$($_.name)|$($_.description)|$($_.alias)|$($_.type)|$($_.mac)|$($_.speedMbps)|$($_.adminStatus)|$($_.operStatus)"
                })
            Neighbors    = @($data.neighbors | ForEach-Object -Process { "$($_.localPort)|$($_.chassisId)|$($_.port)|$($_.sysName)|$($_.capabilities)" })
        }
        $found = [ordered]@{
            SysObjectId  = $device[0].SysObjectId
            Description  = $device[0].Description
            Location     = $device[0].Location
            Contact      = $device[0].Contact
            Uptime       = $device[0].UptimeSeconds
            Model        = $device[0].Model
            SerialNumber = $device[0].SerialNumber
            ChassisId    = $device[0].ChassisId
            Role         = $device[0].Role
            Capabilities = $device[0].Capabilities
            Subnets      = $device[0].Subnets
            Interfaces   = @($device[0].Interfaces | ForEach-Object -Process {
                    "$($_.IfIndex)|$($_.Name)|$($_.Description)|$($_.Alias)|$($_.Type)|$($_.MacAddress)|$($_.SpeedMbps)|$($_.AdminStatus)|$($_.OperStatus)"
                })
            Neighbors    = @($device[0].LldpNeighbors | ForEach-Object -Process { "$($_.LocalPortId)|$($_.ChassisId)|$($_.PortId)|$($_.SysName)|$($_.SysCapEnabled)" })
        }
        ConvertTo-Json -InputObject $found | Should-BeString (ConvertTo-Json -InputObject $wanted) -CaseSensitive
    }

    It 'all carry the given LastSeen' {
        Assert-MiraTestSequence -Actual @($devices.LastSeen | Sort-Object -Unique) -Expected @($lastSeen)
        @($devices | Where-Object -Property LastSeen -CEQ -Value $lastSeen).Count | Should-Be $expected.counts.devices
    }

    It 'give no warning about an identity, only those of the planned SNMP failures' {
        [string[]] $wanted = @(foreach ($oracle in $expected.devices) {
                if ($null -ne $oracle.snmp) {
                    foreach ($code in $oracle.snmp.errors) { "$($oracle.ipAddresses[0]) $code" }
                }
            }) | Sort-Object
        [string[]] $found = @($entries | Where-Object -Property level -CIn -Value 'Warning', 'Error' | ForEach-Object -Process { "$($_.target) $($_.event)" } | Sort-Object)

        $wanted.Count | Should-BeGreaterThan 0
        Assert-MiraTestSequence -Actual $found -Expected $wanted
    }

    It 'are the same bytes when the partial devices come in another order' {
        [object[]] $reversed = @($run['Partials'])
        [array]::Reverse($reversed)

        $again = InModuleScope $MiraModuleName -Parameters @{ Partial = $reversed; LastSeen = $lastSeen } {
            param([object[]] $Partial, [string] $LastSeen)
            Merge-MiraDevice -Partial $Partial -LastSeen $LastSeen
        }

        ConvertTo-Json -InputObject @($again) -Depth 6 | Should-BeString (ConvertTo-Json -InputObject @($devices) -Depth 6) -CaseSensitive
    }

    It 'leave no secret in the devices, the data root, the streams or $Error' {
        # Not empty, so that the search does not pass on nothing.
        $logText.Length | Should-BeGreaterThan 0
        foreach ($type in @([System.Management.Automation.VerboseRecord], [System.Management.Automation.DebugRecord], [System.Management.Automation.WarningRecord])) {
            @($streams | Where-Object -FilterScript { $_ -is $type }).Count | Should-BeGreaterThan 0
        }
        [string[]] $texts = @(
            ConvertTo-Json -InputObject @($devices) -Depth 6
            Get-ChildItem -LiteralPath $env:MIRA_HOME -File -Recurse -Force | ForEach-Object -Process { [System.IO.File]::ReadAllText($_.FullName) }
            # The width keeps Out-String from splitting a long value over two lines.
            $streams | Format-List -Property * -Force | Out-String -Width 100000
            foreach ($record in $global:Error.ToArray()) {
                $record | Format-List -Property * -Force | Out-String -Width 100000
                if ($record -is [System.Management.Automation.ErrorRecord]) {
                    $record.Exception | Format-List -Property * -Force | Out-String -Width 100000
                }
            }
        )

        foreach ($text in $texts) {
            $text.Contains('MIRA-CANARY', [System.StringComparison]::Ordinal) | Should-BeFalse
        }
    }
}
