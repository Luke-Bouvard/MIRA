function ConvertFrom-PocVarbind {
    # A pure parser in the main runspace, like ConvertFrom-MiraSnmpSystem (plan section 5.6).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string] $Address,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable[]] $Varbind
    )

    $name = $null
    $uptime = $null
    foreach ($entry in $Varbind) {
        switch ($entry.Oid) {
            '1.3.6.1.2.1.1.5.0' {
                $name = $entry.Text
            }
            '1.3.6.1.2.1.1.3.0' {
                $ticks = 0L
                if (-not [long]::TryParse($entry.Text, [ref] $ticks)) {
                    throw "Invalid TimeTicks '$($entry.Text)' from $Address."
                }
                $uptime = [timespan]::FromMilliseconds($ticks * 10)
            }
            default {
                Write-Verbose -Message "Ignored $($entry.Oid) from $Address."
            }
        }
    }
    [pscustomobject]@{
        PSTypeName = 'Poc.Device'
        Address    = $Address
        Name       = $name
        Uptime     = $uptime
    }
}
