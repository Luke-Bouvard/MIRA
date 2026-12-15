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

    It 'resolves a relative MIRA_HOME against the current PowerShell location' {
        $env:MIRA_HOME = 'relative-home'
        Push-Location -LiteralPath $TestDrive
        try {
            $result = InModuleScope $MiraModuleName { Get-MiraDataRoot }
        } finally {
            Pop-Location
        }

        $result | Should-Be (Join-Path -Path $TestDrive -ChildPath 'relative-home')
    }

    It 'uses LocalApplicationData/MIRA when MIRA_HOME is <Case>' -ForEach @(
        @{ Case = 'not set'; Value = $null }
        @{ Case = 'blank'; Value = '   ' }
    ) {
        $env:MIRA_HOME = $Value
        $expected = Join-Path -Path ([System.Environment]::GetFolderPath('LocalApplicationData')) -ChildPath 'MIRA'

        InModuleScope $MiraModuleName { Get-MiraDataRoot } | Should-Be $expected
    }

    It 'creates no folder' {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'not-created/deeper'

        $null = InModuleScope $MiraModuleName { Get-MiraDataRoot }

        Test-Path -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'not-created') | Should-BeFalse
    }

    It 'rejects a MIRA_HOME outside the file system' {
        $env:MIRA_HOME = 'Env:\MIRA_TEST_NOT_A_FOLDER'

        $message = Get-MiraTestErrorMessage -ScriptBlock { InModuleScope $MiraModuleName { Get-MiraDataRoot } }

        $message | Should-BeLikeString '*MIRA_HOME*file system*'
    }
}

Describe 'Get-MiraDataRoot on Unix with an existing MIRA_HOME' -Skip:$IsWindows {
    BeforeAll {
        $script:openMode = [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute, GroupRead, GroupExecute, OtherRead, OtherExecute'
        $script:privateMode = [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute'
    }

    AfterEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    }

    It 'warns once when the folder is readable by other users and leaves its mode unchanged' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'shared-home'
        $null = [System.IO.Directory]::CreateDirectory($folder, $openMode)
        $env:MIRA_HOME = $folder

        $firstWarning = @(InModuleScope $MiraModuleName { Get-MiraDataRoot } 3>&1 | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] })
        $secondWarning = @(InModuleScope $MiraModuleName { Get-MiraDataRoot } 3>&1 | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] })

        @($firstWarning).Count | Should-Be 1
        "$($firstWarning[0])" | Should-BeLikeString "*$folder*755*"
        @($secondWarning).Count | Should-Be 0
        [System.IO.File]::GetUnixFileMode($folder) | Should-Be $openMode
    }

    It 'does not warn when only the user can read the folder' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'private-home'
        $null = [System.IO.Directory]::CreateDirectory($folder, $privateMode)
        $env:MIRA_HOME = $folder

        $warnings = @(InModuleScope $MiraModuleName { Get-MiraDataRoot } 3>&1 | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] })

        @($warnings).Count | Should-Be 0
    }
}
