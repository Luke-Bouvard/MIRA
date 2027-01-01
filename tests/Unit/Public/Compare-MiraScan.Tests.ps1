BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME

    function Save-TestScan {
        # Saves the test snapshot as the scan of a day in December 2026 and returns its id. The model of
        # the router is "EX-<day>", so every pair of days differs.
        param([Parameter(Mandatory)] [int] $Day, [string[]] $Subnet = '198.18.1.0/24', [string[]] $Exclude = @())
        $snapshot = New-MiraTestSnapshot -ScanId "202612$($Day.ToString('00'))T101500Z-1a2b3c4d"
        $snapshot.Parameters.Subnets = [string[]]$Subnet
        $snapshot.Parameters.Exclude = [string[]]$Exclude
        @($snapshot.Devices | Where-Object { $_.Name -eq 'rtr-1' })[0].Model = "EX-$Day"
        $null = Save-MiraTestSnapshot -Snapshot $snapshot
        $snapshot.ScanId
    }

    function Invoke-TestCompare {
        # Runs Compare-MiraScan. Returns its output, the day of both scans as "28 > 30", and the warnings.
        param([hashtable] $Parameters = @{})
        $output = @(Compare-MiraScan @Parameters -WarningVariable warnings -WarningAction SilentlyContinue)
        [pscustomobject]@{
            Output  = $output
            Days    = @(foreach ($diff in $output) { "$($diff.ReferenceScanId.Substring(6, 2)) > $($diff.DifferenceScanId.Substring(6, 2))" }) -join ', '
            Warning = @(foreach ($warning in $warnings) { "$warning" })
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Compare-MiraScan' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
    }

    It 'compares the latest scan with the one before it' {
        foreach ($day in 28..30) { $null = Save-TestScan -Day $day }

        $result = Invoke-TestCompare

        $result.Days | Should-Be '29 > 30'
        $result.Warning.Count | Should-Be 0
        $diff = $result.Output[0]
        $diff.PSObject.TypeNames[0] | Should-Be 'Mira.ScanDiff'
        $diff.Added.Length + $diff.Removed.Length | Should-Be 0
        $diff.Changed.Length | Should-Be 1
        $diff.Changed[0].Properties[0].Old | Should-Be 'EX-29'
        $diff.Changed[0].Properties[0].New | Should-Be 'EX-30'
    }

    It 'takes the previous scan of the same scope, also with <Reason>' -ForEach @(
        @{ Reason = 'scans of other scopes in between'; Subnet = @('198.18.1.0/24', '198.18.2.0/24'); Exclude = @('198.18.1.7', '198.18.1.8') }
        @{ Reason = 'the subnets and exclusions in another order'; Subnet = @('198.18.2.0/24', '198.18.1.0/24'); Exclude = @('198.18.1.8', '198.18.1.7') }
    ) {
        $scope = @{ Subnet = @('198.18.1.0/24', '198.18.2.0/24'); Exclude = @('198.18.1.7', '198.18.1.8') }
        $null = Save-TestScan -Day 26 @scope
        $null = Save-TestScan -Day 27 @scope
        $null = Save-TestScan -Day 28 -Subnet '198.18.1.0/24'
        $null = Save-TestScan -Day 29 -Subnet $scope.Subnet
        $null = Save-TestScan -Day 30 -Subnet $Subnet -Exclude $Exclude

        $result = Invoke-TestCompare

        $result.Days | Should-Be '27 > 30'
        $result.Warning.Count | Should-Be 0
    }

    It 'compares the scan given with -DifferenceScanId with the scan of the same scope before it' {
        $null = Save-TestScan -Day 27
        $null = Save-TestScan -Day 28 -Subnet '198.18.2.0/24'
        $difference = Save-TestScan -Day 29
        $null = Save-TestScan -Day 30

        (Invoke-TestCompare -Parameters @{ DifferenceScanId = $difference }).Days | Should-Be '27 > 29'
    }

    It 'compares the latest scan with the scan given with -ReferenceScanId' {
        $reference = Save-TestScan -Day 28
        $null = Save-TestScan -Day 29
        $null = Save-TestScan -Day 30

        (Invoke-TestCompare -Parameters @{ ReferenceScanId = $reference }).Days | Should-Be '28 > 30'
    }

    It 'compares two named scans, in the order of the user' {
        $old = Save-TestScan -Day 28
        $null = Save-TestScan -Day 29
        $new = Save-TestScan -Day 30

        (Invoke-TestCompare -Parameters @{ ReferenceScanId = $new; DifferenceScanId = $old }).Days | Should-Be '30 > 28'
    }

    It 'warns when the named scans have different scopes, and compares them' {
        $reference = Save-TestScan -Day 29 -Subnet '198.18.2.0/24'
        $difference = Save-TestScan -Day 30

        foreach ($parameters in @(@{ ReferenceScanId = $reference; DifferenceScanId = $difference }, @{ ReferenceScanId = $reference })) {
            $result = Invoke-TestCompare -Parameters $parameters

            $result.Days | Should-Be '29 > 30'
            $result.Warning.Count | Should-Be 1
            $result.Warning[0] | Should-BeLikeString "*$reference*$difference*added or removed*"
        }
    }

    It 'logs the difference in scope as DIFF_SCOPE_MISMATCH' {
        $reference = Save-TestScan -Day 29 -Exclude '198.18.1.7'
        $null = Save-TestScan -Day 30
        Mock -ModuleName $MiraModuleName Write-MiraLog

        $null = Compare-MiraScan -ReferenceScanId $reference

        Should -Invoke -ModuleName $MiraModuleName Write-MiraLog -ParameterFilter { $EventCode -eq 'DIFF_SCOPE_MISMATCH' } -Times 1 -Exactly
    }

    It 'warns and returns nothing when <Reason>' -ForEach @(
        @{ Reason = 'the only earlier scan has another scope'; Day = 29; Subnet = '198.18.2.0/24' }
        @{ Reason = 'the only other scan of the scope is newer'; Day = 31; Subnet = '198.18.1.0/24' }
    ) {
        $difference = Save-TestScan -Day 30
        $null = Save-TestScan -Day $Day -Subnet $Subnet

        $result = Invoke-TestCompare -Parameters @{ DifferenceScanId = $difference }

        $result.Output.Count | Should-Be 0
        $result.Warning.Count | Should-Be 1
        $result.Warning[0] | Should-BeLikeString "*$difference*no earlier scan*-ReferenceScanId*"
    }

    It 'warns and returns nothing when there are no scans' {
        $result = Invoke-TestCompare

        $result.Output.Count | Should-Be 0
        $result.Warning.Count | Should-Be 1
        $result.Warning[0] | Should-BeLikeString '*no stored scan*Start-MiraScan*'
    }

    It 'logs a missing reference as DIFF_NO_REFERENCE' {
        $null = Save-TestScan -Day 30
        Mock -ModuleName $MiraModuleName Write-MiraLog

        $null = Compare-MiraScan

        Should -Invoke -ModuleName $MiraModuleName Write-MiraLog -ParameterFilter { $EventCode -eq 'DIFF_NO_REFERENCE' } -Times 1 -Exactly
    }

    It 'stops when the scan given with -<Parameter> is not stored' -ForEach @(
        @{ Parameter = 'ReferenceScanId' }
        @{ Parameter = 'DifferenceScanId' }
    ) {
        $null = Save-TestScan -Day 30
        $parameters = @{ $Parameter = '20260101T000000Z-1a2b3c4d' }

        $problem = $null
        try { $null = Compare-MiraScan @parameters } catch { $problem = $_ }

        $problem.FullyQualifiedErrorId.Split(',')[0] | Should-Be 'SNAPSHOT_NOT_FOUND'
        $problem.Exception.Message | Should-BeLikeString '*20260101T000000Z-1a2b3c4d*'
    }

    It 'stops and says to update MIRA when a newer version stored the latest scan' {
        $null = Save-TestScan -Day 29
        $path = Join-Path -Path $env:MIRA_HOME -ChildPath "scans/$(Save-TestScan -Day 30).json"
        [System.IO.File]::WriteAllText($path, [System.IO.File]::ReadAllText($path).Replace('"SchemaVersion": 1,', '"SchemaVersion": 99,'))

        $problem = $null
        try { $null = Compare-MiraScan } catch { $problem = $_ }

        $problem.FullyQualifiedErrorId.Split(',')[0] | Should-Be 'SNAPSHOT_VERSION_UNSUPPORTED'
        $problem.ErrorDetails.RecommendedAction | Should-BeLikeString '*Update MIRA*'
    }

    It 'compares only the properties of Diff.Properties in the configuration' {
        $null = Save-TestScan -Day 29
        $null = Save-TestScan -Day 30
        [System.IO.File]::WriteAllText((Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.config.psd1'), "@{ Diff = @{ Properties = 'Name' } }")

        (Compare-MiraScan).Changed.Length | Should-Be 0
    }
}
