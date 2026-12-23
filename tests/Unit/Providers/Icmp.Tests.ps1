# Unit tests of the ICMP provider (plan section 5.6). Invoke-MiraWorker is mocked, so no test sends
# a ping (plan section 7.3). The workers themselves are checked against the lab in P4.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Runs the provider with a scope of 198.18.10.0/29 (198.18.10.1 to 198.18.10.6) and the given
    # ICMP settings. The fake worker answers for every even last byte with that byte as round trip
    # time, and fails with an error for the addresses in Failing. Returns the devices, the worker
    # calls and the context.
    function Invoke-TestIcmpProvider {
        param(
            [string[]] $Address = @('198.18.10.1', '198.18.10.2', '198.18.10.3', '198.18.10.4'),
            [hashtable] $Icmp = @{},
            [bool] $Parallel = $true,
            [string[]] $Failing = @(),
            [switch] $NoScope
        )
        [hashtable] $parameters = @{ Address = $Address; Icmp = $Icmp; Parallel = $Parallel; Failing = $Failing; NoScope = [bool]$NoScope }
        InModuleScope $MiraModuleName -Parameters $parameters {
            param([string[]] $Address, [hashtable] $Icmp, [bool] $Parallel, [string[]] $Failing, [bool] $NoScope)

            $script:TestCalls = [System.Collections.Generic.List[hashtable]]::new()
            $script:TestFailing = $Failing
            Mock Invoke-MiraWorker {
                $script:TestCalls.Add(@{ Name = $Name; InputObject = @($InputObject); ThrottleLimit = $ThrottleLimit; Parallel = [bool]$Parallel; Activity = $Activity })
                foreach ($item in $InputObject) {
                    [int] $lastByte = [int]$item.Address.Split('.')[3]
                    if ($item.Address -in $script:TestFailing) {
                        [pscustomobject]@{ Address = $item.Address; Alive = $false; RoundTripMs = $null; Error = "no ping for $($item.Address)" }
                        continue
                    }
                    [bool] $alive = $lastByte % 2 -eq 0
                    [pscustomobject]@{ Address = $item.Address; Alive = $alive; RoundTripMs = $alive ? $lastByte : $null; Error = $null }
                }
            }

            $config = Get-MiraConfiguration
            foreach ($key in $Icmp.Keys) {
                $config['Icmp'][$key] = $Icmp[$key]
            }
            $config['Parallel'] = $Parallel
            $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
            $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config $config -LogQueue $queue
            if (-not $NoScope) {
                $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256
            }
            [object[]] $targets = @(if ($Address.Count -gt 0) { New-MiraTarget -Address $Address -Source 'Scope' })

            [object[]] $devices = @(Invoke-MiraIcmpProvider -Target $targets -Context $context)
            [pscustomobject]@{
                Devices = $devices
                Calls   = $script:TestCalls.ToArray()
                Context = $context
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Invoke-MiraIcmpProvider' {
    It 'is registered as the first discovery provider' {
        $provider = InModuleScope $MiraModuleName { @(Get-MiraProvider)[0] }

        $provider.Name | Should-Be 'Icmp'
        $provider.Phase | Should-Be 'Discovery'
        $provider.Command | Should-Be 'Invoke-MiraIcmpProvider'
    }

    It 'runs the <Worker> worker for Icmp.Method <Method>' -ForEach @(
        @{ Method = 'PingAsync'; Worker = 'IcmpPingAsync' }
        @{ Method = 'Ping'; Worker = 'IcmpPing' }
        @{ Method = 'TestConnection'; Worker = 'IcmpTestConnection' }
    ) {
        $run = Invoke-TestIcmpProvider -Icmp @{ Method = $Method }

        @($run.Calls).Count | Should-Be 1
        $run.Calls[0].Name | Should-Be $Worker
    }

    It 'passes the throttle limit, the timeout, the log queue and the Parallel setting <Parallel>' -ForEach @(
        @{ Parallel = $true }
        @{ Parallel = $false }
    ) {
        $run = Invoke-TestIcmpProvider -Icmp @{ ThrottleLimit = 9; TimeoutMs = 450 } -Parallel $Parallel

        $run.Calls[0].ThrottleLimit | Should-Be 9
        $run.Calls[0].Parallel | Should-Be $Parallel
        foreach ($item in $run.Calls[0].InputObject) {
            $item.TimeoutMs | Should-Be 450
            [object]::ReferenceEquals($item.LogQueue, $run.Context.LogQueue) | Should-BeTrue
        }
    }

    It 'gives the progress an activity of its own' {
        $run = Invoke-TestIcmpProvider
        $expected = InModuleScope $MiraModuleName { Get-MiraString -Key 'TEXT_PROGRESS_ICMP' }

        $run.Calls[0].Activity | Should-Be $expected
    }

    It 'rounds the timeout up to whole seconds for TestConnection: <TimeoutMs> ms is <Seconds> s' -ForEach @(
        @{ TimeoutMs = 100; Seconds = 1 }
        @{ TimeoutMs = 1000; Seconds = 1 }
        @{ TimeoutMs = 1001; Seconds = 2 }
        @{ TimeoutMs = 2500; Seconds = 3 }
        @{ TimeoutMs = 60000; Seconds = 60 }
    ) {
        $run = Invoke-TestIcmpProvider -Icmp @{ Method = 'TestConnection'; TimeoutMs = $TimeoutMs }

        foreach ($item in $run.Calls[0].InputObject) {
            $item.TimeoutSeconds | Should-Be $Seconds
            $item.TimeoutMs | Should-Be $TimeoutMs
        }
    }

    It 'hands every address in scope to the worker once, in the order of the targets' {
        $run = Invoke-TestIcmpProvider -Address '198.18.10.4', '198.18.10.1', '198.18.10.4', '198.18.10.6', '198.18.10.1'

        Assert-MiraTestSequence -Actual @($run.Calls[0].InputObject | ForEach-Object -Process { $_.Address }) -Expected @('198.18.10.4', '198.18.10.1', '198.18.10.6')
    }

    It 'never hands an address outside the scope to the worker' {
        $run = Invoke-TestIcmpProvider -Address '198.18.10.0', '198.18.10.2', '198.18.10.7', '198.18.20.5', '10.0.0.1'

        Assert-MiraTestSequence -Actual @($run.Calls[0].InputObject | ForEach-Object -Process { $_.Address }) -Expected @('198.18.10.2')
    }

    It 'checks and pings the same address, also when a target gives another address on a second read' {
        $output = InModuleScope $MiraModuleName {
            $script:TestCalls = [System.Collections.Generic.List[hashtable]]::new()
            Mock Invoke-MiraWorker { $script:TestCalls.Add(@{ InputObject = @($InputObject) }) }
            $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
            $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256
            $target = [pscustomobject]@{ PSTypeName = 'Mira.Target'; Source = 'Scope'; Reads = 0 }
            $target | Add-Member -MemberType ScriptProperty -Name 'Address' -Value {
                $this.Reads++
                if ($this.Reads -eq 1) { '198.18.10.2' } else { '10.0.0.1' }
            }

            $null = Invoke-MiraIcmpProvider -Target $target -Context $context
            $script:TestCalls.ToArray()
        }
        # @() keeps the one call an array: the pipeline unrolls a single hashtable.
        $calls = @($output)

        Assert-MiraTestSequence -Actual @($calls[0].InputObject | ForEach-Object -Process { $_.Address }) -Expected @('198.18.10.2')
    }

    It 'puts only the address, the timeouts and the log queue in a work item, never the context or a credential' {
        $run = Invoke-TestIcmpProvider -Address '198.18.10.2'

        Assert-MiraTestSequence -Actual @($run.Calls[0].InputObject[0].Keys | Sort-Object) -Expected @('Address', 'LogQueue', 'TimeoutMs', 'TimeoutSeconds')
    }

    It 'contacts nothing and returns nothing when the context has no scope yet' {
        $run = Invoke-TestIcmpProvider -NoScope

        @($run.Calls).Count | Should-Be 0
        @($run.Devices).Count | Should-Be 0
    }

    It 'contacts nothing and returns nothing without targets' {
        $run = Invoke-TestIcmpProvider -Address @()

        @($run.Calls).Count | Should-Be 0
        @($run.Devices).Count | Should-Be 0
    }

    It 'returns one partial device per address that answered, and none for the others' {
        $run = Invoke-TestIcmpProvider -Address '198.18.10.1', '198.18.10.2', '198.18.10.3', '198.18.10.4'

        Assert-MiraTestSequence -Actual @($run.Devices | ForEach-Object -Process { $_.PrimaryIp }) -Expected @('198.18.10.2', '198.18.10.4')
    }

    It 'fills the device of an address that answered with its address and round trip time' {
        $run = Invoke-TestIcmpProvider -Address '198.18.10.4'
        $device = $run.Devices[0]

        $device.PSObject.TypeNames[0] | Should-Be 'Mira.Device'
        Assert-MiraTestSequence -Actual $device.Aliases -Expected @('ip:198.18.10.4')
        Assert-MiraTestSequence -Actual $device.Sources -Expected @('Icmp')
        Assert-MiraTestSequence -Actual $device.IpAddresses -Expected @('198.18.10.4')
        $device.PrimaryIp | Should-Be '198.18.10.4'
        $device.DisplayName | Should-Be '198.18.10.4'
        $device.Reachability.Icmp | Should-BeTrue
        $device.Reachability.Snmp | Should-BeFalse
        $device.Reachability.RoundTripMs | Should-Be 4
        Assert-MiraTestSequence -Actual $device.Errors -Expected @()
    }

    It 'returns nothing when no address answered' {
        $run = Invoke-TestIcmpProvider -Address '198.18.10.1', '198.18.10.3'

        @($run.Calls).Count | Should-Be 1
        @($run.Devices).Count | Should-Be 0
    }

    It 'logs ICMP_STARTED with the addresses and the settings, and ICMP_COMPLETED with the answers and the duration' {
        InModuleScope $MiraModuleName {
            Mock Write-MiraLog
            Mock Invoke-MiraWorker {
                [pscustomobject]@{ Address = '198.18.10.2'; Alive = $true; RoundTripMs = 1; Error = $null }
                [pscustomobject]@{ Address = '198.18.10.3'; Alive = $false; RoundTripMs = $null; Error = $null }
            }
            $config = Get-MiraConfiguration
            $config['Icmp']['ThrottleLimit'] = 9
            $config['Icmp']['TimeoutMs'] = 450
            $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config $config -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
            $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256

            $null = Invoke-MiraIcmpProvider -Target @(New-MiraTarget -Address '198.18.10.2', '198.18.10.3', '10.0.0.1' -Source 'Scope') -Context $context

            $startedFilter = {
                $EventCode -eq 'ICMP_STARTED' -and $Provider -eq 'Icmp' -and
                ($ArgumentList -join '|') -eq '2|PingAsync|9|450'
            }
            $completedFilter = {
                $EventCode -eq 'ICMP_COMPLETED' -and $Provider -eq 'Icmp' -and
                ($ArgumentList -join '|') -eq '1|2' -and $PesterBoundParameters.ContainsKey('DurationMs')
            }
            Should -Invoke Write-MiraLog -ParameterFilter $startedFilter -Times 1 -Exactly
            Should -Invoke Write-MiraLog -ParameterFilter $completedFilter -Times 1 -Exactly
            Should -Invoke Write-MiraLog -Times 2 -Exactly
        }
    }

    It 'logs ICMP_COMPLETED also when no address is in scope' {
        InModuleScope $MiraModuleName {
            Mock Write-MiraLog
            Mock Invoke-MiraWorker
            $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
            $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256

            $null = Invoke-MiraIcmpProvider -Target @(New-MiraTarget -Address '10.0.0.1' -Source 'Scope') -Context $context

            Should -Invoke Write-MiraLog -ParameterFilter { $EventCode -eq 'ICMP_COMPLETED' -and ($ArgumentList -join '|') -eq '0|0' } -Times 1 -Exactly
            Should -Invoke Invoke-MiraWorker -Times 0 -Exactly
        }
    }

    It 'warns once with ICMP_ERROR AllFailed, the count and the first error, when every ping failed with an error' {
        Mock Write-MiraLog -ModuleName $MiraModuleName

        $run = Invoke-TestIcmpProvider -Address '198.18.10.1', '198.18.10.2' -Failing '198.18.10.1', '198.18.10.2'

        $summaryFilter = {
            $EventCode -eq 'ICMP_ERROR' -and $Case -eq 'AllFailed' -and $Level -eq 'Warning' -and $Provider -eq 'Icmp' -and
            ($ArgumentList -join '|') -eq '2|2|no ping for 198.18.10.1' -and -not $PesterBoundParameters.ContainsKey('Target')
        }
        Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter $summaryFilter -Times 1 -Exactly
        Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'ICMP_ERROR' } -Times 1 -Exactly
        @($run.Devices).Count | Should-Be 0
    }

    It 'warns once with ICMP_ERROR SomeFailed when some pings failed with an error, and keeps the devices that answered' {
        Mock Write-MiraLog -ModuleName $MiraModuleName

        $run = Invoke-TestIcmpProvider -Address '198.18.10.1', '198.18.10.2', '198.18.10.3', '198.18.10.4' -Failing '198.18.10.3'

        $summaryFilter = {
            $EventCode -eq 'ICMP_ERROR' -and $Case -eq 'SomeFailed' -and $Level -eq 'Warning' -and $Provider -eq 'Icmp' -and
            ($ArgumentList -join '|') -eq '1|4|no ping for 198.18.10.3' -and -not $PesterBoundParameters.ContainsKey('Target')
        }
        Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter $summaryFilter -Times 1 -Exactly
        Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'ICMP_ERROR' } -Times 1 -Exactly
        Assert-MiraTestSequence -Actual @($run.Devices | ForEach-Object -Process { $_.PrimaryIp }) -Expected @('198.18.10.2', '198.18.10.4')
    }

    It 'keeps the ICMP_ERROR entry of each address at Debug, so only the summary warns' {
        InModuleScope $MiraModuleName { $script:MiraEventCatalog['ICMP_ERROR'] } | Should-Be 'Debug'
    }

    It 'does not warn when no ping failed with an error, also when no address answered' {
        Mock Write-MiraLog -ModuleName $MiraModuleName

        $null = Invoke-TestIcmpProvider -Address '198.18.10.1', '198.18.10.3'

        Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'ICMP_ERROR' } -Times 0 -Exactly
        Should -Invoke Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'ICMP_COMPLETED' } -Times 1 -Exactly
    }

    It 'refuses an Icmp.Method without a worker as a MIRA bug, naming its type and never its value' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            Invoke-TestIcmpProvider -Icmp @{ Method = 'MIRA-CANARY-method' }
        }

        $thrown | Should-BeLikeString '*Icmp.Method of type System.String*'
        $thrown | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'refuses a result of the worker for an address it was not given, as a MIRA bug' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Mock Invoke-MiraWorker { [pscustomobject]@{ Address = '198.18.20.5'; Alive = $true; RoundTripMs = 1; Error = $null } }
                $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config (Get-MiraConfiguration) -LogQueue ([System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new())
                $context.Scope = Resolve-MiraScope -Subnet '198.18.10.0/29' -MaxAddressCount 256

                Invoke-MiraIcmpProvider -Target @(New-MiraTarget -Address '198.18.10.2' -Source 'Scope') -Context $context
            }
        }

        $thrown | Should-BeLikeString "*'IcmpPingAsync'*'198.18.20.5'*"
    }
}

Describe 'ICMP workers' {
    It 'registers <Name> as a <Mode> worker' -ForEach @(
        @{ Name = 'IcmpPingAsync'; Mode = 'AllItems' }
        @{ Name = 'IcmpPing'; Mode = 'PerItem' }
        @{ Name = 'IcmpTestConnection'; Mode = 'PerItem' }
    ) {
        $worker = InModuleScope $MiraModuleName -Parameters @{ Name = $Name } {
            param($Name)
            $script:MiraWorkers[$Name]
        }

        $worker | Should-NotBeNull
        $worker.Mode | Should-Be $Mode
    }

    It 'calls no module function in <File>, because workers run in other runspaces' -ForEach @(
        @{ File = 'IcmpPingAsync.ps1' }
        @{ File = 'IcmpPing.ps1' }
        @{ File = 'IcmpTestConnection.ps1' }
    ) {
        $path = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Private/Workers/$File"
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
        $block = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }, $true))[0]
        # The module scope sees the private functions as well.
        $moduleFunctions = [string[]]@(InModuleScope $MiraModuleName {
                Get-ChildItem -Path 'Function:' | Where-Object -FilterScript { $_.Name -like '*-Mira*' } | ForEach-Object -Process { $_.Name }
            })

        $called = @($block.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object -Process { $_.GetCommandName() } | Where-Object -FilterScript { $_ -in $moduleFunctions })

        Assert-MiraTestSequence -Actual $called -Expected @()
    }
}
