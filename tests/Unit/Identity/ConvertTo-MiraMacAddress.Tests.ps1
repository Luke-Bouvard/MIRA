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

Describe 'ConvertTo-MiraMacAddress' {
    It 'turns <Value> (<Form>) into <Expected>' -ForEach @(
        @{ Form = 'Windows'; Value = '00-00-5E-00-53-A5'; Expected = '00005e0053a5' }
        @{ Form = 'Linux'; Value = '00:00:5e:00:53:a5'; Expected = '00005e0053a5' }
        @{ Form = 'macOS, leading zeros dropped'; Value = '0:0:5e:0:53:a5'; Expected = '00005e0053a5' }
        @{ Form = 'upper case with colons'; Value = 'AA:BB:CC:DD:EE:FF'; Expected = 'aabbccddeeff' }
        @{ Form = 'twelve digits'; Value = '00005E0053A5'; Expected = '00005e0053a5' }
        @{ Form = 'broadcast'; Value = 'ff-ff-ff-ff-ff-ff'; Expected = 'ffffffffffff' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) ConvertTo-MiraMacAddress -Value $Value }

        Should-HaveType -Actual $result -Expected ([string])
        $result | Should-Be $Expected
    }

    It 'returns $null for <Reason>' -ForEach @(
        @{ Reason = '$null'; Value = $null }
        @{ Reason = 'empty text'; Value = '' }
        @{ Reason = 'an IPv4 address, as a tunnel neighbor shows'; Value = '198.51.100.1' }
        @{ Reason = 'five groups'; Value = '0:0:5e:0:53' }
        @{ Reason = 'seven groups'; Value = '00:00:5e:00:53:a5:01' }
        @{ Reason = 'a 20-byte InfiniBand address'; Value = '80:00:00:48:fe:80:00:00:00:00:00:00:00:02:c9:03:00:0d:5f:f1' }
        @{ Reason = 'mixed separators'; Value = '00:00-5e:00:53:a5' }
        @{ Reason = 'a group of three digits'; Value = '000:0:5e:0:53:a5' }
        @{ Reason = 'a letter that is not hexadecimal'; Value = '00:00:5e:00:53:g5' }
        @{ Reason = 'a trailing newline'; Value = "00:00:5e:00:53:a5`n" }
        @{ Reason = 'eleven digits'; Value = '00005e0053a' }
        @{ Reason = 'the macOS text for a missing address'; Value = '(incomplete)' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) ConvertTo-MiraMacAddress -Value $Value }

        $result | Should-BeNull
    }
}
