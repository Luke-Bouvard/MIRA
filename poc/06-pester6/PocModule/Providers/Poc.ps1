function Invoke-PocProvider {
    # Shaped like a provider (plan section 5.6): builds work items, runs the worker through the
    # mock boundary and parses the plain data it returns in the main runspace.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string[]] $Address,

        [ValidateRange(1, 256)]
        [int] $ThrottleLimit = 4
    )

    $items = [hashtable[]]@(for ($index = 0; $index -lt $Address.Count; $index++) {
            @{ Address = $Address[$index]; Index = $index + 1 }
        })
    foreach ($result in Invoke-PocWorker -Name 'PocWalk' -InputObject $items -ThrottleLimit $ThrottleLimit) {
        try {
            ConvertFrom-PocVarbind -Address $result.Address -Varbind $result.Varbinds
        } catch [System.Management.Automation.RuntimeException] {
            Write-Warning -Message "Skipped $($result.Address): $($_.Exception.Message)"
        }
    }
}
