function Compare-MiraScan {
    <#
    .SYNOPSIS
        Shows what changed in the network between two scans.

    .DESCRIPTION
        Returns the devices that were added, removed or changed, with the old and new values, and the links
        that were added or removed. MIRA recognizes a device by its MAC addresses and chassis id, so a
        device with a new IP address is changed, and not removed and added.

        Without scan ids the command compares the latest scan with its reference: the most recent earlier
        scan of the same subnets and exclusions, in any order. When there is none, it warns and returns
        nothing. That is normal for the first scan of a subnet.

        Two scans that you name are always compared. When they do not have the same subnets and exclusions,
        the command warns: a device can then show as added or removed only because one of the scans did not
        look for it.

        When a device answered SNMP in only one of the scans, the result shows that, and not the values that
        are only missing because MIRA could not read them. A lower uptime than before shows as Rebooted, with
        both uptimes in seconds. Diff.Properties in mira.config.psd1 sets which properties are compared.

    .PARAMETER ReferenceScanId
        The id of the scan to compare with, normally the older one. The default is the most recent scan of
        the same subnets and exclusions before the other scan.

    .PARAMETER DifferenceScanId
        The id of the other scan, normally the newer one. The default is the latest scan.

    .EXAMPLE
        Compare-MiraScan

        Shows how many devices and links changed since the previous scan of the same subnets.

    .EXAMPLE
        (Compare-MiraScan).Changed | Where-Object -Property DisplayName -EQ 'core-1' | Select-Object -ExpandProperty Properties

        Shows the old and new value of every property that changed on one device.

    .EXAMPLE
        Compare-MiraScan -ReferenceScanId 20261124T101500Z-1a2b3c4d -DifferenceScanId 20261201T101500Z-5e6f7a8b

        Compares two scans that you choose. Get-MiraScan shows the ids.

    .INPUTS
        None. This command takes no input from the pipeline.

    .OUTPUTS
        Mira.ScanDiff

    .LINK
        Get-MiraScan

    .LINK
        Get-MiraDevice

    .LINK
        Start-MiraScan
    #>
    [CmdletBinding()]
    [OutputType('Mira.ScanDiff')]
    param(
        [Parameter()]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ReferenceScanId,

        [Parameter()]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $DifferenceScanId
    )

    try {
        [hashtable] $config = Get-MiraConfiguration
        [pscustomobject] $storage = Get-MiraStorage -Name $config.Storage.Backend

        if (-not $PSBoundParameters.ContainsKey('DifferenceScanId')) {
            [pscustomobject] $latest = & $storage.List | Select-Object -First 1
            if ($null -eq $latest) {
                Write-MiraLog -EventCode 'DIFF_NO_REFERENCE' -Case 'NoScans'
                return
            }
            $DifferenceScanId = $latest.ScanId
        }
        [pscustomobject] $difference = & $storage.Read -ScanId $DifferenceScanId

        if (-not $PSBoundParameters.ContainsKey('ReferenceScanId')) {
            [hashtable] $search = @{
                Backend = $config.Storage.Backend
                Subnet  = $difference.Parameters.Subnets
                Exclude = $difference.Parameters.Exclude
                Before  = $DifferenceScanId
            }
            # Untyped: $null means there is none, and the parameter would refuse it.
            $previousId = Find-MiraReferenceScan @search
            if ($null -eq $previousId) {
                Write-MiraLog -EventCode 'DIFF_NO_REFERENCE' -ArgumentList $DifferenceScanId
                return
            }
            $ReferenceScanId = $previousId
        }
        [pscustomobject] $reference = & $storage.Read -ScanId $ReferenceScanId

        [string[]] $scopeKeys = foreach ($snapshot in @($reference, $difference)) {
            Get-MiraScopeKey -Subnet $snapshot.Parameters.Subnets -Exclude $snapshot.Parameters.Exclude
        }
        if ($scopeKeys[0] -cne $scopeKeys[1]) {
            Write-MiraLog -EventCode 'DIFF_SCOPE_MISMATCH' -ArgumentList $ReferenceScanId, $DifferenceScanId
        }
        Compare-MiraSnapshot -Reference $reference -Difference $difference -Property $config.Diff.Properties
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
}
