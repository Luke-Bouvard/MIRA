BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Invoke-FreshUserId {
        # Clears the cached id and calls Get-MiraCurrentUserId, through /proc or through the probe.
        param([switch] $Probe)
        InModuleScope $MiraModuleName -Parameters @{ Probe = [bool]$Probe } {
            param($Probe)
            $previousPath = $script:MiraProcStatusPath
            $script:MiraCurrentUserId = $null
            if ($Probe) {
                $script:MiraProcStatusPath = Join-Path -Path $TestDrive -ChildPath 'no-proc-status'
            }
            try {
                Get-MiraCurrentUserId
            } finally {
                $script:MiraProcStatusPath = $previousPath
                $script:MiraCurrentUserId = $null
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraCurrentUserId on Unix' -Skip:$IsWindows {
    BeforeAll {
        $folder = Join-Path -Path $TestDrive -ChildPath 'owned'
        $null = [System.IO.Directory]::CreateDirectory($folder)
        $script:ownerId = [long](Get-Item -LiteralPath $folder -Force).UnixStat.UserId
    }

    BeforeEach {
        $script:previousTmp = $env:TMPDIR
    }

    AfterEach {
        $env:TMPDIR = $script:previousTmp
    }

    It 'returns the owner of a folder this process creates' {
        Invoke-FreshUserId | Should-Be $ownerId
    }

    It 'returns the same id through the temporary folder probe and deletes the probe' {
        $env:TMPDIR = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'tmp-probe')

        Invoke-FreshUserId -Probe | Should-Be $ownerId

        @([System.IO.Directory]::GetFileSystemEntries($env:TMPDIR)).Count | Should-Be 0
    }

    It 'fails with CONFIG_INVALID when the probe cannot use the temporary folder' {
        $env:TMPDIR = Join-Path -Path $TestDrive -ChildPath 'tmp-missing'
        $record = $null

        try {
            $null = Invoke-FreshUserId -Probe
        } catch {
            $record = $_
        }

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString '*tmp-missing*'
        $record.ErrorDetails.RecommendedAction | Should-BeLikeString '*TMPDIR*'
    }
}

Describe 'Get-MiraCurrentUserId on Windows' -Skip:(-not $IsWindows) {
    It 'returns nothing' {
        InModuleScope $MiraModuleName { Get-MiraCurrentUserId } | Should-BeNull
    }
}
