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

Describe 'Format-MiraUnixOwner' {
    It 'returns "<Expected>" when the user name is "<Name>"' -ForEach @(
        @{ Name = 'alice'; Expected = 'user alice (uid 1001)' }
        @{ Name = ''; Expected = 'uid 1001' }
        @{ Name = '1001'; Expected = 'uid 1001' }
    ) {
        # A stand-in for UnixStat with the two members the function reads.
        $stat = [pscustomobject]@{ UserId = 1001 }
        $stat | Add-Member -MemberType ScriptMethod -Name GetUserName -Value ([scriptblock]::Create("'$Name'"))

        InModuleScope $MiraModuleName -Parameters @{ Stat = $stat } { param($Stat) Format-MiraUnixOwner -Stat $Stat } | Should-Be $Expected
    }
}
