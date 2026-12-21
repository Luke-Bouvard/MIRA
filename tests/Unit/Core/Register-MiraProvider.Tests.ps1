BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Test providers, defined in the module scope like real ones.
    InModuleScope $MiraModuleName {
        function script:Invoke-MiraTestOneProvider { [CmdletBinding()] param() }
        function script:Invoke-MiraTestTwoProvider { [CmdletBinding()] param() }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Register-MiraProvider and Get-MiraProvider' {
    AfterEach {
        InModuleScope $MiraModuleName { $script:MiraProviders.Clear() }
    }

    It 'registers a provider with its phase, order and command' {
        $provider = InModuleScope $MiraModuleName {
            Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestOneProvider'
            Get-MiraProvider
        }

        @($provider).Count | Should-Be 1
        Should-BeCollection -Actual @($provider.PSObject.Properties.Name) -Expected @('Name', 'Phase', 'Order', 'Command')
        Should-BeCollection -Actual @($provider.PSObject.Properties.Value) -Expected @('TestOne', 'Discovery', 10, 'Invoke-MiraTestOneProvider')
    }

    It 'lists the providers by phase, then by order, then by name' {
        $names = InModuleScope $MiraModuleName {
            Register-MiraProvider -Name 'Late' -Phase 'Discovery' -Order 30 -Command 'Invoke-MiraTestOneProvider'
            Register-MiraProvider -Name 'Beta' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestTwoProvider'
            Register-MiraProvider -Name 'Alpha' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestOneProvider'
            @(Get-MiraProvider | ForEach-Object -Process { $_.Name })
        }

        Should-BeCollection -Actual $names -Expected @('Alpha', 'Beta', 'Late')
    }

    It 'lists nothing when no provider is registered' {
        @(InModuleScope $MiraModuleName { Get-MiraProvider }).Count | Should-Be 0
    }

    It 'refuses a second provider with the same name' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraTestOneProvider'
                Register-MiraProvider -Name 'TESTONE' -Phase 'Discovery' -Order 20 -Command 'Invoke-MiraTestTwoProvider'
            }
        }

        $thrown | Should-BeLikeString "*'TESTONE'*already registered*"
    }

    It 'refuses a command that the module does not have' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'TestOne' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraMissingProvider'
            }
        }

        $thrown | Should-BeLikeString "*'Invoke-MiraMissingProvider'*"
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
