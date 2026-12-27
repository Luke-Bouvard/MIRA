# Integration test of the providers against the generated lab (plan sections 5.6, 7.2 and 7.6). The ICMP
# provider finds every address that answers ping, and the SNMP provider reads every device as
# lab/out/expected.json says, with exactly the planned failures. The oracle uses no MIRA code.
#
# Linux only. Needs a running lab: ./lab/Start-MiraLab.ps1 -Topology small. It reads the lab in lab/out,
# whichever topology runs, and changes nothing in it. Sends ping and SNMP only to the subnets of the lab.
#
# Run it with ./build/build.ps1 -Task IntegrationTest, or alone:
#   Invoke-Pester -Path ./tests/Integration/Providers.Tests.ps1 -Output Detailed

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

Describe 'The providers against the running lab' -Skip:(-not $IsLinux) {
    BeforeAll {
        $labFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab'
        $manifestPath = Join-Path -Path $labFolder -ChildPath 'out/lab.manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            throw 'The lab was never started. Run: ./lab/Start-MiraLab.ps1 -Topology small'
        }
        $script:manifest = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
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

        # Checked before the first scan: with another secret, the canary search below would find nothing.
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
        $script:v3Credential = New-MiraSnmpCredential @v3Parameters
        $script:v2cCredential = New-MiraSnmpCredential -Name $v2c['Name'] -Community (ConvertTo-MiraTestSecureString -Text $v2c['Community'])

        # Everything that the canary search reads: the devices and the streams of every run.
        $script:allOutput = [System.Collections.Generic.List[object]]::new()

        function Invoke-TestLabProvider {
            # Runs one provider as a scan does, with a log of its own. Without Address it gets every
            # address of the lab subnets. Returns the devices, the log entries and the time taken.
            param(
                [ValidateSet('Icmp', 'Snmp')] [string] $Name,
                [string[]] $Address = @(),
                [pscustomobject[]] $SnmpCredential = @(),
                [hashtable] $Snmp = @{}
            )
            [string[]] $subnets = @($expected.subnets.cidr)
            foreach ($subnet in $subnets) {
                if ($subnet -cnotmatch '\A198\.1[89]\.') { throw "$subnet is outside the lab range 198.18.0.0/15." }
            }
            [hashtable] $arguments = @{
                Name           = $Name
                Address        = $Address
                SnmpCredential = $SnmpCredential
                Snmp           = $Snmp + @{ Port = [int]$manifest.port }
                Subnet         = $subnets
            }
            $run = @{}
            [object[]] $output = @(InModuleScope $MiraModuleName -Parameters ($arguments + @{ Run = $run }) {
                    param([string] $Name, [string[]] $Address, [pscustomobject[]] $SnmpCredential, [hashtable] $Snmp, [string[]] $Subnet, [hashtable] $Run)
                    # Without these the canary search would not see what -Verbose and -Debug show.
                    $VerbosePreference = 'Continue'
                    $DebugPreference = 'Continue'
                    [hashtable] $config = Get-MiraConfiguration
                    foreach ($key in $Snmp.Keys) { $config['Snmp'][$key] = $Snmp[$key] }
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
                        if ($Address.Count -eq 0) { $Address = @(Get-MiraScopeAddress -Scope $context.Scope) }
                        $targets = New-MiraTarget -Address $Address -Source 'Scope'
                        [System.Diagnostics.Stopwatch] $watch = [System.Diagnostics.Stopwatch]::StartNew()
                        & "Invoke-Mira${Name}Provider" -Target $targets -Context $context
                        $Run['ElapsedMs'] = $watch.ElapsedMilliseconds
                    } finally {
                        Close-MiraLog
                    }
                    $Run['ScanId'] = $scanId
                } *>&1)
            $allOutput.AddRange($output)
            [string] $logPath = @(Get-ChildItem -LiteralPath $env:MIRA_HOME -Filter "$($run['ScanId']).jsonl" -File -Recurse)[0].FullName
            [pscustomobject]@{
                Devices   = @($output | Where-Object -FilterScript { $_.PSTypeNames -ccontains 'Mira.Device' })
                Entries   = @([System.IO.File]::ReadAllLines($logPath) | ForEach-Object -Process { $_ | ConvertFrom-Json })
                ElapsedMs = $run['ElapsedMs']
            }
        }

        function Test-TestCanary {
            # True when a device, a stream record, an error or a text holds a lab secret. Of a record it
            # reads every property and the exception, not only the message. The width keeps Out-String from
            # splitting a long value over two lines.
            param([object[]] $InputObject)
            foreach ($item in $InputObject) {
                [string] $text = if ($item -is [string]) {
                    $item
                } elseif ($item.PSTypeNames -ccontains 'Mira.Device') {
                    ConvertTo-Json -InputObject $item -Depth 6
                } else {
                    $item | Format-List -Property * -Force | Out-String -Width 100000
                    if ($item -is [System.Management.Automation.ErrorRecord]) {
                        $item.Exception | Format-List -Property * -Force | Out-String -Width 100000
                    }
                }
                if ($text.Contains('MIRA-CANARY', [System.StringComparison]::Ordinal)) { return $true }
            }
            $false
        }

        function Get-TestLogTarget {
            # Which devices the log names with an event code of this level, as "address code", sorted.
            param([object[]] $Entry, [string] $Level)
            @($Entry | Where-Object -Property level -CEQ -Value $Level | ForEach-Object -Process { "$($_.target) $($_.event)" } | Sort-Object -Unique)
        }

        # The SNMP devices of the oracle, with the addresses that they answer on.
        $script:snmpDevices = @($expected.devices | Where-Object -FilterScript { $null -ne $_.snmp } | ForEach-Object -Process {
                [string] $deviceName = $_.name
                [pscustomobject]@{
                    Oracle    = $_
                    Addresses = [string[]]@($manifest.endpoints | Where-Object -Property device -CEQ -Value $deviceName | ForEach-Object -Process { $_.address })
                }
            })
        # The SNMPv2c credential comes first here, and MIRA must still try SNMPv3 first.
        $script:scan = Invoke-TestLabProvider -Name 'Snmp' -Address $manifest.addresses -SnmpCredential $v2cCredential, $v3Credential
        $script:answers = @($scan.Devices | Where-Object -FilterScript { 'Snmp' -cin $_.Sources })
    }

    It 'finds exactly the addresses that answer ping, in every subnet of the lab' {
        $run = Invoke-TestLabProvider -Name 'Icmp'

        $manifest.addresses.Count | Should-BeGreaterThan 0
        Assert-MiraTestSequence -Actual @($run.Devices.PrimaryIp | Sort-Object) -Expected @($manifest.addresses | Sort-Object)
        Assert-MiraTestSequence -Actual @(Get-TestLogTarget -Entry $run.Entries -Level 'Warning') -Expected @()
    }

    It 'reads every SNMP device in full, over the expected SNMP version' {
        [object[]] $readable = @($snmpDevices | Where-Object -FilterScript { $null -ne $_.Oracle.snmp.data })

        $readable.Count | Should-Be $expected.counts.snmpDevicesRead
        foreach ($item in $readable) {
            $data = $item.Oracle.snmp.data
            $wanted = [ordered]@{
                Name         = $data.sysName
                Version      = $item.Oracle.snmp.version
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
                IpAddresses  = @($item.Oracle.ipAddresses)
                MacAddresses = @($item.Oracle.macAddresses)
                Interfaces   = @($data.interfaces | ForEach-Object -Process {
                        "$($_.ifIndex)|$($_.name)|$($_.description)|$($_.alias)|$($_.type)|$($_.mac)|$($_.speedMbps)|$($_.adminStatus)|$($_.operStatus)"
                    })
                Neighbors    = @($data.neighbors | ForEach-Object -Process { "$($_.localPort)|$($_.chassisId)|$($_.port)|$($_.sysName)|$($_.capabilities)" })
            }

            # A device on several addresses is read in full on the first one.
            [object[]] $device = @($answers | Where-Object -Property PrimaryIp -CEQ -Value $item.Addresses[0])
            $device.Count | Should-Be 1 -Because "$($item.Oracle.name) answers on $($item.Addresses[0])"
            $found = [ordered]@{
                Name         = $device[0].Name
                Version      = $device[0].Reachability.SnmpVersion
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
                IpAddresses  = $device[0].IpAddresses
                MacAddresses = $device[0].MacAddresses
                Interfaces   = @($device[0].Interfaces | ForEach-Object -Process {
                        "$($_.IfIndex)|$($_.Name)|$($_.Description)|$($_.Alias)|$($_.Type)|$($_.MacAddress)|$($_.SpeedMbps)|$($_.AdminStatus)|$($_.OperStatus)"
                    })
                Neighbors    = @($device[0].LldpNeighbors | ForEach-Object -Process { "$($_.LocalPortId)|$($_.ChassisId)|$($_.PortId)|$($_.SysName)|$($_.SysCapEnabled)" })
            }
            ConvertTo-Json -InputObject $found | Should-BeString (ConvertTo-Json -InputObject $wanted) -CaseSensitive
        }
    }

    It 'gives a device exactly the expected event codes, and no other device any' {
        # A device that never answers is only logged. One that answered has the code in Errors too.
        [string[]] $wantedErrors = @(foreach ($item in $snmpDevices) {
                foreach ($code in $item.Oracle.snmp.errors) { "$($item.Addresses[0]) $code" }
            }) | Sort-Object
        [string[]] $foundErrors = @(foreach ($device in $scan.Devices) {
                foreach ($code in $device.Errors) { "$($device.PrimaryIp) $code" }
            }) | Sort-Object

        $wantedErrors.Count | Should-BeGreaterThan 0
        Assert-MiraTestSequence -Actual $foundErrors -Expected $wantedErrors
        Assert-MiraTestSequence -Actual @(Get-TestLogTarget -Entry $scan.Entries -Level 'Warning') -Expected $wantedErrors
        Assert-MiraTestSequence -Actual @(Get-TestLogTarget -Entry $scan.Entries -Level 'Error') -Expected @()
    }

    It 'returns only the refusal of a device that refused the credentials, and nothing for one that never answered' {
        [object[]] $unread = @($snmpDevices | Where-Object -FilterScript { $null -eq $_.Oracle.snmp.data })
        [string[]] $timeouts = Get-TestLogTarget -Entry $scan.Entries -Level 'Debug'

        # One of each kind, so that neither branch below goes untested.
        Assert-MiraTestSequence -Actual @($unread.Oracle.snmp.eventCodes | Sort-Object) -Expected @('SNMP_AUTH_FAILED', 'SNMP_TIMEOUT')
        foreach ($item in $unread) {
            [object[]] $device = @($answers | Where-Object -Property PrimaryIp -CIn -Value $item.Addresses)
            if ($item.Oracle.snmp.eventCodes -ccontains 'SNMP_TIMEOUT') {
                $device.Count | Should-Be 0
                "$($item.Addresses[0]) SNMP_TIMEOUT" -cin $timeouts | Should-BeTrue
            } else {
                $device.Count | Should-Be 1
                $device[0].Name | Should-BeNull
                $device[0].Reachability.Snmp | Should-BeFalse
                $device[0].Reachability.SnmpVersion | Should-BeNull
                Assert-MiraTestSequence -Actual $device[0].Interfaces -Expected @()
            }
        }
    }

    It 'returns a device for every address that answers, and reads a router on two addresses in full once' {
        [string[]] $wanted = @($snmpDevices | Where-Object -FilterScript { $_.Oracle.snmp.eventCodes -cnotcontains 'SNMP_TIMEOUT' } | ForEach-Object -Process { $_.Addresses } | Sort-Object)
        Assert-MiraTestSequence -Actual @($answers.PrimaryIp | Sort-Object) -Expected $wanted

        $router = @($snmpDevices | Where-Object -FilterScript { $_.Addresses.Count -gt 1 })
        $router.Count | Should-Be 1
        $first, $second = foreach ($address in $router[0].Addresses) { $answers | Where-Object -Property PrimaryIp -CEQ -Value $address }
        $first.Interfaces.Count | Should-BeGreaterThan 0
        Assert-MiraTestSequence -Actual $second.Interfaces -Expected @()
        Assert-MiraTestSequence -Actual $second.Aliases -Expected $first.Aliases
        $second.Reachability.SnmpVersion | Should-Be $router[0].Oracle.snmp.version
    }

    It 'takes every other device of the lab from the ARP table of the router' {
        [object[]] $neighbors = @($scan.Devices | Where-Object -FilterScript { 'RouterArp' -cin $_.Sources })
        [string[]] $found = @($neighbors | ForEach-Object -Process { "$($_.PrimaryIp) $($_.MacAddresses)" })

        [object[]] $others = @($expected.devices | Where-Object -Property kind -CNE -Value 'Router')
        $others.Count | Should-Be ($expected.counts.devices - 1)
        [string[]] $missing = @($others | ForEach-Object -Process { "$($_.ipAddresses[0]) $($_.mac)" } | Where-Object -FilterScript { $_ -cnotin $found })
        $missing -join ', ' | Should-Be ''
    }

    It 'stops the slow device at a low time budget, within the budget plus one request timeout' {
        $slow = @($snmpDevices | Where-Object -FilterScript { $_.Oracle.snmp.errors -ccontains 'SNMP_WALK_PARTIAL' })
        $slow.Count | Should-Be 1

        # The failed walk starts its last retry after about 4.75 s and ends at about 6.75 s, so a budget of
        # 3 s runs out while it runs. Only the credential that works: a refused one costs a probe first.
        $run = Invoke-TestLabProvider -Name 'Snmp' -Address $slow[0].Addresses -SnmpCredential $v2cCredential -Snmp @{ DeviceTimeBudgetSeconds = 3; TimeoutMs = 2000 }

        [object[]] $device = @($run.Devices)
        $device.Count | Should-Be 1
        $device[0].Name | Should-Be $slow[0].Oracle.snmp.data.sysName
        Assert-MiraTestSequence -Actual $device[0].Errors -Expected @('SNMP_DEVICE_BUDGET_EXCEEDED')
        Assert-MiraTestSequence -Actual @(Get-TestLogTarget -Entry $run.Entries -Level 'Warning') -Expected @("$($slow[0].Addresses[0]) SNMP_DEVICE_BUDGET_EXCEEDED")
        # 3 s, 2 s and a margin of 1 s, which is still below the end of the failed walk.
        $run.ElapsedMs | Should-BeGreaterThanOrEqual 3000
        $run.ElapsedMs | Should-BeLessThan 6000
    }

    It 'leaves no secret in the data root, the devices, the streams or $Error' {
        [System.IO.FileInfo[]] $files = @(Get-ChildItem -LiteralPath $env:MIRA_HOME -File -Recurse -Force)
        # The logs of the scan, the ping sweep and the slow device.
        $files.Count | Should-BeGreaterThanOrEqual 3
        # Every kind of output that a scan has, so that the search does not pass on an empty list.
        foreach ($type in @([System.Management.Automation.VerboseRecord], [System.Management.Automation.DebugRecord], [System.Management.Automation.WarningRecord])) {
            @($allOutput | Where-Object -FilterScript { $_ -is $type }).Count | Should-BeGreaterThan 0
        }

        Test-TestCanary -InputObject @($files | ForEach-Object -Process { $_.FullName; [System.IO.File]::ReadAllText($_.FullName) }) | Should-BeFalse
        Test-TestCanary -InputObject $allOutput.ToArray() | Should-BeFalse
        Test-TestCanary -InputObject $global:Error.ToArray() | Should-BeFalse
    }

    It 'would find a secret in <Name>' -ForEach @(
        @{ Name = 'a long error message'; Kind = 'Error' }
        @{ Name = 'a verbose message'; Kind = 'Verbose' }
        @{ Name = 'a device'; Kind = 'Device' }
    ) {
        # One long word, which Out-String would split at the width of the terminal.
        [string] $planted = ('x' * 115) + 'MIRA-CANARY-planted'
        $item = switch ($Kind) {
            'Error' { [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new($planted), 'Planted', 'NotSpecified', $null) }
            'Verbose' { [System.Management.Automation.VerboseRecord]::new($planted) }
            'Device' { InModuleScope $MiraModuleName -Parameters @{ Text = $planted } { param([string] $Text) New-MiraDevice -Alias 'ip:198.18.1.1' -Source 'Snmp' -Contact $Text } }
        }

        Test-TestCanary -InputObject $item | Should-BeTrue
    }
}
