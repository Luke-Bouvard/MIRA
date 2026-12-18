function Protect-MiraLogData {
    <#
    .SYNOPSIS
        Returns a copy of log data with the values of secret-looking keys replaced.

    .DESCRIPTION
        Defense in depth for the data field of the scan log (plan section 5.10). Every key that
        matches (?i)pass|secret|community|token|key|credential gets the value "[redacted]", in the
        data itself, in nested sections, in sections inside lists and in the properties of objects.
        The whole value of a matching key is replaced, also when it is a section. The real
        guarantee is the canary test (plan section 7.6): code never puts secrets in log data.

        The copy holds only sections (ordered dictionaries), lists (object arrays), strings, numbers,
        Booleans, dates and $null. Any other object becomes its ToString() text. A section or list
        nested deeper than 8 levels becomes "[truncated]", so ConvertTo-Json never writes the text
        of an object it could not look into. The data given is not changed.

    .PARAMETER Data
        The data of one log entry.

    .EXAMPLE
        Protect-MiraLogData -Data @{ UserName = 'monitor'; AuthPassword = $plain }

        Returns @{ UserName = 'monitor'; AuthPassword = '[redacted]' }.

    .EXAMPLE
        (Protect-MiraLogData -Data @{ Device = @{ Snmp = @{ Community = $community } } }).Device.Snmp.Community

        Returns "[redacted]": nested sections are checked too.

    .OUTPUTS
        System.Collections.Specialized.OrderedDictionary
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNull()]
        [System.Collections.IDictionary] $Data
    )

    $secretKey = '(?i)pass|secret|community|token|key|credential'
    $maxDepth = 8

    # Copies one value. A list comes back wrapped in a one-item array, so the caller's assignment
    # keeps it as an array, also with one item or none.
    $copy = {
        param($Value, [int] $Depth)

        if ($null -eq $Value -or $Value -is [string] -or $Value -is [System.ValueType]) {
            return $Value
        }
        $isSection = $Value -is [System.Collections.IDictionary] -or $Value -is [System.Management.Automation.PSCustomObject]
        $isList = -not $isSection -and $Value -is [System.Collections.IEnumerable]
        if (-not $isSection -and -not $isList) {
            return $Value.ToString()
        }
        if ($Depth -ge $maxDepth) {
            return '[truncated]'
        }

        if ($isList) {
            $items = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $Value) {
                $items.Add((& $copy $item ($Depth + 1)))
            }
            return , $items.ToArray()
        }

        $section = [ordered]@{}
        if ($Value -is [System.Collections.IDictionary]) {
            foreach ($key in $Value.Keys) {
                $name = [string]$key
                $section[$name] = if ($name -match $secretKey) { '[redacted]' } else { & $copy $Value[$key] ($Depth + 1) }
            }
        } else {
            foreach ($property in $Value.PSObject.Properties) {
                $section[$property.Name] = if ($property.Name -match $secretKey) { '[redacted]' } else { & $copy $property.Value ($Depth + 1) }
            }
        }
        $section
    }

    & $copy $Data 0
}
