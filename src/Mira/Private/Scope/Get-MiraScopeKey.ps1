function Get-MiraScopeKey {
    <#
    .SYNOPSIS
        Returns a text that is the same for two scans of the same scope.

    .DESCRIPTION
        Two scans have the same scope when they have the same set of subnets and the same set of
        exclusions (plan section 5.8). Order and repeats do not matter. MIRA compares only such scans
        by default, and retention keeps the two latest scans of each scope.

        The subnets are compared as the user gave them: 198.18.1.0/24 is another scope than
        198.18.1.0/25 with 198.18.1.128/25, although the addresses are nearly the same.

        Compare the keys with -ceq. The text has no other use.

    .PARAMETER Subnet
        The subnets of the scan: Subnets of a Mira.ScanSummary or of the Parameters of a snapshot.

    .PARAMETER Exclude
        The exclusions of the scan: Exclude of the same object.

    .EXAMPLE
        $key = Get-MiraScopeKey -Subnet $scan.Subnets -Exclude $scan.Exclude
        $scans | Where-Object -FilterScript { (Get-MiraScopeKey -Subnet $_.Subnets -Exclude $_.Exclude) -ceq $key }

        Gets the scans with the same scope as $scan.

    .EXAMPLE
        Get-MiraScopeKey -Subnet $snapshot.Parameters.Subnets -Exclude $snapshot.Parameters.Exclude

        Returns the key of a loaded snapshot.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string[]] $Subnet,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]] $Exclude = @()
    )

    $subnets = [System.Collections.Generic.SortedSet[string]]::new($Subnet, [System.StringComparer]::Ordinal)
    $exclusions = [System.Collections.Generic.SortedSet[string]]::new($Exclude, [System.StringComparer]::Ordinal)
    # JSON, because it quotes the texts: a list in a file that somebody changed cannot pass for another.
    ConvertTo-Json -InputObject @([string[]]@($subnets), [string[]]@($exclusions)) -Compress
}
