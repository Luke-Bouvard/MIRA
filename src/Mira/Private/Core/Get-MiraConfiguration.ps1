function Get-MiraConfiguration {
    <#
    .SYNOPSIS
        Returns the MIRA configuration: the defaults with the user's settings merged over them.

    .DESCRIPTION
        Reads the default configuration from Data/defaults.psd1 in the module folder. The user's
        settings come from -ConfigPath when it is given, else from mira.config.psd1 in the data
        root (Get-MiraDataRoot) when that file exists. Both files are read with
        Import-PowerShellDataFile, so they may hold only constant values: a file with commands or
        variables in it is rejected and nothing in it runs.

        Test-MiraConfiguration checks the user's settings first. Every invalid value is fatal: the
        function stops with one CONFIG_INVALID error that names the file and the full key path of
        every invalid value. Unknown keys only give a warning and are left out of the result.
        Merge-MiraConfiguration then merges the settings over the defaults (plan section 5.11).

        Each call reads the files again and returns a new hashtable. The function creates nothing.

    .PARAMETER ConfigPath
        The configuration file to read instead of mira.config.psd1 in the data root. A relative
        path is resolved against the current location. The file must exist.

    .EXAMPLE
        $config = Get-MiraConfiguration
        $config.Snmp.TimeoutMs

        Returns the SNMP timeout: 2000 by default, or the value set in mira.config.psd1 in the data root.

    .EXAMPLE
        Get-MiraConfiguration -ConfigPath ./lab.config.psd1

        Merges the settings in lab.config.psd1 over the defaults and ignores mira.config.psd1.

    .OUTPUTS
        System.Collections.Hashtable
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string] $ConfigPath
    )

    # Reads a data file, or stops with CONFIG_INVALID and the reason it cannot be read.
    [scriptblock] $read = {
        param([string] $Path)
        try {
            Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop
        } catch [System.InvalidOperationException] {
            [System.Management.Automation.Language.ParseError[]] $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$parseErrors)
            [string] $reason = if (@($parseErrors).Count -gt 0) {
                # Only the place and the parser's error id: the parser message quotes the bad token,
                # which may be a secret typed in the wrong place, or hold control characters.
                Get-MiraString -Key 'CONFIG_INVALID' -Case 'FileSyntaxError' -ArgumentList $parseErrors[0].ErrorId, $parseErrors[0].Extent.StartLineNumber, $parseErrors[0].Extent.StartColumnNumber
            } elseif ($_.FullyQualifiedErrorId -like 'CouldNotParseAsPowerShellDataFileNoHashtableRoot*') {
                Get-MiraString -Key 'CONFIG_INVALID' -Case 'FileNoHashtable'
            } else {
                Get-MiraString -Key 'CONFIG_INVALID' -Case 'FileNotConstant'
            }
            [hashtable] $errorParameters = @{
                ArgumentList = @($Path, $reason)
                Category     = 'InvalidData'
                TargetObject = $Path
            }
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotDataFile' @errorParameters))
        } catch [System.ArgumentException] {
            [hashtable] $errorParameters = @{
                ArgumentList   = @($Path, $_.Exception.Message)
                Category       = 'ReadError'
                TargetObject   = $Path
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotFoundOrUnreadable' @errorParameters))
        } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            [hashtable] $errorParameters = @{
                ArgumentList   = @($Path, $_.Exception.Message)
                Category       = 'ReadError'
                TargetObject   = $Path
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileUnreadable' @errorParameters))
        }
    }

    [string] $moduleBase = $ExecutionContext.SessionState.Module.ModuleBase
    [hashtable] $defaults = & $read -Path (Join-Path -Path $moduleBase -ChildPath 'Data' -AdditionalChildPath 'defaults.psd1')

    # Untyped: $null means there is no user file, and [string] would turn it into empty text.
    $userPath = $null
    if ($PSBoundParameters.ContainsKey('ConfigPath')) {
        [string] $resolved = ''
        try {
            $resolved = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ConfigPath)
        } catch [System.Management.Automation.ProviderNotFoundException], [System.Management.Automation.DriveNotFoundException], [System.NotSupportedException] {
            [hashtable] $errorParameters = @{
                ArgumentList = $ConfigPath
                Category     = 'ObjectNotFound'
                TargetObject = $ConfigPath
            }
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotInFileSystem' @errorParameters))
        }
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            [hashtable] $errorParameters = @{
                ArgumentList = $resolved
                Category     = 'ObjectNotFound'
                TargetObject = $resolved
            }
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' @errorParameters))
        }
        $userPath = $resolved
    } else {
        # The catch stops the function, so a refused MIRA_HOME or a missing drive never gives the defaults.
        # Join-Path only stops for a missing drive with -ErrorAction Stop.
        try {
            [string] $candidate = Join-Path -Path (Get-MiraDataRoot) -ChildPath 'mira.config.psd1' -ErrorAction Stop
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        # Not Test-Path: it answers $false for some errors, such as a link to itself. The settings of
        # the user, such as a lower Scope.MaxAddresses, would then be left out without a word.
        [bool] $isFolder = $false
        try {
            $isFolder = [System.IO.File]::GetAttributes($candidate).HasFlag([System.IO.FileAttributes]::Directory)
            $userPath = $candidate
        } catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] {
            Write-Verbose -Message "No configuration file '$candidate': the default settings apply."
        } catch {
            [System.Exception] $failure = $_.Exception
            if ($failure -is [System.Management.Automation.MethodInvocationException] -and $null -ne $failure.InnerException) {
                $failure = $failure.InnerException
            }
            [hashtable] $errorParameters = @{
                ArgumentList   = @($candidate, $failure.Message)
                Category       = 'ReadError'
                TargetObject   = $candidate
                InnerException = $failure
            }
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileUnreadable' @errorParameters))
        }
        if ($isFolder) {
            [hashtable] $errorParameters = @{
                ArgumentList = $candidate
                Category     = 'InvalidData'
                TargetObject = $candidate
            }
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileIsFolder' @errorParameters))
        }
    }

    if ($null -eq $userPath) {
        return Merge-MiraConfiguration -Default $defaults -Override @{}
    }

    [hashtable] $settings = & $read -Path $userPath
    [System.Collections.ArrayList] $configErrors = $null
    [hashtable] $testParameters = @{
        Configuration = $settings
        Source        = $userPath
        ErrorAction   = 'SilentlyContinue'
        ErrorVariable = 'configErrors'
    }
    $null = Test-MiraConfiguration @testParameters
    if (@($configErrors).Count -gt 0) {
        [string] $problems = @($configErrors | ForEach-Object -Process { $_.Exception.Message }) -join '; '
        [hashtable] $errorParameters = @{
            ArgumentList = @($userPath, $problems)
            Category     = 'InvalidData'
            TargetObject = $userPath
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'SettingsInvalid' @errorParameters))
    }

    Merge-MiraConfiguration -Default $defaults -Override $settings
}
