function New-MiraErrorRecord {
    <#
    .SYNOPSIS
        Builds an ErrorRecord for a MIRA event code, with its message and remediation text.

    .DESCRIPTION
        Every error that MIRA reports goes through this function (plan section 4.4). The event code
        must be in Data/events.psd1, and its texts come from Mira.Strings.psd1 through
        Get-MiraString: the entry of the code, or one of its cases.

        The record has:
        * FullyQualifiedErrorId: the event code. When a function throws the record with
          $PSCmdlet.ThrowTerminatingError() or writes it with Write-Error, PowerShell appends the
          name of that function, as in "CONFIG_INVALID,Get-MiraDataRoot".
        * Exception: an exception of ExceptionType whose Message is the message text alone, so a
          caller can combine several messages into one.
        * ErrorDetails.Message: the message and the remediation, which PowerShell shows to the user.
          A message without a closing period, such as one CONFIG_INVALID problem with a key, gets
          one there.
        * ErrorDetails.RecommendedAction: the remediation text.

        The function only builds the record: throw it with $PSCmdlet.ThrowTerminatingError() or
        write it with Write-Error -ErrorRecord.

    .PARAMETER EventCode
        The event code, such as CONFIG_INVALID. Always pass constant text, so the unit test that
        checks every code can find it.

    .PARAMETER Case
        The name of a variant under Cases of the event in Mira.Strings.psd1. Constant text too.

    .PARAMETER ArgumentList
        The values for {0}, {1} and so on in the message and the remediation.

    .PARAMETER Category
        The error category. The default is NotSpecified.

    .PARAMETER TargetObject
        The object the error is about, such as a path or a configuration key path.

    .PARAMETER ExceptionType
        The type of exception to create. The default is System.InvalidOperationException. The type
        needs a constructor that takes a message, and one that takes a message and an inner
        exception when InnerException is given.

    .PARAMETER InnerException
        The exception that caused this error, kept as the InnerException.

    .EXAMPLE
        [hashtable] $errorParameters = @{
            ArgumentList = $path
            Category     = 'ObjectNotFound'
            TargetObject = $path
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' @errorParameters))

        Stops the calling function with the CONFIG_INVALID error for a missing configuration file.

    .EXAMPLE
        [hashtable] $errorParameters = @{
            ArgumentList = @('Snmp.Port', 'text (String)')
            Category     = 'InvalidData'
            TargetObject = 'Snmp.Port'
        }
        Write-Error -ErrorRecord (New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'NotInteger' @errorParameters)

        Writes a non-terminating CONFIG_INVALID error for one configuration key and goes on.

    .OUTPUTS
        System.Management.Automation.ErrorRecord
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state (decision 2026-12-15).')]
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ErrorRecord])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\z', ErrorMessage = 'EventCode "{0}" is not an event code in UPPER_SNAKE_CASE.')]
        [string] $EventCode,

        [Parameter()]
        [ValidatePattern('\A[A-Za-z][A-Za-z0-9]*\z', ErrorMessage = 'Case "{0}" is not a case name in PascalCase.')]
        [string] $Case,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]] $ArgumentList = @(),

        [Parameter()]
        [System.Management.Automation.ErrorCategory] $Category = [System.Management.Automation.ErrorCategory]::NotSpecified,

        [Parameter()]
        [AllowNull()]
        [object] $TargetObject,

        [Parameter()]
        [ValidateScript({ [System.Exception].IsAssignableFrom($_) }, ErrorMessage = 'ExceptionType "{0}" is not an Exception type.')]
        [type] $ExceptionType = [System.InvalidOperationException],

        [Parameter()]
        [System.Exception] $InnerException
    )

    if (-not $script:MiraEventCatalog.ContainsKey($EventCode)) {
        throw [System.Diagnostics.UnreachableException]::new("Event code '$EventCode' is not in Data/events.psd1.")
    }

    [hashtable] $textParameters = @{ Key = $EventCode; ArgumentList = $ArgumentList }
    if ($PSBoundParameters.ContainsKey('Case')) {
        $textParameters['Case'] = $Case
    }
    [string] $message = Get-MiraString @textParameters -Part Message
    [string] $remediation = Get-MiraString @textParameters -Part Remediation

    # Without an inner exception the one-argument constructor: a $null second argument would be
    # ambiguous for types such as ArgumentException, which also take (message, paramName).
    [object[]] $constructorArguments = if ($null -eq $InnerException) { [object[]]@($message) } else { [object[]]@($message, $InnerException) }
    [System.Exception] $exception = [System.Activator]::CreateInstance($ExceptionType, $constructorArguments)
    $record = [System.Management.Automation.ErrorRecord]::new($exception, $EventCode, $Category, $TargetObject)
    # Case messages that are also parts of a longer message have no closing period of their own.
    [string] $sentence = if ($message -match '[.!?]\z') { $message } else { "$message." }
    $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new("$sentence $remediation")
    $record.ErrorDetails.RecommendedAction = $remediation
    $record
}
