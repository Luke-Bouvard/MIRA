BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME

    # Creates logs/<name> under the data root with one log file in it, and returns its path.
    function Initialize-TestLogFolder {
        param([string] $Name)
        $folder = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath $Name
        InModuleScope $MiraModuleName -Parameters @{ Path = $folder } {
            param($Path)
            New-MiraDirectory -Path (Get-MiraDataRoot)
            New-MiraDirectory -Path $Path
        }
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'scan.jsonl') -Value '{}'
        $folder
    }

    # The name of the log folder of the day that lies the given number of days before today (UTC).
    function Get-TestDayName {
        param([int] $DaysAgo)
        [datetime]::UtcNow.Date.AddDays(-$DaysAgo).ToString('yyyyMMdd', [cultureinfo]::InvariantCulture)
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Remove-MiraExpiredLog' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ('mira-{0:x8}' -f (Get-Random))
    }

    It 'removes log folders older than the retention and keeps the others' {
        $old = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 31)
        $older = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 400)
        $edge = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 30)
        $today = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 0)

        InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 30 }

        Test-Path -LiteralPath $old | Should-BeFalse
        Test-Path -LiteralPath $older | Should-BeFalse
        Test-Path -LiteralPath $edge | Should-BeTrue
        Test-Path -LiteralPath $today | Should-BeTrue
    }

    It 'keeps folders and files whose name is not a date: <Name>' -ForEach @(
        @{ Name = 'notes' }
        @{ Name = '20250231' }
        @{ Name = '2025010' }
        @{ Name = '202501011' }
    ) {
        $folder = Initialize-TestLogFolder -Name $Name
        $file = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath '20200101.jsonl'
        Set-Content -LiteralPath $file -Value '{}'

        InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 1 }

        Test-Path -LiteralPath $folder | Should-BeTrue
        Test-Path -LiteralPath $file | Should-BeTrue
    }

    It 'does nothing when there is no logs folder' {
        InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 30 }

        Test-Path -LiteralPath $env:MIRA_HOME | Should-BeFalse
    }

    It 'stops when MIRA_HOME <Cause>, also without a try around the call' -ForEach @(
        @{ Cause = 'is refused'; Setup = ''; ErrorId = 'CONFIG_INVALID*' }
        @{ Cause = 'is on a missing drive'; Setup = 'function script:Get-MiraDataRoot { "nodrive:/mira" }; '; ErrorId = 'DriveNotFound*' }
    ) {
        $env:MIRA_HOME = 'relative/mira'

        $result = Invoke-MiraInNewProcess -Command ($Setup + 'Remove-MiraExpiredLog -RetentionDays 30; "succeeded: $?"')

        $result.ErrorId | Should-BeLikeString $ErrorId
        $result.Output | Should-Be 'succeeded: False'
    }

    It 'removes nothing with -WhatIf' {
        $old = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 90)

        InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 30 -WhatIf }

        Test-Path -LiteralPath $old | Should-BeTrue
    }

    It 'rejects a retention of <Days> days' -ForEach @(
        @{ Days = 0 }
        @{ Days = 3651 }
    ) {
        { InModuleScope $MiraModuleName -Parameters @{ Days = $Days } { param($Days) Remove-MiraExpiredLog -RetentionDays $Days } } | Should-Throw
    }
}

Describe 'Remove-MiraExpiredLog on Unix' -Skip:$IsWindows {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ('mira-{0:x8}' -f (Get-Random))
    }

    It 'removes nothing and warns when the logs folder is a symbolic link' {
        $elsewhere = Join-Path -Path $TestDrive -ChildPath ('elsewhere-{0:x8}' -f (Get-Random))
        $old = Join-Path -Path $elsewhere -ChildPath (Get-TestDayName -DaysAgo 90)
        $null = New-Item -ItemType Directory -Path $old
        Set-Content -LiteralPath (Join-Path -Path $old -ChildPath 'scan.jsonl') -Value '{}'
        InModuleScope $MiraModuleName { New-MiraDirectory -Path (Get-MiraDataRoot) }
        $logs = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs'
        $null = New-Item -ItemType SymbolicLink -Path $logs -Target $elsewhere

        $warnings = InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 30 3>&1 }

        Test-Path -LiteralPath (Join-Path -Path $old -ChildPath 'scan.jsonl') | Should-BeTrue
        @($warnings).Count | Should-Be 1
        $warnings[0].Message | Should-BeLikeString "MIRA removes no old logs: the folder '$logs' is a symbolic link or belongs to another user.*"
    }

    It 'removes nothing and warns when the logs folder belongs to another user' {
        $old = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 90)

        $warnings = InModuleScope $MiraModuleName {
            # Another owner cannot be produced here, so the current user gets another id.
            Mock Get-MiraCurrentUserId { [long]4242 }
            Remove-MiraExpiredLog -RetentionDays 30 3>&1
        }

        Test-Path -LiteralPath $old | Should-BeTrue
        @($warnings | Where-Object { $_.Message -like 'MIRA removes no old logs:*' }).Count | Should-Be 1
    }

    It 'removes nothing when the current user is unknown (<Failure>)' -ForEach @(
        @{ Failure = 'NoTempFolder' }
        @{ Failure = 'UnreadableStatus' }
    ) {
        $old = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 90)

        # The path was checked before, as in a session that has already used the data root.
        $result = Invoke-MiraWithoutUserId -Command '$null = $script:MiraDataRootChecked.Add($env:MIRA_HOME); Remove-MiraExpiredLog -RetentionDays 30' -Failure $Failure

        $result.ErrorId | Should-NotBe ''
        Test-Path -LiteralPath $old | Should-BeTrue
    }

    It 'keeps a symbolic link with the name of an old day, and what it points to' {
        $target = Initialize-TestLogFolder -Name 'elsewhere'
        $link = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath (Get-TestDayName -DaysAgo 90)
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $target

        InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 30 }

        Test-Path -LiteralPath $link | Should-BeTrue
        Test-Path -LiteralPath (Join-Path -Path $target -ChildPath 'scan.jsonl') | Should-BeTrue
    }

    It 'removes a symbolic link inside an old folder, but not what it points to' {
        $outside = Initialize-TestLogFolder -Name 'outside'
        $old = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 90)
        $null = New-Item -ItemType SymbolicLink -Path (Join-Path -Path $old -ChildPath 'link') -Target $outside

        InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 30 }

        Test-Path -LiteralPath $old | Should-BeFalse
        Test-Path -LiteralPath (Join-Path -Path $outside -ChildPath 'scan.jsonl') | Should-BeTrue
    }

    It 'warns with LOG_PRUNE_FAILED when a folder cannot be removed, and goes on with the next' {
        $stuck = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 90)
        $next = Initialize-TestLogFolder -Name (Get-TestDayName -DaysAgo 91)
        $locked = Join-Path -Path $stuck -ChildPath 'locked'
        $null = New-Item -ItemType Directory -Path $locked
        Set-Content -LiteralPath (Join-Path -Path $locked -ChildPath 'scan.jsonl') -Value '{}'
        [System.IO.File]::SetUnixFileMode($locked, [System.IO.UnixFileMode]'UserRead, UserExecute')
        try {
            $warnings = InModuleScope $MiraModuleName { Remove-MiraExpiredLog -RetentionDays 30 3>&1 }
        } finally {
            [System.IO.File]::SetUnixFileMode($locked, [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
        }

        @($warnings).Count | Should-Be 1
        $warnings[0].Message | Should-BeLikeString "MIRA could not remove the old log folder '$stuck':*"
        Test-Path -LiteralPath $next | Should-BeFalse
    }
}
