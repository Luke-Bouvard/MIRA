function Invoke-MiraWithRetry {
    <#
    .SYNOPSIS
        Runs a script block and tries again, with growing pauses, when it fails.

    .DESCRIPTION
        Makes at most 1 + RetryCount attempts (plan section 5.11). The pause before the first retry
        is BackoffBaseMs, and it doubles before each next one. Every pause gets up to 100 ms of
        random jitter, so calls that failed together do not all come back at the same moment.

        Every terminating error counts as a failure. A non-terminating error does not, unless the
        call has -ErrorAction Stop or the caller's $ErrorActionPreference is Stop. When the last
        attempt fails, its error is thrown unchanged. Each retry is written to the verbose stream.

        The output of an attempt is returned when the attempt succeeds. Output of a failed attempt
        is dropped, so the caller never gets the same object twice.

        The script block runs in a child scope of this function. A variable of the caller with the
        name of a parameter or variable of this function, such as $attempt, is hidden from it.

        Parallel workers cannot call module functions, so they hold their own copy of this logic.

    .PARAMETER ScriptBlock
        The work to do. It must be safe to run more than once. To leave it early, use return: break
        and continue outside a loop of its own are an error.

    .PARAMETER RetryCount
        How many times to try again after the first attempt. 0 means a single attempt.

    .PARAMETER BackoffBaseMs
        The pause before the first retry in milliseconds, without the jitter.

    .EXAMPLE
        Invoke-MiraWithRetry -RetryCount $config.Snmp.Retries -BackoffBaseMs $config.Snmp.BackoffBaseMs -ScriptBlock { Get-Content -LiteralPath $path -ErrorAction Stop }

        Reads a file. With the default configuration it tries three times, with pauses of about 250
        and 500 ms.

    .EXAMPLE
        Invoke-MiraWithRetry -RetryCount 1 -BackoffBaseMs 100 -Verbose -ScriptBlock { Get-MiraLocalNeighborRaw }

        Tries at most twice and shows the retry.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNull()]
        [scriptblock] $ScriptBlock,

        [Parameter(Mandatory)]
        [ValidateRange(0, 10)]
        [int] $RetryCount,

        [Parameter(Mandatory)]
        [ValidateRange(0, 10000)]
        [int] $BackoffBaseMs
    )

    [int] $attemptCount = 1 + $RetryCount
    [bool] $completed = $false
    for ([int] $attempt = 1; ; $attempt++) {
        try {
            # A stray break or continue in the script block ends this inner loop, not the retry loop.
            do {
                # Collected first: output that went straight to the caller could not be taken back.
                [object[]] $output = @(& $ScriptBlock)
                $completed = $true
            } while ($false)
            break
        } catch {
            if ($attempt -ge $attemptCount) {
                throw
            }
            # Get-Random never returns the maximum itself.
            [int] $delayMs = ($BackoffBaseMs -shl ($attempt - 1)) + (Get-Random -Minimum 0 -Maximum 101)
            # Only the type: the message may hold text from a device. The last error is thrown in full.
            Write-Verbose -Message "Attempt $attempt of $attemptCount failed with $($_.Exception.GetType().Name). Trying again in $delayMs ms."
            Start-Sleep -Milliseconds $delayMs
        }
    }
    if (-not $completed) {
        throw [System.Diagnostics.UnreachableException]::new('The script block of Invoke-MiraWithRetry used break or continue outside a loop of its own. Use return instead.')
    }
    $output
}
