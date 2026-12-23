function Import-MiraVendorProfile {
    <#
    .SYNOPSIS
        Loads every valid vendor profile of a folder.

    .DESCRIPTION
        Initialize-MiraModule calls this function once for Data/vendors (plan sections 5.6 and 8.2).
        Every .json file is one profile, so adding a vendor is adding a file.

        generic.json comes first, because the other profiles build on its OIDs. The others follow in
        alphabetical order, the same on every platform: Select-MiraVendorProfile depends on it.

        An invalid file is skipped with a VENDOR_PROFILE_INVALID warning and the rest is loaded. When
        generic.json itself is missing or not valid, the function returns nothing: without its OIDs no
        other profile can read a device.

        A missing folder, or a schema that is missing or damaged, means that the module is not
        complete, so the function fails.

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

    [string] $schema = Get-Content -LiteralPath $SchemaPath -Raw -ErrorAction Stop
    # Test-Json answers "valid" for every file when it cannot read the schema. The real schema refuses
    # an empty object, so one that accepts it would check nothing.
    if (Test-Json -Json '{}' -Schema $schema -ErrorAction SilentlyContinue) {
        throw [System.Diagnostics.UnreachableException]::new("The schema '$SchemaPath' is damaged: it accepts an empty profile. Install MIRA again.")
    }
    [System.IO.FileInfo[]] $files = @(Get-ChildItem -LiteralPath $Path -Filter '*.json' -File -ErrorAction Stop)

    [pscustomobject] $generic = ConvertFrom-MiraVendorProfile -Path (Join-Path -Path $Path -ChildPath 'generic.json') -Schema $schema
    if ($null -eq $generic) {
        return
    }
    $generic

    [string[]] $names = @(
        foreach ($file in $files) {
            if ($file.Name -cne 'generic.json') {
                $file.Name
            }
        }
    )
    [array]::Sort($names, [System.StringComparer]::Ordinal)
    foreach ($name in $names) {
        ConvertFrom-MiraVendorProfile -Path (Join-Path -Path $Path -ChildPath $name) -Schema $schema -BaseOid $generic.Oids
    }
}
