function Get-MiraDeviceMatchKey {
    <#
    .SYNOPSIS
        Gives the aliases by which each device of a scan can be recognized in another scan.

    .DESCRIPTION
        Returns one object per device, in the same order, with two lists:
        * Strong: the MAC addresses and the chassis id. A bridge address counts as the MAC address that
          it is, so basemac:<mac> becomes mac:<mac>.
        * Address: the ip: aliases.

        A chassis id that is not a MAC address is only a name. When several devices of the scan have
        the same one, it identifies none of them (plan section 5.4), so it is left out.

    .PARAMETER Device
        The devices of one scan.

    .EXAMPLE
        Get-MiraDeviceMatchKey -Device $snapshot.Devices

        Returns the aliases of every device of the scan.

    .EXAMPLE
        @(Get-MiraDeviceMatchKey -Device $device)[0].Strong.Count

        Returns 0 for a host of which only the IP address is known.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSTypeName('Mira.Device')]
        [object[]] $Device
    )

    # Ordinal sets: the PowerShell operators ignore invisible characters, so two names could be equal.
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $shared = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($item in $Device) {
        foreach ($alias in $item.Aliases) {
            if ($alias.StartsWith('chassis:', [System.StringComparison]::Ordinal) -and -not $seen.Add($alias)) {
                $null = $shared.Add($alias)
            }
        }
    }

    foreach ($item in $Device) {
        $strong = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        $address = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($alias in $item.Aliases) {
            if ($alias.StartsWith('ip:', [System.StringComparison]::Ordinal)) {
                $null = $address.Add($alias)
            } elseif ($alias.StartsWith('basemac:', [System.StringComparison]::Ordinal)) {
                $null = $strong.Add($alias.Substring(4))
            } elseif (-not $shared.Contains($alias)) {
                $null = $strong.Add($alias)
            }
        }
        [pscustomobject]@{
            Strong  = [string[]]@($strong)
            Address = [string[]]@($address)
        }
    }
}
