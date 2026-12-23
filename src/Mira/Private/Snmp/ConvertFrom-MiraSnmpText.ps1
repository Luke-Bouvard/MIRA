function ConvertFrom-MiraSnmpText {
    <#
    .SYNOPSIS
        Returns the text of a varbind, or $null when the device gave none.

    .DESCRIPTION
        The text is the UTF-8 text that the SnmpWalk worker read. SNMP does not say which encoding a
        device used, so bytes that are not valid UTF-8 stay the replacement character U+FFFD: MIRA
        does not guess (decision 2026-12-23).

        NUL bytes at the end are removed, because some devices send a text with the unused rest of
        its buffer. Empty text gives $null. Everything else stays as the device sent it: the output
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
    $text ? $text : $null
}
