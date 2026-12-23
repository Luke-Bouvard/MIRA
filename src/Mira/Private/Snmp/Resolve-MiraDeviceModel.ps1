function Resolve-MiraDeviceModel {
    <#
    .SYNOPSIS
        Returns the model of a device: the one of ENTITY-MIB, else the one its vendor profile finds.

    .DESCRIPTION
        The chassis model of ENTITY-MIB comes first (plan section 5.3). Without one, the regular
        expression of the vendor profile runs on sysDescr, and its group named value is the model,
        without spaces around it. A profile without an expression, a text that does not match and an
        empty group give $null.

        So does an expression that takes longer than its limit of one second
        (ConvertFrom-MiraVendorProfile). The function then warns once with VENDOR_PROFILE_INVALID and
        removes the expression from the loaded profile, so it is not used for the next devices.

    .PARAMETER ChassisModel
        The Model of ConvertFrom-MiraSnmpChassis, or $null.

    .PARAMETER Description
        The Description (sysDescr) of ConvertFrom-MiraSnmpSystem, or $null.

    .PARAMETER VendorProfile
        The profile of Select-MiraVendorProfile. With $null only the chassis model counts.

    .EXAMPLE
        Resolve-MiraDeviceModel -ChassisModel $chassis.Model -Description $system.Description -VendorProfile $vendorProfile

        Returns the model for the Model property of the device.

    .EXAMPLE
        Resolve-MiraDeviceModel -ChassisModel $null -Description 'Example X1, Version 1' -VendorProfile $example

        Returns X1 when the profile has the expression '^Example (?<value>[^,]+)'.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $ChassisModel,

        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Description,

        [Parameter(Mandatory)]
        [AllowNull()]
        [pscustomobject] $VendorProfile
    )

    if ($ChassisModel) {
        return $ChassisModel
    }
    if (-not $Description -or $null -eq $VendorProfile -or $null -eq $VendorProfile.ModelRegex) {
        return $null
    }
    [regex] $expression = $VendorProfile.ModelRegex
    try {
        # A new object for each match: with NonBacktracking, .NET does not keep to the time limit in
        # the matches that follow a slow one on the same object (measured in the review of P3.5).
        $matcher = [regex]::new($expression.ToString(), $expression.Options, $expression.MatchTimeout)
        # A group that did not match has an empty value.
        [string] $model = $matcher.Match($Description).Groups['value'].Value.Trim()
    } catch [System.Text.RegularExpressions.RegexMatchTimeoutException] {
        # Not used again, so a bad expression costs its time limit once and not for every device.
        $VendorProfile.ModelRegex = $null
        Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -Case 'SlowRegex' -ArgumentList $VendorProfile.Name, $expression.MatchTimeout.TotalSeconds
        return $null
    }
    $model ? $model : $null
}
