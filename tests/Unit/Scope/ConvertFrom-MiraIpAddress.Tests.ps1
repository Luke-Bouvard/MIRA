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

Describe 'ConvertFrom-MiraIpAddress' {
    It 'turns <Value> into <Expected>' -ForEach @(
        @{ Value = '0.0.0.0'; Expected = 0 }
        @{ Value = '0.0.1.0'; Expected = 256 }
        @{ Value = '198.18.10.5'; Expected = 3323070981 }
        @{ Value = '255.255.255.255'; Expected = 4294967295 }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) ConvertFrom-MiraIpAddress -Value $Value }

        Should-HaveType -Actual $result -Expected ([long])
        $result | Should-Be $Expected
    }

    It 'returns $null for <Reason>' -ForEach @(
        @{ Reason = 'empty text'; Value = '' }
        @{ Reason = '$null'; Value = $null }
        @{ Reason = 'three numbers, which .NET accepts'; Value = '10.0.1' }
        @{ Reason = 'one number, which .NET accepts'; Value = '167772161' }
        @{ Reason = 'a leading zero, which some tools read as octal'; Value = '10.0.0.010' }
        @{ Reason = 'a hexadecimal number'; Value = '0x0a.0.0.1' }
        @{ Reason = 'a number above 255'; Value = '10.0.0.256' }
        @{ Reason = 'five numbers'; Value = '10.0.0.0.1' }
        @{ Reason = 'a trailing dot'; Value = '10.0.0.1.' }
        @{ Reason = 'a trailing newline'; Value = "10.0.0.1`n" }
        @{ Reason = 'a leading space'; Value = ' 10.0.0.1' }
        @{ Reason = 'digits of another script'; Value = "10.0.0.$([char]0x0661)" }
        @{ Reason = 'an IPv6 address'; Value = '2001:db8::1' }
        @{ Reason = 'a subnet'; Value = '10.0.0.0/24' }
        @{ Reason = 'a host name'; Value = 'core1.example.net' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) ConvertFrom-MiraIpAddress -Value $Value }

        $result | Should-BeNull
    }
}

Describe 'ConvertTo-MiraIpAddress' {
    It 'turns <Number> into <Expected>' -ForEach @(
        @{ Number = 0; Expected = '0.0.0.0' }
        @{ Number = 256; Expected = '0.0.1.0' }
        @{ Number = 3323070981; Expected = '198.18.10.5' }
        @{ Number = 4294967295; Expected = '255.255.255.255' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Number = $Number } { param($Number) ConvertTo-MiraIpAddress -Number $Number }

        $result | Should-Be $Expected
    }

    It 'refuses <Number>, which is not an IPv4 address' -ForEach @(
        @{ Number = -1 }
        @{ Number = 4294967296 }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Number = $Number } { param($Number) ConvertTo-MiraIpAddress -Number $Number }
        }

        $message | Should-BeLikeString "*parameter 'Number'*"
    }
}
