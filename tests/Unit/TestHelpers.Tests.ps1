# Unit tests of the shared test helpers that check something themselves: a helper that never fails
# would hide mistakes in every test that uses it.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
}

Describe 'Assert-MiraTestSequence' {
    It 'accepts the same items in the same order: <Name>' -ForEach @(
        @{ Name = 'text'; Actual = @('a', 'b'); Expected = @('a', 'b') }
        @{ Name = 'mixed types'; Actual = @('a', 1, $null); Expected = @('a', 1, $null) }
        @{ Name = 'one item'; Actual = @('a'); Expected = @('a') }
        @{ Name = 'no item'; Actual = @(); Expected = @() }
    ) {
        Get-MiraTestErrorMessage -ScriptBlock { Assert-MiraTestSequence -Actual $Actual -Expected $Expected } | Should-BeNull
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name = 'another order'; Actual = @('b', 'a'); Expected = @('a', 'b') }
        @{ Name = 'another order of numbers'; Actual = @(2, 1); Expected = @(1, 2) }
        @{ Name = 'upper case instead of lower case'; Actual = @('A'); Expected = @('a') }
        @{ Name = 'a missing item'; Actual = @('a'); Expected = @('a', 'b') }
        @{ Name = 'an extra item'; Actual = @('a', 'b'); Expected = @('a') }
        @{ Name = 'another item'; Actual = @('a', 'c'); Expected = @('a', 'b') }
    ) {
        Get-MiraTestErrorMessage -ScriptBlock { Assert-MiraTestSequence -Actual $Actual -Expected $Expected } | Should-NotBeNull
    }

    It 'names both sequences when only the order differs' {
        $message = Get-MiraTestErrorMessage -ScriptBlock { Assert-MiraTestSequence -Actual @('b', 'a') -Expected @('a', 'b') }

        $message | Should-Be "Expected the items in the order 'a', 'b', but got 'b', 'a'."
    }
}

Describe 'Assert-MiraTestGoldenText' {
    BeforeAll {
        $script:goldenPath = Join-Path -Path $TestDrive -ChildPath 'golden.json'
        [System.IO.File]::WriteAllText($script:goldenPath, "{`n  `"a`": 1`n}")
    }

    It 'accepts the same text with <Name> line endings' -ForEach @(
        @{ Name = 'LF'; Actual = "{`n  `"a`": 1`n}" }
        @{ Name = 'CRLF'; Actual = "{`r`n  `"a`": 1`r`n}" }
    ) {
        Get-MiraTestErrorMessage -ScriptBlock { Assert-MiraTestGoldenText -Actual $Actual -GoldenPath $script:goldenPath } | Should-BeNull
    }

    It 'names the first line that differs for <Name>' -ForEach @(
        @{ Name = 'another value'; Actual = "{`n  `"a`": 2`n]"; Line = 2 }
        @{ Name = 'upper case'; Actual = "{`n  `"A`": 1`n}"; Line = 2 }
        @{ Name = 'an extra line'; Actual = "{`n  `"a`": 1`n}`n"; Line = 4 }
        @{ Name = 'a missing line'; Actual = "{`n  `"a`": 1"; Line = 3 }
    ) {
        Get-MiraTestErrorMessage -ScriptBlock { Assert-MiraTestGoldenText -Actual $Actual -GoldenPath $script:goldenPath } | Should-BeLikeString "Line $Line differs from golden.json.*"
    }
}
