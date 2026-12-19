function Write-MiraLogStream {
    <#
    .SYNOPSIS
        Shows one log entry in the PowerShell stream of its level.

    .DESCRIPTION
        Mirrors log entries to the streams (plan section 5.10): Debug goes to Write-Debug,
        Information to Write-Verbose, Warning to Write-Warning and Error to Write-Error, as a
        non-terminating error. The text comes from Mira.Strings.psd1 through Get-MiraString.
        Warnings carry the message and the remediation, as error records do: a message without a
        closing period gets one before the remediation. An error record is built with
        New-MiraErrorRecord, so its FullyQualifiedErrorId starts with the event code.

        Control and format characters in text arguments and in the target, such as an escape
        sequence or a right-to-left override in a device name, are shown as \uXXXX, so they cannot
        drive or reorder the terminal.

        Write-MiraLog and Sync-MiraLog call this function. It writes nothing to the log file, and
        the usual preference variables decide what the user sees: -Verbose and -Debug on the
        command show the lower levels.

    .PARAMETER Level
        Debug, Information, Warning or Error.

    .PARAMETER EventCode
        The event code of the entry.

    .PARAMETER Case
        The case of the event in Mira.Strings.psd1, if any.

    .PARAMETER ArgumentList
        The values for the placeholders of the texts.

    .PARAMETER Target
        The address or object the entry is about. It becomes the TargetObject of an error record.

    .EXAMPLE
        Write-MiraLogStream -Level 'Warning' -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList @('Snmp.Typo')

        Writes "Unknown configuration key Snmp.Typo is ignored." and its remediation as a warning.

    .EXAMPLE
        Write-MiraLogStream -Level 'Error' -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' -ArgumentList @($path) -Target $path

        Writes a non-terminating CONFIG_INVALID error about the file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Debug', 'Information', 'Warning', 'Error', IgnoreCase = $false)]
        [string] $Level,

        [Parameter(Mandatory)]
        [ValidatePattern('\A[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\z', Options = 'None', ErrorMessage = 'EventCode "{0}" is not an event code in UPPER_SNAKE_CASE.')]
        [string] $EventCode,

        [Parameter()]
        [ValidatePattern('\A[A-Za-z][A-Za-z0-9]*\z', ErrorMessage = 'Case "{0}" is not a case name in PascalCase.')]
        [string] $Case,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]] $ArgumentList = @(),

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Target
    )

    # Control and format characters in text, such as a device name with a terminal escape sequence
    # or a right-to-left override, are shown as \uXXXX, so they cannot drive or reorder the terminal.
    [scriptblock] $escape = { param([string] $Text) [regex]::Replace($Text, '[\p{Cc}\p{Cf}]', { param([System.Text.RegularExpressions.Match] $match) '\u{0:X4}' -f [int]$match.Value[0] }) }
    $ArgumentList = [object[]]@(
        foreach ($argument in @($ArgumentList)) {
            if ($argument -is [string]) {
                & $escape -Text $argument
            } else {
                $argument
            }
        }
    )
    if (-not [string]::IsNullOrEmpty($Target)) {
        $Target = & $escape -Text $Target
    }
    [hashtable] $textParameters = @{ Key = $EventCode; ArgumentList = $ArgumentList }
    if ($PSBoundParameters.ContainsKey('Case')) {
        $textParameters['Case'] = $Case
    }

    switch -CaseSensitive ($Level) {
        'Debug' {
            Write-Debug -Message (Get-MiraString @textParameters)
        }
        'Information' {
            Write-Verbose -Message (Get-MiraString @textParameters)
        }
        'Warning' {
            [string] $message = Get-MiraString @textParameters
            [string] $sentence = if ($message -match '[.!?]\z') { $message } else { "$message." }
            Write-Warning -Message "$sentence $(Get-MiraString @textParameters -Part Remediation)"
        }
        'Error' {
            [hashtable] $recordParameters = @{ EventCode = $EventCode; ArgumentList = $ArgumentList }
            if ($PSBoundParameters.ContainsKey('Case')) {
                $recordParameters['Case'] = $Case
            }
            if (-not [string]::IsNullOrEmpty($Target)) {
                $recordParameters['TargetObject'] = $Target
            }
            Write-Error -ErrorRecord (New-MiraErrorRecord @recordParameters)
        }
    }
}
