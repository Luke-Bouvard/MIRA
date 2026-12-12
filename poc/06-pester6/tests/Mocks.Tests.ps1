BeforeAll {
    # PoC 6 (task P0.9): which Pester 6 mocks reach parallel code. Each test states one observation.
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '../PocModule/PocModule.psd1') -Force
    $script:mainRunspace = [runspace]::DefaultRunspace.InstanceId.ToString()
    $script:items = [hashtable[]]@(foreach ($index in 1..4) {
            @{ Address = "198.18.1.$index"; Index = $index }
        })
}

AfterAll {
    Remove-Module -Name PocModule -Force -ErrorAction Ignore
}

Describe 'Mocks and code in other runspaces' -Tag 'Mocks' {
    BeforeEach {
        Mock Get-PocMarker -ModuleName PocModule { 'mocked' }
        Mock Get-Date -ModuleName PocModule { [datetime]::new(2000, 1, 1) }
    }

    It 'reach a worker that runs in a plain loop in the caller runspace' {
        $results = @(InModuleScope PocModule -Parameters @{ Items = $items } {
                param($Items)
                $script:PocConfig.Mode = 'Loop'
                Invoke-PocWorker -Name 'PocWalk' -InputObject $Items -ThrottleLimit 4
            })

        $results.Count | Should-Be 4
        Should-BeCollection -Actual @($results.Marker | Sort-Object -Unique) -Expected @('mocked')
        Should-BeCollection -Actual @($results.Year | Sort-Object -Unique) -Expected @(2000)
        Should-BeCollection -Actual @($results.Runspace | Sort-Object -Unique) -Expected @($mainRunspace)
        Should -Invoke Get-PocMarker -ModuleName PocModule -Times 4 -Exactly
    }

    It 'do not reach a worker in <Mode> runspaces: module functions are missing and cmdlet mocks do not apply' -ForEach @(
        @{ Mode = 'Parallel' }
        @{ Mode = 'ThreadJob' }
    ) {
        $results = @(InModuleScope PocModule -Parameters @{ Items = $items; Mode = $Mode } {
                param($Items, $Mode)
                $script:PocConfig.Mode = $Mode
                Invoke-PocWorker -Name 'PocWalk' -InputObject $Items -ThrottleLimit 4
            })

        $results.Count | Should-Be 4
        Should-BeCollection -Actual @($results.Marker | Sort-Object -Unique) -Expected @('not available')
        @($results | Where-Object { $_.Year -eq 2000 }).Count | Should-Be 0
        @($results | Where-Object { $_.Runspace -eq $mainRunspace }).Count | Should-Be 0
        Should -Invoke Get-PocMarker -ModuleName PocModule -Times 0 -Exactly
        Should -Invoke Get-Date -ModuleName PocModule -Times 0 -Exactly
    }

    It 'do not reach ForEach-Object -Parallel even when defined in the test script scope' {
        Mock Get-Date { [datetime]::new(2000, 1, 1) }

        $inside = @(1..2 | ForEach-Object -Parallel { (Get-Date).Year })

        (Get-Date).Year | Should-Be 2000
        @($inside | Where-Object { $_ -eq 2000 }).Count | Should-Be 0
    }

    It 'do not hang a thread job that runs a passed script block when the command is not mocked' {
        # ThreadJobHang.Tests.ps1 shows the same job with a mocked command. It hangs the process.
        $block = { (Get-Date).Year }

        $year = Start-ThreadJob -ScriptBlock { & $using:block } | Wait-Job -Timeout 5 | Receive-Job -Wait -AutoRemoveJob

        $year | Should-Be ([datetime]::Now.Year)
    }
}

Describe 'Script blocks passed into runspaces' -Tag 'Mocks' {
    It 'ForEach-Object -Parallel refuses a script block in a $using: variable' {
        $block = { 'inner' }

        $message = try {
            1 | ForEach-Object -Parallel { & $using:block }
        } catch {
            $_.Exception.Message
        }

        $message | Should-BeLikeString '*using variable cannot be a script block*'
    }

    It 'Start-ThreadJob accepts a script block in a $using: variable without a warning' {
        $block = { 'inner' }

        $result = Start-ThreadJob -ScriptBlock { & $using:block } | Receive-Job -Wait -AutoRemoveJob

        $result | Should-Be 'inner'
    }
}

Describe 'Invoke-PocWorker as the mock boundary' -Tag 'Mocks' {
    It 'lets the provider run on fixture data without runspaces' {
        Mock Invoke-PocWorker -ModuleName PocModule {
            foreach ($item in $InputObject) {
                [pscustomobject]@{
                    Address  = $item.Address
                    Varbinds = @(@{ Oid = '1.3.6.1.2.1.1.5.0'; Type = 'OctetString'; Text = "fixture-$($item.Index)"; Hex = '' })
                }
            }
        }

        $devices = @(Invoke-PocScan -Address '198.18.1.1', '198.18.1.2')

        Should-BeCollection -Actual @($devices.Name) -Expected @('fixture-1', 'fixture-2')
        Should -Invoke Invoke-PocWorker -ModuleName PocModule -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'PocWalk' -and (@($InputObject | ForEach-Object { $_.Address }) -join ',') -eq '198.18.1.1,198.18.1.2'
        }
    }

    It 'fails a call that matches no filter when only a filtered mock exists' {
        Mock Invoke-PocWorker -ModuleName PocModule -ParameterFilter { $Name -eq 'Other' } { }

        $message = try {
            $null = Invoke-PocScan -Address '198.18.1.1'
        } catch {
            $_.Exception.Message
        }

        $message | Should-NotBeNull
    }

    It 'uses the default mock without filter for calls that match no filter' {
        Mock Invoke-PocWorker -ModuleName PocModule -ParameterFilter { $Name -eq 'Other' } { }
        Mock Invoke-PocWorker -ModuleName PocModule { }

        $devices = @(Invoke-PocScan -Address '198.18.1.1')

        $devices.Count | Should-Be 0
        Should -Invoke Invoke-PocWorker -ModuleName PocModule -Times 1 -Exactly
    }
}
