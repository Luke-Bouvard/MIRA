BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:repositoryRoot = Get-MiraTestRepositoryRoot
    $script:buildScript = Join-Path -Path $repositoryRoot -ChildPath 'build/build.ps1'
    $version = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath 'build/dependencies.psd1')).DevModules.PSScriptAnalyzer
    Import-Module -Name PSScriptAnalyzer -RequiredVersion $version -Force

    function Get-TestFinding {
        # A diagnostic record shaped like the ones Invoke-ScriptAnalyzer returns.
        param([string] $Severity)
        [pscustomobject]@{
            Severity = $Severity
            RuleName = 'PSAvoidUsingCmdletAliases'
            ScriptPath = Join-Path -Path $script:repositoryRoot -ChildPath 'build/build.ps1'
            Line = 1
            Message = 'test finding'
        }
    }

    function Get-ErrorMessage {
        # Runs the script block and returns the message of the error it throws, or $null.
        param([scriptblock] $ScriptBlock)
        try {
            & $ScriptBlock
        } catch {
            return $_.Exception.Message
        }
        $null
    }
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task Analyze' {
    BeforeEach {
        # build.ps1 has its own script scope, so the mock shares state through this hashtable.
        $state = @{ Calls = [System.Collections.Generic.List[object]]::new(); FindingSeverity = $null }
        Mock Invoke-ScriptAnalyzer {
            $state.Calls.Add([pscustomobject]@{ Path = $Path; Settings = $Settings })
            if ($state.FindingSeverity) { Get-TestFinding -Severity $state.FindingSeverity }
        }
    }

    It 'excludes PSAvoidUsingWriteHost for build and lab scripts only' {
        & $buildScript -Task Analyze -InformationAction Ignore

        $targets = @($state.Calls | ForEach-Object { [System.IO.Path]::GetFileName($_.Path) })
        Should-BeEquivalent -Expected @('build', 'src', 'tests') -Actual @($targets | Where-Object { $_ -ne 'lab' } | Sort-Object)
        foreach ($call in $state.Calls) {
            $excluded = if ($call.Settings -is [hashtable] -and $call.Settings.ContainsKey('ExcludeRules')) { @($call.Settings.ExcludeRules) } else { @() }
            $isScriptFolder = [System.IO.Path]::GetFileName($call.Path) -in @('build', 'lab')
            ($excluded -contains 'PSAvoidUsingWriteHost') | Should-Be $isScriptFolder
        }
    }

    It 'fails when the analyzer reports a Warning' {
        $state.FindingSeverity = 'Warning'

        $message = Get-ErrorMessage { & $buildScript -Task Analyze -InformationAction Ignore }

        $message | Should-BeLikeString 'Analyze:*findings with severity Error or Warning*'
    }
}
