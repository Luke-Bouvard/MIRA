# Data roots already warned about in this session, so the warning appears once per path.
$script:MiraDataRootWarned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

function Get-MiraDataRoot {
    <#
    .SYNOPSIS
        Returns the full path of the MIRA data root.

    .DESCRIPTION
        The data root holds scans, reports, logs, mira.lock and the optional mira.config.psd1
        (plan section 5.7). It is $env:MIRA_HOME when that is set and not blank, resolved against
        the current PowerShell location when relative. Otherwise it is the MIRA folder under
        LocalApplicationData: ~/.local/share/MIRA on Linux, ~/Library/Application Support/MIRA on
        macOS and %LOCALAPPDATA%\MIRA on Windows.

        The function creates nothing. Callers create the folders they need with New-MiraDirectory,
        which sets mode 700 on Unix.

        MIRA never changes the mode of a folder that already exists. When MIRA_HOME names an
        existing folder that other users can read, the function warns once per path and session
        on Linux and macOS.

    .EXAMPLE
        New-MiraDirectory -Path (Join-Path -Path (Get-MiraDataRoot) -ChildPath 'scans')

        Creates the scans folder under the data root, with mode 700 on Unix.

    .EXAMPLE
        $env:MIRA_HOME = '/srv/mira'
        Get-MiraDataRoot

        Returns /srv/mira, and warns if other users can read that folder.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $customHome = $env:MIRA_HOME
    if ([string]::IsNullOrWhiteSpace($customHome)) {
        $localData = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::LocalApplicationData)
        if ([string]::IsNullOrEmpty($localData)) {
            $exception = [System.InvalidOperationException]::new('No local application data folder found for the current user. Set MIRA_HOME to the folder MIRA should use, for example $env:MIRA_HOME = ''/srv/mira''.')
            $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'CONFIG_INVALID', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null))
        }
        return Join-Path -Path $localData -ChildPath 'MIRA'
    }

    $provider = $null
    $drive = $null
    $resolved = $null
    $resolveError = $null
    try {
        $resolved = $PSCmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($customHome, [ref]$provider, [ref]$drive)
    } catch [System.Management.Automation.SessionStateException] {
        # Rethrown below as the inner exception of the CONFIG_INVALID error.
        $resolveError = $_.Exception
        $provider = $null
    }
    if ($null -eq $provider -or $provider.Name -ne 'FileSystem') {
        $exception = [System.ArgumentException]::new("MIRA_HOME '$customHome' is not a folder on the file system. Set it to a folder path, for example `$env:MIRA_HOME = '/srv/mira'.", $resolveError)
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'CONFIG_INVALID', [System.Management.Automation.ErrorCategory]::InvalidArgument, $customHome))
    }
    $root = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($resolved))

    if (-not $IsWindows -and -not $script:MiraDataRootWarned.Contains($root) -and [System.IO.Directory]::Exists($root)) {
        $mode = [System.IO.File]::GetUnixFileMode($root)
        $readableByOthers = [System.IO.UnixFileMode]::GroupRead -bor [System.IO.UnixFileMode]::OtherRead
        if (($mode -band $readableByOthers) -ne 0) {
            $null = $script:MiraDataRootWarned.Add($root)
            $octal = [System.Convert]::ToString([int]$mode, 8)
            Write-Warning -Message "MIRA_HOME folder '$root' has mode $octal, so other users can read it. Snapshots, reports and logs show your network layout. MIRA does not change the mode of an existing folder: restrict it yourself, for example with chmod 700."
        }
    }

    $root
}
