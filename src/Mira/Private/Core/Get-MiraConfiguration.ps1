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

    # Stops the function with a CONFIG_INVALID error about the given file. The texts stay inline
    # until P1.3 moves them to New-MiraErrorRecord and en-US/Mira.Strings.psd1.
    $fail = {
        param([string] $Message, [System.Management.Automation.ErrorCategory] $Category, [string] $Path)
        $exception = [System.InvalidOperationException]::new($Message)
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($exception, 'CONFIG_INVALID', $Category, $Path))
    }

    # Reads a data file, or stops with CONFIG_INVALID and the reason it cannot be read.
    $read = {
        param([string] $Path)
        try {
            Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop
        } catch [System.InvalidOperationException] {
            $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$parseErrors)
            $reason = if (@($parseErrors).Count -gt 0) {
                # Only the place and the parser's error id: the parser message quotes the bad token,
                # which may be a secret typed in the wrong place, or hold control characters.
                "syntax error $($parseErrors[0].ErrorId) at line $($parseErrors[0].Extent.StartLineNumber), column $($parseErrors[0].Extent.StartColumnNumber)"
            } elseif ($_.FullyQualifiedErrorId -like 'CouldNotParseAsPowerShellDataFileNoHashtableRoot*') {
                'it does not hold a hashtable'
            } else {
                'it holds commands, variables or other values that are not constant'
            }
            & $fail "Configuration file '$Path' is not a valid PowerShell data file: $reason. A configuration file holds one hashtable of constant values, for example @{ Snmp = @{ TimeoutMs = 5000 } }." InvalidData $Path
        } catch [System.ArgumentException] {
            & $fail "Configuration file '$Path' was not found or could not be read: $($_.Exception.Message)" ReadError $Path
        } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            & $fail "Configuration file '$Path' could not be read: $($_.Exception.Message)" ReadError $Path
        }
    }

    $moduleBase = $ExecutionContext.SessionState.Module.ModuleBase
    $defaults = & $read (Join-Path -Path $moduleBase -ChildPath 'Data' -AdditionalChildPath 'defaults.psd1')

    $userPath = $null
    if ($PSBoundParameters.ContainsKey('ConfigPath')) {
        $resolved = $null
        try {
            $resolved = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ConfigPath)
        } catch [System.Management.Automation.ProviderNotFoundException], [System.Management.Automation.DriveNotFoundException], [System.NotSupportedException] {
            & $fail "Configuration file '$ConfigPath' was not found: it is not a path in the file system." ObjectNotFound $ConfigPath
        }
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            & $fail "Configuration file '$resolved' was not found. Check the path given to -ConfigPath." ObjectNotFound $resolved
        }
        $userPath = $resolved
    } else {
        $candidate = Join-Path -Path (Get-MiraDataRoot) -ChildPath 'mira.config.psd1'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $userPath = $candidate
        } elseif (Test-Path -LiteralPath $candidate) {
            & $fail "Configuration file '$candidate' is not a file. Remove or rename it, or put the configuration in a file with that name." InvalidData $candidate
        }
    }

    if ($null -eq $userPath) {
        return Merge-MiraConfiguration -Default $defaults -Override @{}
    }

    $settings = & $read $userPath
    $configErrors = $null
    $null = Test-MiraConfiguration -Configuration $settings -Source $userPath -ErrorAction SilentlyContinue -ErrorVariable configErrors
    if (@($configErrors).Count -gt 0) {
        $problems = @($configErrors | ForEach-Object -Process { $_.Exception.Message }) -join '; '
        & $fail "Configuration file '$userPath' is not valid: $problems. Correct these settings, or remove them to use the defaults." InvalidData $userPath
    }

    Merge-MiraConfiguration -Default $defaults -Override $settings
}
