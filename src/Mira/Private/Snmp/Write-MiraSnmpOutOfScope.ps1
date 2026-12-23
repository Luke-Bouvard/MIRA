function Write-MiraSnmpOutOfScope {
    <#
    .SYNOPSIS
        Logs how many ARP entries of a router are outside the scope, one entry per router.

    .DESCRIPTION
        ConvertFrom-MiraRouterArp is pure and only counts the entries that it drops. The SNMP provider
        passes the count of a router to this function, which logs TARGET_OUT_OF_SCOPE once (plan
        section 5.6), at Information, and nothing when the count is 0.

    .PARAMETER Address
        The IPv4 address of the router.

    .PARAMETER Count
        The OutOfScopeCount of ConvertFrom-MiraRouterArp.

    .EXAMPLE
        Write-MiraSnmpOutOfScope -Address $result.Address -Count $arp.OutOfScopeCount

        Logs the number of entries that MIRA ignores.

    .EXAMPLE
        Write-MiraSnmpOutOfScope -Address '198.18.10.1' -Count 0

        Logs nothing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Address,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $Count
    )

    if ($Count -gt 0) {
        Write-MiraLog -EventCode 'TARGET_OUT_OF_SCOPE' -ArgumentList $Address, $Count -Target $Address -Provider 'Snmp'
    }
}
