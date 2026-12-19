BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'New-MiraScanId' {
    It 'returns an id in the format of plan section 5.3, for the current time' {
        $before = [datetime]::UtcNow
        $id = InModuleScope $MiraModuleName { New-MiraScanId }
        $after = [datetime]::UtcNow

        ($id -cmatch '\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\z') | Should-BeTrue
        $stamp = $id.Substring(0, 16)
        ([string]::CompareOrdinal($stamp, $before.ToString("yyyyMMdd'T'HHmmss'Z'", [cultureinfo]::InvariantCulture)) -ge 0) | Should-BeTrue
        ([string]::CompareOrdinal($stamp, $after.ToString("yyyyMMdd'T'HHmmss'Z'", [cultureinfo]::InvariantCulture)) -le 0) | Should-BeTrue
    }

    It 'writes the start time of the scan in UTC' {
        $id = InModuleScope $MiraModuleName {
            New-MiraScanId -StartedAt ([System.DateTimeOffset]::new(2026, 12, 19, 1, 2, 3, [timespan]::FromHours(2)))
        }

        $id.Substring(0, 17) | Should-Be '20261218T230203Z-'
    }

    It 'gives two scans that start in the same second different ids' {
        $ids = InModuleScope $MiraModuleName {
            $startedAt = [System.DateTimeOffset]::UtcNow
            foreach ($number in 1..20) { New-MiraScanId -StartedAt $startedAt }
        }

        @($ids | Sort-Object -Unique).Count | Should-Be 20
    }

    It 'uses the Gregorian calendar, whatever the culture' {
        $previous = [cultureinfo]::CurrentCulture
        try {
            [cultureinfo]::CurrentCulture = [cultureinfo]::GetCultureInfo('th-TH')
            $id = InModuleScope $MiraModuleName { New-MiraScanId -StartedAt ([System.DateTimeOffset]::new(2026, 12, 19, 10, 15, 0, [timespan]::Zero)) }
        } finally {
            [cultureinfo]::CurrentCulture = $previous
        }

        $id.Substring(0, 17) | Should-Be '20261219T101500Z-'
    }

    It 'is accepted by Open-MiraLog' {
        $path = InModuleScope $MiraModuleName {
            $null = Open-MiraLog -ScanId (New-MiraScanId) -Level 'Information'
            try { $script:MiraLog.Path } finally { Close-MiraLog }
        }

        $path | Should-BeLikeString '*.jsonl'
    }
}
