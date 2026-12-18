function Assert-MiraLogArgument {
    <#
    .SYNOPSIS
        Accepts only plain values as log arguments: text, numbers, dates and addresses.

    .DESCRIPTION
        Log arguments go into the message of an entry as their text, in the log file and in the
        streams. Plan section 5.10 allows a raw .NET exception message as one argument, never the
        exception itself: its text holds the stack trace and, for some libraries, the data of the
        request, such as an SNMP community. The text of other objects, such as a section of values
        or a request message of SharpSnmpLib, can hold secrets as well (plan section 7.6).

        So the function accepts only $null, strings, primitive numbers and Booleans, decimals,
        enums, DateTime, DateTimeOffset, TimeSpan, Guid and IPAddress. Any other argument is a
        MIRA bug: the function throws an UnreachableException that names its type. It returns
        nothing. Write-MiraLog checks its arguments with it, and Sync-MiraLog the arguments of the
        entries that workers enqueue.

    .PARAMETER ArgumentList
        The arguments of one log entry.

    .PARAMETER EventCode
        The event code of the entry, named in the message of the exception.

    .EXAMPLE
        Assert-MiraLogArgument -ArgumentList @($address, $_.Exception.Message) -EventCode 'SNMP_TIMEOUT'

        Returns without output: an address and an exception message are plain text.

    .EXAMPLE
        Assert-MiraLogArgument -ArgumentList @($_.Exception) -EventCode 'SNMP_TIMEOUT'

        Throws an UnreachableException: pass $_.Exception.Message instead.

    .EXAMPLE
        Assert-MiraLogArgument -ArgumentList @([pscustomobject]@{ User = 'lab' }) -EventCode 'SNMP_TIMEOUT'

        Throws an UnreachableException: the text of an object may hold secrets.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]] $ArgumentList,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $EventCode
    )

    foreach ($argument in @($ArgumentList)) {
        if ($null -eq $argument -or $argument -is [string] -or $argument.GetType().IsPrimitive -or $argument -is [decimal] -or $argument -is [enum] -or
            $argument -is [datetime] -or $argument -is [datetimeoffset] -or $argument -is [timespan] -or $argument -is [guid] -or
            $argument -is [System.Net.IPAddress]) {
            continue
        }
        throw [System.Diagnostics.UnreachableException]::new("A log argument of '$EventCode' is a $($argument.GetType().FullName). Pass plain text, numbers, dates or addresses, such as the Message of an exception, never an exception, an object or a secret.")
    }
}
