function Get-MiraScopeAddress {
    <#
    .SYNOPSIS
        Lists every address of a scope, in ascending order.

    .DESCRIPTION
        Writes the addresses one by one, so a caller can stop early or use the pipeline.

    .PARAMETER Scope
        The Mira.Scope from Resolve-MiraScope.

    .EXAMPLE
        Get-MiraScopeAddress -Scope $context.Scope

        Lists the addresses that the first scan step contacts.

    .EXAMPLE
        Get-MiraScopeAddress -Scope (Resolve-MiraScope -Subnet '198.18.1.0/30' -MaxAddressCount 65536)

        Returns 198.18.1.1 and 198.18.1.2.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Scope')]
        [pscustomobject] $Scope
    )

    foreach ($range in $Scope.Ranges) {
        for ([long] $number = $range.First; $number -le $range.Last; $number++) {
            ConvertTo-MiraIpAddress -Number $number
        }
    }
}
