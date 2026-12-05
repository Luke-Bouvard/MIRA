BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:workflowPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath '.github/workflows/ci.yml'
    # Plain text checks: no YAML parser is a dependency (plan section 2.2).
    $script:lines = if (Test-Path -LiteralPath $workflowPath -PathType Leaf) { [string[]][System.IO.File]::ReadAllLines($workflowPath) } else { [string[]]@() }
    $script:text = $lines -join "`n"
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'CI workflow (.github/workflows/ci.yml)' {
    It 'exists' {
        Test-Path -LiteralPath $workflowPath -PathType Leaf | Should-BeTrue
    }

    It 'pins every action to a full commit SHA with the tag in a comment (plan section 6)' {
        $uses = @($lines | Where-Object { $_ -match '^\s*(-\s+)?uses:' })
        $uses.Count | Should-BeGreaterThan 0
        $unpinned = @($uses | Where-Object { $_ -notmatch '^\s*(-\s+)?uses:\s+[\w.-]+/[\w.-]+@[0-9a-f]{40}\s+#\s+v\d+(\.\d+){0,2}\s*$' })
        Should-BeEquivalent -Expected @() -Actual $unpinned
    }

    It 'grants only read access to the repository contents' {
        $text | Should-MatchString '(?m)^permissions:\n  contents: read\n(?!  )'
        $text | Should-NotMatchString '(?m)^\s+permissions:'
        $text | Should-NotMatchString 'write'
    }

    It 'runs on pushes to main and on pull requests, never on pull_request_target' {
        $text | Should-MatchString '(?m)^  push:\n    branches: \[main\]$'
        $text | Should-MatchString '(?m)^  pull_request:$'
        $text | Should-NotMatchString 'pull_request_target'
    }

    It 'runs the unit job on Linux and Windows without stopping the other platform on a failure' {
        $text | Should-MatchString '(?m)^\s+os: \[ubuntu-latest, windows-latest\]$'
        $text | Should-MatchString '(?m)^\s+fail-fast: false$'
        $text | Should-MatchString '(?m)^\s+runs-on: \$\{\{ matrix\.os \}\}$'
    }

    It 'checks out without keeping the token in the git configuration' {
        $text | Should-MatchString '(?m)^\s+persist-credentials: false$'
    }

    It 'requires PowerShell 7.6 and runs every build task the unit job needs' {
        $text | Should-MatchString "\[version\]'7\.6'"
        $text | Should-MatchString '(?m)^\s+run: \./build/build\.ps1 -Task Bootstrap, Fetch, Build, Analyze, UnitTest$'
    }

    It 'uploads the test results even when a step fails' {
        $text | Should-MatchString '(?m)^\s+if: always\(\)$'
        $text | Should-MatchString '(?m)^\s+path: out/test-results$'
    }

    It 'limits how long a job may run, because the analyzer can hang (plan section 12)' {
        $text | Should-MatchString '(?m)^    timeout-minutes: \d+$'
    }
}
