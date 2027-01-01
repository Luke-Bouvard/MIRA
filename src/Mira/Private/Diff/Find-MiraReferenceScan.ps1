function Find-MiraReferenceScan {
    <#
    .SYNOPSIS
        Finds the scan that another scan is compared with.

    .DESCRIPTION
        Returns the id of the most recent stored scan of the same scope before the given scan (plan section
        5.8), or nothing when there is none. Get-MiraScopeKey says what the same scope is. Every command
        that needs a reference scan uses this function.

        The given scan does not have to be stored. The function reads no more scans than it needs.

    .PARAMETER Backend
        The name of the storage backend: Storage.Backend of the configuration.

    .PARAMETER Subnet
        The subnets of the given scan.

    .PARAMETER Exclude
        The exclusions of the given scan.

    .PARAMETER Before
        The id of the given scan. Scan ids sort by time, so only scans with a lower id count.

    .EXAMPLE
        Find-MiraReferenceScan -Backend $config.Storage.Backend -Subnet $scope.Subnets -Exclude $scope.Exclude -Before $scanId

        Finds the reference of a scan that starts now.

    .EXAMPLE
        Find-MiraReferenceScan -Backend 'Json' -Subnet '198.18.1.0/24' -Before '20261124T101500Z-1a2b3c4d'

        Returns the id of the scan of this subnet before the one of 24 November.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Backend,

        [Parameter(Mandatory)]
        [string[]] $Subnet,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]] $Exclude = @(),

        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $Before
    )

    [string] $scopeKey = Get-MiraScopeKey -Subnet $Subnet -Exclude $Exclude
    try {
        [pscustomobject] $storage = Get-MiraStorage -Name $Backend
        # Newest first. Select-Object stops the list at the first match.
        & $storage.List | Where-Object -FilterScript {
            [string]::CompareOrdinal($_.ScanId, $Before) -lt 0 -and (Get-MiraScopeKey -Subnet $_.Subnets -Exclude $_.Exclude) -ceq $scopeKey
        } | Select-Object -First 1 -ExpandProperty ScanId
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
}
