function Invoke-PocScan {
    <#
    .SYNOPSIS
        Runs the PoC provider on the given addresses.
    .DESCRIPTION
        PoC 6 only. The worker sends no traffic: it builds its answer from the work item.
    .PARAMETER Address
        Addresses to hand to the worker.
    .EXAMPLE
        Invoke-PocScan -Address '198.18.1.1'

        Returns one Poc.Device for the address.
    .EXAMPLE
        Invoke-PocScan -Address '198.18.1.1', '198.18.1.2'

        Returns one Poc.Device per address.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string[]] $Address
    )

    Invoke-PocProvider -Address $Address
}
