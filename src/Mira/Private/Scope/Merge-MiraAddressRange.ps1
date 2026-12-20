function Merge-MiraAddressRange {
    <#
    .SYNOPSIS
        Sorts address ranges and joins the ones that overlap or touch.

    .DESCRIPTION
        The result covers exactly the same addresses, each once, in ascending order. Resolve-MiraScope
        uses it for the subnets and for the exclusions.

    .PARAMETER Range
        Objects with First and Last, the numbers of the first and last address. May be empty.

    .EXAMPLE
        Merge-MiraAddressRange -Range ([pscustomobject]@{ First = 5; Last = 9 }), ([pscustomobject]@{ First = 1; Last = 6 })

        Returns one range, from 1 to 9.

    .EXAMPLE
        [object[]] $merged = @(Merge-MiraAddressRange -Range $ranges)

        Keeps the result an array, also with one range or none.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [pscustomobject[]] $Range
    )

    [pscustomobject] $current = $null
    foreach ($item in ($Range | Sort-Object -Property First)) {
        if ($null -eq $current) {
            $current = [pscustomobject]@{ First = [long]$item.First; Last = [long]$item.Last }
        } elseif ($item.First -le $current.Last + 1) {
            $current.Last = [math]::Max([long]$current.Last, [long]$item.Last)
        } else {
            $current
            $current = [pscustomobject]@{ First = [long]$item.First; Last = [long]$item.Last }
        }
    }
    if ($null -ne $current) {
        $current
    }
}
