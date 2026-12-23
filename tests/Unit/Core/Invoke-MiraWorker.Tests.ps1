BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Test workers, registered like the files in Private/Workers. Nothing here sends traffic.
    InModuleScope $MiraModuleName {
        Register-MiraWorker -Name 'TestDouble' -ScriptBlock {
            param([hashtable] $Item)
            [pscustomobject]@{
                Address  = $Item.Address
                Value    = $Item.Value * 2
                Runspace = [runspace]::DefaultRunspace.InstanceId.ToString()
                # Parallel runspaces rebuild the worker from its text: module functions are not there.
                CanLog   = $null -ne (Get-Command -Name 'Write-MiraLog' -ErrorAction SilentlyContinue)
            }
        }
        Register-MiraWorker -Name 'TestAll' -AllItems -ScriptBlock {
            param([hashtable[]] $Item, [int] $ThrottleLimit)
            $Item[0].Calls.Enqueue([pscustomobject]@{
                    Count         = $Item.Count
                    ThrottleLimit = $ThrottleLimit
                    Runspace      = [runspace]::DefaultRunspace.InstanceId.ToString()
                })
            foreach ($entry in $Item) {
                [pscustomobject]@{ Address = $entry.Address; Value = $entry.Value * 2 }
            }
        }
        Register-MiraWorker -Name 'TestNeverCalled' -AllItems -ScriptBlock {
            param([hashtable[]] $Item, [int] $ThrottleLimit)
            throw "An empty input must not reach the worker, got $($Item.Count) items and limit $ThrottleLimit."
        }
        Register-MiraWorker -Name 'TestThrows' -ScriptBlock {
            param([hashtable] $Item)
            if ($Item.Value -eq 3) {
                # Conversion errors quote the value, which in a real worker can be a secret.
                $null = [int]"MIRA-CANARY-$($Item.Address)"
            }
            [pscustomobject]@{ Address = $Item.Address }
        }
        Register-MiraWorker -Name 'TestAllThrows' -AllItems -ScriptBlock {
            param([hashtable[]] $Item, [int] $ThrottleLimit)
            throw [System.InvalidOperationException]::new("broken batch of $($Item.Count) at $ThrottleLimit")
        }
        # Errors that do not stop the worker by themselves: a Write-Error, or a cmdlet without
        # -ErrorAction Stop. Their message can quote a secret as well.
        Register-MiraWorker -Name 'TestWritesError' -ScriptBlock {
            param([hashtable] $Item)
            if ($Item.Value -eq 2) {
                Write-Error -Message "MIRA-CANARY-write-$($Item.Address)"
            }
            [pscustomobject]@{ Address = $Item.Address }
        }
        Register-MiraWorker -Name 'TestWritesErrorContinue' -ScriptBlock {
            param([hashtable] $Item)
            if ($Item.Value -eq 2) {
                Write-Error -Message "MIRA-CANARY-continue-$($Item.Address)" -ErrorAction Continue
            }
            [pscustomobject]@{ Address = $Item.Address }
        }
        Register-MiraWorker -Name 'TestAllWritesError' -AllItems -ScriptBlock {
            param([hashtable[]] $Item, [int] $ThrottleLimit)
            Write-Error -Message "MIRA-CANARY-batch-$($Item.Count)-$ThrottleLimit"
            foreach ($entry in $Item) {
                [pscustomobject]@{ Address = $entry.Address }
            }
        }
        # Workers that handle a failed conversion themselves. PowerShell still keeps the error, with
        # the value it quotes, in $Error of the runspace.
        Register-MiraWorker -Name 'TestCatchesInside' -ScriptBlock {
            param([hashtable] $Item)
            try {
                $null = [int]"MIRA-CANARY-inside-$($Item.Address)"
            } catch {
                $null = $_.Exception.GetType()
            }
            [pscustomobject]@{ Address = $Item.Address }
        }
        Register-MiraWorker -Name 'TestAllCatchesInside' -AllItems -ScriptBlock {
            param([hashtable[]] $Item, [int] $ThrottleLimit)
            foreach ($entry in $Item) {
                try {
                    $null = [int]"MIRA-CANARY-inside-$($entry.Address)-$ThrottleLimit"
                } catch {
                    $null = $_.Exception.GetType()
                }
                [pscustomobject]@{ Address = $entry.Address }
            }
        }
        Register-MiraWorker -Name 'TestLogs' -ScriptBlock {
            param([hashtable] $Item)
            $Item.LogQueue.Enqueue(@{ EventCode = 'CONFIG_UNKNOWN_KEY'; Level = 'Debug'; Target = $Item.Address; Arguments = @($Item.Address) })
            [pscustomobject]@{ Address = $Item.Address }
        }
        Register-MiraWorker -Name 'TestBusy' -ScriptBlock {
            param([hashtable] $Item)
            [hashtable] $state = $Item.State
            [System.Threading.Monitor]::Enter($state.SyncRoot)
            try {
                $state.Current++
                if ($state.Current -gt $state.Max) {
                    $state.Max = $state.Current
                }
            } finally {
                [System.Threading.Monitor]::Exit($state.SyncRoot)
            }
            Start-Sleep -Milliseconds 50
            [System.Threading.Monitor]::Enter($state.SyncRoot)
            try {
                $state.Current--
            } finally {
                [System.Threading.Monitor]::Exit($state.SyncRoot)
            }
            [pscustomobject]@{ Address = $Item.Address }
        }
    }

    function Get-TestItem {
        param([int] $Count, [hashtable] $Extra = @{})
        [hashtable[]]@(foreach ($number in 1..$Count) {
                [hashtable] $item = @{ Address = "198.18.10.$number"; Value = $number }
                foreach ($key in $Extra.Keys) {
                    $item[$key] = $Extra[$key]
                }
                $item
            })
    }

    # Runs a worker after a record of our own was added to $Error, and returns the error text of
    # the session afterwards, so a test can look for leaked worker errors and for that record.
    # Other test files leave canary values in $Error on purpose, so it starts empty.
    function Get-TestErrorTextAfter {
        param([string] $Name, [hashtable[]] $Item, [bool] $Parallel)
        $global:Error.Clear()
        Write-Error -Message 'MIRA test record from before the call' -ErrorAction SilentlyContinue
        try {
            $null = Invoke-TestWorker -Name $Name -Item $Item -Parallel $Parallel
        } catch {
            $null = $_.Exception.GetType()
        }
        @($global:Error | ForEach-Object -Process { [string]$_ }) -join "`n"
    }

    function Invoke-TestWorker {
        param([string] $Name, [hashtable[]] $Item, [int] $ThrottleLimit = 4, [bool] $Parallel)
        $ProgressPreference = 'SilentlyContinue'
        [hashtable] $parameters = @{ Name = $Name; Item = $Item; ThrottleLimit = $ThrottleLimit; Parallel = $Parallel }
        InModuleScope $MiraModuleName -Parameters $parameters {
            param($Name, $Item, $ThrottleLimit, $Parallel)
            Invoke-MiraWorker -Name $Name -InputObject $Item -ThrottleLimit $ThrottleLimit -Parallel:$Parallel
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Invoke-MiraWorker with a per-item worker' {
    It 'gives the same results in parallel and sequential mode' {
        $items = Get-TestItem -Count 20

        $parallel = @(Invoke-TestWorker -Name 'TestDouble' -Item $items -Parallel $true)
        $sequential = @(Invoke-TestWorker -Name 'TestDouble' -Item $items -Parallel $false)

        [string[]] $expected = @(foreach ($number in 1..20) { "198.18.10.$number=$($number * 2)" })
        [string[]] $fromParallel = @($parallel | ForEach-Object -Process { "$($_.Address)=$($_.Value)" } | Sort-Object)
        [string[]] $fromSequential = @($sequential | ForEach-Object -Process { "$($_.Address)=$($_.Value)" } | Sort-Object)
        Assert-MiraTestSequence -Actual $fromParallel -Expected @($expected | Sort-Object)
        Assert-MiraTestSequence -Actual $fromSequential -Expected @($expected | Sort-Object)
    }

    It 'runs the worker in other runspaces, rebuilt from its text, in parallel mode' {
        $caller = InModuleScope $MiraModuleName { [runspace]::DefaultRunspace.InstanceId.ToString() }

        $results = @(Invoke-TestWorker -Name 'TestDouble' -Item (Get-TestItem -Count 4) -Parallel $true)

        $caller -in @($results | ForEach-Object -Process { $_.Runspace }) | Should-BeFalse
        @($results | Where-Object -FilterScript { $_.CanLog }).Count | Should-Be 0
    }

    It 'runs in sequence when -Parallel is left out' {
        $result = InModuleScope $MiraModuleName -Parameters @{ Item = (Get-TestItem -Count 2) } {
            param($Item)
            $ProgressPreference = 'SilentlyContinue'
            [pscustomobject]@{
                Caller  = [runspace]::DefaultRunspace.InstanceId.ToString()
                Results = @(Invoke-MiraWorker -Name 'TestDouble' -InputObject $Item -ThrottleLimit 4)
            }
        }

        Assert-MiraTestSequence -Actual @($result.Results | ForEach-Object -Process { $_.Runspace } | Sort-Object -Unique) -Expected @($result.Caller)
    }

    It 'runs the stored worker in the runspace of the caller in sequential mode' {
        $caller = InModuleScope $MiraModuleName { [runspace]::DefaultRunspace.InstanceId.ToString() }

        $results = @(Invoke-TestWorker -Name 'TestDouble' -Item (Get-TestItem -Count 4) -Parallel $false)

        Assert-MiraTestSequence -Actual @($results | ForEach-Object -Process { $_.Runspace } | Sort-Object -Unique) -Expected @($caller)
    }

    It 'runs at most ThrottleLimit workers at once in parallel mode' {
        $state = [hashtable]::Synchronized(@{ Current = 0; Max = 0 })

        $results = @(Invoke-TestWorker -Name 'TestBusy' -Item (Get-TestItem -Count 12 -Extra @{ State = $state }) -ThrottleLimit 3 -Parallel $true)

        $results.Count | Should-Be 12
        $state.Max -le 3 | Should-BeTrue
    }

    It 'fails with an UnreachableException that names the worker and the error type, never its message, in <Mode> mode' -ForEach @(
        @{ Mode = 'parallel'; Parallel = $true }
        @{ Mode = 'sequential'; Parallel = $false }
    ) {
        $thrown = $null
        $streams = $null
        try {
            $streams = @(Invoke-TestWorker -Name 'TestThrows' -Item (Get-TestItem -Count 5) -Parallel $Parallel *>&1 | ForEach-Object -Process { [string]$_ })
        } catch {
            $thrown = $_.Exception
        }

        $thrown | Should-HaveType ([System.Diagnostics.UnreachableException])
        $thrown.Message | Should-BeLikeString "*'TestThrows'*System.Management.Automation.*"
        $thrown.Message.Contains('MIRA-CANARY') | Should-BeFalse
        (@($streams) -join "`n").Contains('MIRA-CANARY') | Should-BeFalse
    }

    It 'fails with an UnreachableException that names only the error type when the <Name> worker writes an error without throwing, in <Mode> mode' -ForEach @(
        @{ Name = 'TestWritesError'; Mode = 'parallel'; Parallel = $true }
        @{ Name = 'TestWritesError'; Mode = 'sequential'; Parallel = $false }
        @{ Name = 'TestWritesErrorContinue'; Mode = 'parallel'; Parallel = $true }
        @{ Name = 'TestWritesErrorContinue'; Mode = 'sequential'; Parallel = $false }
    ) {
        $thrown = $null
        $streams = $null
        try {
            $streams = @(Invoke-TestWorker -Name $Name -Item (Get-TestItem -Count 3) -Parallel $Parallel *>&1 | ForEach-Object -Process { [string]$_ })
        } catch {
            $thrown = $_.Exception
        }

        $thrown | Should-HaveType ([System.Diagnostics.UnreachableException])
        $thrown.Message | Should-BeLikeString "*'$Name'*WriteErrorException*"
        $thrown.Message.Contains('MIRA-CANARY') | Should-BeFalse
        (@($streams) -join "`n").Contains('MIRA-CANARY') | Should-BeFalse
    }

    # In sequential mode these rows test the removal. A parallel runspace keeps its own $Error, so
    # the parallel rows show that nothing comes back from it.
    It 'leaves no error of the <Name> worker in $Error and keeps the records from before, in <Mode> mode' -ForEach @(
        @{ Name = 'TestThrows'; Mode = 'parallel'; Parallel = $true }
        @{ Name = 'TestThrows'; Mode = 'sequential'; Parallel = $false }
        @{ Name = 'TestCatchesInside'; Mode = 'parallel'; Parallel = $true }
        @{ Name = 'TestCatchesInside'; Mode = 'sequential'; Parallel = $false }
        @{ Name = 'TestWritesError'; Mode = 'parallel'; Parallel = $true }
        @{ Name = 'TestWritesError'; Mode = 'sequential'; Parallel = $false }
        @{ Name = 'TestWritesErrorContinue'; Mode = 'parallel'; Parallel = $true }
        @{ Name = 'TestWritesErrorContinue'; Mode = 'sequential'; Parallel = $false }
    ) {
        $errorText = Get-TestErrorTextAfter -Name $Name -Item (Get-TestItem -Count 5) -Parallel $Parallel

        $errorText.Contains('MIRA-CANARY') | Should-BeFalse
        $errorText.Contains('MIRA test record from before the call') | Should-BeTrue
    }

    It 'leaves no error of the worker in $Error when the run adds more records than $Error keeps' {
        # Each item adds one record, so the newest record from before the run drops out of $Error.
        # $Error keeps 256 records unless $MaximumErrorCount is set, which it is not in every host.
        [int] $maximum = (Get-Variable -Name 'MaximumErrorCount' -ValueOnly -ErrorAction Ignore) ?? 256
        [int] $count = $maximum + 50
        $global:Error.Clear()
        Write-Error -Message 'MIRA test record from before the call' -ErrorAction SilentlyContinue

        $results = @(Invoke-TestWorker -Name 'TestCatchesInside' -Item (Get-TestItem -Count $count) -Parallel $false)
        [string] $errorText = @($global:Error | ForEach-Object -Process { [string]$_ }) -join "`n"

        $results.Count | Should-Be $count
        $errorText.Contains('MIRA-CANARY') | Should-BeFalse
    }

    It 'also removes the records that the pipeline of the caller adds while results stream' {
        $global:Error.Clear()
        Write-Error -Message 'MIRA test record from before the call' -ErrorAction SilentlyContinue

        $results = InModuleScope $MiraModuleName -Parameters @{ Item = (Get-TestItem -Count 3) } {
            param($Item)
            $ProgressPreference = 'SilentlyContinue'
            Invoke-MiraWorker -Name 'TestDouble' -InputObject $Item -ThrottleLimit 4 | ForEach-Object -Process {
                Write-Error -Message 'MIRA test record from downstream' -ErrorAction SilentlyContinue
                $_
            }
        }
        [string] $errorText = @($global:Error | ForEach-Object -Process { [string]$_ }) -join "`n"

        @($results).Count | Should-Be 3
        $errorText.Contains('MIRA test record from downstream') | Should-BeFalse
        $errorText.Contains('MIRA test record from before the call') | Should-BeTrue
    }
}

Describe 'Invoke-MiraWorker with an all-items worker' {
    It 'calls the worker once with every item and the throttle limit, in the runspace of the caller, in <Mode> mode' -ForEach @(
        @{ Mode = 'parallel'; Parallel = $true }
        @{ Mode = 'sequential'; Parallel = $false }
    ) {
        $calls = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        $caller = InModuleScope $MiraModuleName { [runspace]::DefaultRunspace.InstanceId.ToString() }

        $results = @(Invoke-TestWorker -Name 'TestAll' -Item (Get-TestItem -Count 10 -Extra @{ Calls = $calls }) -ThrottleLimit 7 -Parallel $Parallel)

        $calls.Count | Should-Be 1
        [object[]] $recorded = $calls.ToArray()
        $recorded[0].Count | Should-Be 10
        $recorded[0].ThrottleLimit | Should-Be 7
        $recorded[0].Runspace | Should-Be $caller
        Assert-MiraTestSequence -Actual @($results | ForEach-Object -Process { $_.Value }) -Expected @(2, 4, 6, 8, 10, 12, 14, 16, 18, 20)
    }

    It 'fails with an UnreachableException that names the worker when it throws' {
        $thrown = $null
        try {
            $null = Invoke-TestWorker -Name 'TestAllThrows' -Item (Get-TestItem -Count 2) -Parallel $true
        } catch {
            $thrown = $_.Exception
        }

        $thrown | Should-HaveType ([System.Diagnostics.UnreachableException])
        $thrown.Message | Should-BeLikeString "*'TestAllThrows'*System.InvalidOperationException*"
        $thrown.Message.Contains('broken batch') | Should-BeFalse
    }

    It 'fails with an UnreachableException that names only the error type when the worker writes an error without throwing, in <Mode> mode' -ForEach @(
        @{ Mode = 'parallel'; Parallel = $true }
        @{ Mode = 'sequential'; Parallel = $false }
    ) {
        $thrown = $null
        $streams = $null
        try {
            $streams = @(Invoke-TestWorker -Name 'TestAllWritesError' -Item (Get-TestItem -Count 3) -Parallel $Parallel *>&1 | ForEach-Object -Process { [string]$_ })
        } catch {
            $thrown = $_.Exception
        }

        $thrown | Should-HaveType ([System.Diagnostics.UnreachableException])
        $thrown.Message | Should-BeLikeString "*'TestAllWritesError'*WriteErrorException*"
        $thrown.Message.Contains('MIRA-CANARY') | Should-BeFalse
        (@($streams) -join "`n").Contains('MIRA-CANARY') | Should-BeFalse
    }

    # An all-items worker runs in the runspace of the caller in both modes, so every row tests the removal.
    It 'leaves no error of the <Name> worker in $Error and keeps the records from before, in <Mode> mode' -ForEach @(
        @{ Name = 'TestAllThrows'; Mode = 'sequential'; Parallel = $false; Secret = 'broken batch' }
        @{ Name = 'TestAllCatchesInside'; Mode = 'parallel'; Parallel = $true; Secret = 'MIRA-CANARY' }
        @{ Name = 'TestAllCatchesInside'; Mode = 'sequential'; Parallel = $false; Secret = 'MIRA-CANARY' }
        @{ Name = 'TestAllWritesError'; Mode = 'parallel'; Parallel = $true; Secret = 'MIRA-CANARY' }
        @{ Name = 'TestAllWritesError'; Mode = 'sequential'; Parallel = $false; Secret = 'MIRA-CANARY' }
    ) {
        $errorText = Get-TestErrorTextAfter -Name $Name -Item (Get-TestItem -Count 5) -Parallel $Parallel

        $errorText.Contains($Secret) | Should-BeFalse
        $errorText.Contains('MIRA test record from before the call') | Should-BeTrue
    }
}

Describe 'Invoke-MiraWorker' {
    It 'returns nothing and calls no worker for an empty input, in <Mode> mode' -ForEach @(
        @{ Mode = 'parallel'; Parallel = $true }
        @{ Mode = 'sequential'; Parallel = $false }
    ) {
        $results = @(Invoke-TestWorker -Name 'TestNeverCalled' -Item @() -Parallel $Parallel)

        $results.Count | Should-Be 0
    }

    It 'writes the log entries of the workers to the scan log before it returns' {
        $scanId = '20261221T101500Z-0000c0de'
        $queue = InModuleScope $MiraModuleName -Parameters @{ ScanId = $scanId } {
            param($ScanId)
            Write-Output -InputObject (Open-MiraLog -ScanId $ScanId -Level 'Debug') -NoEnumerate
        }
        try {
            $null = Invoke-TestWorker -Name 'TestLogs' -Item (Get-TestItem -Count 3 -Extra @{ LogQueue = $queue }) -Parallel $true

            $queue.Count | Should-Be 0
            $path = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath '20261221', "$scanId.jsonl"
            $targets = @(Get-Content -LiteralPath $path | ForEach-Object -Process { ($_ | ConvertFrom-Json).target } | Sort-Object)
            Assert-MiraTestSequence -Actual $targets -Expected @('198.18.10.1', '198.18.10.2', '198.18.10.3')
        } finally {
            InModuleScope $MiraModuleName { Close-MiraLog }
        }
    }

    It 'accepts a throttle limit of <Limit>, the range of the configuration (plan section 5.11)' -ForEach @(
        @{ Limit = 1 }
        @{ Limit = 1024 }
    ) {
        @(Invoke-TestWorker -Name 'TestDouble' -Item (Get-TestItem -Count 1) -ThrottleLimit $Limit -Parallel $false).Count | Should-Be 1
    }

    It 'refuses <Reason>' -ForEach @(
        @{ Reason = 'an unknown worker'; Name = 'TestMissing'; Limit = 4; Expected = '*Unknown worker "TestMissing"*' }
        @{ Reason = 'a throttle limit of 0'; Name = 'TestDouble'; Limit = 0; Expected = '*ThrottleLimit*' }
        @{ Reason = 'a throttle limit above 1024'; Name = 'TestDouble'; Limit = 1025; Expected = '*ThrottleLimit*' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock { Invoke-TestWorker -Name $Name -Item (Get-TestItem -Count 1) -ThrottleLimit $Limit -Parallel $false }

        $message | Should-BeLikeString $Expected
    }
}
