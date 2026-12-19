function Merge-MiraConfiguration {
    <#
    .SYNOPSIS
        Deep-merges a user configuration over the default configuration.

    .DESCRIPTION
        Returns a new hashtable with the keys of Default. A section (a nested hashtable) is merged
        key by key, so a user who sets only Snmp.TimeoutMs keeps every other Snmp default. Any other
        value in Override replaces the default value. A list replaces the default list, it is not
        appended to, and a single value given for a list becomes a list with one item.

        Keys that are not in Default are left out at every level, and so is an override that is
        not a section where Default has one. Call Test-MiraConfiguration on Override first: it
        warns about unknown keys and rejects values of the wrong type.

        The result keeps the key names of Default, whatever their case in Override. Neither input
        is changed, and the result shares no hashtable or list with them.

    .PARAMETER Default
        The default configuration, from Data/defaults.psd1.

    .PARAMETER Override
        The user configuration, from mira.config.psd1 or -ConfigPath. It may be partial or empty.

    .EXAMPLE
        Merge-MiraConfiguration -Default $defaults -Override @{ Snmp = @{ TimeoutMs = 5000 } }

        Returns the defaults with Snmp.TimeoutMs set to 5000 and every other Snmp value kept.

    .EXAMPLE
        Merge-MiraConfiguration -Default $defaults -Override @{ Report = @{ Formats = 'Csv' } }

        Returns the defaults with Report.Formats set to the one-item list @('Csv').

    .OUTPUTS
        System.Collections.Hashtable
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Default,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.IDictionary] $Override
    )

    [hashtable] $result = @{}
    foreach ($key in $Default.Keys) {
        [object] $defaultValue = $Default[$key]
        [bool] $hasOverride = $Override.Contains($key)
        [object] $overrideValue = if ($hasOverride) { $Override[$key] } else { $null }

        if ($defaultValue -is [System.Collections.IDictionary]) {
            [System.Collections.IDictionary] $section = if ($overrideValue -is [System.Collections.IDictionary]) { $overrideValue } else { @{} }
            $result[$key] = Merge-MiraConfiguration -Default $defaultValue -Override $section
        } elseif ($defaultValue -is [array]) {
            [object] $source = if ($hasOverride) { $overrideValue } else { $defaultValue }
            # A new array, so the result shares no list with the inputs.
            $result[$key] = [object[]]@(foreach ($entry in @($source)) { $entry })
        } elseif ($hasOverride) {
            $result[$key] = $overrideValue
        } else {
            $result[$key] = $defaultValue
        }
    }
    $result
}
