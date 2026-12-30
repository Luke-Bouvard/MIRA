# Retention of plan section 5.7, with the JSON backend and real files under TestDrive.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME

    function Save-TestScan {
        # Saves a scan per day of December 2026, each of the given scope, and returns nothing.
        param([Parameter(Mandatory)] [int[]] $Day, [string[]] $Subnet = @('198.18.1.0/24'), [string[]] $Exclude = @())
        foreach ($number in $Day) {
            $snapshot = New-MiraTestSnapshot -ScanId ('202612{0:00}T080000Z-0000000a' -f $number)
            $snapshot.Parameters.Subnets = $Subnet
            $snapshot.Parameters.Exclude = $Exclude
            InModuleScope $MiraModuleName -Parameters @{ Snapshot = $snapshot } {
                param($Snapshot)
                $null = Save-MiraJsonSnapshot -Snapshot $Snapshot
            }
        }
    }

    function Get-TestDay {
        # The days whose snapshot is still there, oldest first.
        $files = @(Get-ChildItem -LiteralPath (Join-Path -Path $env:MIRA_HOME -ChildPath 'scans') -Filter '*.json' -File | Sort-Object -Property 'Name')
        , [object[]]@($files | ForEach-Object -Process { [int]$_.Name.Substring(6, 2) })
    }

    function Invoke-TestRetention {
        # Runs retention with a mocked log, or only describes it. Returns what it logged.
        param([Parameter(Mandatory)] [int] $SnapshotRetention, [switch] $Describe)
        InModuleScope $MiraModuleName -Parameters @{ SnapshotRetention = $SnapshotRetention; Describe = $Describe } {
            param($SnapshotRetention, $Describe)
            $script:RetentionLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:RetentionLog.Add([hashtable]$PesterBoundParameters) }
            Remove-MiraExpiredSnapshot -Backend 'Json' -SnapshotRetention $SnapshotRetention -WhatIf:$Describe | Should-BeNull
            $script:RetentionLog
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Remove-MiraExpiredSnapshot' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
    }

    It 'keeps the newest snapshots, removes the others and logs one SNAPSHOT_PRUNED entry' {
        Save-TestScan -Day 1, 2, 3, 4, 5

        $log = @(Invoke-TestRetention -SnapshotRetention 3)

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(3, 4, 5)
        $log.Count | Should-Be 1
        $log[0].EventCode | Should-Be 'SNAPSHOT_PRUNED'
        $log[0].ContainsKey('Case') | Should-BeFalse
        $log[0].ArgumentList[0] | Should-Be 2
        Assert-MiraTestSequence -Actual $log[0].Data['ScanIds'] -Expected @('20261202T080000Z-0000000a', '20261201T080000Z-0000000a')
    }

    It 'removes nothing with a retention of 0, which keeps all' {
        Save-TestScan -Day 1, 2, 3, 4

        @(Invoke-TestRetention -SnapshotRetention 0).Count | Should-Be 0

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(1, 2, 3, 4)
    }

    It 'removes and logs nothing when there are no more snapshots than the retention' {
        Save-TestScan -Day 1, 2, 3

        @(Invoke-TestRetention -SnapshotRetention 3).Count | Should-Be 0

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(1, 2, 3)
    }

    It 'keeps the two latest scans of each scope when two scopes are scanned in turn' {
        Save-TestScan -Day 1, 3, 5, 7 -Subnet '198.18.1.0/24', '198.18.2.0/24'
        Save-TestScan -Day 2, 4, 6, 8 -Subnet '198.18.3.0/24'

        $null = Invoke-TestRetention -SnapshotRetention 1

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(5, 6, 7, 8)
    }

    It 'keeps the two latest scans of a scope that was not scanned for a while' {
        Save-TestScan -Day 1, 2, 3 -Exclude '198.18.1.1'
        Save-TestScan -Day 4, 5, 6, 7

        $null = Invoke-TestRetention -SnapshotRetention 2

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(2, 3, 6, 7)
    }

    It 'treats the same subnets in another order as one scope' {
        Save-TestScan -Day 1, 3 -Subnet '198.18.1.0/24', '198.18.2.0/24'
        Save-TestScan -Day 2, 4 -Subnet '198.18.2.0/24', '198.18.1.0/24'

        $null = Invoke-TestRetention -SnapshotRetention 1

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(3, 4)
    }

    It 'never removes, and does not count, a file that List skips: <Reason>' -ForEach @(
        @{ Reason = 'a header ScanId that is not its name'; Name = '20261109T080000Z-0000000a.json'; Find = '"ScanId": "20261109T080000Z-0000000a"'; Replace = '"ScanId": "../../20261109T080000Z-0000000a"' }
        @{ Reason = 'a header field of the wrong type'; Name = '20261109T080000Z-0000000a.json'; Find = '"StartedAt": "2026-11-09T08:00:00.0000000Z"'; Replace = '"StartedAt": {}' }
        @{ Reason = 'text that is not JSON'; Name = '20261109T080000Z-0000000a.json'; Find = '{'; Replace = '' }
        @{ Reason = 'a name in upper case'; Name = '20261109T080000Z-0000000A.json'; Find = ''; Replace = '' }
        @{ Reason = 'a name that is no scan id'; Name = 'notes.json'; Find = ''; Replace = '' }
    ) {
        Save-TestScan -Day 1, 2, 3, 4
        $json = ConvertTo-Json -InputObject (New-MiraTestSnapshot -ScanId '20261109T080000Z-0000000a') -Depth 12
        if ($Find) {
            $json.Contains($Find) | Should-BeTrue
            $json = $json.Replace($Find, $Replace)
        }
        $path = Join-Path -Path $env:MIRA_HOME -ChildPath 'scans' -AdditionalChildPath $Name
        Set-Content -LiteralPath $path -Value $json

        $null = Invoke-TestRetention -SnapshotRetention 2

        Test-Path -LiteralPath $path | Should-BeTrue
        Remove-Item -LiteralPath $path
        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(3, 4)
    }

    It 'warns about a snapshot that it cannot remove, and removes the others' {
        Save-TestScan -Day 1, 2, 3, 4

        $log = InModuleScope $MiraModuleName {
            $script:RetentionLog = [System.Collections.Generic.List[hashtable]]::new()
            Mock Write-MiraLog { $script:RetentionLog.Add([hashtable]$PesterBoundParameters) }
            Mock Remove-MiraJsonSnapshot { throw [System.UnauthorizedAccessException]::new('Access is denied.') } -ParameterFilter { $ScanId -ceq '20261202T080000Z-0000000a' }
            Mock Remove-MiraJsonSnapshot { [System.IO.File]::Delete((Get-MiraJsonSnapshotPath -ScanId $ScanId)) }
            Remove-MiraExpiredSnapshot -Backend 'Json' -SnapshotRetention 2
            $script:RetentionLog
        }

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(2, 3, 4)
        Assert-MiraTestSequence -Actual @($log | ForEach-Object -Process { "$($_.EventCode) $($_['Case']) $($_['Level'])" }) -Expected @('SNAPSHOT_PRUNED Failed Warning', 'SNAPSHOT_PRUNED  ')
        Assert-MiraTestSequence -Actual $log[0].ArgumentList -Expected @('20261202T080000Z-0000000a', 'Access is denied.')
    }

    It 'never removes a file with a line feed at the end of the id' -Skip:$IsWindows {
        Save-TestScan -Day 1, 2, 3
        $path = Join-Path -Path $env:MIRA_HOME -ChildPath 'scans' -AdditionalChildPath "20261109T080000Z-0000000a`n.json"
        Set-Content -LiteralPath $path -Value (ConvertTo-Json -InputObject (New-MiraTestSnapshot -ScanId '20261109T080000Z-0000000a') -Depth 12)

        $null = Invoke-TestRetention -SnapshotRetention 2

        Test-Path -LiteralPath $path | Should-BeTrue
        Remove-Item -LiteralPath $path
        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(2, 3)
    }

    It 'removes nothing and warns once when scans/ is a symbolic link' -Skip:$IsWindows {
        Save-TestScan -Day 1, 2, 3, 4, 5
        $scans = Join-Path -Path $env:MIRA_HOME -ChildPath 'scans'
        $elsewhere = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        Move-Item -LiteralPath $scans -Destination $elsewhere
        $null = New-Item -ItemType SymbolicLink -Path $scans -Target $elsewhere

        $log = @(Invoke-TestRetention -SnapshotRetention 2)

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(1, 2, 3, 4, 5)
        Assert-MiraTestSequence -Actual @($log | ForEach-Object -Process { "$($_.EventCode) $($_['Case']) $($_['Level'])" }) -Expected @('SNAPSHOT_PRUNED Failed Warning')
        $log[0].ArgumentList[1] | Should-BeLikeString "*'$scans' is a symbolic link*"
    }

    It 'removes and logs nothing with -WhatIf' {
        Save-TestScan -Day 1, 2, 3

        @(Invoke-TestRetention -SnapshotRetention 1 -Describe).Count | Should-Be 0

        Assert-MiraTestSequence -Actual (Get-TestDay) -Expected @(1, 2, 3)
    }

    It 'fails when the snapshots cannot be listed' {
        $env:MIRA_HOME = 'relative/mira'

        $result = Invoke-MiraInNewProcess -Command 'Remove-MiraExpiredSnapshot -Backend Json -SnapshotRetention 1; "succeeded: $?"'

        $result.ErrorId | Should-BeLikeString 'CONFIG_INVALID,*'
        $result.Output | Should-Be 'succeeded: False'
    }

    It 'rejects a retention of <SnapshotRetention>' -ForEach @(
        @{ SnapshotRetention = -1 }
        @{ SnapshotRetention = 100001 }
    ) {
        { Invoke-TestRetention -SnapshotRetention $SnapshotRetention } | Should-Throw
    }
}
