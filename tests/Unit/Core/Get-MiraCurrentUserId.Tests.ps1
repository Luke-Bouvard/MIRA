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

Describe 'Get-MiraCurrentUserId on Unix' -Skip:$IsWindows {
    It 'returns the owner of a folder this process creates' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'owned'
        $null = [System.IO.Directory]::CreateDirectory($folder)

        $result = InModuleScope $MiraModuleName { $script:MiraCurrentUserId = $null; Get-MiraCurrentUserId }

        $result | Should-Be ([long](Get-Item -LiteralPath $folder -Force).UnixStat.UserId)
    }

    It 'deletes its temporary folder' {
        $before = @([System.IO.Directory]::GetDirectories([System.IO.Path]::GetTempPath(), 'mira-uid-*'))

        $null = InModuleScope $MiraModuleName { $script:MiraCurrentUserId = $null; Get-MiraCurrentUserId }

        @([System.IO.Directory]::GetDirectories([System.IO.Path]::GetTempPath(), 'mira-uid-*')).Count | Should-Be @($before).Count
    }
}

Describe 'Get-MiraCurrentUserId on Windows' -Skip:(-not $IsWindows) {
    It 'returns nothing' {
        InModuleScope $MiraModuleName { Get-MiraCurrentUserId } | Should-BeNull
    }
}
