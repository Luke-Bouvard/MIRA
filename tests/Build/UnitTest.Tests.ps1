BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function ConvertTo-TestCoverageXml {
        # Cobertura text shaped like Pester's report. Each key is a file name relative to the
        # repository root, each value @(covered lines, valid lines).
        param([System.Collections.IDictionary] $File)

        $classes = foreach ($name in $File.Keys) {
            $covered = $File[$name][0]
            $valid = $File[$name][1]
            $lines = foreach ($number in 1..$valid) {
                "<line number=`"$number`" hits=`"$(if ($number -le $covered) { 1 } else { 0 })`" />"
            }
            "<class name=`"$([System.IO.Path]::GetFileName($name))`" filename=`"$name`"><methods /><lines>$($lines -join '')</lines></class>"
        }
        @(
            '<?xml version="1.0" encoding="utf-8"?>'
            '<!DOCTYPE coverage SYSTEM "coverage-loose.dtd"[]>'
            "<coverage><sources><source>root</source></sources><packages><package name=`"all`"><classes>$($classes -join '')</classes></package></packages></coverage>"
        ) -join "`n"
    }
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task UnitTest' {
    BeforeEach {
        $script:root = Initialize-MiraTestRepository -Parent $TestDrive
        $script:buildScript = "$root/build/build.ps1"
        $script:countFile = "$root/tests/expected-test-count.txt"
        Set-Content -LiteralPath $countFile -Value '5 unit', '50 integration'
        # build.ps1 has its own script scope, so the mock reads the result and the coverage report
        # through this hashtable. Coverage $null means Pester writes no coverage file.
        $state = @{
            Result   = [pscustomobject]@{ Result = 'Passed'; FailedCount = 0; FailedContainersCount = 0; TotalCount = 5; NotRunCount = 0 }
            Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{ 'src/Mira/Mira.psm1' = @(4, 5) })
        }
        # The running Pester must not be imported again, and its run is replaced by a result object.
        Mock Import-Module { }
        Mock Invoke-Pester {
            # Pester's default OutputPath is relative to the current folder: never write there.
            $target = $Configuration.CodeCoverage.OutputPath.Value
            if ($null -ne $state.Coverage -and [System.IO.Path]::IsPathRooted($target)) {
                Set-Content -LiteralPath $target -Value $state.Coverage -Encoding utf8BOM -NoNewline
            }
            $state.Result
        }
    }

    It 'passes when every test ran and passed' {
        & $buildScript -Task UnitTest -InformationAction Ignore

        Should -Invoke Invoke-Pester -Times 1 -Exactly
    }

    It 'runs the unit, contract, build and lab tests, and no integration or browser test' {
        foreach ($folder in @('Unit', 'Contract', 'Build', 'Lab', 'Integration', 'Browser')) {
            $null = New-Item -ItemType Directory -Path "$root/tests/$folder" -Force
        }

        & $buildScript -Task UnitTest -InformationAction Ignore

        $fullRoot = [System.IO.Path]::GetFullPath($root)
        $expected = @(foreach ($folder in @('Unit', 'Contract', 'Build', 'Lab')) {
                [System.IO.Path]::Combine($fullRoot, 'tests', $folder)
            }) -join ','
        Should -Invoke Invoke-Pester -Times 1 -Exactly -ParameterFilter {
            (@($Configuration.Run.Path.Value | ForEach-Object -Process { [System.IO.Path]::GetFullPath($_) }) -join ',') -eq $expected
        }
    }

    It 'measures line coverage of src/Mira with the Profiler tracer and writes Cobertura to out/test-results' {
        & $buildScript -Task UnitTest -InformationAction Ignore

        $fullRoot = [System.IO.Path]::GetFullPath($root)
        Should -Invoke Invoke-Pester -Times 1 -Exactly -ParameterFilter {
            $coverage = $Configuration.CodeCoverage
            $coverage.Enabled.Value -and
            -not $coverage.UseBreakpoints.Value -and
            $coverage.OutputFormat.Value -eq 'Cobertura' -and
            (@($coverage.Path.Value) -join ',') -eq [System.IO.Path]::Combine($fullRoot, 'src', 'Mira') -and
            $coverage.OutputPath.Value -eq [System.IO.Path]::Combine($fullRoot, 'out', 'test-results', 'coverage.xml') -and
            $coverage.ReportRoot.Value -eq $fullRoot
        }
    }

    It 'fails when tests/expected-test-count.txt is <Case>' -ForEach @(
        @{ Case = 'missing'; Content = $null }
        @{ Case = 'not a number'; Content = 'about 30' }
        @{ Case = 'without a unit count'; Content = '50 integration' }
        @{ Case = 'holding two unit counts'; Content = '5 unit', '3 unit' }
    ) {
        if ($null -eq $Content) { Remove-Item -LiteralPath $countFile } else { Set-Content -LiteralPath $countFile -Value $Content }

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString "UnitTest: tests/expected-test-count.txt must exist and hold one line such as '120 unit'*"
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

Describe 'build.ps1 -Task UnitTest coverage gate' {
    BeforeEach {
        $script:root = Initialize-MiraTestRepository -Parent $TestDrive
        $script:buildScript = "$root/build/build.ps1"
        Set-Content -LiteralPath "$root/tests/expected-test-count.txt" -Value '5 unit', '50 integration'
        foreach ($file in @('Private/Scope/Resolve-MiraScope.ps1', 'Private/Snmp/Parsers/ConvertFrom-MiraLldp.ps1')) {
            $path = Join-Path -Path "$root/src/Mira" -ChildPath $file
            $null = New-Item -ItemType Directory -Path ([System.IO.Path]::GetDirectoryName($path)) -Force
            Set-Content -LiteralPath $path -Value 'function Test-Core { 1 }' -Encoding utf8NoBOM
        }
        $state = @{
            Result   = [pscustomobject]@{ Result = 'Passed'; FailedCount = 0; FailedContainersCount = 0; TotalCount = 5; NotRunCount = 0 }
            Coverage = $null
        }
        Mock Import-Module { }
        Mock Invoke-Pester {
            # Pester's default OutputPath is relative to the current folder: never write there.
            $target = $Configuration.CodeCoverage.OutputPath.Value
            if ($null -ne $state.Coverage -and [System.IO.Path]::IsPathRooted($target)) {
                Set-Content -LiteralPath $target -Value $state.Coverage -Encoding utf8BOM -NoNewline
            }
            $state.Result
        }
    }

    It 'passes at exactly 80 % line coverage of the core paths and reports both figures' {
        $state.Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{
                'src/Mira/Private/Scope/Resolve-MiraScope.ps1'           = @(5, 6)
                'src/Mira/Private/Snmp/Parsers/ConvertFrom-MiraLldp.ps1' = @(3, 4)
                'src/Mira/Public/Start-MiraScan.ps1'                     = @(0, 10)
            })

        & $buildScript -Task UnitTest -InformationVariable information -InformationAction SilentlyContinue

        $text = @($information | ForEach-Object { [string]$_.MessageData }) -join "`n"
        $text | Should-BeLikeString '*core paths 80.0 % (8 of 10 lines, target 80 %)*'
        $text | Should-BeLikeString '*whole module 40.0 % (8 of 20 lines)*'
    }

    It 'fails below 80 % line coverage of the core paths' {
        $state.Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{
                'src/Mira/Private/Scope/Resolve-MiraScope.ps1'           = @(4, 6)
                'src/Mira/Private/Snmp/Parsers/ConvertFrom-MiraLldp.ps1' = @(3, 4)
            })

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*line coverage of the core paths is 70.0 % (7 of 10 lines), below the target of 80 %*'
    }

    It 'counts <Folder> for the whole module only, not for the gate' -ForEach @(
        @{ Folder = 'Private/Workers' }
        @{ Folder = 'Private/Core' }
        @{ Folder = 'Public' }
    ) {
        $state.Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{
                'src/Mira/Private/Scope/Resolve-MiraScope.ps1' = @(9, 10)
                "src/Mira/$Folder/Other.ps1"                   = @(0, 30)
            })

        & $buildScript -Task UnitTest -InformationVariable information -InformationAction SilentlyContinue

        $text = @($information | ForEach-Object { [string]$_.MessageData }) -join "`n"
        $text | Should-BeLikeString '*core paths 90.0 % (9 of 10 lines, target 80 %)*'
        $text | Should-BeLikeString '*whole module 22.5 % (9 of 40 lines)*'
    }

    It 'gates every core path: <Folder>' -ForEach @(
        @{ Folder = 'Private/Scope' }
        @{ Folder = 'Private/Identity' }
        @{ Folder = 'Private/Diff' }
        @{ Folder = 'Private/Topology' }
        @{ Folder = 'Private/Snmp' }
        @{ Folder = 'Private/Arp' }
        @{ Folder = 'Providers' }
    ) {
        $state.Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{ "src/Mira/$Folder/Low.ps1" = @(1, 10) })

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*line coverage of the core paths is 10.0 % (1 of 10 lines)*'
    }

    It 'passes and says so while the core paths hold no script' {
        Remove-Item -LiteralPath "$root/src/Mira/Private" -Recurse -Force
        $state.Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{ 'src/Mira/Mira.psm1' = @(1, 7) })

        & $buildScript -Task UnitTest -InformationVariable information -InformationAction SilentlyContinue

        $text = @($information | ForEach-Object { [string]$_.MessageData }) -join "`n"
        $text | Should-BeLikeString '*core paths hold no script yet*'
        $text | Should-BeLikeString '*whole module 14.2 % (1 of 7 lines)*'
    }

    It 'fails when the core paths hold scripts but the report has no lines for them' {
        # Pester writes a file with only a byte order mark when no script was analyzed (PoC 6).
        $state.Coverage = ''

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*coverage.xml has no lines for the 2 scripts under the core paths*'
    }

    It 'fails when no coverage file was written' {
        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*out/test-results/coverage.xml was not written*'
    }

    It 'fails when Pester writes no coverage file, even if an earlier run left one' {
        $null = New-Item -ItemType Directory -Path "$root/out/test-results" -Force
        Set-Content -LiteralPath "$root/out/test-results/coverage.xml" -Encoding utf8NoBOM -Value (ConvertTo-TestCoverageXml -File ([ordered]@{ 'src/Mira/Private/Scope/Resolve-MiraScope.ps1' = @(10, 10) }))

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*out/test-results/coverage.xml was not written*'
    }

    It 'rounds the percentage down, so a value just below the target never shows as the target' {
        $state.Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{ 'src/Mira/Providers/Snmp.ps1' = @(799, 1000) })

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*is 79.9 % (799 of 1000 lines), below the target of 80 %*'
    }

    It 'fails when the coverage file is not a Cobertura report' {
        $state.Coverage = '<coverage><packages>'

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*out/test-results/coverage.xml is not a readable Cobertura report*'
    }

    It 'never resolves an entity that the coverage file declares' {
        $secretFile = Join-Path -Path $TestDrive -ChildPath 'entity-target.txt'
        Set-Content -LiteralPath $secretFile -Value 'entity-content-marker' -Encoding utf8NoBOM
        $fileUri = [System.Uri]::new($secretFile).AbsoluteUri
        $state.Coverage = @(
            '<?xml version="1.0" encoding="utf-8"?>'
            "<!DOCTYPE coverage [<!ENTITY x SYSTEM `"$fileUri`">]>"
            '<coverage><packages><package name="p"><classes><class name="c" filename="&x;"><lines><line number="1" hits="1" /></lines></class></classes></package></packages></coverage>'
        ) -join "`n"

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*out/test-results/coverage.xml is not a readable Cobertura report*'
        $message | Should-NotBeLikeString '*entity-content-marker*'
    }

    It 'reports a coverage problem together with a failed test' {
        $state.Result.Result = 'Failed'
        $state.Result.FailedCount = 1
        $state.Coverage = ConvertTo-TestCoverageXml -File ([ordered]@{ 'src/Mira/Providers/Icmp.ps1' = @(0, 10) })

        $message = Get-MiraTestErrorMessage { & $buildScript -Task UnitTest -InformationAction Ignore }

        $message | Should-BeLikeString '*result is Failed*'
        $message | Should-BeLikeString '*0.0 % (0 of 10 lines)*'
    }
}
