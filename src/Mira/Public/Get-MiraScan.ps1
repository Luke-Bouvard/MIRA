function Get-MiraScan {
    <#
    .SYNOPSIS
        Lists the stored scans, newest first, or gets one of them.

    .DESCRIPTION
        Returns a summary of every scan in the data root: when it ran, which subnets it covered and how
        many devices it found. Get-MiraDevice returns the devices of a scan, and Compare-MiraScan shows
        what changed between two scans.

        A stored scan that is damaged is left out, with a warning that names it. The other scans are
        still listed. A scan that a newer version of MIRA stored is listed too, but the other commands
        cannot read it until you update MIRA. Without any scan the command returns nothing.

        Added, Removed and Changed are empty, because a scan is stored before it is compared. Use
        Compare-MiraScan. WarningCount and ErrorCount count up to the moment that the scan was stored.
        ReportPath, CsvPath and LogPath are empty when the file is not in the data root, for example
        because an old log was removed.

    .PARAMETER ScanId
        The id of one scan, such as 20261124T101500Z-1a2b3c4d. A scan that is not stored gives an error.

    .PARAMETER First
        How many scans to return, starting with the newest. The default is all.

    .EXAMPLE
        Get-MiraScan

        Lists all scans, newest first.

    .EXAMPLE
        Get-MiraScan -First 1 | Get-MiraDevice

        Gets the devices of the latest scan.

    .EXAMPLE
        Get-MiraScan | Where-Object -Property Subnets -Contains '10.0.0.0/24'

        Lists the scans that covered this subnet.

    .INPUTS
        None. This command takes no input from the pipeline.

    .OUTPUTS
        Mira.ScanSummary

    .LINK
        Get-MiraDevice

    .LINK
        Compare-MiraScan

    .LINK
        Start-MiraScan
    #>
    [CmdletBinding(DefaultParameterSetName = 'List')]
    [OutputType('Mira.ScanSummary')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Id')]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId,

        [Parameter(ParameterSetName = 'List')]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $First = [int]::MaxValue
    )

    # The files of a scan in the layout of plan section 5.7. The storage backend knows only the snapshot.
    [scriptblock] $addPath = {
        [hashtable] $files = @{
            ReportPath = [System.IO.Path]::Join($dataRoot, 'reports', "$($_.ScanId).html")
            CsvPath    = [System.IO.Path]::Join($dataRoot, 'reports', "$($_.ScanId).csv")
            LogPath    = [System.IO.Path]::Join($dataRoot, 'logs', $_.ScanId.Substring(0, 8), "$($_.ScanId).jsonl")
        }
        foreach ($name in $files.Keys) {
            if ([System.IO.File]::Exists($files[$name])) {
                $_.$name = $files[$name]
            }
        }
        # Select-Object puts this name in front of Mira.ScanSummary.
        $null = $_.PSObject.TypeNames.Remove('Selected.System.Management.Automation.PSCustomObject')
        $_
    }

    try {
        [string] $dataRoot = Get-MiraDataRoot
        [pscustomobject] $storage = Get-MiraStorage -Name (Get-MiraConfiguration).Storage.Backend
        if ($PSCmdlet.ParameterSetName -ceq 'List') {
            & $storage.List | Select-Object -First $First | ForEach-Object -Process $addPath
            return
        }

        # Without the warnings of the list: other scans do not matter here, and Read reports this one.
        [object[]] $scan = @(& $storage.List -WarningAction SilentlyContinue | Where-Object -FilterScript { $_.ScanId -ceq $ScanId } | Select-Object -First 1 | ForEach-Object -Process $addPath)
        if ($scan.Count -eq 0) {
            # Read knows why the scan is not in the list: it is not stored, or it is damaged.
            try {
                $null = & $storage.Read -ScanId $ScanId
            } catch {
                Write-Error -ErrorRecord $_
            }
        }
        $scan
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
}
