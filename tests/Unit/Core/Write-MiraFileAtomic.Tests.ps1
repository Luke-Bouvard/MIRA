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

Describe 'Write-MiraFileAtomic' {
    BeforeEach {
        $script:folder = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:folder
        $script:target = Join-Path -Path $script:folder -ChildPath 'scan.json'
    }

    It 'writes the content as UTF-8 without a byte order mark' {
        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content "{`"Name`":`"caf$([char]0xE9)`"}`n" }

        [System.Convert]::ToHexString([System.IO.File]::ReadAllBytes($target)) | Should-Be '7B224E616D65223A22636166C3A9227D0A'
    }

    It 'writes a byte order mark with -ByteOrderMark' {
        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'a;b' -ByteOrderMark }

        [System.Convert]::ToHexString([System.IO.File]::ReadAllBytes($target)) | Should-Be 'EFBBBF613B62'
    }

    It 'writes an empty file for empty content' {
        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content '' }

        (Get-Item -LiteralPath $target).Length | Should-Be 0
    }

    It 'replaces a file that exists and returns nothing' {
        Set-Content -LiteralPath $target -Value 'old' -NoNewline

        $result = InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' }

        $result | Should-BeNull
        Get-Content -LiteralPath $target -Raw | Should-Be 'new'
    }

    It 'leaves only the target in the folder' {
        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' }

        Should-BeCollection -Actual @((Get-ChildItem -LiteralPath $folder -Force).Name) -Expected @('scan.json')
    }

    It 'writes the temp file in the folder of the target, under a name that ends in .tmp' {
        $script:tempPath = $null
        Mock Move-MiraFile -ModuleName $MiraModuleName {
            $script:tempPath = $Path
            [System.IO.File]::Move($Path, $Destination, $true)
        }

        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' }

        [System.IO.Path]::GetDirectoryName($script:tempPath) | Should-Be $folder
        [System.IO.Path]::GetFileName($script:tempPath) | Should-BeLikeString 'scan.json.*.tmp'
        Should -Invoke Move-MiraFile -ModuleName $MiraModuleName -Times 1 -Exactly -ParameterFilter { $Destination -eq $target }
    }

    It 'uses a new temp name on every write' {
        $script:tempPaths = [System.Collections.Generic.List[string]]::new()
        Mock Move-MiraFile -ModuleName $MiraModuleName {
            $script:tempPaths.Add($Path)
            [System.IO.File]::Move($Path, $Destination, $true)
        }

        InModuleScope $MiraModuleName -Parameters @{ Path = $target } {
            param($Path)
            Write-MiraFileAtomic -Path $Path -Content 'one'
            Write-MiraFileAtomic -Path $Path -Content 'two'
        }

        $script:tempPaths.Count | Should-Be 2
        $script:tempPaths[0] | Should-NotBe $script:tempPaths[1]
    }

    It 'keeps the old file and removes the temp file when the move fails' {
        Set-Content -LiteralPath $target -Value 'old' -NoNewline
        $script:tempWritten = $false
        Mock Move-MiraFile -ModuleName $MiraModuleName {
            $script:tempWritten = [System.IO.File]::ReadAllText($Path) -eq 'new'
            throw [System.IO.IOException]::new('simulated failure between write and move')
        }

        {
            InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' }
        } | Should-Throw -ExceptionType ([System.IO.IOException]) -ExceptionMessage 'simulated failure between write and move'

        $script:tempWritten | Should-BeTrue
        Get-Content -LiteralPath $target -Raw | Should-Be 'old'
        Should-BeCollection -Actual @((Get-ChildItem -LiteralPath $folder -Force).Name) -Expected @('scan.json')
    }

    It 'creates no file when the move fails and there was no old file' {
        Mock Move-MiraFile -ModuleName $MiraModuleName { throw [System.IO.IOException]::new('simulated failure between write and move') }

        { InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' } } | Should-Throw

        Should-BeCollection -Actual @(Get-ChildItem -LiteralPath $folder -Force) -Expected @()
    }

    It 'fails, and creates nothing, when the folder does not exist' {
        $path = Join-Path -Path $folder -ChildPath 'missing/scan.json'

        $result = InModuleScope $MiraModuleName -Parameters @{ Path = $path } {
            param($Path)
            try {
                Write-MiraFileAtomic -Path $Path -Content 'new'
            } catch [System.IO.DirectoryNotFoundException] {
                'folder not found'
            }
        }

        $result | Should-Be 'folder not found'

        Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath 'missing') | Should-BeFalse
    }

    It 'rejects a relative path and names an example' {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName { Write-MiraFileAtomic -Path 'scans/scan.json' -Content 'new' }
        }

        $message | Should-BeLikeString '*scans/scan.json*full path*'
    }

    It 'rejects a path that ends with a folder separator' {
        $path = $folder + [System.IO.Path]::DirectorySeparatorChar

        { InModuleScope $MiraModuleName -Parameters @{ Path = $path } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' } } |
            Should-Throw -ExceptionMessage '*does not name a file*'
    }
}

Describe 'Write-MiraFileAtomic on Unix' -Skip:$IsWindows {
    BeforeAll {
        $script:fileMode = [System.IO.UnixFileMode]'UserRead, UserWrite'
    }

    BeforeEach {
        $script:folder = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:folder
        $script:target = Join-Path -Path $script:folder -ChildPath 'scan.json'
    }

    It 'creates the temp file with mode 600 and writes the content to it' {
        $script:tempMode = $null
        $script:tempLength = $null
        Mock Move-MiraFile -ModuleName $MiraModuleName {
            $script:tempMode = [System.IO.File]::GetUnixFileMode($Path)
            $script:tempLength = (Get-Item -LiteralPath $Path).Length
            [System.IO.File]::Move($Path, $Destination, $true)
        }

        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' }

        $script:tempMode | Should-Be $fileMode
        $script:tempLength | Should-Be 3
    }

    It 'leaves the new file with mode 600, also when the old file had mode 644' {
        Set-Content -LiteralPath $target -Value 'old' -NoNewline
        [System.IO.File]::SetUnixFileMode($target, [System.IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead')

        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' }

        [System.IO.File]::GetUnixFileMode($target) | Should-Be $fileMode
    }

    It 'replaces a symbolic link at the target and leaves the file it pointed to unchanged' {
        $elsewhere = Join-Path -Path $TestDrive -ChildPath "elsewhere-$([guid]::NewGuid().ToString('N'))"
        Set-Content -LiteralPath $elsewhere -Value 'not mine to change' -NoNewline
        $null = New-Item -ItemType SymbolicLink -Path $target -Target $elsewhere

        InModuleScope $MiraModuleName -Parameters @{ Path = $target } { param($Path) Write-MiraFileAtomic -Path $Path -Content 'new' }

        Get-Content -LiteralPath $elsewhere -Raw | Should-Be 'not mine to change'
        (Get-Item -LiteralPath $target).LinkType | Should-BeNull
        Get-Content -LiteralPath $target -Raw | Should-Be 'new'
    }
}
