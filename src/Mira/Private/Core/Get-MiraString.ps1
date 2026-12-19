function Get-MiraString {
    <#
    .SYNOPSIS
        Returns a user-facing text of MIRA with its arguments filled in.

    .DESCRIPTION
        Reads a text from the strings that Initialize-MiraModule loaded from Mira.Strings.psd1
        (plan section 5.10). Key is an event code, an ARGUMENT_ key or a TEXT_ key. Case names one
        of the variants under Cases of that entry. Part chooses the Message or the Remediation. A
        case without its own Remediation returns the Remediation of its entry.

        The text is a .NET format string: {0}, {1} and so on take the values of ArgumentList, in the
        current culture. Braces in the arguments are kept as they are. A missing key, case or part,
        or too few arguments, is a MIRA bug: the function then throws an UnreachableException that
        names the key and the case.

        New-MiraErrorRecord uses this function for error records. Call it directly for warnings and
        for the parts that a message is built from.

    .PARAMETER Key
        The entry: an event code such as CONFIG_INVALID, an ARGUMENT_ key or a TEXT_ key. Always pass
        constant text, so the unit test that checks every key can find it.

    .PARAMETER Case
        The name of a variant under Cases of the entry, such as HomeNotFullPath. Constant text too.

    .PARAMETER Part
        Message (the default) or Remediation.

    .PARAMETER ArgumentList
        The values for {0}, {1} and so on.

    .EXAMPLE
        Get-MiraString -Key 'CONFIG_INVALID' -Case 'HomeNotFullPath' -ArgumentList 'relative/path'

        Returns "MIRA_HOME 'relative/path' is not a full path."

    .EXAMPLE
        Get-MiraString -Key 'STORAGE_ROOT_EXPOSED' -Part Remediation

        Returns the remediation text of the STORAGE_ROOT_EXPOSED warning.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\z', ErrorMessage = 'Key "{0}" is not an event code or strings key in UPPER_SNAKE_CASE.')]
        [string] $Key,

        [Parameter()]
        [ValidatePattern('\A[A-Za-z][A-Za-z0-9]*\z', ErrorMessage = 'Case "{0}" is not a case name in PascalCase.')]
        [string] $Case,

        [Parameter()]
        [ValidateSet('Message', 'Remediation')]
        [string] $Part = 'Message',

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]] $ArgumentList = @()
    )

    [object] $entry = $script:MiraStrings[$Key]
    if ($entry -isnot [System.Collections.IDictionary]) {
        throw [System.Diagnostics.UnreachableException]::new("Mira.Strings.psd1 has no entry '$Key'.")
    }

    [object] $text = $null
    if ($PSBoundParameters.ContainsKey('Case')) {
        [object] $cases = $entry['Cases']
        [object] $caseEntry = if ($cases -is [System.Collections.IDictionary]) { $cases[$Case] } else { $null }
        if ($caseEntry -isnot [System.Collections.IDictionary]) {
            throw [System.Diagnostics.UnreachableException]::new("Mira.Strings.psd1 entry '$Key' has no case '$Case'.")
        }
        $text = $caseEntry[$Part]
    }
    if ($null -eq $text -and $Part -eq 'Remediation') {
        $text = $entry['Remediation']
    } elseif (-not $PSBoundParameters.ContainsKey('Case')) {
        $text = $entry[$Part]
    }
    # Names the text in the messages below, for example 'CONFIG_INVALID' case 'FileNotFound'.
    [string] $place = if ($PSBoundParameters.ContainsKey('Case')) { "'$Key' case '$Case'" } else { "'$Key'" }
    if ($text -isnot [string]) {
        throw [System.Diagnostics.UnreachableException]::new("Mira.Strings.psd1 entry $place has no $Part.")
    }

    try {
        [string]::Format([System.Globalization.CultureInfo]::CurrentCulture, $text, [object[]]@($ArgumentList))
    } catch [System.FormatException] {
        throw [System.Diagnostics.UnreachableException]::new("Mira.Strings.psd1 entry $place`: the $Part needs more arguments than the $(@($ArgumentList).Count) given, or has a stray brace.", $_.Exception)
    }
}
