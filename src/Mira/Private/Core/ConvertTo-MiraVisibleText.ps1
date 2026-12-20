function ConvertTo-MiraVisibleText {
    <#
    .SYNOPSIS
        Returns text with its control and format characters shown as \uXXXX.

    .DESCRIPTION
        For text from outside MIRA that is shown to the user, such as a device name or a value that
        was refused (plan section 5.10). An escape sequence or a right-to-left override in it can then
        not drive or reorder the terminal. All other characters stay as they are.

        Sync-MiraLog has its own code for the log file, because it writes JSON escapes. The views in
        Mira.format.ps1xml have their own too: they run outside the module and cannot call this
        function.

    .PARAMETER Text
        The text to show.

    .EXAMPLE
        ConvertTo-MiraVisibleText -Text "core1$([char]0x1B)[2J"

        Returns core1\u001B[2J.

    .EXAMPLE
        Get-MiraString -Key 'ARGUMENT_SCAN_ID' -ArgumentList (ConvertTo-MiraVisibleText -Text $Value)

        Puts a refused value safely in a message.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Text
    )

    [regex]::Replace($Text, '[\p{Cc}\p{Cf}]', { param([System.Text.RegularExpressions.Match] $match) '\u{0:X4}' -f [int]$match.Value[0] })
}
