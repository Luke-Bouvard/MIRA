function Test-MiraTargetInScope {
    <#
    .SYNOPSIS
        Returns $true when MIRA may contact an address, and $false in every other case.

    .DESCRIPTION
        The single scope check, used by every provider and by the merge step (plan section 5.12).

        Any doubt is a no. Text that is not an IPv4 address, such as a value from the ARP table of a
        router, is out of scope. So are a list of addresses, and every address when there is no
        Mira.Scope or a damaged one. The function returns $false instead of an error: after an error,
        PowerShell can go on with the next statement, and a caller that skips on "not in scope" would
        then contact the address.

    .PARAMETER Address
        The address to check, as text. One address: a list is never in scope.

    .PARAMETER Scope
        The Mira.Scope from Resolve-MiraScope, as in the Scope property of the scan context.

    .EXAMPLE
        if (Test-MiraTargetInScope -Address $target.Address -Scope $Context.Scope) { $target }

        Keeps a target that is in scope.

    .EXAMPLE
        Test-MiraTargetInScope -Address '203.0.113.1' -Scope (Resolve-MiraScope -Subnet '198.18.1.0/24' -MaxAddressCount 65536)

        Returns $false.

    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        # [object] for both: another type must give $false here, not a parameter error.
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [AllowEmptyCollection()]
        [object] $Address,

        # [object], as above.
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [AllowEmptyCollection()]
        [object] $Scope
    )

    if ($Address -isnot [string] -or $null -eq $Scope -or $Scope.PSObject.TypeNames -cnotcontains 'Mira.Scope') {
        return $false
    }
    # The try makes every error in a damaged scope end the search. Without it, PowerShell would go on
    # inside the loop, which then never ends.
    try {
        [System.Nullable[long]] $number = ConvertFrom-MiraIpAddress -Value $Address
        if ($null -eq $number) {
            return $false
        }

        # Binary search: the ranges are sorted and do not overlap.
        [int] $low = 0
        [int] $high = $Scope.Ranges.Count - 1
        while ($low -le $high) {
            [int] $middle = ($low + $high) -shr 1
            if ($number -lt $Scope.Ranges[$middle].First) {
                $high = $middle - 1
            } elseif ($number -gt $Scope.Ranges[$middle].Last) {
                $low = $middle + 1
            } else {
                # $null and NaN are neither below nor above a number, so a damaged range ends here too.
                return $Scope.Ranges[$middle].First -is [long] -and $Scope.Ranges[$middle].Last -is [long]
            }
        }
        $false
    } catch {
        Write-Debug -Message "The scope is damaged, so no address is in scope: $($_.Exception.Message)"
        $false
    }
}
