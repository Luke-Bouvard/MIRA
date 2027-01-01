BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME

    function Write-TestFile {
        # Creates a file under the data root, with its folder, and returns its path.
        param([Parameter(Mandatory)] [string] $RelativePath, [string] $Text = 'x')
        $path = Join-Path -Path $env:MIRA_HOME -ChildPath $RelativePath
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $Text)
        $path
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraScan' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
    }

    Context 'with three scans' {
        BeforeEach {
            $script:scanIds = @('20261230T101500Z-1a2b3c4d', '20261229T101500Z-1a2b3c4d', '20261228T101500Z-1a2b3c4d')
            foreach ($scanId in $scanIds) { $null = Save-MiraTestSnapshot -ScanId $scanId }
        }

        It 'lists every scan, newest first' {
            $scans = @(Get-MiraScan)

            Assert-MiraTestSequence -Actual @($scans.ScanId) -Expected $scanIds
            $scans[0].PSObject.TypeNames[0] | Should-Be 'Mira.ScanSummary'
            $scans[0].DevicesFound | Should-Be 3
        }

        It 'returns the newest scans with -First' {
            Assert-MiraTestSequence -Actual @((Get-MiraScan -First 2).ScanId) -Expected $scanIds[0..1]
            Assert-MiraTestSequence -Actual @((Get-MiraScan -First 9).ScanId) -Expected $scanIds
        }

        It 'returns one scan with -ScanId' {
            Assert-MiraTestSequence -Actual @((Get-MiraScan -ScanId $scanIds[1]).ScanId) -Expected @($scanIds[1])
        }

        It 'stops without an error when the next command needs no more scans' {
            $scan = Get-MiraScan | Select-Object -First 1

            $scan.ScanId | Should-Be $scanIds[0]
        }

        It 'does not take -ScanId together with -First' {
            { Get-MiraScan -ScanId $scanIds[0] -First 1 } | Should-Throw -FullyQualifiedErrorId 'AmbiguousParameterSet,Get-MiraScan'
        }

        It 'gives the paths of the report, the CSV file and the log that exist' {
            $report = Write-TestFile -RelativePath "reports/$($scanIds[0]).html"
            $csv = Write-TestFile -RelativePath "reports/$($scanIds[0]).csv"
            $log = Write-TestFile -RelativePath "logs/20261230/$($scanIds[0]).jsonl"

            $scans = @(Get-MiraScan)

            $scans[0].ReportPath | Should-Be $report
            $scans[0].CsvPath | Should-Be $csv
            $scans[0].LogPath | Should-Be $log
            foreach ($name in @('ReportPath', 'CsvPath', 'LogPath')) { $scans[1].$name | Should-BeNull }
        }

        It 'does not know what changed since the scan before: Added, Removed and Changed are $null' {
            $scan = Get-MiraScan -First 1

            foreach ($name in @('Added', 'Removed', 'Changed')) { $scan.$name | Should-BeNull }
        }

        It 'gives one error for a scan that is not stored, which stops with -ErrorAction Stop' {
            # -ErrorAction, because the build runs the tests with the preference Stop.
            $output = @(Get-MiraScan -ScanId '20260101T000000Z-1a2b3c4d' -ErrorAction Continue 2>&1)

            $output.Count | Should-Be 1
            $output[0].FullyQualifiedErrorId | Should-Be 'SNAPSHOT_NOT_FOUND,Get-MiraScan'
            $output[0].Exception.Message | Should-BeLikeString '*20260101T000000Z-1a2b3c4d*'
            { Get-MiraScan -ScanId '20260101T000000Z-1a2b3c4d' -ErrorAction Stop } | Should-Throw
        }

        It 'warns about a damaged scan and lists the others' {
            $null = Write-TestFile -RelativePath "scans/$($scanIds[1]).json" -Text '{'

            $output = @(Get-MiraScan 3>&1)

            $output.Count | Should-Be 3
            $output[0].ScanId | Should-Be $scanIds[0]
            Should-HaveType -Actual $output[1] -Expected ([System.Management.Automation.WarningRecord])
            $output[1].Message | Should-BeLikeString "*$($scanIds[1])*"
            $output[2].ScanId | Should-Be $scanIds[2]
        }

        It 'names the damaged file when that scan is asked for' {
            $path = Write-TestFile -RelativePath "scans/$($scanIds[1]).json" -Text '{'

            $output = @(Get-MiraScan -ScanId $scanIds[1] -ErrorAction Continue 2>&1 3>&1)

            $output.Count | Should-Be 1
            $output[0].FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Get-MiraScan'
            $output[0].Exception.Message.Contains($path) | Should-BeTrue
        }

        It 'does not warn about another scan that is damaged when one scan is asked for' {
            $null = Write-TestFile -RelativePath "scans/$($scanIds[0]).json" -Text '{'

            $output = @(Get-MiraScan -ScanId $scanIds[1] 3>&1)

            $output.Count | Should-Be 1
            $output[0].ScanId | Should-Be $scanIds[1]
        }
    }

    It 'returns nothing, without an error, when there are no scans' {
        $output = @(Get-MiraScan 3>&1)

        $output.Count | Should-Be 0
    }

    It 'stops when the configuration is not valid' {
        # The save creates a private data root.
        $null = Save-MiraTestSnapshot
        $null = Write-TestFile -RelativePath 'mira.config.psd1' -Text "@{ Storage = @{ Backend = 'Paper' } }"

        { Get-MiraScan } | Should-Throw -ExceptionMessage '*Storage.Backend*'
    }
}
