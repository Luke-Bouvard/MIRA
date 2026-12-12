BeforeAll {
    # PoC 6 (task P0.9): tests that drive the PoC module, so the coverage runs of Invoke-Pester6Poc.ps1
    # can see which lines the Profiler tracer counts. Tags pick the path: Mocked (boundary mocked),
    # Loop, Parallel and ThreadJob (the worker runs for real, without network).
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '../PocModule/PocModule.psd1') -Force
}

AfterAll {
    Remove-Module -Name PocModule -Force -ErrorAction Ignore
}

Describe 'ConvertFrom-PocVarbind' -Tag 'Mocked' {
    It 'reads the name and the uptime' {
        InModuleScope PocModule {
            $varbinds = [hashtable[]]@(
                @{ Oid = '1.3.6.1.2.1.1.5.0'; Type = 'OctetString'; Text = 'core1'; Hex = '636F726531' }
                @{ Oid = '1.3.6.1.2.1.1.3.0'; Type = 'TimeTicks'; Text = '360000'; Hex = $null }
                @{ Oid = '1.3.6.1.2.1.1.1.0'; Type = 'OctetString'; Text = 'ignored'; Hex = '' }
            )

            $device = ConvertFrom-PocVarbind -Address '198.18.1.1' -Varbind $varbinds

            $device.Name | Should-Be 'core1'
            $device.Uptime | Should-Be ([timespan]::FromHours(1))
        }
    }

    It 'throws on TimeTicks that are not a number' {
        InModuleScope PocModule {
            $varbinds = [hashtable[]]@(@{ Oid = '1.3.6.1.2.1.1.3.0'; Type = 'TimeTicks'; Text = 'soon'; Hex = $null })

            { ConvertFrom-PocVarbind -Address '198.18.1.1' -Varbind $varbinds } | Should-Throw -ExceptionMessage "Invalid TimeTicks 'soon' from 198.18.1.1."
        }
    }
}

Describe 'Invoke-PocScan with Invoke-PocWorker mocked' -Tag 'Mocked' {
    BeforeEach {
        Mock Invoke-PocWorker -ModuleName PocModule {
            foreach ($item in $InputObject) {
                $ticks = if ($item.Address -eq '198.18.1.9') { 'broken' } else { '100' }
                [pscustomobject]@{
                    Address  = $item.Address
                    Varbinds = @(
                        @{ Oid = '1.3.6.1.2.1.1.5.0'; Type = 'OctetString'; Text = "fixture-$($item.Index)"; Hex = '' }
                        @{ Oid = '1.3.6.1.2.1.1.3.0'; Type = 'TimeTicks'; Text = $ticks; Hex = $null }
                    )
                }
            }
        }
    }

    It 'returns one device per address' {
        $devices = @(Invoke-PocScan -Address '198.18.1.1', '198.18.1.2')

        Should-BeCollection -Actual @($devices.Name) -Expected @('fixture-1', 'fixture-2')
    }

    It 'skips a device whose data does not parse, with a warning' {
        $devices = @(Invoke-PocScan -Address '198.18.1.1', '198.18.1.9' -WarningVariable warnings -WarningAction SilentlyContinue)

        $devices.Count | Should-Be 1
        @($warnings).Count | Should-Be 1
    }
}

Describe 'Invoke-PocScan with the worker in <_> mode' -ForEach @('Loop', 'Parallel', 'ThreadJob') -Tag 'Worker' {
    BeforeAll {
        $mode = $_
        InModuleScope PocModule -Parameters @{ Mode = $mode } {
            param($Mode)
            $script:PocConfig.Mode = $Mode
        }
    }

    AfterAll {
        InModuleScope PocModule { $script:PocConfig.Mode = 'Parallel' }
    }

    It 'returns one device per address' -Tag $_ {
        $devices = @(Invoke-PocScan -Address '198.18.1.1', '198.18.1.2', '198.18.1.3')

        Should-BeCollection -Actual @($devices.Name | Sort-Object) -Expected @('host-198-18-1-1', 'host-198-18-1-2', 'host-198-18-1-3')
    }
}
