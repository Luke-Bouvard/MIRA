function Get-MiraDevice {
    <#
    .SYNOPSIS
        Gets the devices of a scan.

    .DESCRIPTION
        Reads a stored scan and returns its devices, with everything that MIRA learned about them. Without
        -ScanId it reads the latest scan. -Name, -IPAddress and -Level each leave out the devices that do
        not match, and a device must match all that are given.

        A scan that is not stored, that is damaged or that a newer version of MIRA stored gives an error.
        With several scans from the pipeline the command goes on with the next one.

        The table shows control characters in device names as \uXXXX, so a device cannot change your
        terminal. The properties themselves hold the text exactly as the device sent it, and Format-List
        shows it that way too.

    .PARAMETER ScanId
        The id of the scan, as shown by Get-MiraScan. The default is the latest scan.

    .PARAMETER Name
        The name of the device, as in the column DisplayName. Upper and lower case are the same, and
        wildcards work. A device without a name has its IP address there.

    .PARAMETER IPAddress
        An IPv4 address, such as 10.0.0.5. Every address of a device counts, not only its primary one.

    .PARAMETER Level
        The level in the topology: 0 for core, 1 for distribution, 2 for access, 3 or higher for the
        devices behind it. A device without a level never matches.

    .EXAMPLE
        Get-MiraDevice -Name 'core*'

        Gets all devices of the latest scan whose name starts with "core".

    .EXAMPLE
        Get-MiraDevice -IPAddress 10.0.0.1 | Select-Object -ExpandProperty Interfaces

        Lists the interfaces of the device that has this address.

    .EXAMPLE
        Get-MiraScan -First 2 | Get-MiraDevice -Level 0

        Gets the core devices of the two latest scans through the pipeline.

    .INPUTS
        System.String

        The property ScanId of an object, such as a scan from Get-MiraScan.

    .OUTPUTS
        Mira.Device

    .LINK
        Get-MiraScan

    .LINK
        Compare-MiraScan

    .LINK
        Start-MiraScan
    #>
    [CmdletBinding()]
    [OutputType('Mira.Device')]
    param(
        [Parameter(ValueFromPipelineByPropertyName)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId,

        [Parameter()]
        [SupportsWildcards()]
        [ValidateNotNullOrEmpty()]
        [string] $Name = '*',

        [Parameter()]
        [ValidateScript({ Assert-MiraIpAddress -Value $_ })]
        [string] $IPAddress,

        [Parameter()]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $Level
    )

    begin {
        try {
            # A pattern that is not complete, such as 'sw[', fails here once, and not for every device.
            $null = 'x' -like $Name
            [pscustomobject] $storage = Get-MiraStorage -Name (Get-MiraConfiguration).Storage.Backend
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        [bool] $hasAddress = $PSBoundParameters.ContainsKey('IPAddress')
        [bool] $hasLevel = $PSBoundParameters.ContainsKey('Level')
    }

    process {
        try {
            [string] $id = $ScanId
            if (-not $PSBoundParameters.ContainsKey('ScanId')) {
                [pscustomobject] $latest = & $storage.List | Select-Object -First 1
                if ($null -eq $latest) {
                    Write-Error -ErrorRecord (New-MiraErrorRecord -EventCode 'SNAPSHOT_NOT_FOUND' -Case 'NoScans' -Category ObjectNotFound)
                    return
                }
                $id = $latest.ScanId
            }
            [pscustomobject] $snapshot = & $storage.Read -ScanId $id
        } catch {
            # Not terminating: the next scan in the pipeline can be fine (plan section 4.4).
            Write-Error -ErrorRecord $_
            return
        }

        foreach ($device in $snapshot.Devices) {
            if ($device.DisplayName -like $Name -and
                (-not $hasAddress -or $device.IpAddresses -ccontains $IPAddress) -and
                (-not $hasLevel -or $device.Level -eq $Level)) {
                $device
            }
        }
    }
}
