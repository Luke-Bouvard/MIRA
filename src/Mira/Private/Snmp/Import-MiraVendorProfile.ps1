function Import-MiraVendorProfile {
    <#
    .SYNOPSIS
        Loads every valid vendor profile of a folder.

    .DESCRIPTION
        Initialize-MiraModule calls this function once for Data/vendors (plan sections 5.6 and 8.2).
        Every .json file is one profile, so adding a vendor is adding a file.

        generic.json comes first, because the other profiles build on its OIDs. The others follow in
        alphabetical order, the same on every platform: Select-MiraVendorProfile depends on it.

        The profile of a vendor is optional: an invalid file is skipped with a VENDOR_PROFILE_INVALID
        warning and the rest is loaded. The schema and generic.json are parts of the module. When one
        of them is missing or not valid, the function fails with VENDOR_PROFILE_INVALID: without the
        schema nothing is checked, and without generic.json MIRA cannot read any device over SNMP.

    .PARAMETER Path
        The folder with the profiles.

    .PARAMETER SchemaPath
        The path of vendor-profile.v1.schema.json.

    .EXAMPLE
        $profiles = @(Import-MiraVendorProfile -Path $vendorPath -SchemaPath $schemaPath)

        Loads the profiles, generic first.

    .EXAMPLE
        (Import-MiraVendorProfile -Path $vendorPath -SchemaPath $schemaPath).Name

        Lists the names of the valid profiles, such as generic and netsnmp.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Path,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $SchemaPath
    )

    [hashtable] $schemaErrorParameters = @{ Category = 'InvalidData'; TargetObject = $SchemaPath }
    try {
        [string] $schema = [System.IO.File]::ReadAllText($SchemaPath)
    } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
        [string] $reason = $_.Exception.GetBaseException().Message
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'VENDOR_PROFILE_INVALID' -Case 'SchemaUnreadable' -ArgumentList $SchemaPath, $reason @schemaErrorParameters))
    }
    # Test-Json answers "valid" for every file when it cannot read the schema. The real schema refuses
    # an empty object, so one that accepts it would check nothing.
    if (-not $schema -or (Test-Json -Json '{}' -Schema $schema -ErrorAction SilentlyContinue)) {
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'VENDOR_PROFILE_INVALID' -Case 'SchemaDamaged' -ArgumentList $SchemaPath @schemaErrorParameters))
    }

    try {
        [pscustomobject] $generic = ConvertFrom-MiraVendorProfile -Path (Join-Path -Path $Path -ChildPath 'generic.json') -Schema $schema
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $generic

    [string[]] $names = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $Path -Filter '*.json' -File -ErrorAction Stop)) {
            if ($file.Name -cne 'generic.json') {
                $file.Name
            }
        }
    )
    [array]::Sort($names, [System.StringComparer]::Ordinal)
    foreach ($name in $names) {
        try {
            ConvertFrom-MiraVendorProfile -Path (Join-Path -Path $Path -ChildPath $name) -Schema $schema -BaseOid $generic.Oids
        } catch {
            # Any other error is a fault in MIRA, not in the file.
            if (-not $_.FullyQualifiedErrorId.StartsWith('VENDOR_PROFILE_INVALID,', [System.StringComparison]::Ordinal)) {
                throw
            }
            Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -Case 'Skipped' -ArgumentList $_.Exception.Message
        }
    }
}
