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

Describe 'Move-MiraFile' {
    BeforeEach {
        $script:folder = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:folder
        $script:source = Join-Path -Path $script:folder -ChildPath 'scan.json.tmp'
        $script:target = Join-Path -Path $script:folder -ChildPath 'scan.json'
        Set-Content -LiteralPath $script:source -Value 'new' -NoNewline
    }

    It 'moves the file to a name that is free' {
        InModuleScope $MiraModuleName -Parameters @{ Source = $source; Target = $target } { param($Source, $Target) Move-MiraFile -Path $Source -Destination $Target }

        Get-Content -LiteralPath $target -Raw | Should-Be 'new'
        Test-Path -LiteralPath $source | Should-BeFalse
    }

    It 'replaces a file that exists and returns nothing' {
        Set-Content -LiteralPath $target -Value 'old' -NoNewline

        $result = InModuleScope $MiraModuleName -Parameters @{ Source = $source; Target = $target } { param($Source, $Target) Move-MiraFile -Path $Source -Destination $Target }

        $result | Should-BeNull
        Get-Content -LiteralPath $target -Raw | Should-Be 'new'
        Test-Path -LiteralPath $source | Should-BeFalse
    }

    It 'fails at once, without a retry, when the source is missing' {
        Remove-Item -LiteralPath $source

        $verbose = InModuleScope $MiraModuleName -Parameters @{ Source = $source; Target = $target } {
            param($Source, $Target)
            try {
                Move-MiraFile -Path $Source -Destination $Target -RetryDelayMs 0 -Verbose 4>&1
            } catch [System.IO.FileNotFoundException] {
                'not found'
            }
        }

        Should-BeCollection -Actual @($verbose) -Expected @('not found')
    }

    It 'rejects a relative <Name>' -ForEach @(
        @{ Name = 'Path'; Arguments = @{ Path = 'scan.json.tmp'; Destination = '/srv/mira/scans/scan.json' } }
        @{ Name = 'Destination'; Arguments = @{ Path = '/srv/mira/scans/scan.json.tmp'; Destination = 'scans/scan.json' } }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Arguments = $Arguments } { param($Arguments) Move-MiraFile @Arguments }
        }

        $message | Should-BeLikeString '*is not a full path*'
    }
}

Describe 'Move-MiraFile on Unix' -Skip:$IsWindows {
    It 'replaces a file that another handle holds open' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'unix-open'
        $null = New-Item -ItemType Directory -Path $folder
        $source = Join-Path -Path $folder -ChildPath 'scan.json.tmp'
        $target = Join-Path -Path $folder -ChildPath 'scan.json'
        Set-Content -LiteralPath $source -Value 'new' -NoNewline
        Set-Content -LiteralPath $target -Value 'old' -NoNewline
        $handle = [System.IO.File]::Open($target, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try {
            InModuleScope $MiraModuleName -Parameters @{ Source = $source; Target = $target } { param($Source, $Target) Move-MiraFile -Path $Source -Destination $Target }
        } finally {
            $handle.Dispose()
        }

        Get-Content -LiteralPath $target -Raw | Should-Be 'new'
    }
}

Describe 'Move-MiraFile on Windows' -Skip:(-not $IsWindows) {
    It 'tries again while another process holds the target, then fails and keeps the source' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'windows-open'
        $null = New-Item -ItemType Directory -Path $folder
        $source = Join-Path -Path $folder -ChildPath 'scan.json.tmp'
        $target = Join-Path -Path $folder -ChildPath 'scan.json'
        Set-Content -LiteralPath $source -Value 'new' -NoNewline
        Set-Content -LiteralPath $target -Value 'old' -NoNewline
        $handle = [System.IO.File]::Open($target, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try {
            $result = InModuleScope $MiraModuleName -Parameters @{ Source = $source; Target = $target } {
                param($Source, $Target)
                try {
                    Move-MiraFile -Path $Source -Destination $Target -AttemptCount 3 -RetryDelayMs 1 -Verbose 4>&1
                } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
                    'failed'
                }
            }
        } finally {
            $handle.Dispose()
        }

        $records = @($result)
        $records.Count | Should-Be 3
        @($records | Where-Object -FilterScript { $_ -is [System.Management.Automation.VerboseRecord] }).Count | Should-Be 2
        $records[-1] | Should-Be 'failed'
        Get-Content -LiteralPath $target -Raw | Should-Be 'old'
        Get-Content -LiteralPath $source -Raw | Should-Be 'new'
    }
}
