# The provider contract of plan section 5.6, run against every provider that has a fixture in
# Providers/ (see Providers/Dummy.ps1 for its fields). Both mock boundaries of plan section 7.3,
# Invoke-MiraWorker and Get-MiraLocalNeighborRaw, are mocked with the fake transport of the
# fixture, so no test sends traffic or reads the neighbor table of this machine. Write-MiraLog is
# mocked to record what the provider logs itself.

BeforeDiscovery {
    $script:providerCases = @(
        foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'Providers') -Filter '*.ps1' -File | Sort-Object -Property Name)) {
            $fixture = & $file.FullName
            @{ Name = $fixture.Name; File = $file.FullName }
        }
    )
}

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # The scope holds 198.18.10.1 to 198.18.10.6. The other targets are outside it: the network and
    # broadcast addresses of the subnet, a neighbor subnet, and an address of another network.
    $script:scopeSubnet = '198.18.10.0/29'
    $script:outOfScope = @('198.18.10.0', '198.18.10.7', '198.18.20.5', '10.0.0.1')
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Provider contract fixtures' {
    BeforeAll {
        $script:registered = [string[]]@(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } })
        $script:fixtures = @(
            foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'Providers') -Filter '*.ps1' -File)) {
                & $file.FullName
            }
        )
    }

    It 'has a fixture for every provider of the module' {
        [string[]] $names = @($script:fixtures | ForEach-Object -Process { $_.Name })

        Assert-MiraTestSequence -Actual @($script:registered | Where-Object -FilterScript { $_ -notin $names }) -Expected @()
    }

    It 'has no fixture of a provider that the module does not register, except test providers with a Setup' {
        [string[]] $orphans = @($script:fixtures | Where-Object -FilterScript { -not $_.ContainsKey('Setup') -and $_.Name -notin $script:registered } | ForEach-Object -Process { $_.Name })

        Assert-MiraTestSequence -Actual $orphans -Expected @()
    }
}

Describe 'Provider contract: <Name>' -ForEach $script:providerCases {
    BeforeAll {
        $script:fixture = & $File
        if ($script:fixture.ContainsKey('Setup')) {
            InModuleScope $MiraModuleName $script:fixture.Setup
        }

        [hashtable] $runParameters = @{
            Fixture     = $script:fixture
            Subnet      = $script:scopeSubnet
            OutOfScope  = $script:outOfScope
            ContextData = @{}
        }
        if ($script:fixture.ContainsKey('SnmpCredential')) {
            $runParameters.ContextData['SnmpCredential'] = @(& $script:fixture.SnmpCredential)
        }
        $script:runs = InModuleScope $MiraModuleName -Parameters $runParameters {
            param($Fixture, $Subnet, $OutOfScope, $ContextData)

            $script:ContractWorker = $Fixture['Worker']
            $script:ContractNeighbor = $Fixture['LocalNeighbor']
            $script:ContractCalls = [System.Collections.Generic.List[hashtable]]::new()
            $script:ContractWritten = [System.Collections.Generic.List[hashtable]]::new()
            Mock Invoke-MiraWorker {
                if ($null -eq $script:ContractWorker) {
                    throw 'The fixture has no Worker, so the provider must not run one.'
                }
                $script:ContractCalls.Add(@{ Name = $Name; InputObject = @($InputObject); ThrottleLimit = $ThrottleLimit; Parallel = [bool]$Parallel })
                & $script:ContractWorker -Name $Name -InputObject $InputObject -ThrottleLimit $ThrottleLimit
            }
            Mock Get-MiraLocalNeighborRaw {
                if ($null -eq $script:ContractNeighbor) {
                    throw 'The fixture has no LocalNeighbor, so the provider must not read the neighbor table.'
                }
                & $script:ContractNeighbor
            }
            Mock Write-MiraLog { $script:ContractWritten.Add([hashtable]$PesterBoundParameters) }

            $provider = @(Get-MiraProvider | Where-Object -FilterScript { $_.Name -eq $Fixture.Name })[0]
            foreach ($parallel in @($true, $false)) {
                $config = Get-MiraConfiguration
                foreach ($section in $Fixture.Config.Keys) {
                    if ($config[$section] -is [hashtable] -and $Fixture.Config[$section] -is [hashtable]) {
                        foreach ($key in $Fixture.Config[$section].Keys) {
                            $config[$section][$key] = $Fixture.Config[$section][$key]
                        }
                    } else {
                        $config[$section] = $Fixture.Config[$section]
                    }
                }
                $config['Parallel'] = $parallel
                $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
                $context = New-MiraScanContext -ScanId '20261221T120000Z-c0ffee00' -Config $config -LogQueue $queue @ContextData
                $context.Scope = Resolve-MiraScope -Subnet $Subnet -MaxAddressCount 256
                $targets = @(
                    New-MiraTarget -Address @(foreach ($number in 0..7) { "198.18.10.$number" }) -Source 'Scope'
                    New-MiraTarget -Address $OutOfScope[2] -Source 'Arp'
                    New-MiraTarget -Address $OutOfScope[3] -Source 'RouterArp'
                )

                $script:ContractCalls.Clear()
                $script:ContractWritten.Clear()
                $thrown = $null
                $output = @()
                try {
                    # Warnings about the failing target are expected; the provider's own tests check them.
                    $output = @(& $provider.Command -Target $targets -Context $context 6>&1 3>$null)
                } catch {
                    $thrown = $_
                }
                [pscustomobject]@{
                    Parallel = $parallel
                    Thrown   = $thrown
                    Output   = $output
                    Calls    = $script:ContractCalls.ToArray()
                    Log      = $queue.ToArray()
                    Written  = $script:ContractWritten.ToArray()
                    Scope    = $context.Scope
                }
            }
        }
        $script:reference = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.1.1' -Source 'Icmp' }
    }

    It 'takes -Target and -Context' {
        $parameters = InModuleScope $MiraModuleName -Parameters @{ Name = $Name } {
            param($Name)
            $provider = @(Get-MiraProvider | Where-Object -FilterScript { $_.Name -eq $Name })[0]
            (Get-Command -Name $provider.Command).Parameters
        }

        $parameters.ContainsKey('Target') | Should-BeTrue
        $parameters.ContainsKey('Context') | Should-BeTrue
    }

    Context 'with Parallel = <Parallel>' -ForEach @(
        @{ Parallel = $true }
        @{ Parallel = $false }
    ) {
        BeforeAll {
            $script:run = @($script:runs | Where-Object -FilterScript { $_.Parallel -eq $Parallel })[0]
            $script:devices = @($script:run.Output | Where-Object -FilterScript { $_ -isnot [System.Management.Automation.InformationRecord] })
        }

        It 'does not throw, also when one target fails' {
            $script:run.Thrown | Should-BeNull
        }

        It 'returns only Mira.Device objects with every property of New-MiraDevice' {
            $script:devices.Count -gt 0 | Should-BeTrue
            [string[]] $expected = @($script:reference.PSObject.Properties.Name)
            foreach ($device in $script:devices) {
                $device.PSObject.TypeNames[0] | Should-Be 'Mira.Device'
                Assert-MiraTestSequence -Actual @($device.PSObject.Properties.Name) -Expected $expected
            }
        }

        It 'gives every device only sources that the fixture names, at least <Name>, and at least one alias' {
            [string[]] $allowed = $script:fixture.ContainsKey('Sources') ? $script:fixture.Sources : @($Name)
            [string[]] $used = @(
                foreach ($device in $script:devices) {
                    @($device.Sources).Count -gt 0 | Should-BeTrue
                    @($device.Aliases).Count -gt 0 | Should-BeTrue
                    $device.Sources
                }
            )

            $Name -cin $allowed | Should-BeTrue
            Assert-MiraTestSequence -Actual @($used | Sort-Object -Unique) -Expected @($allowed | Sort-Object)
        }

        It 'gives no alias or MAC address that several devices can share' {
            # Plan section 5.4: the merge step relies on it, because one such alias joins two devices.
            foreach ($device in $script:devices) {
                [string[]] $macs = @($device.MacAddresses) + @($device.Aliases | Where-Object -FilterScript { $_ -cmatch '\A(?:base)?mac:' } | ForEach-Object -Process { $_.Split(':')[1] })
                foreach ($mac in $macs) {
                    InModuleScope $MiraModuleName -Parameters @{ Mac = $mac } { param($Mac) Test-MiraIdentityMacAddress -Value $Mac } | Should-BeTrue -Because "$($device.PrimaryIp) has $mac"
                }
                foreach ($alias in @($device.Aliases | Where-Object -FilterScript { $_ -cmatch '\A(?:ip|chassis:5):' })) {
                    [string] $address = $alias -creplace '\A(?:ip|chassis:5):', ''
                    InModuleScope $MiraModuleName -Parameters @{ Address = $address } { param($Address) Test-MiraIdentityIpAddress -Value $Address } | Should-BeTrue -Because "$($device.PrimaryIp) has $alias"
                }
            }
        }

        It 'leaves LastSeen empty, because the merge step sets it from the time of the scan' {
            # Decision 2026-12-21: Merge-MiraDevice sets LastSeen, so the same input merges alike.
            foreach ($device in $script:devices) {
                $device.LastSeen | Should-BeNull
            }
        }

        It 'hands only addresses in scope to Invoke-MiraWorker, and runs no worker without a Worker in the fixture' {
            [string[]] $addresses = @(foreach ($call in $script:run.Calls) { foreach ($item in $call.InputObject) { $item['Address'] } })

            # Not empty for a provider that contacts addresses, so the check below has something to check.
            $addresses.Count -gt 0 | Should-Be ($null -ne $script:fixture['Worker'])
            foreach ($address in $addresses) {
                $address -in $script:outOfScope | Should-BeFalse
                InModuleScope $MiraModuleName -Parameters @{ Address = $address; Scope = $script:run.Scope } {
                    param($Address, $Scope)
                    Test-MiraTargetInScope -Address $Address -Scope $Scope
                } | Should-BeTrue
            }
        }

        It 'returns devices only for addresses in scope' {
            foreach ($device in $script:devices) {
                foreach ($alias in @($device.Aliases | Where-Object -FilterScript { $_ -clike 'ip:*' })) {
                    InModuleScope $MiraModuleName -Parameters @{ Address = $alias.Substring(3); Scope = $script:run.Scope } {
                        param($Address, $Scope)
                        Test-MiraTargetInScope -Address $Address -Scope $Scope
                    } | Should-BeTrue
                }
            }
        }

        It 'uses the throttle limit and the timeouts of the configuration' {
            foreach ($call in $script:run.Calls) {
                $call.ThrottleLimit -in $script:fixture.ThrottleLimit | Should-BeTrue
                foreach ($item in $call.InputObject) {
                    if ($item.ContainsKey('TimeoutMs')) {
                        $item.TimeoutMs -in $script:fixture.TimeoutMs | Should-BeTrue
                    }
                }
            }
        }

        It 'runs the workers in parallel exactly when Parallel is on' {
            foreach ($call in $script:run.Calls) {
                $call.Parallel | Should-Be $Parallel
            }
        }

        It 'logs the failing target and records an event code in the Errors of its device' {
            [string] $failing = $script:fixture.FailingAddress

            [object[]] $failed = @($script:devices | Where-Object -FilterScript { "ip:$failing" -cin $_.Aliases })

            # A worker queues its entries; a provider that reads without a worker calls Write-MiraLog.
            [object[]] $entries = @(@($script:run.Log) + @($script:run.Written) | Where-Object -FilterScript { $_['Target'] -eq $failing })
            $entries.Count -gt 0 | Should-BeTrue
            $failed.Count -gt 0 | Should-Be ([bool]$script:fixture.FailingDevice)
            foreach ($device in $failed) {
                @($device.Errors).Count -gt 0 | Should-BeTrue
            }
        }

        It 'writes no file and nothing to the information stream' {
            @($script:run.Output | Where-Object -FilterScript { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should-Be 0
            Test-Path -LiteralPath $env:MIRA_HOME | Should-BeFalse
        }
    }
}
