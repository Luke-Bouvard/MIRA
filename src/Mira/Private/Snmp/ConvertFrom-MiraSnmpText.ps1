function ConvertFrom-MiraSnmpText {
    <#
    .SYNOPSIS
        Returns the text of a varbind, or $null when the device gave none.

    .DESCRIPTION
        The text is the UTF-8 text that the SnmpWalk worker read. SNMP does not say which encoding a
        device used, so bytes that are not valid UTF-8 stay the replacement character U+FFFD: MIRA
        does not guess (decision 2026-12-23).

        NUL bytes at the end are removed, because some devices send a text with the unused rest of
        its buffer. Empty text gives $null.

        Text of more than 4096 characters is cut there and ends in three dots, so that a faulty or
        hostile device cannot fill the snapshot and the report. The MIBs allow at most 255 characters
        (RFC 2579 and RFC 3411), so no normal value comes near the limit. Everything else stays as the device sent it: the output
        code makes control characters visible (plan section 5.10).

    .PARAMETER Varbind
        The varbind, or $null when the device did not send the object.

    .EXAMPLE
        ConvertFrom-MiraSnmpText -Varbind $scalars['sysName']

        Returns the name of the device.

    .EXAMPLE
        ConvertFrom-MiraSnmpText -Varbind $null

        Returns $null.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject] $Varbind
    )

    if ($null -eq $Varbind) {
        return $null
    }
    [string] $text = ([string]$Varbind.Text).TrimEnd([char]0)
    [int] $maximumLength = 4096
    if ($text.Length -gt $maximumLength) {
        # A character outside the basic plane takes two UTF-16 units, which must stay together.
        [int] $end = [char]::IsHighSurrogate($text, $maximumLength - 1) ? $maximumLength - 1 : $maximumLength
        $text = "$($text.Substring(0, $end))..."
    }
    $text ? $text : $null
}
