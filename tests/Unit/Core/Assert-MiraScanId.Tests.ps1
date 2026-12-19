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

Describe 'Assert-MiraScanId' {
    It 'returns $true for a scan id' {
        $result = InModuleScope $MiraModuleName { Assert-MiraScanId -Value '20261124T101500Z-1a2b3c4d' }

        Should-HaveType -Actual $result -Expected ([bool])
        $result | Should-BeTrue
    }

    It 'rejects <Reason>' -ForEach @(
        @{ Reason = 'upper case hexadecimal characters'; Value = '20261124T101500Z-1A2B3C4D' }
        @{ Reason = 'a lower case t and z'; Value = '20261124t101500z-1a2b3c4d' }
        @{ Reason = 'a trailing newline'; Value = "20261124T101500Z-1a2b3c4d`n" }
        @{ Reason = 'a missing character'; Value = '20261124T101500Z-1a2b3c4' }
        @{ Reason = 'digits of another script'; Value = "2026112$([char]0x0664)T101500Z-1a2b3c4d" }
        @{ Reason = 'a path'; Value = '../20261124T101500Z-1a2b3c4d' }
        @{ Reason = 'empty text'; Value = '' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Assert-MiraScanId -Value $Value }
        }

        $message | Should-BeLikeString '*is not a scan id*'
    }

    It 'shows control characters in the rejected value as text' {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName { Assert-MiraScanId -Value "a$([char]0x1B)[31m" }
        }

        $message.Contains('a\u001B[31m') | Should-BeTrue
        $message.Contains([string][char]0x1B) | Should-BeFalse
    }

    It 'gives a parameter that uses it the localized message and the remediation' {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName {
                function Test-ScanIdParameter {
                    param([ValidateScript({ Assert-MiraScanId -Value $_ })] [string] $ScanId)
                    $ScanId
                }
                Test-ScanIdParameter -ScanId 'latest'
            }
        }

        $message | Should-BeLikeString "*parameter 'ScanId'*'latest' is not a scan id*Get-MiraScan*"
    }

    It 'is the only place in the module with the pattern of a scan id' {
        $source = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName"
        $files = @(Get-ChildItem -LiteralPath $source -Include '*.ps1', '*.psm1' -File -Recurse |
                Where-Object { [System.IO.File]::ReadAllText($_.FullName).Contains('T[0-9]{6}Z') } |
                ForEach-Object { $_.Name })

        Should-BeCollection -Actual $files -Expected @('Assert-MiraScanId.ps1')
    }
}
