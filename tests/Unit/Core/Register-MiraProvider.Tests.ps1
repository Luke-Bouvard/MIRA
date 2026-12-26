BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Test providers, defined in the module scope like real ones.
    InModuleScope $MiraModuleName {
        function script:Invoke-MiraTestOneProvider { [CmdletBinding()] param() }
        function script:Invoke-MiraTestTwoProvider { [CmdletBinding()] param() }
        function script:Invoke-MiraTestThreeProvider { [CmdletBinding()] param() }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Register-MiraProvider and Get-MiraProvider' {
    BeforeAll {
        # The module registered its own providers at import. These tests start from none.
        InModuleScope $MiraModuleName { $script:MiraProviders.Clear() }
    }

    AfterEach {
        InModuleScope $MiraModuleName { $script:MiraProviders.Clear() }
    }

    It 'registers a provider with its phase, order and command' {
        $provider = InModuleScope $MiraModuleName {
            Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestOneProvider'
            Get-MiraProvider
        }

        @($provider).Count | Should-Be 1
        Assert-MiraTestSequence -Actual @($provider.PSObject.Properties.Name) -Expected @('Name', 'Phase', 'Order', 'Command')
        Assert-MiraTestSequence -Actual @($provider.PSObject.Properties.Value) -Expected @('TestOne', 'Discovery', 10, 'Invoke-MiraTestOneProvider')
    }

    It 'lists the providers by phase, then by order, whatever the order of registration' {
        $names = InModuleScope $MiraModuleName {
            Register-MiraProvider -Name 'TestThree' -Phase 'Discovery' -Order 30 -Command 'Invoke-MiraTestThreeProvider'
            Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestOneProvider'
            Register-MiraProvider -Name 'TestTwo' -Phase 'Discovery' -Order 20 -Command 'Invoke-MiraTestTwoProvider'
            @(Get-MiraProvider | ForEach-Object -Process { $_.Name })
        }

        Assert-MiraTestSequence -Actual $names -Expected @('TestOne', 'TestTwo', 'TestThree')
    }

    It 'lists nothing when no provider is registered' {
        @(InModuleScope $MiraModuleName { Get-MiraProvider }).Count | Should-Be 0
    }

    It 'refuses a second provider with the same name' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestOneProvider'
                Register-MiraProvider -Name 'TESTONE' -Phase 'Discovery' -Order 20 -Command 'Invoke-MiraTestOneProvider'
            }
        }

        $thrown | Should-BeLikeString "*'TESTONE'*already registered*"
    }

    It 'refuses a second provider with the same phase and order, because the run order would be a guess' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestOneProvider'
                Register-MiraProvider -Name 'TestTwo' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestTwoProvider'
            }
        }

        $thrown | Should-BeLikeString "*'TestTwo'*order 10*'TestOne'*"
        Assert-MiraTestSequence -Actual @(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } }) -Expected @('TestOne')
    }

    It 'refuses a command that does not carry the name of the provider, as in Invoke-MiraIcmpProvider for Icmp' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestTwoProvider'
            }
        }

        $thrown | Should-BeLikeString "*'Invoke-MiraTestTwoProvider'*'Invoke-MiraTestOneProvider'*"
        @(InModuleScope $MiraModuleName { Get-MiraProvider }).Count | Should-Be 0
    }

    It 'refuses a command that the module does not have' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'Missing' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraMissingProvider'
            }
        }

        $thrown | Should-BeLikeString "*'Invoke-MiraMissingProvider'*does not have*"
        @(InModuleScope $MiraModuleName { Get-MiraProvider }).Count | Should-Be 0
    }

    It 'refuses <Reason>' -ForEach @(
        @{ Reason = 'an unknown phase'; Name = 'TestOne'; Phase = 'Report'; Order = 10; Command = 'Invoke-MiraTestOneProvider'; Expected = '*Phase*' }
        @{ Reason = 'a negative order'; Name = 'TestOne'; Phase = 'Discovery'; Order = -1; Command = 'Invoke-MiraTestOneProvider'; Expected = '*Order*' }
        @{ Reason = 'a name in lower case'; Name = 'testOne'; Phase = 'Discovery'; Order = 10; Command = 'Invoke-MiraTestOneProvider'; Expected = '*Name*' }
        @{ Reason = 'a command that is not a provider command'; Name = 'TestOne'; Phase = 'Discovery'; Order = 10; Command = 'Get-ChildItem'; Expected = '*Command*' }
    ) {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Name = $Name; Phase = $Phase; Order = $Order; Command = $Command } {
                param($Name, $Phase, $Order, $Command)
                Register-MiraProvider -Name $Name -Phase $Phase -Order $Order -Command $Command
            }
        }

        $thrown | Should-BeLikeString $Expected
    }
}
