BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Invoke-WithTestCatalog {
        # Runs the script block in the module with a small event catalog and strings table.
        param([Parameter(Mandatory)] [scriptblock] $ScriptBlock)
        $catalog = @{ TEST_FAILED = 'Error' }
        $table = @{
            TEST_FAILED = @{
                Message     = 'Test {0} failed.'
                Remediation = 'Run {0} again.'
                Cases       = @{
                    Locked = @{ Message = 'Test {0} is locked.'; Remediation = 'Wait for {0}.' }
                    Part   = @{ Message = '{0} is wrong' }
                }
            }
            TEXT_ONLY   = @{ Message = 'Only text.' }
        }
        InModuleScope $MiraModuleName -Parameters @{ Catalog = $catalog; Table = $table; Block = $ScriptBlock.ToString() } {
            param($Catalog, $Table, $Block)
            $previousCatalog = $script:MiraEventCatalog
            $previousTable = $script:MiraStrings
            $script:MiraEventCatalog = $Catalog
            $script:MiraStrings = $Table
            try {
                & ([scriptblock]::Create($Block))
            } finally {
                $script:MiraEventCatalog = $previousCatalog
                $script:MiraStrings = $previousTable
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'New-MiraErrorRecord' {
    It 'uses the event code as error id, with the category and the target object' {
        $record = Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEST_FAILED' -ArgumentList 'x' -Category InvalidData -TargetObject 'target' }

        $record | Should-HaveType ([System.Management.Automation.ErrorRecord])
        $record.FullyQualifiedErrorId | Should-Be 'TEST_FAILED'
        $record.CategoryInfo.Category | Should-Be ([System.Management.Automation.ErrorCategory]::InvalidData)
        $record.TargetObject | Should-Be 'target'
    }

    It 'puts the message in the exception and the remediation in RecommendedAction' {
        $record = Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEST_FAILED' -ArgumentList 'x' }

        $record.Exception.Message | Should-Be 'Test x failed.'
        $record.ErrorDetails.RecommendedAction | Should-Be 'Run x again.'
    }

    It 'shows the message and the remediation together' {
        $record = Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEST_FAILED' -ArgumentList 'x' }

        $record.ErrorDetails.Message | Should-Be 'Test x failed. Run x again.'
        "$record" | Should-Be 'Test x failed. Run x again.'
    }

    It 'ends a message without a closing period with one before the remediation' {
        $record = Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEST_FAILED' -Case 'Part' -ArgumentList 'x' }

        $record.Exception.Message | Should-Be 'x is wrong'
        "$record" | Should-Be 'x is wrong. Run x again.'
    }

    It 'uses the texts of a case' {
        $record = Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEST_FAILED' -Case 'Locked' -ArgumentList 'y' }

        $record.FullyQualifiedErrorId | Should-Be 'TEST_FAILED'
        $record.Exception.Message | Should-Be 'Test y is locked.'
        $record.ErrorDetails.RecommendedAction | Should-Be 'Wait for y.'
    }

    It 'creates an InvalidOperationException with category NotSpecified by default' {
        $record = Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEST_FAILED' -ArgumentList 'x' }

        $record.Exception | Should-HaveType ([System.InvalidOperationException])
        $record.CategoryInfo.Category | Should-Be ([System.Management.Automation.ErrorCategory]::NotSpecified)
        $record.TargetObject | Should-BeNull
    }

    It 'creates the given exception type with the inner exception' {
        $record = Invoke-WithTestCatalog {
            $inner = [System.IO.IOException]::new('disk')
            New-MiraErrorRecord -EventCode 'TEST_FAILED' -ArgumentList 'x' -ExceptionType ([System.UnauthorizedAccessException]) -InnerException $inner
        }

        $record.Exception | Should-HaveType ([System.UnauthorizedAccessException])
        $record.Exception.Message | Should-Be 'Test x failed.'
        $record.Exception.InnerException.Message | Should-Be 'disk'
    }

    It 'gives the command name after the event code when a function throws it' {
        $record = $null
        try {
            Invoke-WithTestCatalog {
                function Test-MiraThrow {
                    [CmdletBinding()]
                    param()
                    $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'TEST_FAILED' -ArgumentList 'x'))
                }
                Test-MiraThrow
            }
        } catch {
            $record = $_
        }

        $record.FullyQualifiedErrorId | Should-Be 'TEST_FAILED,Test-MiraThrow'
        $record.ErrorDetails.RecommendedAction | Should-Be 'Run x again.'
    }

    It 'fails for a code that is not in the event catalog' {
        $message = Get-MiraTestErrorMessage { Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEXT_ONLY' } }

        $message | Should-BeLikeString "*'TEXT_ONLY'*events.psd1*"
    }

    It 'rejects an exception type that is not an exception' {
        $message = Get-MiraTestErrorMessage { Invoke-WithTestCatalog { New-MiraErrorRecord -EventCode 'TEST_FAILED' -ArgumentList 'x' -ExceptionType ([string]) } }

        $message | Should-BeLikeString '*System.String*Exception*'
    }

    It 'builds records from the catalog and strings that Initialize-MiraModule loaded' {
        $record = InModuleScope $MiraModuleName { New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' -ArgumentList '/x.psd1' }

        $record.Exception.Message | Should-Be "Configuration file '/x.psd1' was not found."
        $record.ErrorDetails.RecommendedAction | Should-Be 'Check the path given to -ConfigPath.'
    }
}
