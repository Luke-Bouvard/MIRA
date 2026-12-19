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
        is reached through a symbolic link that another user owns, at any hop of a chain of links.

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

    [string] $customHome = $env:MIRA_HOME
    if ([string]::IsNullOrEmpty($customHome)) {
        [string] $localData = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::LocalApplicationData)
        if ([string]::IsNullOrEmpty($localData)) {
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'NoLocalDataFolder' -Category ObjectNotFound))
        }
        return Join-Path -Path $localData -ChildPath 'MIRA'
    }

    if (-not [System.IO.Path]::IsPathFullyQualified($customHome)) {
        [hashtable] $errorParameters = @{
            ArgumentList  = $customHome
            Category      = 'InvalidArgument'
            TargetObject  = $customHome
            ExceptionType = [System.ArgumentException]
        }
        [System.Management.Automation.ErrorRecord] $record = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'HomeNotFullPath' @errorParameters
        $PSCmdlet.ThrowTerminatingError($record)
    }
    [string] $root = [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($customHome))

    if (-not $IsWindows -and -not $script:MiraDataRootChecked.Contains($root) -and [System.IO.Directory]::Exists($root)) {
        $issues = [System.Collections.Generic.List[string]]::new()
        # Stop when the id is unknown. Outside a try, PowerShell would go on after the error with the
        # id 0 of a [long] without a value, and that is root.
        try {
            [long] $currentUserId = Get-MiraCurrentUserId
        } catch {
            # Every type: an error that no catch matches would let the function go on too.
            $PSCmdlet.ThrowTerminatingError($_)
        }
        # Follow a chain of links one hop at a time: the owner of any link in it can re-point it.
        # Directory.Exists succeeded, so the chain ends in a folder within the kernel's 40-link limit.
        [string] $current = $root
        [object] $stat = (Get-Item -LiteralPath $current -Force -ErrorAction Stop).UnixStat
        while ("$($stat.ItemType)" -eq 'SymbolicLink') {
            if ($stat.UserId -ne $currentUserId) {
                $issues.Add((Get-MiraString -Key 'STORAGE_ROOT_EXPOSED' -Case 'LinkOtherOwner' -ArgumentList $current, (Format-MiraUnixOwner -Stat $stat)))
            }
            $current = [System.IO.Directory]::ResolveLinkTarget($current, $false).FullName
            $stat = (Get-Item -LiteralPath $current -Force -ErrorAction Stop).UnixStat
        }
        if ($stat.UserId -ne $currentUserId) {
            $issues.Add((Get-MiraString -Key 'STORAGE_ROOT_EXPOSED' -Case 'OtherOwner' -ArgumentList (Format-MiraUnixOwner -Stat $stat)))
        }
        $mode = [System.IO.UnixFileMode]($stat.Mode -band 0x1FF)
        [string] $octalMode = [System.Convert]::ToString([int]$mode, 8)
        if (($mode -band [System.IO.UnixFileMode]'GroupRead, OtherRead') -ne 0) {
            $issues.Add((Get-MiraString -Key 'STORAGE_ROOT_EXPOSED' -Case 'OthersCanRead' -ArgumentList $octalMode))
        }
        if (($mode -band [System.IO.UnixFileMode]'GroupWrite, OtherWrite') -ne 0) {
            $issues.Add((Get-MiraString -Key 'STORAGE_ROOT_EXPOSED' -Case 'OthersCanWrite' -ArgumentList $octalMode))
        }
        # Only a finished check counts, so an error above leaves the path to be checked again.
        $null = $script:MiraDataRootChecked.Add($root)
        if ($issues.Count -gt 0) {
            # STORAGE_ROOT_EXPOSED: Write-MiraLog (P1.4) will log it and mirror it to the warning stream.
            [string] $warningText = Get-MiraString -Key 'STORAGE_ROOT_EXPOSED' -ArgumentList $root, ($issues -join '; ')
            [string] $remediation = Get-MiraString -Key 'STORAGE_ROOT_EXPOSED' -Part Remediation
            Write-Warning -Message "$warningText $remediation"
        }
    }

    $root
}
