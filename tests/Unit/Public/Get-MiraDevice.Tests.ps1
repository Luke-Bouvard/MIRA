BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $script:oldId = '20261229T101500Z-1a2b3c4d'
    $script:newId = '20261230T101500Z-1a2b3c4d'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraDevice' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
    }

    Context 'with two scans' {
        BeforeEach {
            # The older scan has only the router.
            $snapshot = New-MiraTestSnapshot -ScanId $oldId
            $snapshot.Devices = @($snapshot.Devices | Where-Object { $_.Name -eq 'rtr-1' })
            $null = Save-MiraTestSnapshot -Snapshot $snapshot
            $null = Save-MiraTestSnapshot -ScanId $newId
        }

        It 'returns every device of the latest scan' {
            $devices = @(Get-MiraDevice)

            Assert-MiraTestSequence -Actual @($devices.Id) -Expected @('ip:198.18.1.50', 'mac:00a0c9000001', 'mac:00a0c9000002', 'mac:00a0c9000099')
            $devices[0].PSObject.TypeNames[0] | Should-Be 'Mira.Device'
        }

        It 'returns the devices of the scan given with -ScanId' {
            Assert-MiraTestSequence -Actual @((Get-MiraDevice -ScanId $oldId).Id) -Expected @('mac:00a0c9000001')
        }

        It 'takes scans from Get-MiraScan through the pipeline' {
            $devices = @(Get-MiraScan | Get-MiraDevice -Name 'rtr-1')

            Assert-MiraTestSequence -Actual @($devices.LastSeen) -Expected @('2026-12-30T10:15:00.0000000Z', '2026-12-29T10:15:00.0000000Z')
        }

        It 'filters with <Filter>' -ForEach @(
            @{ Filter = @{ Name = 'RTR-*' }; Expected = @('mac:00a0c9000001') }
            @{ Filter = @{ Name = 'rtr' }; Expected = @() }
            # A device without a name shows its address.
            @{ Filter = @{ Name = '198.18.1.*' }; Expected = @('ip:198.18.1.50') }
            # The second address of the router.
            @{ Filter = @{ IPAddress = '198.18.10.1' }; Expected = @('mac:00a0c9000001') }
            # Exact: not 198.18.1.50 too.
            @{ Filter = @{ IPAddress = '198.18.1.5' }; Expected = @() }
            # The devices without a level do not count as level 0.
            @{ Filter = @{ Level = 0 }; Expected = @('mac:00a0c9000001') }
            @{ Filter = @{ Level = 2 }; Expected = @('mac:00a0c9000002') }
            @{ Filter = @{ Name = '*-1'; Level = 2 }; Expected = @('mac:00a0c9000002') }
        ) {
            $devices = @(Get-MiraDevice @Filter)

            Assert-MiraTestSequence -Actual @(foreach ($device in $devices) { $device.Id }) -Expected $Expected
        }

        It 'refuses an address with <Reason>' -ForEach @(
            @{ Reason = 'three numbers'; Address = '198.18.1' }
            @{ Reason = 'a number above 255'; Address = '198.18.1.300' }
            @{ Reason = 'a prefix length'; Address = '198.18.1.0/24' }
            @{ Reason = 'an escape sequence'; Address = "198.18.1.5$([char]0x1B)[2J" }
        ) {
            $message = Get-MiraTestErrorMessage -ScriptBlock { Get-MiraDevice -IPAddress $Address }

            $message | Should-BeLikeString "*parameter 'IPAddress'*is not an IPv4 address*such as*"
            $message.Contains([char]0x1B) | Should-BeFalse
        }

        It 'fails once for a name with a wildcard that is not complete' {
            $output = $null
            $problem = $null
            try { $output = Get-MiraDevice -Name 'rtr[' } catch { $problem = $_ }

            $output | Should-BeNull
            $problem.Exception.Message | Should-BeLikeString '*rtr`[*'
        }

        It 'reports a scan that is not stored or damaged, and goes on with the next' {
            $path = Join-Path -Path $env:MIRA_HOME -ChildPath "scans/$newId.json"
            [System.IO.File]::WriteAllText($path, '{')
            $scans = foreach ($scanId in @('20260101T000000Z-1a2b3c4d', $newId, $oldId)) { [pscustomobject]@{ ScanId = $scanId } }

            # -ErrorAction, because the build runs the tests with the preference Stop.
            $output = @($scans | Get-MiraDevice -ErrorAction Continue 2>&1)

            $output.Count | Should-Be 3
            $output[0].FullyQualifiedErrorId | Should-Be 'SNAPSHOT_NOT_FOUND,Get-MiraDevice'
            $output[1].FullyQualifiedErrorId | Should-Be 'SNAPSHOT_INVALID,Get-MiraDevice'
            $output[2].Id | Should-Be 'mac:00a0c9000001'
        }

        It 'says to update MIRA for a listed scan of a newer version, and goes on with the next' {
            $path = Join-Path -Path $env:MIRA_HOME -ChildPath "scans/$newId.json"
            [System.IO.File]::WriteAllText($path, [System.IO.File]::ReadAllText($path).Replace('"SchemaVersion": 1,', '"SchemaVersion": 99,'))

            $output = @(Get-MiraScan | Get-MiraDevice -ErrorAction Continue 2>&1)

            $output.Count | Should-Be 2
            $output[0].FullyQualifiedErrorId | Should-Be 'SNAPSHOT_VERSION_UNSUPPORTED,Get-MiraDevice'
            $output[0].ErrorDetails.RecommendedAction | Should-BeLikeString '*Update MIRA*'
            $output[1].Id | Should-Be 'mac:00a0c9000001'
        }
    }

    It 'fails with an explanation when there are no scans' {
        $output = @(Get-MiraDevice -ErrorAction Continue 2>&1)

        $output.Count | Should-Be 1
        $output[0].FullyQualifiedErrorId | Should-Be 'SNAPSHOT_NOT_FOUND,Get-MiraDevice'
        $output[0].ErrorDetails.Message | Should-BeLikeString '*no stored scan*Start-MiraScan*'
    }

    It 'returns nothing when Get-MiraScan has no scans to pass on' {
        @(Get-MiraScan | Get-MiraDevice 2>&1).Count | Should-Be 0
    }
}
