BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Test-MiraTestFileHeld {
        # True when another handle holds the file, so this process cannot open it with FileShare.None.
        param([Parameter(Mandatory)] [string] $Path)

        try {
            [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None).Dispose()
            $false
        } catch [System.IO.IOException] {
            $true
        }
    }
}

AfterAll {
    InModuleScope $MiraModuleName { Unlock-MiraDataStore }
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Lock-MiraDataStore' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $script:lockPath = Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.lock'
    }

    AfterEach {
        InModuleScope $MiraModuleName { Unlock-MiraDataStore }
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    }

    It 'creates the data root and mira.lock in it, and returns nothing' {
        $result = InModuleScope $MiraModuleName { Lock-MiraDataStore }

        $result | Should-BeNull
        Test-Path -LiteralPath $lockPath -PathType Leaf | Should-BeTrue
    }

    It 'fails a second lock attempt with SCAN_LOCKED that names the lock file' {
        $record = InModuleScope $MiraModuleName {
            Lock-MiraDataStore
            try {
                Lock-MiraDataStore
            } catch {
                $_
            }
        }

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'SCAN_LOCKED'
        $record.CategoryInfo.Category | Should-Be ([System.Management.Automation.ErrorCategory]::ResourceBusy)
        $record.Exception.Message | Should-BeLikeString "*'$lockPath'*"
        $record.ErrorDetails.RecommendedAction | Should-NotBeNull
    }

    It 'keeps the first lock after a second attempt failed' {
        InModuleScope $MiraModuleName {
            Lock-MiraDataStore
            try {
                Lock-MiraDataStore
            } catch {
                Write-Verbose -Message 'expected SCAN_LOCKED'
            }
        }

        Test-MiraTestFileHeld -Path $lockPath | Should-BeTrue
    }

    It 'fails with SCAN_LOCKED when another handle holds mira.lock' {
        $null = Initialize-MiraTestFolder -Path $env:MIRA_HOME -Mode '700'
        $handle = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try {
            $record = InModuleScope $MiraModuleName {
                try {
                    Lock-MiraDataStore
                } catch {
                    $_
                }
            }
        } finally {
            $handle.Dispose()
        }

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'SCAN_LOCKED'
        $record.Exception.InnerException | Should-HaveType ([System.IO.IOException])
    }

    It 'fails with SCAN_LOCKED in a second PowerShell process while this one holds the lock' {
        InModuleScope $MiraModuleName { Lock-MiraDataStore }
        # The manifest path goes to the child through the environment, never into the command text.
        $env:MIRA_TEST_MANIFEST = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/$MiraModuleName.psd1"
        $command = 'try { & (Import-Module -Name $env:MIRA_TEST_MANIFEST -PassThru) { Lock-MiraDataStore }; ''locked'' } catch { ($_.FullyQualifiedErrorId -split '','')[0] }'
        try {
            $output = & ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -NoProfile -NonInteractive -Command $command
        } finally {
            Remove-Item -Path 'Env:MIRA_TEST_MANIFEST'
        }

        @($output)[-1] | Should-Be 'SCAN_LOCKED'
    }

    It 'locks again after Unlock-MiraDataStore and keeps mira.lock' {
        InModuleScope $MiraModuleName {
            Lock-MiraDataStore
            Unlock-MiraDataStore
        }
        Test-Path -LiteralPath $lockPath -PathType Leaf | Should-BeTrue

        InModuleScope $MiraModuleName { Lock-MiraDataStore }

        Test-MiraTestFileHeld -Path $lockPath | Should-BeTrue
    }

    It 'leaves the content of an existing mira.lock unchanged' {
        $null = Initialize-MiraTestFolder -Path $env:MIRA_HOME -Mode '700'
        Set-Content -LiteralPath $lockPath -Value 'left by an earlier scan' -NoNewline

        InModuleScope $MiraModuleName { Lock-MiraDataStore }
        InModuleScope $MiraModuleName { Unlock-MiraDataStore }

        Get-Content -LiteralPath $lockPath -Raw | Should-Be 'left by an earlier scan'
    }

    It 'fails with the error of the file system, not SCAN_LOCKED, when mira.lock is a folder' {
        $null = Initialize-MiraTestFolder -Path $env:MIRA_HOME -Mode '700'
        $null = Initialize-MiraTestFolder -Path $lockPath -Mode '700'

        $record = InModuleScope $MiraModuleName {
            try {
                Lock-MiraDataStore
            } catch {
                $_
            }
        }

        $record | Should-NotBeNull
        $record.FullyQualifiedErrorId | Should-NotBeLikeString 'SCAN_LOCKED*'
        InModuleScope $MiraModuleName { $null -eq $script:MiraDataStoreLock } | Should-BeTrue
    }
}

Describe 'Unlock-MiraDataStore' {
    It 'does nothing when no lock is held' {
        $result = InModuleScope $MiraModuleName {
            Unlock-MiraDataStore
            Unlock-MiraDataStore
        }

        $result | Should-BeNull
    }

    It 'releases the lock for other programs' {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'unlock'
        try {
            InModuleScope $MiraModuleName {
                Lock-MiraDataStore
                Unlock-MiraDataStore
            }

            $path = Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.lock'
            Test-MiraTestFileHeld -Path $path | Should-BeFalse
        } finally {
            $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
        }
    }
}

Describe 'Lock-MiraDataStore on Unix' -Skip:$IsWindows {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $script:lockPath = Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.lock'
    }

    AfterEach {
        InModuleScope $MiraModuleName { Unlock-MiraDataStore }
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    }

    It 'creates mira.lock with mode 600 and the data root with mode 700' {
        InModuleScope $MiraModuleName { Lock-MiraDataStore }

        [System.IO.File]::GetUnixFileMode($lockPath) | Should-Be ([System.IO.UnixFileMode]'UserRead, UserWrite')
        [System.IO.File]::GetUnixFileMode($env:MIRA_HOME) | Should-Be ([System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
    }

    It 'leaves the mode of an existing mira.lock unchanged' {
        $null = Initialize-MiraTestFolder -Path $env:MIRA_HOME -Mode '700'
        Set-Content -LiteralPath $lockPath -Value '' -NoNewline
        [System.IO.File]::SetUnixFileMode($lockPath, [System.IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead')

        InModuleScope $MiraModuleName { Lock-MiraDataStore }

        [System.IO.File]::GetUnixFileMode($lockPath) | Should-Be ([System.IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead')
    }

    It 'stops with STORAGE_FOLDER_UNSAFE and creates no mira.lock when the new data root is not private' {
        Mock Get-MiraCurrentUserId -ModuleName $MiraModuleName { [long]2147480000 }

        $record = InModuleScope $MiraModuleName {
            try {
                Lock-MiraDataStore
            } catch {
                $_
            }
        }

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'STORAGE_FOLDER_UNSAFE'
        Test-Path -LiteralPath $lockPath | Should-BeFalse
    }

    It 'takes no lock in a new data root that it refuses, also without a try around the call' {
        # Another id for the current user, so the new data root seems to belong to someone else.
        $result = Invoke-MiraInNewProcess -Command 'function script:Get-MiraCurrentUserId { [long]2147480000 }; Lock-MiraDataStore; "held: $($null -ne $script:MiraDataStoreLock)"'

        $result.ErrorId | Should-BeLikeString 'STORAGE_FOLDER_UNSAFE*'
        $result.Output | Should-BeLikeString '*held: False'
        Test-Path -LiteralPath $lockPath | Should-BeFalse
    }
}
