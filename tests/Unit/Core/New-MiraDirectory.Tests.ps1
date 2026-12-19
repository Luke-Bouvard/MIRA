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

Describe 'New-MiraDirectory' {
    It 'creates the folder and every missing parent' {
        $path = Join-Path -Path $TestDrive -ChildPath 'both/one/two'

        InModuleScope $MiraModuleName -Parameters @{ Path = $path } { param($Path) New-MiraDirectory -Path $Path }

        Test-Path -LiteralPath $path -PathType Container | Should-BeTrue
    }

    It 'returns nothing' {
        $path = Join-Path -Path $TestDrive -ChildPath 'quiet'

        $result = InModuleScope $MiraModuleName -Parameters @{ Path = $path } { param($Path) New-MiraDirectory -Path $Path }

        $result | Should-BeNull
    }

    It 'accepts a folder that already exists' {
        $path = Join-Path -Path $TestDrive -ChildPath 'twice'

        InModuleScope $MiraModuleName -Parameters @{ Path = $path } {
            param($Path)
            New-MiraDirectory -Path $Path
            New-MiraDirectory -Path $Path
        }

        Test-Path -LiteralPath $path -PathType Container | Should-BeTrue
    }

    It 'creates nothing with -WhatIf' {
        $path = Join-Path -Path $TestDrive -ChildPath 'whatif/inner'

        InModuleScope $MiraModuleName -Parameters @{ Path = $path } { param($Path) New-MiraDirectory -Path $Path -WhatIf }

        Test-Path -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'whatif') | Should-BeFalse
    }

    It 'rejects a relative path and names an example' {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName { New-MiraDirectory -Path 'relative/folder' }
        }

        $message | Should-BeLikeString '*relative/folder*full path*'
    }

    It 'fails when a file is in the way' {
        $file = Join-Path -Path $TestDrive -ChildPath 'blocker'
        Set-Content -LiteralPath $file -Value 'not a folder'

        {
            InModuleScope $MiraModuleName -Parameters @{ Path = (Join-Path -Path $file -ChildPath 'child') } {
                param($Path)
                New-MiraDirectory -Path $Path
            }
        } | Should-Throw

        Test-Path -LiteralPath $file -PathType Leaf | Should-BeTrue
    }
}

Describe 'New-MiraDirectory on Unix' -Skip:$IsWindows {
    BeforeAll {
        $script:privateMode = [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute'
        $script:openMode = [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute, GroupRead, GroupExecute, OtherRead, OtherExecute'
    }

    It 'creates every missing folder with mode 700' {
        $top = Join-Path -Path $TestDrive -ChildPath 'unix-new'
        $path = Join-Path -Path $top -ChildPath 'logs/20261215'

        InModuleScope $MiraModuleName -Parameters @{ Path = $path } { param($Path) New-MiraDirectory -Path $Path }

        foreach ($folder in @($top, (Join-Path -Path $top -ChildPath 'logs'), $path)) {
            [System.IO.File]::GetUnixFileMode($folder) | Should-Be $privateMode -Because $folder
        }
    }

    It 'leaves the mode of folders that already exist unchanged' {
        $parent = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'unix-existing') -Mode '755'
        $child = Join-Path -Path $parent -ChildPath 'scans'

        InModuleScope $MiraModuleName -Parameters @{ Path = $child } { param($Path) New-MiraDirectory -Path $Path }
        InModuleScope $MiraModuleName -Parameters @{ Path = $parent } { param($Path) New-MiraDirectory -Path $Path }

        [System.IO.File]::GetUnixFileMode($parent) | Should-Be $openMode
        [System.IO.File]::GetUnixFileMode($child) | Should-Be $privateMode
    }

    It 'creates the data root from MIRA_HOME with mode 700' {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'unix-home/mira'
        try {
            InModuleScope $MiraModuleName { New-MiraDirectory -Path (Get-MiraDataRoot) }

            foreach ($folder in @((Join-Path -Path $TestDrive -ChildPath 'unix-home'), $env:MIRA_HOME)) {
                [System.IO.File]::GetUnixFileMode($folder) | Should-Be $privateMode -Because $folder
            }
        } finally {
            $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
        }
    }

    It 'checks every folder it creates and no folder that existed' {
        $parent = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'checked') -Mode '755'
        $path = Join-Path -Path $parent -ChildPath 'one/two'
        Mock Assert-MiraPrivateDirectory -ModuleName $MiraModuleName { }

        InModuleScope $MiraModuleName -Parameters @{ Path = $path } { param($Path) New-MiraDirectory -Path $Path }

        Should -Invoke Assert-MiraPrivateDirectory -ModuleName $MiraModuleName -Times 2 -Exactly
        Should -Invoke Assert-MiraPrivateDirectory -ModuleName $MiraModuleName -Times 0 -Exactly -ParameterFilter { $Path -eq $parent }
    }

    It 'fails with STORAGE_FOLDER_UNSAFE when a new folder does not belong to the current user' {
        $path = Join-Path -Path $TestDrive -ChildPath 'taken'
        Mock Get-MiraCurrentUserId -ModuleName $MiraModuleName { [long]2147480000 }
        $record = $null

        try {
            InModuleScope $MiraModuleName -Parameters @{ Path = $path } { param($Path) New-MiraDirectory -Path $Path }
        } catch {
            $record = $_
        }

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'STORAGE_FOLDER_UNSAFE'
        $record.Exception.Message | Should-BeLikeString "*'$path'*belongs to user*"
    }

    It 'creates nothing in a folder that it refuses, also without a try around the call' {
        $refused = Join-Path -Path $TestDrive -ChildPath 'refused'

        # Another id for the current user, so every new folder seems to belong to someone else.
        $result = Invoke-MiraInNewProcess -Command "function script:Get-MiraCurrentUserId { [long]2147480000 }; New-MiraDirectory -Path '$refused/one/two'"

        $result.ErrorId | Should-BeLikeString 'STORAGE_FOLDER_UNSAFE*'
        @(Get-ChildItem -LiteralPath $refused -Force).Count | Should-Be 0
    }

    It 'accepts a new folder under a setgid parent and keeps it private' {
        $parent = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'setgid') -Mode '2755'
        $child = Join-Path -Path $parent -ChildPath 'scans'

        InModuleScope $MiraModuleName -Parameters @{ Path = $child } { param($Path) New-MiraDirectory -Path $Path }

        ([int][System.IO.File]::GetUnixFileMode($child) -band 0x1FF) | Should-Be 0x1C0
    }

    It 'fails on a dangling symbolic link and creates nothing through it' {
        $target = Join-Path -Path $TestDrive -ChildPath 'link-target-missing'
        $link = Join-Path -Path $TestDrive -ChildPath 'dangling'
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $target

        {
            InModuleScope $MiraModuleName -Parameters @{ Path = (Join-Path -Path $link -ChildPath 'child') } {
                param($Path)
                New-MiraDirectory -Path $Path
            }
        } | Should-Throw

        Test-Path -LiteralPath $target | Should-BeFalse
    }
}
