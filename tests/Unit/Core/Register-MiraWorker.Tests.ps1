BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Register-MiraWorker' {
    AfterEach {
        InModuleScope $MiraModuleName {
            foreach ($name in @('TestPerItem', 'TestAllItems', 'TestDuplicate')) {
                $null = $script:MiraWorkers.Remove($name)
            }
        }
    }

    It 'stores a per-item worker with its script block' {
        $worker = InModuleScope $MiraModuleName {
            Register-MiraWorker -Name 'TestPerItem' -ScriptBlock { param([hashtable] $Item) $Item.Address }
            $script:MiraWorkers['TestPerItem']
        }

        $worker.Mode | Should-Be 'PerItem'
        $worker.ScriptBlock | Should-HaveType ([scriptblock])
        $worker.ScriptBlock.ToString().Trim() | Should-Be 'param([hashtable] $Item) $Item.Address'
    }

    It 'stores an all-items worker with -AllItems' {
        $mode = InModuleScope $MiraModuleName {
            Register-MiraWorker -Name 'TestAllItems' -AllItems -ScriptBlock { param([hashtable[]] $Item, [int] $ThrottleLimit) $Item.Count * $ThrottleLimit }
            $script:MiraWorkers['TestAllItems'].Mode
        }

        $mode | Should-Be 'AllItems'
    }

    It 'finds a worker whatever the case of its name' {
        InModuleScope $MiraModuleName {
            Register-MiraWorker -Name 'TestPerItem' -ScriptBlock { param([hashtable] $Item) $Item }
            $script:MiraWorkers.ContainsKey('testperitem')
        } | Should-BeTrue
    }

    It 'refuses a second worker with the same name' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraWorker -Name 'TestDuplicate' -ScriptBlock { param([hashtable] $Item) $Item }
                Register-MiraWorker -Name 'TESTDUPLICATE' -ScriptBlock { param([hashtable] $Item) $Item }
            }
        }

        $thrown | Should-BeLikeString "*'TESTDUPLICATE'*already registered*"
    }

    It 'refuses <Reason>' -ForEach @(
        @{ Reason = 'a per-item worker without an Item parameter'; AllItems = $false; Text = 'param([hashtable] $Target) $Target'; Expected = '*Item*' }
        @{ Reason = 'a worker without a param block'; AllItems = $false; Text = '$Item'; Expected = '*Item*' }
        @{ Reason = 'an all-items worker without a ThrottleLimit parameter'; AllItems = $true; Text = 'param([hashtable[]] $Item) $Item'; Expected = '*ThrottleLimit*' }
        @{ Reason = 'a per-item worker with a ThrottleLimit parameter'; AllItems = $false; Text = 'param([hashtable] $Item, [int] $ThrottleLimit) $Item'; Expected = '*ThrottleLimit*' }
    ) {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ AllItems = $AllItems; Text = $Text } {
                param($AllItems, $Text)
                Register-MiraWorker -Name 'TestPerItem' -ScriptBlock ([scriptblock]::Create($Text)) -AllItems:$AllItems
            }
        }

        $thrown | Should-BeLikeString $Expected
        InModuleScope $MiraModuleName { $script:MiraWorkers.ContainsKey('TestPerItem') } | Should-BeFalse
    }

    It 'refuses the name <Name>' -ForEach @(
        @{ Name = 'icmpPing' }
        @{ Name = 'Icmp-Ping' }
        @{ Name = '' }
    ) {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Name = $Name } {
                param($Name)
                Register-MiraWorker -Name $Name -ScriptBlock { param([hashtable] $Item) $Item }
            }
        }

        $thrown | Should-BeLikeString '*Name*'
    }
}
