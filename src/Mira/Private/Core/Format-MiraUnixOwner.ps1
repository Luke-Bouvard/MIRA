function Format-MiraUnixOwner {
    <#
    .SYNOPSIS
        Describes the owner of a Unix file system item by name and user id.

    .DESCRIPTION
        Returns "user <name> (uid <id>)", or "uid <id>" when the id has no user name, as for a
        container user without a passwd entry or a deleted account. Messages about folder owners
        use it, so they always show who owns the folder. The texts are the TEXT_UNIX_OWNER entry of
        Mira.Strings.psd1, in the language of the current UI culture.

    .PARAMETER Stat
        The UnixStat of the item, as Get-Item returns it on Linux and macOS.

    .EXAMPLE
        Format-MiraUnixOwner -Stat (Get-Item -LiteralPath '/tmp' -Force).UnixStat

        Returns "user root (uid 0)".

    .EXAMPLE
        Get-MiraString -Key 'STORAGE_FOLDER_UNSAFE' -Case 'OtherOwner' -ArgumentList (Format-MiraUnixOwner -Stat $stat)

        Builds the owner part of a warning or error message.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNull()]
        [object] $Stat
    )

    [string] $id = "$($Stat.UserId)"
    [string] $name = "$($Stat.GetUserName())"
    if ([string]::IsNullOrWhiteSpace($name) -or $name -eq $id) {
        return Get-MiraString -Key 'TEXT_UNIX_OWNER' -Case 'UidOnly' -ArgumentList $id
    }
    Get-MiraString -Key 'TEXT_UNIX_OWNER' -ArgumentList $name, $id
}
