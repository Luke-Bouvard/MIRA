# Unit tests of the local ARP provider (plan sections 5.1 and 5.6). Get-MiraLocalNeighborRaw is
# mocked with the fixtures of tests/Fixtures/arp, so no test reads the table of this machine (plan
# section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:fixtureFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'tests/Fixtures/arp'

    # The result of Get-MiraLocalNeighborRaw for a fixture of tests/Fixtures/arp.
    function Get-TestNeighborRaw {
        param([string] $Platform = 'Linux')
        [hashtable] $files = @{ Windows = 'windows-get-netneighbor.json'; Linux = 'linux-ip-neigh.json'; MacOS = 'macos-arp-an.txt' }
        [string] $text = Get-Content -LiteralPath (Join-Path -Path $script:fixtureFolder -ChildPath $files[$Platform]) -Raw
        [object] $output = if ($Platform -eq 'Windows') { , @(ConvertFrom-Json -InputObject $text) } else { $text }
        [pscustomobject]@{ Platform = $Platform; Command = 'fake'; ExitCode = 0; Output = $output }
    }

    # Runs the provider with the given targets, scope and table, with Write-MiraLog and
    # Get-MiraLocalNeighborRaw mocked. Raw is the result of the mock; Throw makes it throw instead.
    # Returns the devices and the log calls.
    function Invoke-TestArpProvider {
        param(
            [string[]] $Address = @('198.18.10.1', '198.18.10.2', '198.18.10.3', '198.18.10.4', '198.18.10.5', '198.18.10.6'),
            [string] $Subnet = '198.18.10.0/29',
            [object] $Raw = (Get-TestNeighborRaw),
            [string] $Throw,
            [object] $Enabled = $true,
            [switch] $NoScope
        )
        [hashtable] $parameters = @{ Address = $Address; Subnet = $Subnet; Raw = $Raw; Throw = $Throw; Enabled = $Enabled; NoScope = [bool]$NoScope }
        InModuleScope $MiraModuleName -Parameters $parameters {
            param([string[]] $Address, [string] $Subnet, [object] $Raw, [string] $Throw, [object] $Enabled, [bool] $NoScope)

            $script:TestLog = [System.Collections.Generic.List[hashtable]]::new()
            $script:TestRaw = $Raw
            $script:TestThrow = $Throw
            Mock Write-MiraLog { $script:TestLog.Add([hashtable]$PesterBoundParameters) }
            Mock Get-MiraLocalNeighborRaw {
                if ($script:TestThrow) {
                    throw $script:TestThrow
                }
                $script:TestRaw
            }
            Mock Invoke-MiraWorker { throw 'The ARP provider must not run a worker.' }

            $config = Get-MiraConfiguration
            $config['Arp']['Enabled'] = $Enabled
            $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config $config -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
            if (-not $NoScope) {
                $context.Scope = Resolve-MiraScope -Subnet $Subnet -MaxAddressCount 256
            }
            [object[]] $targets = @(if ($Address.Count -gt 0) { New-MiraTarget -Address $Address -Source 'Scope' })

            [object[]] $devices = @(Invoke-MiraArpProvider -Target $targets -Context $context)
            [pscustomobject]@{
                Devices = $devices
                Log     = $script:TestLog.ToArray()
            }
        }
    }

    # The log calls of one event code.
    function Get-TestLogCall {
        param([object[]] $Log, [string] $EventCode)
        , @($Log | Where-Object -FilterScript { $_['EventCode'] -eq $EventCode })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Invoke-MiraArpProvider' {
    It 'is registered as the discovery provider after ICMP' {
        $providers = @(InModuleScope $MiraModuleName { Get-MiraProvider })

        $providers[1].Name | Should-Be 'Arp'
        $providers[1].Phase | Should-Be 'Discovery'
        $providers[1].Command | Should-Be 'Invoke-MiraArpProvider'
        $providers[1].Order -gt $providers[0].Order | Should-BeTrue
    }

    It 'returns one Arp device per target in scope that has an entry, from the <Platform> table' -ForEach @(
        @{ Platform = 'Windows' }
        @{ Platform = 'Linux' }
        @{ Platform = 'MacOS' }
    ) {
        $run = Invoke-TestArpProvider -Raw (Get-TestNeighborRaw -Platform $Platform)

        [string[]] $summary = @(foreach ($device in $run.Devices) { '{0}|{1}' -f $device.PrimaryIp, ($device.Aliases -join ',') })
        Assert-MiraTestSequence -Actual $summary -Expected @(
            '198.18.10.1|mac:00005e005301,ip:198.18.10.1'
            '198.18.10.2|mac:00005e005302,ip:198.18.10.2'
            '198.18.10.3|mac:00005e005303,ip:198.18.10.3'
            '198.18.10.4|mac:00005e005304,ip:198.18.10.4'
        )
    }

    It 'gives the shared address of a <Name> group only its ip alias, and no error' -ForEach @(
        @{ Name = 'VRRP for IPv4'; Mac = '00:00:5e:00:01:0a' }
        @{ Name = 'VRRP for IPv6'; Mac = '00:00:5e:00:02:0a' }
        @{ Name = 'HSRP'; Mac = '00:00:0c:07:ac:01' }
        @{ Name = 'HSRP version 2'; Mac = '00:00:0c:9f:f1:23' }
        @{ Name = 'GLBP'; Mac = '00:07:b4:00:01:02' }
    ) {
        [string] $json = '[{"dst":"198.18.10.1","dev":"eth0","lladdr":"' + $Mac + '","state":["REACHABLE"]}]'
        $raw = [pscustomobject]@{ Platform = 'Linux'; Command = 'fake'; ExitCode = 0; Output = $json }

        $run = Invoke-TestArpProvider -Raw $raw

        @($run.Devices).Count | Should-Be 1
        Assert-MiraTestSequence -Actual @($run.Devices[0].Aliases) -Expected @('ip:198.18.10.1')
        Assert-MiraTestSequence -Actual @($run.Devices[0].MacAddresses) -Expected @()
        Assert-MiraTestSequence -Actual @($run.Devices[0].Errors) -Expected @()
        Assert-MiraTestSequence -Actual @($run.Log | ForEach-Object -Process { $_['EventCode'] }) -Expected @('ARP_STARTED', 'ARP_COMPLETED')
    }

    It 'fills the addresses and the source of each device, and no reachability' {
        $run = Invoke-TestArpProvider -Address '198.18.10.1'

        $device = $run.Devices[0]
        $device.PSObject.TypeNames[0] | Should-Be 'Mira.Device'
        Assert-MiraTestSequence -Actual @($device.IpAddresses) -Expected @('198.18.10.1')
        Assert-MiraTestSequence -Actual @($device.MacAddresses) -Expected @('00005e005301')
        Assert-MiraTestSequence -Actual @($device.Sources) -Expected @('Arp')
        Assert-MiraTestSequence -Actual @($device.Errors) -Expected @()
        $device.Reachability.Icmp | Should-BeFalse
        $device.Reachability.Snmp | Should-BeFalse
        $device.LastSeen | Should-BeNull
    }

    It 'drops entries outside the scope and entries of addresses that are not targets' {
        # 198.18.10.7 is the broadcast address of the /29, 198.18.20.5 is in another subnet, and
        # 198.18.10.2 is in scope but not a target.
        $run = Invoke-TestArpProvider -Address '198.18.10.1', '198.18.10.7', '198.18.20.5'

        Assert-MiraTestSequence -Actual @($run.Devices | ForEach-Object -Process { $_.PrimaryIp }) -Expected @('198.18.10.1')
    }

    It 'keeps an entry whose link-layer address is not a MAC, with only its ip alias and ARP_READ_FAILED in Errors' {
        $run = Invoke-TestArpProvider -Address '198.18.11.9' -Subnet '198.18.11.0/24'

        @($run.Devices).Count | Should-Be 1
        Assert-MiraTestSequence -Actual @($run.Devices[0].Aliases) -Expected @('ip:198.18.11.9')
        Assert-MiraTestSequence -Actual @($run.Devices[0].MacAddresses) -Expected @()
        Assert-MiraTestSequence -Actual @($run.Devices[0].Errors) -Expected @('ARP_READ_FAILED')
        $entries = Get-TestLogCall -Log $run.Log -EventCode 'ARP_READ_FAILED'
        @($entries).Count | Should-Be 1
        $entries[0]['Case'] | Should-Be 'Entry'
        $entries[0]['Level'] | Should-Be 'Debug'
        $entries[0]['Target'] | Should-Be '198.18.11.9'
        $entries[0]['Provider'] | Should-Be 'Arp'
        ($entries[0]['ArgumentList'] -join '|') | Should-Be '198.18.11.9|198.51.100.1'
    }

    It 'shows control and format characters of a link-layer address as \uXXXX in the debug stream' {
        # The table text comes from other hosts on the link, so it must not drive the terminal.
        [string] $json = '[{"dst":"198.18.10.3","dev":"eth0","lladdr":"\u001b[2J\u202e","state":["PERMANENT"]}]'
        $raw = [pscustomobject]@{ Platform = 'Linux'; Command = 'fake'; ExitCode = 0; Output = $json }

        [object[]] $records = @(InModuleScope $MiraModuleName -Parameters @{ Raw = $raw } {
                param([object] $Raw)
                $script:TestRaw = $Raw
                Mock Get-MiraLocalNeighborRaw { $script:TestRaw }
                $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
                $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256
                $DebugPreference = 'Continue'
                Invoke-MiraArpProvider -Target @(New-MiraTarget -Address '198.18.10.3' -Source 'Scope') -Context $context -Debug 5>&1 4>$null
            })

        [string[]] $messages = @($records | Where-Object -FilterScript { $_ -is [System.Management.Automation.DebugRecord] } | ForEach-Object -Process { $_.Message })
        [string] $entry = @($messages | Where-Object -FilterScript { $_ -like '*198.18.10.3*' })[0]
        $entry | Should-BeLikeString '*\u001B`[2J\u202E*'
        $entry -match '[\p{Cc}\p{Cf}]' | Should-BeFalse
    }

    It 'builds the messages of its warnings and debug entries with the real Write-MiraLog' {
        # The other tests mock Write-MiraLog: this one checks the texts and their arguments.
        [object[]] $records = @(InModuleScope $MiraModuleName {
                $script:TestRaw = [pscustomobject]@{ Platform = 'Linux'; Command = '/usr/sbin/ip'; ExitCode = 255; Output = '' }
                Mock Get-MiraLocalNeighborRaw { $script:TestRaw }
                $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
                $context.Scope = Resolve-MiraScope -Subnet '198.18.11.0/24' -MaxAddressCount 256
                [object[]] $targets = @(New-MiraTarget -Address '198.18.11.9' -Source 'Scope')
                $DebugPreference = 'Continue'
                Invoke-MiraArpProvider -Target $targets -Context $context -Debug -Verbose 3>&1 4>&1 5>&1
                $script:TestRaw = [pscustomobject]@{ Platform = 'Linux'; Command = 'fake'; ExitCode = 0; Output = '[{"dst":"198.18.11.9","lladdr":"198.51.100.1","state":["PERMANENT"]}]' }
                Invoke-MiraArpProvider -Target $targets -Context $context -Debug -Verbose 3>&1 4>&1 5>&1
            })

        [string[]] $warnings = @($records | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] } | ForEach-Object -Process { $_.Message })
        [string[]] $debug = @($records | Where-Object -FilterScript { $_ -is [System.Management.Automation.DebugRecord] } | ForEach-Object -Process { $_.Message })
        [string[]] $verbose = @($records | Where-Object -FilterScript { $_ -is [System.Management.Automation.VerboseRecord] } | ForEach-Object -Process { $_.Message })
        @($warnings | Where-Object -FilterScript { $_ -like "*'/usr/sbin/ip' ended with exit code 255.*" }).Count | Should-Be 1
        @($debug | Where-Object -FilterScript { $_ -like '*The ARP entry of 198.18.11.9 has a link-layer address that is not a MAC address: 198.51.100.1*' }).Count | Should-Be 1
        @($verbose | Where-Object -FilterScript { $_ -like '*Reading the local ARP table for 1 addresses in scope.*' }).Count | Should-Be 2
        @($verbose | Where-Object -FilterScript { $_ -like '*Local ARP table read: 1 of 1 addresses in scope have an entry.*' }).Count | Should-Be 1
    }

    It 'lets a MIRA bug in parsing end the step, instead of a warning about the table' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Mock Write-MiraLog
                Mock Get-MiraLocalNeighborRaw { [pscustomobject]@{ Platform = 'Linux'; Command = 'fake'; ExitCode = 0; Output = '[]' } }
                Mock ConvertFrom-MiraLocalNeighbor { throw [System.Diagnostics.UnreachableException]::new('parser bug') }
                $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
                $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256
                Invoke-MiraArpProvider -Target @(New-MiraTarget -Address '198.18.10.1' -Source 'Scope') -Context $context
            }
        }

        $thrown | Should-BeLikeString '*parser bug*'
    }

    It 'gives one device per address and MAC address: a repeated entry once, two MAC addresses twice' {
        [string] $json = @(
            '[{"dst":"198.18.10.1","dev":"eth0","lladdr":"00:00:5e:00:53:01","state":["REACHABLE"]},'
            '{"dst":"198.18.10.1","dev":"eth1","lladdr":"00:00:5e:00:53:01","state":["STALE"]},'
            '{"dst":"198.18.10.2","dev":"eth0","lladdr":"00:00:5e:00:53:02","state":["STALE"]},'
            '{"dst":"198.18.10.2","dev":"eth1","lladdr":"00:00:5e:00:53:22","state":["STALE"]}]'
        ) -join ''
        $raw = [pscustomobject]@{ Platform = 'Linux'; Command = 'fake'; ExitCode = 0; Output = $json }

        $run = Invoke-TestArpProvider -Raw $raw

        [string[]] $summary = @(foreach ($device in $run.Devices) { $device.Aliases -join ',' })
        Assert-MiraTestSequence -Actual $summary -Expected @(
            'mac:00005e005301,ip:198.18.10.1'
            'mac:00005e005302,ip:198.18.10.2'
            'mac:00005e005322,ip:198.18.10.2'
        )
        $completed = Get-TestLogCall -Log $run.Log -EventCode 'ARP_COMPLETED'
        ($completed[0]['ArgumentList'] -join '|') | Should-Be '2|6'
    }

    It 'logs ARP_STARTED with the number of targets, and ARP_COMPLETED with the addresses found and the duration' {
        $run = Invoke-TestArpProvider

        $started = Get-TestLogCall -Log $run.Log -EventCode 'ARP_STARTED'
        $completed = Get-TestLogCall -Log $run.Log -EventCode 'ARP_COMPLETED'
        @($started).Count | Should-Be 1
        ($started[0]['ArgumentList'] -join '|') | Should-Be '6'
        $started[0]['Provider'] | Should-Be 'Arp'
        @($completed).Count | Should-Be 1
        ($completed[0]['ArgumentList'] -join '|') | Should-Be '4|6'
        $completed[0]['Provider'] | Should-Be 'Arp'
        $completed[0].ContainsKey('DurationMs') | Should-BeTrue
        @($run.Log).Count | Should-Be 2
    }

    It 'warns with ARP_UNSUPPORTED_PLATFORM and the operating system, returns nothing and goes on' {
        $raw = [pscustomobject]@{ Platform = 'Unsupported'; Command = $null; ExitCode = $null; Output = $null }

        $run = Invoke-TestArpProvider -Raw $raw

        @($run.Devices).Count | Should-Be 0
        $warnings = Get-TestLogCall -Log $run.Log -EventCode 'ARP_UNSUPPORTED_PLATFORM'
        @($warnings).Count | Should-Be 1
        ($warnings[0]['ArgumentList'] -join '|') | Should-Be ([System.Runtime.InteropServices.RuntimeInformation]::OSDescription)
        $warnings[0]['Provider'] | Should-Be 'Arp'
        ($(Get-TestLogCall -Log $run.Log -EventCode 'ARP_COMPLETED')[0]['ArgumentList'] -join '|') | Should-Be '0|6'
    }

    It 'logs ARP_UNSUPPORTED_PLATFORM as a warning by default' {
        InModuleScope $MiraModuleName { $script:MiraEventCatalog['ARP_UNSUPPORTED_PLATFORM'] } | Should-Be 'Warning'
    }

    It 'warns with ARP_READ_FAILED and the error when the table cannot be read, and goes on' {
        $run = Invoke-TestArpProvider -Throw 'no ip program'

        @($run.Devices).Count | Should-Be 0
        $warnings = Get-TestLogCall -Log $run.Log -EventCode 'ARP_READ_FAILED'
        @($warnings).Count | Should-Be 1
        $warnings[0].ContainsKey('Case') | Should-BeFalse
        $warnings[0].ContainsKey('Level') | Should-BeFalse
        ($warnings[0]['ArgumentList'] -join '|') | Should-Be 'no ip program'
        @(Get-TestLogCall -Log $run.Log -EventCode 'ARP_COMPLETED').Count | Should-Be 1
    }

    It 'warns with ARP_READ_FAILED also for an error without a message, and does not throw' {
        $run = InModuleScope $MiraModuleName {
            $script:TestLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:TestLog.Add([hashtable]$PesterBoundParameters) }
            Mock Get-MiraLocalNeighborRaw { throw [System.InvalidOperationException]::new('') }
            $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
            $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256
            [object[]] $devices = @(Invoke-MiraArpProvider -Target @(New-MiraTarget -Address '198.18.10.1' -Source 'Scope') -Context $context)
            [pscustomobject]@{ Devices = $devices; Log = $script:TestLog.ToArray() }
        }

        @($run.Devices).Count | Should-Be 0
        @(Get-TestLogCall -Log $run.Log -EventCode 'ARP_READ_FAILED').Count | Should-Be 1
    }

    It 'warns with ARP_READ_FAILED when the output cannot be parsed' {
        $raw = [pscustomobject]@{ Platform = 'Linux'; Command = '/usr/sbin/ip'; ExitCode = 0; Output = 'Object "neigh" is unknown' }

        $run = Invoke-TestArpProvider -Raw $raw

        @($run.Devices).Count | Should-Be 0
        $warnings = Get-TestLogCall -Log $run.Log -EventCode 'ARP_READ_FAILED'
        @($warnings).Count | Should-Be 1
        $warnings[0].ContainsKey('Case') | Should-BeFalse
    }

    It 'warns with ARP_READ_FAILED, case ExitCode, when the command ends with an error' {
        $raw = [pscustomobject]@{ Platform = 'Linux'; Command = '/usr/sbin/ip'; ExitCode = 255; Output = '' }

        $run = Invoke-TestArpProvider -Raw $raw

        @($run.Devices).Count | Should-Be 0
        $warnings = Get-TestLogCall -Log $run.Log -EventCode 'ARP_READ_FAILED'
        @($warnings).Count | Should-Be 1
        $warnings[0]['Case'] | Should-Be 'ExitCode'
        ($warnings[0]['ArgumentList'] -join '|') | Should-Be '/usr/sbin/ip|255'
    }

    It 'reads nothing, returns nothing and logs nothing when Arp.Enabled is off' {
        $run = Invoke-TestArpProvider -Enabled $false

        @($run.Devices).Count | Should-Be 0
        @($run.Log).Count | Should-Be 0
        InModuleScope $MiraModuleName { Should -Invoke Get-MiraLocalNeighborRaw -Times 0 -Exactly }
    }

    It 'reads nothing when no target is in scope, and logs the empty run' {
        $run = Invoke-TestArpProvider -Address '10.0.0.1'

        @($run.Devices).Count | Should-Be 0
        InModuleScope $MiraModuleName { Should -Invoke Get-MiraLocalNeighborRaw -Times 0 -Exactly }
        ($(Get-TestLogCall -Log $run.Log -EventCode 'ARP_STARTED')[0]['ArgumentList'] -join '|') | Should-Be '0'
        ($(Get-TestLogCall -Log $run.Log -EventCode 'ARP_COMPLETED')[0]['ArgumentList'] -join '|') | Should-Be '0|0'
    }

    It 'treats every address as out of scope when the context has no scope' {
        $run = Invoke-TestArpProvider -NoScope

        @($run.Devices).Count | Should-Be 0
        InModuleScope $MiraModuleName { Should -Invoke Get-MiraLocalNeighborRaw -Times 0 -Exactly }
    }

    It 'takes no targets' {
        $run = Invoke-TestArpProvider -Address @()

        @($run.Devices).Count | Should-Be 0
    }
}
