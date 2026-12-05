BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task UnitTest' {
    BeforeEach {
        $script:root = Initialize-MiraTestRepository -Parent $TestDrive
        $script:buildScript = "$root/build/build.ps1"
        $script:countFile = "$root/tests/expected-test-count.txt"
        Set-Content -LiteralPath $countFile -Value '5'
        # build.ps1 has its own script scope, so the mock reads the result through this hashtable.
        $state = @{ Result = [pscustomobject]@{ Result = 'Passed'; FailedCount = 0; FailedContainersCount = 0; TotalCount = 5; NotRunCount = 0 } }
        # The running Pester must not be imported again, and its run is replaced by a result object.
        Mock Import-Module { }
        Mock Invoke-Pester { $state.Result }
    }

    It 'passes when every test ran and passed' {
        & $buildScript -Task UnitTest -InformationAction Ignore

        Should -Invoke Invoke-Pester -Times 1 -Exactly
    }

    It 'fails when tests/expected-test-count.txt is <Case>' -ForEach @(
        @{ Case = 'missing'; Content = $null }
        @{ Case = 'not a number'; Content = 'about 30' }
    ) {
        if ($null -eq $Content) { Remove-Item -LiteralPath $countFile } else { Set-Content -LiteralPath $countFile -Value $Content }

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*tests/expected-test-count.txt must exist and hold one number*'
    }

    It 'fails when <Case>' -ForEach @(
        @{ Case = 'a test failed'; Property = 'Result'; Value = 'Failed'; Expected = '*result is Failed*' }
        @{ Case = 'a test file failed to run'; Property = 'FailedContainersCount'; Value = 1; Expected = '*1 test files or blocks failed to run*' }
        @{ Case = 'fewer tests ran than expected'; Property = 'NotRunCount'; Value = 2; Expected = '*3 tests ran, tests/expected-test-count.txt expects at least 5*' }
    ) {
        $state.Result.$Property = $Value

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString $Expected
    }
}
