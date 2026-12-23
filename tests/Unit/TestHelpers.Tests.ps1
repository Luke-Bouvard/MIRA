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
