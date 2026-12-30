function Test-MiraIdentityConflict {
    <#
    .SYNOPSIS
        Tells whether devices that share a chassis id are really different devices.

    .DESCRIPTION
        A chassis id that is not a MAC address is only a name, such as the interface name eth0, and
        different devices can have the same one. This check compares what else is known about the
        devices (plan section 5.4). Two of them are different devices when:
        * both list MAC addresses and share none;
        * one of them lists no MAC address, both list IP addresses and they share none.

        Addresses that several devices can share are no evidence: Test-MiraIdentityMacAddress and
        Test-MiraIdentityIpAddress refuse them. A device that lists nothing contradicts no other.

        Two devices that share nothing are still one when others connect them, such as a third one
        that shares a MAC address with each.

        The time grows with the number of addresses, not with the number of pairs, because a device
        can list 100 000 of them.

    .PARAMETER Device
        The devices with the same chassis id, partial or merged. One device alone gives $false.

    .EXAMPLE
        Test-MiraIdentityConflict -Device $first, $second

        Returns $true when the evidence shows that the two are different devices.

    .EXAMPLE
        Test-MiraIdentityConflict -Device $carriers

        Returns $true when a chassis id belongs to more than one device.

    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Device')]
        [object[]] $Device
    )

    [int[]] $parent = [System.Linq.Enumerable]::ToArray([System.Linq.Enumerable]::Range(0, $Device.Count))
    # The first device that lists each address.
    $holders = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    $groups = [System.Collections.Generic.HashSet[int]]::new()
    [int] $holder = 0
    [int] $withMacCount = 0

    # MAC addresses first. When those leave one device, the ones without a MAC address are compared
    # with it, and with each other, by IP address.
    foreach ($property in @('MacAddresses', 'IpAddresses')) {
        $holders.Clear()
        $groups.Clear()
        $listed = [System.Collections.Generic.List[int]]::new()
        for ([int] $index = 0; $index -lt $Device.Count; $index++) {
            [bool] $hasEvidence = $false
            foreach ($value in $Device[$index].$property) {
                [bool] $isUsable = if ($property -ceq 'MacAddresses') { Test-MiraIdentityMacAddress -Value $value } else { Test-MiraIdentityIpAddress -Value $value }
                if (-not $isUsable) {
                    continue
                }
                $hasEvidence = $true
                if (-not $holders.TryGetValue($value, [ref]$holder)) {
                    $holders.Add($value, $index)
                } elseif ($parent[$holder] -ne $parent[$index]) {
                    Join-MiraIdentityGroup -Parent $parent -First $holder -Second $index
                }
            }
            if ($hasEvidence) {
                $listed.Add($index)
            }
        }
        for ([int] $index = 0; $index -lt $parent.Count; $index++) {
            $parent[$index] = $parent[$parent[$index]]
        }
        foreach ($item in $listed) {
            $null = $groups.Add($parent[$item])
        }
        if ($groups.Count -gt 1) {
            return $true
        }
        if ($property -ceq 'MacAddresses') {
            $withMacCount = $listed.Count
        }
        if ($withMacCount -eq $Device.Count) {
            break
        }
    }
    $false
}
