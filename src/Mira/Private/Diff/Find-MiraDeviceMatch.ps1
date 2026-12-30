function Find-MiraDeviceMatch {
    <#
    .SYNOPSIS
        Finds out which devices of two scans are the same device.

    .DESCRIPTION
        A device of the newer scan is, in this order (plan section 5.8):
        1. the device of the reference scan with the same Id;
        2. one that shares a strong alias: a MAC address or a chassis id;
        3. when it has no strong alias, one without a strong alias that shares an IP address.

        A chassis id that is not a MAC address counts only when Test-MiraIdentityConflict finds no
        evidence against it, also when it is the Id.

        When several devices fit, the one that shares the most aliases counts, and the function logs
        DIFF_AMBIGUOUS_MATCH. Each device of the reference scan belongs to one device at most. When two
        devices want the same one, the one that shares the most aliases gets it.

    .PARAMETER Reference
        The devices of the reference scan.

    .PARAMETER Difference
        The devices of the newer scan.

    .EXAMPLE
        Find-MiraDeviceMatch -Reference $Reference.Devices -Difference $Difference.Devices

        Returns a dictionary: the position of a device in the newer scan gives its position in the
        reference scan. A device without a match is not in it.

    .EXAMPLE
        (Find-MiraDeviceMatch -Reference $old -Difference $new).ContainsKey(0)

        Returns $false when the first device of the newer scan is new.

    .OUTPUTS
        System.Collections.Generic.Dictionary[int, int]
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Generic.Dictionary[int, int]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSTypeName('Mira.Device')]
        [object[]] $Reference,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSTypeName('Mira.Device')]
        [object[]] $Difference
    )

    # How many devices a warning names.
    [int] $maximumNames = 5
    $match = [System.Collections.Generic.Dictionary[int, int]]::new()
    $taken = [System.Collections.Generic.HashSet[int]]::new()

    $byId = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    for ([int] $index = 0; $index -lt $Reference.Count; $index++) {
        $null = $byId.TryAdd($Reference[$index].Id, $index)
    }
    [int] $position = 0
    for ([int] $index = 0; $index -lt $Difference.Count; $index++) {
        [string] $id = $Difference[$index].Id
        if (-not $byId.TryGetValue($id, [ref]$position)) {
            continue
        }
        if ($id.StartsWith('chassis:', [System.StringComparison]::Ordinal) -and (Test-MiraIdentityConflict -Device $Reference[$position], $Difference[$index])) {
            continue
        }
        if ($taken.Add($position)) {
            $match.Add($index, $position)
        }
    }

    [object[]] $referenceKeys = @(Get-MiraDeviceMatchKey -Device $Reference)
    [object[]] $differenceKeys = @(Get-MiraDeviceMatchKey -Device $Difference)
    # The remaining devices of the reference scan with each alias.
    $holders = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new([System.StringComparer]::Ordinal)
    # Untyped: TryGetValue needs a variable that holds $null.
    $list = $null
    for ([int] $index = 0; $index -lt $Reference.Count; $index++) {
        if ($taken.Contains($index)) {
            continue
        }
        foreach ($key in @($referenceKeys[$index].Strong; $referenceKeys[$index].Address)) {
            if (-not $holders.TryGetValue($key, [ref]$list)) {
                $list = [System.Collections.Generic.List[int]]::new()
                $holders.Add($key, $list)
            }
            $list.Add($index)
        }
    }

    $pairs = [System.Collections.Generic.List[object]]::new()
    for ([int] $index = 0; $index -lt $Difference.Count; $index++) {
        if ($match.ContainsKey($index)) {
            continue
        }
        # The number of shared aliases per candidate.
        $candidates = [System.Collections.Generic.Dictionary[int, int]]::new()
        # Whether the evidence contradicts a candidate. Kept, because a hostile device can list many
        # chassis ids, and the check goes through all its addresses.
        $conflicts = [System.Collections.Generic.Dictionary[int, bool]]::new()
        [bool] $isStrong = $differenceKeys[$index].Strong.Count -gt 0
        foreach ($key in ($isStrong ? $differenceKeys[$index].Strong : $differenceKeys[$index].Address)) {
            if (-not $holders.TryGetValue($key, [ref]$list)) {
                continue
            }
            foreach ($candidate in $list) {
                if (-not $isStrong -and $referenceKeys[$candidate].Strong.Count -gt 0) {
                    continue
                }
                if ($key.StartsWith('chassis:', [System.StringComparison]::Ordinal)) {
                    if (-not $conflicts.ContainsKey($candidate)) {
                        $conflicts.Add($candidate, (Test-MiraIdentityConflict -Device $Reference[$candidate], $Difference[$index]))
                    }
                    if ($conflicts[$candidate]) {
                        continue
                    }
                }
                $candidates[$candidate] = $candidates.ContainsKey($candidate) ? $candidates[$candidate] + 1 : 1
            }
        }
        if ($candidates.Count -eq 0) {
            continue
        }
        if ($isStrong) {
            # An address makes no candidate here, but it does count as a shared alias.
            foreach ($key in $differenceKeys[$index].Address) {
                if ($holders.TryGetValue($key, [ref]$list)) {
                    foreach ($candidate in $list) {
                        if ($candidates.ContainsKey($candidate)) {
                            $candidates[$candidate]++
                        }
                    }
                }
            }
        }
        [object[]] $found = @(foreach ($candidate in $candidates.Keys) {
                [pscustomobject]@{ Shared = $candidates[$candidate]; Difference = $index; Reference = $candidate }
            })
        if ($found.Count -gt 1) {
            [string[]] $names = @($found | Sort-Object -Property @{ Expression = 'Shared'; Descending = $true }, 'Reference' | Select-Object -First $maximumNames | ForEach-Object -Process { $Reference[$_.Reference].Id })
            [string] $deviceId = $Difference[$index].Id
            Write-MiraLog -EventCode 'DIFF_AMBIGUOUS_MATCH' -ArgumentList $deviceId, $found.Count, ($names -join ', ') -Target $deviceId
        }
        $pairs.AddRange($found)
    }

    # The best pairs first. The positions decide between equal ones: a snapshot is sorted by Id, so the
    # same scans always give the same result.
    foreach ($pair in @($pairs | Sort-Object -Property @{ Expression = 'Shared'; Descending = $true }, 'Difference', 'Reference')) {
        if (-not $match.ContainsKey($pair.Difference) -and $taken.Add($pair.Reference)) {
            $match.Add($pair.Difference, $pair.Reference)
        }
    }
    $match
}
