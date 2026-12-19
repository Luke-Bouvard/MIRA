function Write-MiraLog {
    <#
    .SYNOPSIS
        Logs one event of MIRA: shows it in its stream and queues it for the scan log.

    .DESCRIPTION
        The single way module code logs an event (plan section 5.10). The function:
        * shows the entry right away in the stream of its level, through Write-MiraLogStream:
          Debug in the debug stream, Information in the verbose stream, Warning as a warning and
          Error as a non-terminating error;
        * puts the entry in the queue of the open scan log, when Open-MiraLog started one. The entry
          holds the event code, case and arguments, not the finished text: Sync-MiraLog builds the
          message and writes the JSON line, as it does for the entries of workers.

        The level comes from Data/events.psd1 unless Level is given. The event code and the case
        are checked before anything happens: a code that is not in the catalog, or a case or
        argument count that the strings file does not have, is a MIRA bug and throws an
        UnreachableException.

        Data is copied and redacted when it is queued (Protect-MiraLogData). Arguments end up in
        the message as they are: an exception, an error record or a secret as an argument is
        refused (Assert-MiraLogArgument). Pass the Message of an exception instead.

    .PARAMETER EventCode
        The event code, such as SNMP_TIMEOUT. Always pass constant text, so the unit test that
        checks every code can find it.

    .PARAMETER Case
        The name of a variant under Cases of the event in Mira.Strings.psd1. Constant text too.

    .PARAMETER ArgumentList
        The values for {0}, {1} and so on in the texts.

    .PARAMETER Level
        Overrides the level of the catalog: Debug, Information, Warning or Error.

    .PARAMETER Target
        The address or object the entry is about. Written as "target".

    .PARAMETER Provider
        The provider that logs the entry, such as Snmp. Written as "provider".

    .PARAMETER DurationMs
        How long the step took, in milliseconds. Written as "durationMs".

    .PARAMETER Data
        Extra values, written as "data" after redaction.

    .EXAMPLE
        Write-MiraLog -EventCode 'IDENTITY_IP_CONFLICT' -ArgumentList $address, $macA, $macB -Target $address

        Warns about two devices that claim the same address and logs it for the scan. The merge
        step adds this event code in Phase 5.

    .EXAMPLE
        Write-MiraLog -EventCode 'ICMP_COMPLETED' -ArgumentList $alive, $total -Provider 'Icmp' -DurationMs $watch.ElapsedMilliseconds

        Logs the end of the ICMP phase with its duration, shown with -Verbose. The ICMP provider
        adds this event code in Phase 2.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\z', Options = 'None', ErrorMessage = 'EventCode "{0}" is not an event code in UPPER_SNAKE_CASE.')]
        [string] $EventCode,

        [Parameter()]
        [ValidatePattern('\A[A-Za-z][A-Za-z0-9]*\z', ErrorMessage = 'Case "{0}" is not a case name in PascalCase.')]
        [string] $Case,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]] $ArgumentList = @(),

        [Parameter()]
        [ValidateSet('Debug', 'Information', 'Warning', 'Error', IgnoreCase = $false)]
        [string] $Level,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string] $Target,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string] $Provider,

        [Parameter()]
        [ValidateRange(0, [long]::MaxValue)]
        [long] $DurationMs,

        [Parameter()]
        [ValidateNotNull()]
        [System.Collections.IDictionary] $Data
    )

    [datetime] $timestamp = [datetime]::UtcNow
    if (-not $script:MiraEventCatalog.ContainsKey($EventCode)) {
        throw [System.Diagnostics.UnreachableException]::new("Event code '$EventCode' is not in Data/events.psd1.")
    }
    if (-not $PSBoundParameters.ContainsKey('Level')) {
        $Level = $script:MiraEventCatalog[$EventCode]
    }
    [object[]] $arguments = if ($null -eq $ArgumentList) { [object[]]@() } else { [object[]]$ArgumentList }
    Assert-MiraLogArgument -ArgumentList $arguments -EventCode $EventCode

    [hashtable] $textParameters = @{ Key = $EventCode; ArgumentList = $arguments }
    if ($PSBoundParameters.ContainsKey('Case')) {
        $textParameters['Case'] = $Case
    }
    # Checks the code, case and arguments before the entry is queued: Sync-MiraLog builds the same text.
    $null = Get-MiraString @textParameters

    [hashtable] $log = $script:MiraLog
    if ($null -ne $log) {
        [hashtable] $entry = @{
            Timestamp = $timestamp
            Level     = $Level
            EventCode = $EventCode
            Arguments = $arguments
            Mirrored  = $true
        }
        foreach ($name in @('Case', 'Target', 'Provider', 'DurationMs')) {
            if ($PSBoundParameters.ContainsKey($name)) {
                $entry[$name] = $PSBoundParameters[$name]
            }
        }
        if ($PSBoundParameters.ContainsKey('Data')) {
            # A copy, so a later change by the caller does not reach the log.
            $entry['Data'] = Protect-MiraLogData -Data $Data
        }
        $log.Queue.Enqueue($entry)
    }

    # Mirrored after queueing, so an error that -ErrorAction Stop turns into an exception is logged too.
    [hashtable] $streamParameters = @{ Level = $Level; EventCode = $EventCode; ArgumentList = $arguments }
    foreach ($name in @('Case', 'Target')) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $streamParameters[$name] = $PSBoundParameters[$name]
        }
    }
    Write-MiraLogStream @streamParameters
}
