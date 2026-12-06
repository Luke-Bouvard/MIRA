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

    function Get-ExcludedRule {
        # The ExcludeRules of a recorded analyzer call, or an empty array.
        param($Call)
        if ($Call.Settings -is [hashtable] -and $Call.Settings.ContainsKey('ExcludeRules')) { @($Call.Settings.ExcludeRules) } else { @() }
    }

    function Get-TestFinding {
        # A diagnostic record shaped like the ones Invoke-ScriptAnalyzer returns.
        param([string] $Severity)
        [pscustomobject]@{
            Severity   = $Severity
            RuleName   = 'PSAvoidUsingCmdletAliases'
            ScriptPath = Join-Path -Path $script:repositoryRoot -ChildPath 'build/build.ps1'
            Line       = 1
            Message    = 'test finding'
        }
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

    It 'runs PSUseCorrectCasing alone on every target before the other rules' {
        & $buildScript -Task Analyze -InformationAction Ignore

        $casing = @($state.Calls | Where-Object { Test-CasingCall -Call $_ })
        $other = @($state.Calls | Where-Object { -not (Test-CasingCall -Call $_) })
        $other.Count | Should-BeGreaterThan 0
        foreach ($call in $casing) {
            Should-BeEquivalent -Expected @('PSUseCorrectCasing') -Actual @($call.Settings.IncludeRules)
            $call.Settings.Rules.PSUseCorrectCasing.Enable | Should-BeTrue
        }
        foreach ($call in $other) {
            (Get-ExcludedRule -Call $call) -contains 'PSUseCorrectCasing' | Should-BeTrue
        }
        Should-BeEquivalent -Expected @($other.Path | Sort-Object) -Actual @($casing.Path | Sort-Object)
        $state.Calls.IndexOf($casing[-1]) | Should-BeLessThan $state.Calls.IndexOf($other[0])
    }

    It 'analyzes the proof of concept scripts in poc' {
        & $buildScript -Task Analyze -InformationAction Ignore

        $targets = @($state.Calls | ForEach-Object { [System.IO.Path]::GetFileName($_.Path) })
        @($targets | Where-Object { $_ -eq 'poc' }).Count | Should-Be 2
    }

    It 'excludes PSAvoidUsingWriteHost for build, lab and poc scripts only' {
        & $buildScript -Task Analyze -InformationAction Ignore

        $other = @($state.Calls | Where-Object { -not (Test-CasingCall -Call $_) })
        $targets = @($other | ForEach-Object { [System.IO.Path]::GetFileName($_.Path) })
        Should-BeEquivalent -Expected @('build', 'src', 'tests') -Actual @($targets | Where-Object { $_ -notin @('lab', 'poc') } | Sort-Object)
        foreach ($call in $other) {
            $isScriptFolder = [System.IO.Path]::GetFileName($call.Path) -in @('build', 'lab', 'poc')
            ((Get-ExcludedRule -Call $call) -contains 'PSAvoidUsingWriteHost') | Should-Be $isScriptFolder
        }
    }

    It 'fails when the <Pass> pass reports a Warning' -ForEach @(
        @{ Pass = 'PSUseCorrectCasing'; InCasingPass = $true }
        @{ Pass = 'other rules'; InCasingPass = $false }
    ) {
        $state.FindingSeverity = 'Warning'
        $state.FindingInCasingPass = $InCasingPass

        $message = Get-MiraTestErrorMessage { & $buildScript -Task Analyze -InformationAction Ignore }

        $message | Should-BeLikeString 'Analyze:*findings with severity Error or Warning*'
    }
}

# Temporary: remove with the casing pass in build.ps1 once PSScriptAnalyzer ships pull request 2304.
Describe 'Analyzed scripts' {
    It 'do not call Export-ModuleMember, which crashes PSScriptAnalyzer 1.25.0 at random (PSScriptAnalyzer issue 1351)' {
        $offenders = foreach ($folder in @('src', 'tests', 'build', 'lab', 'poc')) {
            $path = Join-Path -Path $repositoryRoot -ChildPath $folder
            if (-not (Test-Path -LiteralPath $path -PathType Container)) { continue }
            foreach ($file in @(Get-ChildItem -LiteralPath $path -Recurse -File -Include '*.ps1', '*.psm1')) {
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                $calls = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Export-ModuleMember'
                    }, $true)
                if (@($calls).Count -gt 0) { [System.IO.Path]::GetRelativePath($repositoryRoot, $file.FullName) }
            }
        }

        Should-BeEquivalent -Expected @() -Actual @($offenders)
    }
}
