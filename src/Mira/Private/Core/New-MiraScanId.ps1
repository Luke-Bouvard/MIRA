function New-MiraScanId {
    <#
    .SYNOPSIS
        Makes the id of a new scan, such as 20261124T101500Z-1a2b3c4d.

    .DESCRIPTION
        The id is the start time of the scan in UTC plus 8 random lowercase hexadecimal characters
        (plan section 5.3). Ids sort by time, and two scans that start in the same second still get
        different ids.

    .PARAMETER StartedAt
        The start time of the scan. The default is now. The scan passes the time it also stores as
        StartedAt, so that both name the same moment.

    .EXAMPLE
        $scanId = New-MiraScanId -StartedAt $startedAt
        $queue = Open-MiraLog -ScanId $scanId -Level $config.Logging.Level
        $context = New-MiraScanContext -ScanId $scanId -Config $config -LogQueue $queue

        Starts the log of a new scan and builds its context.

    .EXAMPLE
        New-MiraScanId

        Returns an id for a scan that starts now.

    .OUTPUTS
        System.String
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [datetimeoffset] $StartedAt = [datetimeoffset]::UtcNow
    )

    # The invariant culture: some cultures use another calendar, with another year.
    [string] $stamp = $StartedAt.UtcDateTime.ToString("yyyyMMdd'T'HHmmss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
    [string] $suffix = [System.Security.Cryptography.RandomNumberGenerator]::GetHexString(8, $true)
    "$stamp-$suffix"
}
