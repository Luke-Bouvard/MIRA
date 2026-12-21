BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Get-DataRootWarning {
        # Calls Get-MiraDataRoot and returns the warnings it wrote.
        @(InModuleScope $MiraModuleName { Get-MiraDataRoot } 3>&1 | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraDataRoot' {
    AfterEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    }

    It 'returns the full path in MIRA_HOME' {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'custom'

        InModuleScope $MiraModuleName { Get-MiraDataRoot } | Should-Be (Join-Path -Path $TestDrive -ChildPath 'custom')
    }

    It 'drops a trailing separator from MIRA_HOME' {
        $expected = Join-Path -Path $TestDrive -ChildPath 'trailing'
        $env:MIRA_HOME = $expected + [System.IO.Path]::DirectorySeparatorChar

        InModuleScope $MiraModuleName { Get-MiraDataRoot } | Should-Be $expected
    }

    It 'uses LocalApplicationData/MIRA when MIRA_HOME is not set' {
        $env:MIRA_HOME = $null
        $expected = Join-Path -Path ([System.Environment]::GetFolderPath('LocalApplicationData')) -ChildPath 'MIRA'

        InModuleScope $MiraModuleName { Get-MiraDataRoot } | Should-Be $expected
    }

    It 'creates no folder' {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'not-created/deeper'

        $null = InModuleScope $MiraModuleName { Get-MiraDataRoot }

        Test-Path -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'not-created') | Should-BeFalse
    }

    It 'rejects a MIRA_HOME that is <Case> with CONFIG_INVALID' -ForEach @(
        @{ Case = 'relative'; Value = 'relative-home' }
        @{ Case = 'blank'; Value = '   ' }
        @{ Case = 'relative to the home folder'; Value = '~/mira' }
        @{ Case = 'outside the file system'; Value = 'Env:\MIRA_TEST_NOT_A_FOLDER' }
        @{ Case = 'on a PowerShell drive'; Value = 'MiraNoSuchDrive:\mira' }
    ) {
        $env:MIRA_HOME = $Value
        $record = $null

        try {
            $null = InModuleScope $MiraModuleName { Get-MiraDataRoot }
        } catch {
            $record = $_
        }

        $record | Should-NotBeNull
        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*MIRA_HOME '$Value' is not a full path*"
        $record.ErrorDetails.RecommendedAction | Should-BeLikeString '*full path of a folder*'
        "$record" | Should-BeLikeString "*not a full path. Set it to the full path*"
    }
}

Describe 'Get-MiraDataRoot on Unix with an existing MIRA_HOME' -Skip:$IsWindows {
    AfterEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    }

    It 'warns once when other users can read the folder and leaves its mode unchanged' {
        $env:MIRA_HOME = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'readable-home') -Mode '755'

        $firstWarning = Get-DataRootWarning
        $secondWarning = Get-DataRootWarning

        @($firstWarning).Count | Should-Be 1
        "$($firstWarning[0])" | Should-BeLikeString "*$env:MIRA_HOME*other users can read it (mode 755)*"
        "$($firstWarning[0])" | Should-BeLikeString '*MIRA does not change an existing folder*'
        @($secondWarning).Count | Should-Be 0
        [System.Convert]::ToString([int][System.IO.File]::GetUnixFileMode($env:MIRA_HOME), 8) | Should-Be '755'
    }

    It 'warns when other users can write to the folder' {
        $env:MIRA_HOME = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'writable-home') -Mode '733'

        $warnings = Get-DataRootWarning

        @($warnings).Count | Should-Be 1
        "$($warnings[0])" | Should-BeLikeString '*other users can write to it (mode 733)*'
        "$($warnings[0])" | Should-NotBeLikeString '*can read it*'
    }

    It 'warns when another user owns the folder' {
        $env:MIRA_HOME = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'foreign-home') -Mode '700'
        Mock Get-MiraCurrentUserId -ModuleName $MiraModuleName { [long]2147480000 }

        $warnings = Get-DataRootWarning

        @($warnings).Count | Should-Be 1
        "$($warnings[0])" | Should-BeLikeString "*it belongs to user * (uid $((Get-Item -LiteralPath $env:MIRA_HOME -Force).UnixStat.UserId))*"
    }

    It 'does not warn when the folder is private to the current user' {
        $env:MIRA_HOME = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'private-home') -Mode '700'

        @(Get-DataRootWarning).Count | Should-Be 0
    }

    It 'does not warn for an own symbolic link to a private folder' {
        $target = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'private-target') -Mode '700'
        $link = Join-Path -Path $TestDrive -ChildPath 'own-link'
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $target
        $env:MIRA_HOME = $link

        @(Get-DataRootWarning).Count | Should-Be 0
    }

    It 'checks the folder a symbolic link points to' {
        $target = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'readable-target') -Mode '755'
        $link = Join-Path -Path $TestDrive -ChildPath 'link-to-readable'
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $target
        $env:MIRA_HOME = $link

        $warnings = Get-DataRootWarning

        @($warnings).Count | Should-Be 1
        "$($warnings[0])" | Should-BeLikeString '*other users can read it (mode 755)*'
    }

    It 'warns when a symbolic link belongs to another user' {
        $target = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'foreign-link-target') -Mode '700'
        $link = Join-Path -Path $TestDrive -ChildPath 'foreign-link'
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $target
        $env:MIRA_HOME = $link
        Mock Get-MiraCurrentUserId -ModuleName $MiraModuleName { [long]2147480000 }

        $warnings = Get-DataRootWarning

        @($warnings).Count | Should-Be 1
        "$($warnings[0])" | Should-BeLikeString "*the symbolic link '$link' belongs to user *"
    }

    It 'follows a chain of links to the folder at its end' {
        $target = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'chain-target') -Mode '755'
        $middle = Join-Path -Path $TestDrive -ChildPath 'chain-middle'
        $null = New-Item -ItemType SymbolicLink -Path $middle -Target $target
        $first = Join-Path -Path $TestDrive -ChildPath 'chain-first'
        $null = New-Item -ItemType SymbolicLink -Path $first -Target $middle
        $env:MIRA_HOME = $first

        $warnings = Get-DataRootWarning

        @($warnings).Count | Should-Be 1
        "$($warnings[0])" | Should-BeLikeString '*other users can read it (mode 755)*'
        "$($warnings[0])" | Should-NotBeLikeString '*symbolic link*'
    }

    It 'names every link of a chain that belongs to another user' {
        $target = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'foreign-chain-target') -Mode '700'
        $middle = Join-Path -Path $TestDrive -ChildPath 'foreign-chain-middle'
        $null = New-Item -ItemType SymbolicLink -Path $middle -Target $target
        $first = Join-Path -Path $TestDrive -ChildPath 'foreign-chain-first'
        $null = New-Item -ItemType SymbolicLink -Path $first -Target $middle
        $env:MIRA_HOME = $first
        Mock Get-MiraCurrentUserId -ModuleName $MiraModuleName { [long]2147480000 }

        $warnings = Get-DataRootWarning

        "$($warnings[0])" | Should-BeLikeString "*the symbolic link '$first' belongs to*"
        "$($warnings[0])" | Should-BeLikeString "*the symbolic link '$middle' belongs to*"
    }

    It 'shows control and format characters in the name of MIRA_HOME as text' {
        $env:MIRA_HOME = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath "home`e[2J$([char]0x202E)x") -Mode '755'

        $warnings = Get-DataRootWarning

        @($warnings).Count | Should-Be 1
        "$($warnings[0])".Contains('home\u001B[2J\u202Ex') | Should-BeTrue
        "$($warnings[0])" | Should-NotMatchString '[\p{Cc}\p{Cf}]'
    }

    It 'shows control and format characters in the name of a link as text' {
        $target = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'escaped-chain-target') -Mode '700'
        $middle = Join-Path -Path $TestDrive -ChildPath "escaped`e[2J$([char]0x202E)middle"
        $null = New-Item -ItemType SymbolicLink -Path $middle -Target $target
        $first = Join-Path -Path $TestDrive -ChildPath 'escaped-chain-first'
        $null = New-Item -ItemType SymbolicLink -Path $first -Target $middle
        $env:MIRA_HOME = $first
        Mock Get-MiraCurrentUserId -ModuleName $MiraModuleName { [long]2147480000 }

        $warnings = Get-DataRootWarning

        @($warnings).Count | Should-Be 1
        "$($warnings[0])".Contains('escaped\u001B[2J\u202Emiddle') | Should-BeTrue
        "$($warnings[0])" | Should-NotMatchString '[\p{Cc}\p{Cf}]'
    }

    It 'stops when the current user is unknown (<Failure>), so a folder of root never counts as their own' -ForEach @(
        @{ Failure = 'NoTempFolder' }
        @{ Failure = 'UnreadableStatus' }
    ) {
        $env:MIRA_HOME = '/usr'

        $result = Invoke-MiraWithoutUserId -Command 'Get-MiraDataRoot' -Failure $Failure

        $result.ErrorId | Should-NotBe ''
        $result.Output | Should-Be ''
    }
}

Describe 'Get-MiraDataRoot on Windows' -Skip:(-not $IsWindows) {
    AfterEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    }

    It 'rejects the Windows relative path <Value> with CONFIG_INVALID' -ForEach @(
        @{ Value = 'C:relative' }
        @{ Value = '\rooted-without-drive' }
    ) {
        $env:MIRA_HOME = $Value
        $record = $null

        try {
            $null = InModuleScope $MiraModuleName { Get-MiraDataRoot }
        } catch {
            $record = $_
        }

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
    }
}
