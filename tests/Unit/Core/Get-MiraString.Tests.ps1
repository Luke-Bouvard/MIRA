BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Invoke-WithTestString {
        # Runs the script block in the module with a small strings table in place of the real one.
        param([Parameter(Mandatory)] [scriptblock] $ScriptBlock)
        $table = @{
            TEST_EVENT = @{
                Message     = 'Event {0} happened.'
                Remediation = 'Fix {0}.'
                Cases       = @{
                    Plain    = @{ Message = 'Plain case {0} and {1}.' }
                    Fixed    = @{ Message = 'Fixed case.'; Remediation = 'Fixed remediation for {0}.' }
                    Braces   = @{ Message = 'Write @{{ Key = {0} }}.' }
                    TwoParts = @{ Message = '{0} then {1}' }
                }
            }
            TEXT_PART  = @{ Message = 'part {0}' }
        }
        InModuleScope $MiraModuleName -Parameters @{ Table = $table; Block = $ScriptBlock.ToString() } {
            param($Table, $Block)
            $previous = $script:MiraStrings
            $script:MiraStrings = $Table
            try {
                & ([scriptblock]::Create($Block))
            } finally {
                $script:MiraStrings = $previous
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraString' {
    It 'returns the message of an entry with its arguments filled in' {
        Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -ArgumentList 'X' } | Should-Be 'Event X happened.'
    }

    It 'returns the message of a case' {
        Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'Plain' -ArgumentList 'a', 2 } | Should-Be 'Plain case a and 2.'
    }

    It 'returns the remediation of the entry for a case without its own remediation' {
        Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'Plain' -Part Remediation -ArgumentList 'it', 'x' } | Should-Be 'Fix it.'
    }

    It 'returns the remediation of a case that has one' {
        Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'Fixed' -Part Remediation -ArgumentList 'it' } | Should-Be 'Fixed remediation for it.'
    }

    It 'turns doubled braces into single ones' {
        Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'Braces' -ArgumentList 5 } | Should-Be 'Write @{ Key = 5 }.'
    }

    It 'returns a text without arguments as it is' {
        Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'Fixed' } | Should-Be 'Fixed case.'
    }

    It 'inserts braces and format items from the arguments literally' {
        Invoke-WithTestString { Get-MiraString -Key 'TEXT_PART' -ArgumentList '{1} and {{' } | Should-Be 'part {1} and {{'
    }

    It 'keeps a $null argument as empty text' {
        Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'TwoParts' -ArgumentList $null, 'b' } | Should-Be ' then b'
    }

    It 'fails for a key that is not in the strings file' {
        $message = Get-MiraTestErrorMessage { Invoke-WithTestString { Get-MiraString -Key 'MISSING_EVENT' } }

        $message | Should-BeLikeString "*'MISSING_EVENT'*"
    }

    It 'fails for a case that the entry does not have' {
        $message = Get-MiraTestErrorMessage { Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'Missing' } }

        $message | Should-BeLikeString "*'TEST_EVENT'*'Missing'*"
    }

    It 'fails for a case of an entry without cases' {
        $message = Get-MiraTestErrorMessage { Invoke-WithTestString { Get-MiraString -Key 'TEXT_PART' -Case 'Any' -ArgumentList 1 } }

        $message | Should-BeLikeString "*'TEXT_PART'*'Any'*"
    }

    It 'fails for the remediation of an entry without one' {
        $message = Get-MiraTestErrorMessage { Invoke-WithTestString { Get-MiraString -Key 'TEXT_PART' -Part Remediation -ArgumentList 1 } }

        $message | Should-BeLikeString "*'TEXT_PART'*Remediation*"
    }

    It 'fails when an argument is missing' {
        $message = Get-MiraTestErrorMessage { Invoke-WithTestString { Get-MiraString -Key 'TEST_EVENT' -Case 'Plain' -ArgumentList 'a' } }

        $message | Should-BeLikeString "*'TEST_EVENT'*'Plain'*"
    }

    It 'reads the strings that Initialize-MiraModule loaded from en-US' {
        $text = InModuleScope $MiraModuleName { Get-MiraString -Key 'CONFIG_INVALID' -Case 'HomeNotFullPath' -ArgumentList 'relative' }

        $text | Should-Be "MIRA_HOME 'relative' is not a full path."
    }
}
