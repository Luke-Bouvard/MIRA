# Data roots already checked in this session, so the check and its warning run once per path.
$script:MiraDataRootChecked = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

function Get-MiraDataRoot {
    <#
    .SYNOPSIS
        Returns the full path of the MIRA data root.

    .DESCRIPTION
        The data root holds scans, reports, logs, mira.lock and the optional mira.config.psd1
        (plan section 5.7). It is $env:MIRA_HOME when that is set and not empty. MIRA_HOME must be
        a full path: a relative path would move the data root, and with it the history and the
        scan lock, whenever the current folder changes. Otherwise the data root is the MIRA folder
        under LocalApplicationData: ~/.local/share/MIRA on Linux, ~/Library/Application Support/MIRA
        on macOS and %LOCALAPPDATA%\MIRA on Windows.

        The function creates nothing. Callers create the folders they need with New-MiraDirectory,
        which sets mode 700 on Unix.

        MIRA never changes an existing folder. When MIRA_HOME names an existing folder that is not
        private, the function warns once per path and session on Linux and macOS. A folder is not
        private when other users can read it or write to it, when another user owns it, or when it
        is a symbolic link owned by another user.

    .EXAMPLE
        New-MiraDirectory -Path (Join-Path -Path (Get-MiraDataRoot) -ChildPath 'scans')

        Creates the scans folder under the data root, with mode 700 on Unix.

    .EXAMPLE
        $env:MIRA_HOME = '/srv/mira'
        Get-MiraDataRoot

        Returns /srv/mira, and warns if that folder is not private to the current user.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $customHome = $env:MIRA_HOME
    if ([string]::IsNullOrEmpty($customHome)) {
        $localData = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::LocalApplicationData)
        if ([string]::IsNullOrEmpty($localData)) {
            $exception = [System.InvalidOperationException]::new('No local application data folder found for the current user. Set MIRA_HOME to the full path of the folder MIRA should use, for example $env:MIRA_HOME = ''/srv/mira''.')
            $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'CONFIG_INVALID', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null))
        }
        return Join-Path -Path $localData -ChildPath 'MIRA'
    }

    if (-not [System.IO.Path]::IsPathFullyQualified($customHome)) {
        $exception = [System.ArgumentException]::new("MIRA_HOME '$customHome' is not a full path. Set it to the full path of a folder, for example `$env:MIRA_HOME = '/srv/mira' or `$env:MIRA_HOME = Join-Path -Path `$HOME -ChildPath 'mira'.")
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'CONFIG_INVALID', [System.Management.Automation.ErrorCategory]::InvalidArgument, $customHome))
    }
    $root = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($customHome))

    if (-not $IsWindows -and -not $script:MiraDataRootChecked.Contains($root) -and [System.IO.Directory]::Exists($root)) {
        $null = $script:MiraDataRootChecked.Add($root)
        $issues = [System.Collections.Generic.List[string]]::new()
        $currentUserId = Get-MiraCurrentUserId
        $item = Get-Item -LiteralPath $root -Force -ErrorAction Stop
        $targetPath = $root
        if ("$($item.UnixStat.ItemType)" -eq 'SymbolicLink') {
            if ($item.UnixStat.UserId -ne $currentUserId) {
                $issues.Add("it is a symbolic link owned by user $($item.UnixStat.GetUserName())")
            }
            $targetPath = [System.IO.Directory]::ResolveLinkTarget($root, $true).FullName
        }
        $stat = (Get-Item -LiteralPath $targetPath -Force -ErrorAction Stop).UnixStat
        if ($stat.UserId -ne $currentUserId) {
            $issues.Add("it belongs to user $($stat.GetUserName())")
        }
        $mode = [System.IO.UnixFileMode]($stat.Mode -band 0x1FF)
        if (($mode -band [System.IO.UnixFileMode]'GroupRead, OtherRead') -ne 0) {
            $issues.Add("other users can read it (mode $([System.Convert]::ToString([int]$mode, 8)))")
        }
        if (($mode -band [System.IO.UnixFileMode]'GroupWrite, OtherWrite') -ne 0) {
            $issues.Add("other users can write to it (mode $([System.Convert]::ToString([int]$mode, 8)))")
        }
        if ($issues.Count -gt 0) {
            Write-Warning -Message "MIRA_HOME folder '$root' is not private: $($issues -join '; '). Snapshots, reports and logs show your network layout, and other users who can change the folder can plant files that MIRA reads. MIRA does not change an existing folder: make it yours with mode 700, or set MIRA_HOME to a folder you own."
        }
    }

    $root
}
