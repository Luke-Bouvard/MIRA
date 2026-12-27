BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task IntegrationTest' {
    BeforeEach {
        $script:root = Initialize-MiraTestRepository -Parent $TestDrive
        $script:buildScript = "$root/build/build.ps1"
        $script:countFile = "$root/tests/expected-test-count.txt"
        $script:manifestFile = "$root/lab/out/lab.manifest.json"
        Set-Content -LiteralPath $countFile -Value '50 unit', '5 integration'
        $null = New-Item -ItemType Directory -Path "$root/lab/out"
        Set-Content -LiteralPath $manifestFile -Value '{}'
        # build.ps1 has its own script scope, so the mock reads the result through this hashtable.
        $state = @{
            Result = [pscustomobject]@{ Result = 'Passed'; FailedCount = 0; FailedContainersCount = 0; TotalCount = 5; NotRunCount = 0 }
        }
        # The running Pester must not be imported again, and its run is replaced by a result object.
        Mock Import-Module { }
        Mock Invoke-Pester { $state.Result }
    }

    It 'runs only the integration tests, without coverage, and writes NUnit XML to out/test-results' {
        foreach ($folder in @('Unit', 'Contract', 'Build', 'Lab', 'Integration', 'Browser')) {
            $null = New-Item -ItemType Directory -Path "$root/tests/$folder" -Force
        }

        & $buildScript -Task IntegrationTest -InformationAction Ignore

        $fullRoot = [System.IO.Path]::GetFullPath($root)
        Should -Invoke Invoke-Pester -Times 1 -Exactly
        Should -Invoke Invoke-Pester -Times 1 -Exactly -ParameterFilter {
            (@($Configuration.Run.Path.Value) -join ',') -eq [System.IO.Path]::Combine($fullRoot, 'tests', 'Integration') -and
            $Configuration.TestResult.Enabled.Value -and
            $Configuration.TestResult.OutputFormat.Value -eq 'NUnitXml' -and
            $Configuration.TestResult.OutputPath.Value -eq [System.IO.Path]::Combine($fullRoot, 'out', 'test-results', 'integration-tests.xml') -and
            -not $Configuration.CodeCoverage.Enabled.Value
        }
    }

    It 'refuses to run without the lab manifest, and says how to start the lab' {
        Remove-Item -LiteralPath $manifestFile

        $message = Get-MiraTestErrorMessage { & $buildScript -Task IntegrationTest -InformationAction Ignore }

        $message | Should-BeLikeString '*lab/out/lab.manifest.json is missing*./lab/Start-MiraLab.ps1 -Topology small*'
        Should -Invoke Invoke-Pester -Times 0 -Exactly
    }

    It 'fails when tests/expected-test-count.txt is <Case>' -ForEach @(
        @{ Case = 'missing'; Content = $null }
        @{ Case = 'without an integration count'; Content = '50 unit' }
        @{ Case = 'not a number'; Content = '50 unit', 'some integration' }
    ) {
        if ($null -eq $Content) { Remove-Item -LiteralPath $countFile } else { Set-Content -LiteralPath $countFile -Value $Content }

        $message = Get-MiraTestErrorMessage { & $buildScript -Task IntegrationTest -InformationAction Ignore }

        $message | Should-BeLikeString "IntegrationTest: tests/expected-test-count.txt must exist and hold one line such as '120 integration'*"
        Should -Invoke Invoke-Pester -Times 0 -Exactly
    }

    It 'fails when <Case>' -ForEach @(
        @{ Case = 'a test failed'; Property = 'Result'; Value = 'Failed'; Expected = 'IntegrationTest: *result is Failed*' }
        @{ Case = 'a test file failed to run'; Property = 'FailedContainersCount'; Value = 1; Expected = 'IntegrationTest: *1 test files or blocks failed to run*' }
        @{ Case = 'fewer tests ran than expected'; Property = 'NotRunCount'; Value = 2; Expected = 'IntegrationTest: *3 tests ran, tests/expected-test-count.txt expects at least 5*' }
    ) {
        $state.Result.$Property = $Value

        $message = Get-MiraTestErrorMessage { & $buildScript -Task IntegrationTest -InformationAction Ignore }

        $message | Should-BeLikeString $Expected
    }
}
