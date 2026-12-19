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
        Booleans, enums, dates, time spans, GUIDs and $null. A dictionary pair (DictionaryEntry or
        KeyValuePair) becomes a section with Key and Value, and its Value is redacted when its Key
        matches. An exception or an error record becomes its type and message, without the stack
        trace. Any other object becomes its type name. A section or list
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

    [string] $secretKey = '(?i)pass|secret|community|token|key|credential'
    [int] $maxDepth = 8

    # Copies one value. A list comes back wrapped in a one-item array, so the caller's assignment
    # keeps it as an array, also with one item or none.
    [scriptblock] $copy = {
        # Untyped: a type, also [object], replaces a [ref] with the value it points to.
        param($Value, [int] $Depth)

        if ($null -eq $Value -or $Value -is [string] -or $Value.GetType().IsPrimitive -or $Value -is [decimal] -or $Value -is [enum] -or
            $Value -is [datetime] -or $Value -is [datetimeoffset] -or $Value -is [timespan] -or $Value -is [guid]) {
            return $Value
        }
        # Type and message only: the text of an exception holds its stack trace, and for some
        # libraries the data of the request.
        if ($Value -is [System.Management.Automation.ErrorRecord]) {
            $Value = $Value.Exception
        }
        if ($Value -is [System.Exception]) {
            return '{0}: {1}' -f $Value.GetType().FullName, $Value.Message
        }
        [type] $type = $Value.GetType()
        # One pair of a dictionary, as enumerating a hashtable gives: a section with Key and Value.
        if ($Value -is [System.Collections.DictionaryEntry] -or ($type.IsGenericType -and $type.GetGenericTypeDefinition() -eq [System.Collections.Generic.KeyValuePair`2])) {
            $pairKey = [string]$Value.Key
            if ($Depth -ge $maxDepth) {
                return '[truncated]'
            }
            return [ordered]@{
                Key   = $pairKey
                Value = if ($pairKey -match $secretKey) { '[redacted]' } else { & $copy -Value $Value.Value -Depth ($Depth + 1) }
            }
        }
        [bool] $isSection = $Value -is [System.Collections.IDictionary] -or $Value -is [System.Management.Automation.PSCustomObject]
        [bool] $isList = -not $isSection -and $Value -is [System.Collections.IEnumerable]
        if (-not $isSection -and -not $isList) {
            # The type name only: ToString() or the properties of an unknown object may hold secrets.
            return $type.FullName
        }
        if ($Depth -ge $maxDepth) {
            return '[truncated]'
        }

        if ($isList) {
            $items = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $Value) {
                $items.Add((& $copy -Value $item -Depth ($Depth + 1)))
            }
            return , $items.ToArray()
        }

        $section = [ordered]@{}
        if ($Value -is [System.Collections.IDictionary]) {
            foreach ($key in $Value.Keys) {
                $name = [string]$key
                $section[$name] = if ($name -match $secretKey) { '[redacted]' } else { & $copy -Value $Value[$key] -Depth ($Depth + 1) }
            }
        } else {
            foreach ($property in $Value.PSObject.Properties) {
                $section[$property.Name] = if ($property.Name -match $secretKey) { '[redacted]' } else { & $copy -Value $property.Value -Depth ($Depth + 1) }
            }
        }
        $section
    }

    & $copy -Value $Data -Depth 0
}
