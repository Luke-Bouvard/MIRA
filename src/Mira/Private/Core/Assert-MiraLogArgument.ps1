function Assert-MiraLogArgument {
    <#
    .SYNOPSIS
        Refuses log arguments that are exceptions, error records or secrets.

    .DESCRIPTION
        Log arguments go into the message of an entry as their text, in the log file and in the
        streams. Plan section 5.10 allows a raw .NET exception message as one argument, never the
        exception itself: its text holds the stack trace and, for some libraries, the data of the
        request, such as an SNMP community. Secrets never go to a log (plan section 7.6).

        The function throws an UnreachableException, a MIRA bug, when an argument is an
        Exception, an ErrorRecord, a SecureString, a PSCredential or a NetworkCredential. It
        returns nothing. Write-MiraLog checks its arguments with it, and Sync-MiraLog the
        arguments of the entries that workers enqueue.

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

    $refused = @(
        [System.Exception]
        [System.Management.Automation.ErrorRecord]
        [System.Security.SecureString]
        [System.Management.Automation.PSCredential]
        [System.Net.NetworkCredential]
    )
    foreach ($argument in @($ArgumentList)) {
        if ($null -eq $argument) {
            continue
        }
        foreach ($type in $refused) {
            if ($argument -is $type) {
                throw [System.Diagnostics.UnreachableException]::new("A log argument of '$EventCode' is a $($argument.GetType().FullName). Pass plain text, such as the Message of an exception, never an exception, an error record or a secret.")
            }
        }
    }
}
