function ConvertTo-MiraMacAddress {
    <#
    .SYNOPSIS
        Turns the text of a 48-bit MAC address into 12 lowercase hexadecimal characters, or returns
        $null when the text is not one.

    .DESCRIPTION
        Reads the forms that the local ARP commands print (plan sections 5.3 and 5.4):
        * six groups of one or two hexadecimal digits with the same separator, a colon or a hyphen:
          00-00-5E-00-53-A5 (Windows), 00:00:5e:00:53:a5 (Linux) and 0:0:5e:0:53:a5 (macOS, which
          drops leading zeros);
        * twelve hexadecimal digits without separators.

        Anything else gives $null, such as the IPv4 address of a tunnel neighbor, the 20-byte
        address of an InfiniBand neighbor or the text (incomplete). The function only reads the
        form: it keeps every value, also broadcast, multicast and all zeros. The identity code
        decides which MAC addresses it uses (plan section 5.4).

    .PARAMETER Value
        The text to read.

    .EXAMPLE
        ConvertTo-MiraMacAddress -Value '0:0:5e:0:53:a5'

        Returns 00005e0053a5.

    .EXAMPLE
        ConvertTo-MiraMacAddress -Value '198.51.100.1'

        Returns $null.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Value
    )

    # \A and \z instead of ^ and $, which accept a trailing newline. The backreference keeps one
    # separator for the whole address.
    if ($Value -match '\A[0-9A-Fa-f]{12}\z') {
        return $Value.ToLowerInvariant()
    }
    if ($Value -notmatch '\A[0-9A-Fa-f]{1,2}([:-])(?:[0-9A-Fa-f]{1,2}\1){4}[0-9A-Fa-f]{1,2}\z') {
        return $null
    }
    [string[]] $groups = $Value.Split($Matches[1])
    [string[]] $padded = @(foreach ($group in $groups) { $group.PadLeft(2, '0') })
    [string]::Concat($padded).ToLowerInvariant()
}
