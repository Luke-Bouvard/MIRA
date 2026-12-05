BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:repositoryRoot = Get-MiraTestRepositoryRoot
    $script:buildScript = Join-Path -Path $repositoryRoot -ChildPath 'build/build.ps1'
    $version = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath 'build/dependencies.psd1')).DevModules.PSScriptAnalyzer
    Import-Module -Name PSScriptAnalyzer -RequiredVersion $version -Force

    function Test-CasingCall {
        # True when the recorded analyzer call is the pass that runs PSUseCorrectCasing alone.
        param($Call)
        $Call.Settings -is [hashtable] -and $Call.Settings.ContainsKey('IncludeRules')
    }

    function Get-TestFinding {
        # A diagnostic record shaped like the ones Invoke-ScriptAnalyzer returns.
        param([string] $Severity)
        [pscustomobject]@{
            Severity = $Severity
            RuleName = 'PSUseCorrectCasing'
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
        $state = @{ Calls = [System.Collections.Generic.List[object]]::new(); FindingSeverity = $null; FindingInCasingPass = $false }
        Mock Invoke-ScriptAnalyzer {
            $call = [pscustomobject]@{ Path = $Path; Settings = $Settings }
            $state.Calls.Add($call)
            if ($state.FindingSeverity -and ((Test-CasingCall -Call $call) -eq $state.FindingInCasingPass)) {
                Get-TestFinding -Severity $state.FindingSeverity
            }
        }
    }

    It 'runs PSUseCorrectCasing alone on every target, then the other rules without it' {
        & $buildScript -Task Analyze -InformationAction Ignore

        $casing = @($state.Calls | Where-Object { Test-CasingCall -Call $_ })
        $other = @($state.Calls | Where-Object { -not (Test-CasingCall -Call $_) })
        $other.Count | Should-BeGreaterThan 0
        foreach ($call in $casing) {
            Should-BeEquivalent -Expected @('PSUseCorrectCasing') -Actual @($call.Settings.IncludeRules)
            $call.Settings.Rules.PSUseCorrectCasing.Enable | Should-BeTrue
        }
        foreach ($call in $other) {
            $call.Settings | Should-HaveType ([hashtable])
            @($call.Settings.ExcludeRules) -contains 'PSUseCorrectCasing' | Should-BeTrue
        }
        Should-BeEquivalent -Expected @($other.Path | Sort-Object) -Actual @($casing.Path | Sort-Object)
        $state.Calls.IndexOf($casing[-1]) | Should-BeLessThan $state.Calls.IndexOf($other[0])
    }

    It 'fails when the <Pass> pass reports a Warning' -ForEach @(
        @{ Pass = 'PSUseCorrectCasing'; InCasingPass = $true }
        @{ Pass = 'other rules'; InCasingPass = $false }
    ) {
        $state.FindingSeverity = 'Warning'
        $state.FindingInCasingPass = $InCasingPass

        $message = Get-ErrorMessage { & $buildScript -Task Analyze -InformationAction Ignore }

        $message | Should-BeLikeString 'Analyze:*findings with severity Error or Warning*'
    }
}
