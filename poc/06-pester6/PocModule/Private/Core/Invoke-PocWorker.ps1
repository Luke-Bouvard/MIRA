function Invoke-PocWorker {
    # Shaped like Invoke-MiraWorker (plan section 5.6): the single mock boundary for parallel code.
    # Mode Parallel rebuilds the worker from its text in each ForEach-Object -Parallel runspace,
    # mode ThreadJob does the same in one Start-ThreadJob per item, mode Loop calls the stored
    # script block in the caller's runspace.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ $script:PocWorkers.ContainsKey($_) }, ErrorMessage = 'Unknown worker "{0}".')]
        [string] $Name,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable[]] $InputObject,

        [Parameter(Mandatory)]
        [ValidateRange(1, 256)]
        [int] $ThrottleLimit
    )

    if ($InputObject.Count -eq 0) {
        return
    }

    $workerText = $script:PocWorkers[$Name].ToString()
    switch ($script:PocConfig.Mode) {
        'Parallel' {
            $InputObject | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                $worker = [scriptblock]::Create($using:workerText)
                & $worker -Item $_
            }
        }
        'ThreadJob' {
            $jobs = foreach ($item in $InputObject) {
                Start-ThreadJob -ThrottleLimit $ThrottleLimit -ScriptBlock {
                    $worker = [scriptblock]::Create($using:workerText)
                    & $worker -Item $using:item
                }
            }
            $jobs | Receive-Job -Wait -AutoRemoveJob
        }
        default {
            $worker = $script:PocWorkers[$Name]
            $InputObject | ForEach-Object -Process { & $worker -Item $_ }
        }
    }
}
