BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:workflowPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath '.github/workflows/ci.yml'
    # Plain text checks: no YAML parser is a dependency (plan section 2.2).
    $script:lines = if (Test-Path -LiteralPath $workflowPath -PathType Leaf) { [string[]][System.IO.File]::ReadAllLines($workflowPath) } else { [string[]]@() }
    $script:text = $lines -join "`n"
    # One block per step: each block starts at a line whose first non-blank character is '-'.
    $script:steps = @($text -split '(?m)^(?=\s*- )' | Where-Object { $_ -match '^\s*- ' })
    # The text of each job, by name: a job starts at a key with two spaces before it, below "jobs:".
    $script:jobs = [ordered]@{}
    foreach ($block in @(($text -split '(?m)^jobs:\n')[-1] -split '(?m)^(?=  [\w-]+:$)')) {
        if ($block -match '\A  ([\w-]+):\n') { $jobs[$Matches[1]] = $block }
    }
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
        $text | Should-NotMatchString '(?m):\s*write(-all)?\s*$'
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

    It 'uses no untrusted event data, inputs, secrets, caches or workflow_run' {
        foreach ($pattern in '\$\{\{\s*github\.event', 'github\.head_ref', '\$\{\{\s*inputs\.', 'secrets\.', 'actions/cache', 'workflow_run') {
            $text | Should-NotMatchString $pattern
        }
    }

    It 'checks out without keeping the token in the git configuration, in every checkout step' {
        $checkouts = @($steps | Where-Object { $_ -match 'uses:\s+actions/checkout@' })
        $checkouts.Count | Should-BeGreaterThan 0
        $leaky = @($checkouts | Where-Object { $_ -notmatch '(?m)^\s+persist-credentials: false$' })
        Should-BeEquivalent -Expected @() -Actual $leaky
    }

    It 'requires PowerShell 7.6 and runs every build task the unit job needs' {
        $text | Should-MatchString "\[version\]'7\.6'"
        $text | Should-MatchString '(?m)^\s+run: \./build/build\.ps1 -Task Bootstrap, Fetch, Build, Analyze, UnitTest$'
    }

    It 'uploads only the test results, even when a step fails, in every upload step' {
        $uploads = @($steps | Where-Object { $_ -match 'uses:\s+actions/upload-artifact@' })
        $uploads.Count | Should-BeGreaterThan 0
        $wrong = @($uploads | Where-Object { $_ -notmatch '(?m)^\s+if: always\(\)$' -or $_ -notmatch '(?m)^\s+path: out/test-results$' })
        Should-BeEquivalent -Expected @() -Actual $wrong
    }

    It 'limits how long every job may run, because the analyzer can hang (plan section 12)' {
        Assert-MiraTestSequence -Actual @($jobs.Keys) -Expected @('unit', 'integration')
        foreach ($job in $jobs.Values) {
            $job | Should-MatchString '(?m)^    timeout-minutes: \d+$'
        }
    }

    It 'runs the integration tests on Linux after the unit job, in the running small lab (plan section 8.3)' {
        $job = $jobs['integration']
        $job | Should-MatchString '(?m)^    needs: unit$'
        $job | Should-MatchString '(?m)^    runs-on: ubuntu-latest$'
        # The lab scripts look for snmpsim only in .venv, and pip checks every hash (plan section 7.2).
        [string[]] $commands = @(
            'python -m venv .venv'
            '.venv/bin/pip install --require-hashes -r lab/requirements.txt'
            './build/build.ps1 -Task Bootstrap, Fetch, Build'
            './lab/Start-MiraLab.ps1 -Topology small'
            './build/build.ps1 -Task IntegrationTest'
            './lab/Stop-MiraLab.ps1'
        )
        # [object[]]: Should-BeCollection fails on an [int[]].
        [object[]] $positions = @(foreach ($command in $commands) { [regex]::Match($job, "(?m)^\s+(run: )?$([regex]::Escape($command))$").Index })
        $positions -contains 0 | Should-BeFalse
        Assert-MiraTestSequence -Actual $positions -Expected @($positions | Sort-Object)
        $job | Should-NotMatchString 'continue-on-error'
    }

    It 'sets up the Python version that lab/requirements.txt is made for' {
        $setup = @($steps | Where-Object { $_ -match 'uses:\s+actions/setup-python@' })
        $setup.Count | Should-Be 1
        $setup[0] | Should-MatchString "(?m)^\s+python-version: '3\.12'$"
    }

    It 'stops the lab even when a test fails' {
        $stop = @($steps | Where-Object { $_ -match 'Stop-MiraLab\.ps1' })
        $stop.Count | Should-Be 1
        $stop[0] | Should-MatchString '(?m)^\s+if: always\(\)$'
    }

    It 'gives each uploaded artifact its own name' {
        $names = @($lines | Where-Object { $_ -match '^\s+name: [\w-]+-results' } | ForEach-Object { $_.Trim() })
        Assert-MiraTestSequence -Actual $names -Expected @('name: unit-results-${{ matrix.os }}', 'name: integration-results')
    }
}
