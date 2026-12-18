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

Describe 'Assert-MiraLogArgument' {
    It 'accepts text, numbers, $null and no arguments' {
        $result = InModuleScope $MiraModuleName {
            Assert-MiraLogArgument -ArgumentList @('198.18.1.1', 'Timeout after 2000 ms.', 3, $null) -EventCode 'CONFIG_UNKNOWN_KEY'
            Assert-MiraLogArgument -ArgumentList @() -EventCode 'CONFIG_UNKNOWN_KEY'
        }

        $result | Should-BeNull
    }

    It 'refuses a <Name> as an argument' -ForEach @(
        @{ Name = 'exception'; Make = { [System.InvalidOperationException]::new('MIRA-CANARY-exception') } }
        @{ Name = 'error record'; Make = { [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('x'), 'X', 'NotSpecified', $null) } }
        @{ Name = 'secure string'; Make = { [System.Net.NetworkCredential]::new('', 'MIRA-CANARY-secure').SecurePassword } }
        @{ Name = 'PowerShell credential'; Make = { [pscredential]::new('user', [System.Net.NetworkCredential]::new('', 'MIRA-CANARY-credential').SecurePassword) } }
        @{ Name = 'network credential'; Make = { [System.Net.NetworkCredential]::new('user', 'MIRA-CANARY-network') } }
    ) {
        $argument = & $Make

        {
            InModuleScope $MiraModuleName -Parameters @{ Argument = $argument } {
                param($Argument)
                Assert-MiraLogArgument -ArgumentList @('198.18.1.1', $Argument) -EventCode 'CONFIG_UNKNOWN_KEY'
            }
        } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException]) -ExceptionMessage "*'CONFIG_UNKNOWN_KEY'*"
    }
}
