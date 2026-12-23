function ConvertFrom-MiraVendorProfile {
    <#
    .SYNOPSIS
        Reads one vendor profile file, or warns and returns nothing when it is not valid.

    .DESCRIPTION
        The file is checked against the schema (plan section 5.6) and then for what a schema cannot
        say:
        * the name is the file name without .json, so two profiles never have the same name;
        * generic has priority 0 and no prefixes, so it matches every device, and it has OIDs. Every
          other profile has at least one prefix, so it cannot take over devices of other vendors by
          accident;
        * the SNMP library accepts every OID;
        * the regular expression of a field works and has a group named value.

        A file that cannot be read or fails a check gives one VENDOR_PROFILE_INVALID warning, with
        the first problem found.

        The regular expression runs on sysDescr, which a device chooses. It is therefore built with
        NonBacktracking: its time grows only in line with the length of the text. .NET refuses
        lookarounds and backreferences in that mode. Nested counted repeats, such as
        ([ab]{1,90}){1,90}, can still be slow, so a match also stops after one second.

        Returns one object with:
        * Name and Priority;
        * SysObjectIdPrefixes: the prefixes, each with a dot at the end;
        * ExtraWalks: the extra subtrees to walk;
        * ModelRegex: the regular expression for the model, or $null;
        * Oids: the OIDs by name. Those of the profile replace or add to BaseOid (decision
          2026-12-23).

    .PARAMETER Path
        The full path of the file.

    .PARAMETER Schema
        The text of vendor-profile.v1.schema.json.

    .PARAMETER BaseOid
        The OIDs of generic.json. Empty for generic.json itself.

    .EXAMPLE
        $generic = ConvertFrom-MiraVendorProfile -Path $genericPath -Schema $schema

        Reads the profile that every other profile builds on.

    .EXAMPLE
        ConvertFrom-MiraVendorProfile -Path $path -Schema $schema -BaseOid $generic.Oids

        Reads a vendor profile. Its Oids hold those of generic.json, with its own on top.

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
        [string] $Schema,

        [Parameter()]
        [ValidateNotNull()]
        [System.Collections.IDictionary] $BaseOid = @{}
    )

    try {
        [string] $text = [System.IO.File]::ReadAllText($Path)
    } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
        Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -ArgumentList $Path, $_.Exception.GetBaseException().Message
        return
    }

    # The line break changes nothing in JSON, and lets Test-Json report an empty file: -Json refuses
    # empty text.
    [System.Collections.ArrayList] $schemaErrors = @()
    if (-not (Test-Json -Json "$text`n" -Schema $Schema -ErrorVariable schemaErrors -ErrorAction SilentlyContinue)) {
        Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -ArgumentList $Path, $schemaErrors[0].Exception.GetBaseException().Message
        return
    }
    [System.Collections.IDictionary] $content = ConvertFrom-Json -InputObject $text -AsHashtable -DateKind String

    [string] $name = $content['name']
    if ($name -cne [System.IO.Path]::GetFileNameWithoutExtension($Path)) {
        Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -Case 'NameMismatch' -ArgumentList $Path, $name
        return
    }
    [string[]] $prefixes = @(
        foreach ($prefix in $content['match']['sysObjectIdPrefixes']) {
            $prefix.TrimEnd('.') + '.'
        }
    )
    [string[]] $extraWalks = @(if ($content.Contains('extraWalks')) { $content['extraWalks'] })
    # GetEnumerator, because Keys and Count would give the OID of an entry with that name.
    [System.Collections.DictionaryEntry[]] $ownOids = @(if ($content.Contains('oids')) { $content['oids'].GetEnumerator() })
    if ($name -ceq 'generic') {
        if ($prefixes.Count -gt 0 -or $content['priority'] -ne 0 -or $ownOids.Count -eq 0) {
            Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -Case 'GenericIncomplete' -ArgumentList $Path
            return
        }
    } elseif ($prefixes.Count -eq 0) {
        Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -Case 'NoPrefix' -ArgumentList $Path
        return
    }

    # The schema checks the form of an OID. The SNMP library also refuses numbers above 32 bits and
    # a first or second number that does not exist.
    [string[]] $candidates = @(
        foreach ($prefix in $prefixes) { $prefix.TrimEnd('.') }
        $extraWalks
        foreach ($entry in $ownOids) { $entry.Value }
    )
    foreach ($candidate in $candidates) {
        try {
            $null = [Lextm.SharpSnmpLib.ObjectIdentifier]::new($candidate)
        } catch [System.ArgumentException] {
            Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -Case 'BadOid' -ArgumentList $Path, $candidate
            return
        }
    }

    [regex] $modelRegex = $null
    if ($content.Contains('fields') -and $content['fields'].Contains('Model')) {
        [string] $pattern = $content['fields']['Model']['sysDescrRegex']
        try {
            [System.Text.RegularExpressions.RegexOptions] $options = 'NonBacktracking, CultureInvariant'
            $modelRegex = [regex]::new($pattern, $options, [timespan]::FromSeconds(1))
        } catch [System.ArgumentException], [System.NotSupportedException] {
            Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -ArgumentList $Path, $_.Exception.GetBaseException().Message
            return
        }
        if ($modelRegex.GetGroupNames() -cnotcontains 'value') {
            Write-MiraLog -EventCode 'VENDOR_PROFILE_INVALID' -Case 'NoValueGroup' -ArgumentList $Path, $pattern
            return
        }
    }

    # A hashtable, because the parsers call Contains, which a generic dictionary hides.
    [hashtable] $oids = @{}
    foreach ($entry in @($BaseOid.GetEnumerator()) + $ownOids) {
        $oids[$entry.Key] = $entry.Value
    }

    [pscustomobject]@{
        Name                = $name
        Priority            = [int]$content['priority']
        SysObjectIdPrefixes = $prefixes
        ExtraWalks          = $extraWalks
        ModelRegex          = $modelRegex
        Oids                = $oids
    }
}
