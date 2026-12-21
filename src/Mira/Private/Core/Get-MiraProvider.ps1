function Get-MiraProvider {
    <#
    .SYNOPSIS
        Lists the registered providers in the order a scan runs them.

    .DESCRIPTION
        Returns one object per provider that Register-MiraProvider registered, with Name, Phase,
        Order and Command, sorted by phase, then by order. Without providers it
        returns nothing.

    .EXAMPLE
        Get-MiraProvider

        Lists every provider, such as Icmp with order 10 before Arp with order 20.

    .EXAMPLE
        foreach ($provider in @(Get-MiraProvider)) { & $provider.Command -Target $targets -Context $context }

        Runs every provider in turn.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    # Register-MiraProvider refuses two providers with the same phase and order, so this order is unique.
    $script:MiraProviders.Values | Sort-Object -Property 'Phase', 'Order'
}
