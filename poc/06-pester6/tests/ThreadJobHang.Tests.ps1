# PoC 6 (task P0.9): a thread job that calls a mocked command through a script block passed with
# $using: never finishes. Stop-Job blocks as well, and the pwsh process does not exit after the run.
# Invoke-Pester6Poc.ps1 runs this file alone in a child process and kills it after a timeout.
# Never add it to a normal test run.
Describe 'Start-ThreadJob with a mocked command in a passed script block' -Tag 'Hang' {
    It 'does not finish within 5 seconds' {
        Mock Get-Date { [datetime]::new(2000, 1, 1) }
        $block = { (Get-Date).Year }

        $job = Start-ThreadJob -ScriptBlock { & $using:block }
        $finished = Wait-Job -Job $job -Timeout 5

        $finished | Should-BeNull
        $job.State | Should-Be 'Running'
    }
}
