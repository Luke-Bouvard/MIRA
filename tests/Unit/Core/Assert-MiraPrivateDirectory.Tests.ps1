BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Get-AssertRecord {
        # Runs Assert-MiraPrivateDirectory on the path and returns the error record it throws, or $null.
        param([string] $Path)
        try {
            InModuleScope $MiraModuleName -Parameters @{ Path = $Path } { param($Path) Assert-MiraPrivateDirectory -Path $Path }
        } catch {
            return $_
        }
        $null
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Assert-MiraPrivateDirectory' -Skip:$IsWindows {
    It 'accepts a folder of the current user with mode 700' {
        $folder = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'private') -Mode '700'

        Get-AssertRecord -Path $folder | Should-BeNull
    }

    It 'rejects a folder with mode <Mode> and leaves the mode unchanged' -ForEach @(
        @{ Mode = '755' }
        @{ Mode = '710' }
        @{ Mode = '701' }
    ) {
        $folder = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath "mode-$Mode") -Mode $Mode

        $record = Get-AssertRecord -Path $folder

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'STORAGE_FOLDER_UNSAFE'
        $record.Exception.Message | Should-BeLikeString "*'$folder'*mode $Mode instead of 700*"
        $record.Exception | Should-HaveType ([System.UnauthorizedAccessException])
        $record.ErrorDetails.RecommendedAction | Should-BeLikeString '*Remove it*'
        [System.Convert]::ToString([int][System.IO.File]::GetUnixFileMode($folder), 8) | Should-Be $Mode
    }

    It 'rejects a folder that belongs to another user' {
        $folder = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'foreign') -Mode '700'
        Mock Get-MiraCurrentUserId -ModuleName $MiraModuleName { [long]2147480000 }

        $record = Get-AssertRecord -Path $folder

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'STORAGE_FOLDER_UNSAFE'
        $record.Exception.Message | Should-BeLikeString "*it belongs to user * (uid $((Get-Item -LiteralPath $folder -Force).UnixStat.UserId))*"
    }

    It 'rejects a symbolic link, even to a private folder' {
        $target = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'link-target') -Mode '700'
        $link = Join-Path -Path $TestDrive -ChildPath 'link'
        $null = New-Item -ItemType SymbolicLink -Path $link -Target $target

        $record = Get-AssertRecord -Path $link

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'STORAGE_FOLDER_UNSAFE'
        $record.Exception.Message | Should-BeLikeString '*SymbolicLink, not a folder*'
    }

    It 'stops when the current user is unknown (<Failure>), instead of checking only the mode' -ForEach @(
        @{ Failure = 'NoTempFolder' }
        @{ Failure = 'UnreadableStatus' }
    ) {
        $folder = Initialize-MiraTestFolder -Path (Join-Path -Path $TestDrive -ChildPath 'unknown-user') -Mode '755'

        $result = Invoke-MiraWithoutUserId -Command "Assert-MiraPrivateDirectory -Path '$folder'" -Failure $Failure

        $result.ErrorId | Should-NotBe ''
        $result.ErrorId | Should-NotBeLikeString 'STORAGE_FOLDER_UNSAFE*'
    }
}
