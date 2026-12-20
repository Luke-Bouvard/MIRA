function Resolve-MiraScope {
    <#
    .SYNOPSIS
        Turns subnets and exclusions into the scope of a scan: the addresses MIRA may contact.

    .DESCRIPTION
        Step 1 of a scan (plan sections 5.1 and 5.12). The function:
        * takes every address of the subnets, without the network and broadcast address of a subnet
          larger than a /31. Overlapping subnets count once, so an address is in scope when at
          least one of them has it as a host address;
        * removes every address of the exclusions, the network and broadcast address included;
        * fails with SCOPE_TOO_LARGE when more than MaxAddressCount addresses are left. There is no
          switch to get around the limit.

        The result is a Mira.Scope with sorted ranges, not a list of addresses, so a large subnet
        costs no memory before the limit is checked. Test-MiraTargetInScope checks an address
        against it, and Get-MiraScopeAddress lists its addresses.

        When exclusions are given, the function logs once with SCOPE_EXCLUDED how many addresses
        they leave out. A scope can be empty: AddressCount is then 0, and the scan contacts nothing.

    .PARAMETER Subnet
        The subnets to scan: IPv4 CIDR notation such as 10.0.0.0/24, or single addresses. They may
        not hold 224.0.0.0 or a higher address: multicast, reserved or broadcast.

    .PARAMETER Exclude
        The subnets and addresses to leave out, in the same notation.

    .PARAMETER MaxAddressCount
        The largest number of addresses allowed, from Scope.MaxAddresses of the configuration.

    .EXAMPLE
        $context.Scope = Resolve-MiraScope -Subnet $Subnet -Exclude $Exclude -MaxAddressCount $config.Scope.MaxAddresses

        Resolves the scope of a scan and puts it in the scan context.

    .EXAMPLE
        (Resolve-MiraScope -Subnet '198.18.1.0/24' -Exclude '198.18.1.128/25' -MaxAddressCount 65536).AddressCount

        Returns 127.

    .OUTPUTS
        Mira.Scope
    #>
    [CmdletBinding()]
    [OutputType('Mira.Scope')]
    param(
        # AllowEmptyString: the message of Assert-MiraSubnet has an example, the one of PowerShell not.
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [ValidateScript({ Assert-MiraSubnet -Value $_ -ForScan })]
        [string[]] $Subnet,

        [Parameter()]
        [AllowEmptyCollection()]
        [ValidateScript({ Assert-MiraSubnet -Value $_ })]
        [string[]] $Exclude = @(),

        # The same limits as Scope.MaxAddresses in Test-MiraConfiguration.
        [Parameter(Mandatory)]
        [ValidateRange(1, 16777216)]
        [int] $MaxAddressCount
    )

    # The catch stops the function, so a failure never leaves a scope without its exclusions.
    try {
        [pscustomobject[]] $subnetRanges = @(
            foreach ($text in $Subnet) {
                [pscustomobject] $block = ConvertFrom-MiraSubnet -Value $text
                [int] $edge = if ($block.PrefixLength -lt 31) { 1 } else { 0 }
                [pscustomobject]@{ First = $block.First + $edge; Last = $block.Last - $edge }
            }
        )
        [object[]] $included = @(Merge-MiraAddressRange -Range $subnetRanges)
        [pscustomobject[]] $excludeRanges = @(foreach ($text in $Exclude) { ConvertFrom-MiraSubnet -Value $text })
        [object[]] $excluded = @(Merge-MiraAddressRange -Range $excludeRanges)

        # Both lists are sorted and their ranges do not overlap, so one pass over each is enough:
        # an exclusion that ends before this range also ends before every later one.
        $ranges = [System.Collections.Generic.List[object]]::new()
        [long] $totalCount = 0
        [long] $addressCount = 0
        [int] $index = 0
        foreach ($range in $included) {
            $totalCount += $range.Last - $range.First + 1
            [long] $next = $range.First
            while ($index -lt $excluded.Count -and $excluded[$index].Last -lt $next) {
                $index++
            }
            for ([int] $position = $index; $position -lt $excluded.Count -and $excluded[$position].First -le $range.Last; $position++) {
                if ($excluded[$position].First -gt $next) {
                    $ranges.Add([pscustomobject]@{ First = $next; Last = $excluded[$position].First - 1 })
                }
                $next = $excluded[$position].Last + 1
            }
            if ($next -le $range.Last) {
                $ranges.Add([pscustomobject]@{ First = $next; Last = $range.Last })
            }
        }
        foreach ($range in $ranges) {
            $addressCount += $range.Last - $range.First + 1
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    if ($addressCount -gt $MaxAddressCount) {
        [int] $highestLimit = 16777216
        [hashtable] $errorParameters = @{
            ArgumentList = @($addressCount, $MaxAddressCount, $highestLimit)
            Category     = 'LimitsExceeded'
            TargetObject = $Subnet -join ', '
        }
        if ($addressCount -gt $highestLimit) {
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SCOPE_TOO_LARGE' -Case 'AboveHighestLimit' @errorParameters))
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SCOPE_TOO_LARGE' @errorParameters))
    }

    if ($Exclude.Count -gt 0) {
        Write-MiraLog -EventCode 'SCOPE_EXCLUDED' -ArgumentList ($totalCount - $addressCount), $addressCount
    }
    New-MiraScope -Subnet $Subnet -Exclude $Exclude -Range $ranges.ToArray() -AddressCount $addressCount
}
