BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Test backends, defined in the module scope like real ones. The last one has no Remove command.
    InModuleScope $MiraModuleName {
        foreach ($command in @(
                'Save-MiraTestOneSnapshot', 'Read-MiraTestOneSnapshot', 'Get-MiraTestOneScanSummary', 'Remove-MiraTestOneSnapshot'
                'Save-MiraTestTwoSnapshot', 'Read-MiraTestTwoSnapshot', 'Get-MiraTestTwoScanSummary', 'Remove-MiraTestTwoSnapshot'
                'Save-MiraPartialSnapshot', 'Read-MiraPartialSnapshot', 'Get-MiraPartialScanSummary'
            )) {
            Set-Item -Path "function:script:$command" -Value { }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Register-MiraStorage and Get-MiraStorage' {
    BeforeEach {
        InModuleScope $MiraModuleName { $script:MiraStorages.Clear() }
    }

    It 'registers a backend with the commands that follow from its name' {
        $storage = InModuleScope $MiraModuleName {
            Register-MiraStorage -Name 'TestOne'
            Get-MiraStorage
        }

        @($storage).Count | Should-Be 1
        Assert-MiraTestSequence -Actual @($storage.PSObject.Properties.Name) -Expected @('Name', 'Save', 'Read', 'List', 'Remove')
        Assert-MiraTestSequence -Actual @($storage.PSObject.Properties.Value) -Expected @(
            'TestOne', 'Save-MiraTestOneSnapshot', 'Read-MiraTestOneSnapshot', 'Get-MiraTestOneScanSummary', 'Remove-MiraTestOneSnapshot'
        )
    }

    It 'lists every backend by name, and returns one by its name, whatever the case' {
        $result = InModuleScope $MiraModuleName {
            Register-MiraStorage -Name 'TestTwo'
            Register-MiraStorage -Name 'TestOne'
            @{ All = @((Get-MiraStorage).Name); One = @((Get-MiraStorage -Name 'testtwo').Name) }
        }

        Assert-MiraTestSequence -Actual $result.All -Expected @('TestOne', 'TestTwo')
        Assert-MiraTestSequence -Actual $result.One -Expected @('TestTwo')
    }

    It 'lists nothing when no backend is registered' {
        @(InModuleScope $MiraModuleName { Get-MiraStorage }).Count | Should-Be 0
    }

    It 'refuses to return a backend that is not registered' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock { InModuleScope $MiraModuleName { Get-MiraStorage -Name 'Sqlite' } }

        $thrown | Should-BeLikeString "*'Sqlite'*not registered*"
    }

    It 'refuses a second backend with the same name' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                Register-MiraStorage -Name 'TestOne'
                Register-MiraStorage -Name 'TESTONE'
            }
        }

        $thrown | Should-BeLikeString "*'TESTONE'*already registered*"
    }

    It 'refuses a backend without one of its commands, and registers nothing' {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock { InModuleScope $MiraModuleName { Register-MiraStorage -Name 'Partial' } }

        $thrown | Should-BeLikeString "*'Remove-MiraPartialSnapshot'*does not have*"
        @(InModuleScope $MiraModuleName { Get-MiraStorage }).Count | Should-Be 0
    }

    It 'refuses the name <Name>' -ForEach @(
        @{ Name = 'testOne' }
        @{ Name = '../TestOne' }
        @{ Name = "TestOne`n" }
    ) {
        $thrown = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Name = $Name } { param($Name) Register-MiraStorage -Name $Name }
        }

        $thrown | Should-BeLikeString '*PascalCase*'
    }
}
