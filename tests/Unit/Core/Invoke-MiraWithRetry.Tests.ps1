BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Invoke-RetryScenario {
        # Runs a script block that fails the first FailureCount times. Returns what came out, the
        # error that came through, the start time of each attempt in ms and the verbose messages.
        param([int] $FailureCount, [int] $RetryCount, [int] $BackoffBaseMs)

        InModuleScope $MiraModuleName -Parameters @{ FailureCount = $FailureCount; RetryCount = $RetryCount; BackoffBaseMs = $BackoffBaseMs } {
            param($FailureCount, $RetryCount, $BackoffBaseMs)

            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            $startedAt = [System.Collections.Generic.List[double]]::new()
            $state = @{ FailuresLeft = $FailureCount }
            $arguments = @{
                RetryCount    = $RetryCount
                BackoffBaseMs = $BackoffBaseMs
                ScriptBlock   = {
                    $startedAt.Add($clock.Elapsed.TotalMilliseconds)
                    "output $($startedAt.Count)"
                    if ($state.FailuresLeft -gt 0) {
                        $state.FailuresLeft--
                        throw [System.TimeoutException]::new("failure $($startedAt.Count)")
                    }
                }
            }
            $failure = $null
            $records = [System.Collections.Generic.List[object]]::new()
            try {
                Invoke-MiraWithRetry @arguments -Verbose 4>&1 | ForEach-Object -Process { $records.Add($_) }
            } catch {
                $failure = $_
            }
            [pscustomobject]@{
                StartedAt = $startedAt.ToArray()
                Output    = @($records | Where-Object -FilterScript { $_ -isnot [System.Management.Automation.VerboseRecord] })
                Verbose   = @($records | Where-Object -FilterScript { $_ -is [System.Management.Automation.VerboseRecord] } | ForEach-Object -MemberName Message)
                Failure   = $failure
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Invoke-MiraWithRetry' {
    It 'runs the script block <Attempts> times when it fails <FailureCount> times with <RetryCount> retries' -ForEach @(
        @{ FailureCount = 0; RetryCount = 2; Attempts = 1 }
        @{ FailureCount = 1; RetryCount = 2; Attempts = 2 }
        @{ FailureCount = 2; RetryCount = 2; Attempts = 3 }
    ) {
        $result = Invoke-RetryScenario -FailureCount $FailureCount -RetryCount $RetryCount -BackoffBaseMs 0

        $result.StartedAt.Count | Should-Be $Attempts
        $result.Failure | Should-BeNull
        # Only the attempt that succeeded returns output, so a retry never gives duplicates.
        Should-BeCollection -Actual $result.Output -Expected @("output $Attempts")
        $result.Verbose.Count | Should-Be ($Attempts - 1)
    }

    It 'gives up after 1 + <RetryCount> attempts and throws the last error' -ForEach @(
        @{ RetryCount = 0 }
        @{ RetryCount = 3 }
    ) {
        $result = Invoke-RetryScenario -FailureCount 100 -RetryCount $RetryCount -BackoffBaseMs 0

        $result.StartedAt.Count | Should-Be (1 + $RetryCount)
        $result.Failure.Exception.GetType().FullName | Should-Be 'System.TimeoutException'
        $result.Failure.Exception.Message | Should-Be "failure $(1 + $RetryCount)"
        $result.Output.Count | Should-Be 0
        $result.Verbose.Count | Should-Be $RetryCount
    }

    It 'doubles the pause before each retry and adds up to 100 ms of jitter' {
        # With a base above 100 ms the jitter cannot hide the growth: 110-210, 220-320, 440-540.
        $result = Invoke-RetryScenario -FailureCount 3 -RetryCount 3 -BackoffBaseMs 110

        $announced = @($result.Verbose | ForEach-Object -Process { [int][regex]::Match($_, 'in (\d+) ms').Groups[1].Value })
        $announced.Count | Should-Be 3
        for ($n = 0; $n -lt 3; $n++) {
            $minimum = 110 * [math]::Pow(2, $n)
            $announced[$n] | Should-BeGreaterThanOrEqual $minimum
            $announced[$n] | Should-BeLessThanOrEqual ($minimum + 100)
            # The real pause. Timers may wake a little early (16 ms on Windows) and late on a busy machine.
            $pause = $result.StartedAt[$n + 1] - $result.StartedAt[$n]
            $pause | Should-BeGreaterThanOrEqual ($announced[$n] - 16)
        }
    }

    It 'varies the jitter between runs' {
        $delays = foreach ($run in 1..4) {
            (Invoke-RetryScenario -FailureCount 3 -RetryCount 3 -BackoffBaseMs 0).Verbose |
                ForEach-Object -Process { [int][regex]::Match($_, 'in (\d+) ms').Groups[1].Value }
        }

        @($delays).Count | Should-Be 12
        @($delays | Sort-Object -Unique).Count | Should-BeGreaterThan 1
        ($delays | Measure-Object -Maximum).Maximum | Should-BeLessThanOrEqual 100
    }

    It 'keeps the event code of a MIRA error and names only the error type in the verbose stream' {
        $result = InModuleScope $MiraModuleName {
            $messages = [System.Collections.Generic.List[string]]::new()
            $errorId = $null
            try {
                Invoke-MiraWithRetry -RetryCount 1 -BackoffBaseMs 0 -Verbose -ScriptBlock {
                    $exception = [System.InvalidOperationException]::new("text from a device`e[31m")
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'SNMP_TIMEOUT', 'OperationTimeout', $null)
                } 4>&1 | ForEach-Object -Process { $messages.Add([string]$_) }
            } catch {
                $errorId = $_.FullyQualifiedErrorId
            }
            [pscustomobject]@{ ErrorId = $errorId; Messages = $messages.ToArray() }
        }

        $result.ErrorId.Split(',')[0] | Should-Be 'SNMP_TIMEOUT'
        $result.Messages.Count | Should-Be 1
        $result.Messages[0] | Should-BeLikeString '*InvalidOperationException*'
        $result.Messages[0] | Should-NotBeLikeString '*text from a device*'
    }

    It 'retries a non-terminating error only with -ErrorAction Stop' {
        $attempts = InModuleScope $MiraModuleName {
            # Set here, because GitHub Actions runs pwsh steps with the preference Stop.
            $ErrorActionPreference = 'Continue'
            $count = @{ Default = 0; Stop = 0 }
            Invoke-MiraWithRetry -RetryCount 1 -BackoffBaseMs 0 -ScriptBlock { $count.Default++; Write-Error -Message 'one target failed' } 2>$null
            try {
                Invoke-MiraWithRetry -RetryCount 1 -BackoffBaseMs 0 -ErrorAction Stop -ScriptBlock { $count.Stop++; Write-Error -Message 'one target failed' }
            } catch [Microsoft.PowerShell.Commands.WriteErrorException] {
                $null = $_
            }
            $count
        }

        $attempts.Default | Should-Be 1
        $attempts.Stop | Should-Be 2
    }

    It 'stops after one attempt when the script block uses <Keyword> outside a loop of its own' -ForEach @(
        @{ Keyword = 'break' }
        @{ Keyword = 'continue' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Keyword = $Keyword } {
            param($Keyword)
            $state = @{ Keyword = $Keyword; Attempts = 0; Failure = $null }
            try {
                Invoke-MiraWithRetry -RetryCount 2 -BackoffBaseMs 0 -ScriptBlock {
                    $state.Attempts++
                    # Ends the test if the keyword ever reaches the retry loop again.
                    if ($state.Attempts -gt 5) { throw 'The attempt limit does not hold.' }
                    if ($state.Keyword -eq 'break') { break } else { continue }
                }
            } catch {
                $state.Failure = $_.Exception.GetType().FullName
            }
            $state
        }

        $result.Attempts | Should-Be 1
        $result.Failure | Should-Be 'System.Diagnostics.UnreachableException'
    }

    It 'returns <Name> as the script block wrote it' -ForEach @(
        @{ Name = 'nothing'; ScriptBlock = { }; Expected = 0 }
        @{ Name = 'several objects'; ScriptBlock = { 1; 2; 3 }; Expected = 3 }
        @{ Name = 'one array as one object'; ScriptBlock = { , @(1, 2) }; Expected = 1 }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Block = $ScriptBlock } {
            param($Block)
            $items = [System.Collections.Generic.List[object]]::new()
            Invoke-MiraWithRetry -RetryCount 0 -BackoffBaseMs 0 -ScriptBlock $Block | ForEach-Object -Process { $items.Add($_) }
            $items.Count
        }

        $result | Should-Be $Expected
    }

    It 'rejects <Name> <Value>' -ForEach @(
        @{ Name = 'RetryCount'; Value = -1 }
        @{ Name = 'RetryCount'; Value = 11 }
        @{ Name = 'BackoffBaseMs'; Value = -1 }
        @{ Name = 'BackoffBaseMs'; Value = 10001 }
    ) {
        $arguments = @{ ScriptBlock = { }; RetryCount = 0; BackoffBaseMs = 0 }
        $arguments[$Name] = $Value

        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Arguments = $arguments } { param($Arguments) Invoke-MiraWithRetry @Arguments }
        }

        $message | Should-BeLikeString "*'$Name'*"
    }
}
