# The schema version of the snapshots that this module writes, and the highest that it reads. The same
# number is in New-MiraSnapshot and in the schema.
[int] $script:MiraSnapshotVersion = 1

# The migrations of plan section 5.8: the version that a step upgrades from, and the private function
# that does it. ConvertTo-MiraSnapshotCurrent describes such a function. Version 1 is the first
# version, so there is no step yet. The task that brings version 2 adds: 1 = 'Edit-MiraSnapshotV1'.
[hashtable] $script:MiraSnapshotMigrations = @{}

function ConvertTo-MiraSnapshotCurrent {
    <#
    .SYNOPSIS
        Upgrades a stored snapshot of an older schema version to the version of this module.

    .DESCRIPTION
        Runs the steps of $script:MiraSnapshotMigrations one after the other, from the version of the
        snapshot up to the current one (plan section 5.8). It changes the given table and returns it.
        It logs one SNAPSHOT_MIGRATED entry, and changes nothing that is stored. A snapshot of the
        current version comes back as it is.

        It fails with SNAPSHOT_VERSION_UNSUPPORTED when the snapshot has a newer version. It fails
        with SNAPSHOT_INVALID when there is no step for an older version, or when a step fails.

        The function does not check the result against the schema: the caller does.

        A step is a private function with one parameter, -Snapshot. It gets the whole snapshot as a
        table with nested tables, and changes it in place. Its output is ignored, and it does not have
        to set SchemaVersion. When a version changes the header, Parameters or Summary, the List
        command of the storage backend needs a change too, because it reads files without this function.

    .PARAMETER InputObject
        The snapshot as ConvertFrom-Json returns it with -AsHashtable and -DateKind String. Its
        SchemaVersion must be a whole number.

    .PARAMETER Path
        Where the snapshot is stored, for the messages.

    .EXAMPLE
        ConvertTo-MiraSnapshotCurrent -InputObject (ConvertFrom-Json -InputObject $json -AsHashtable -DateKind String) -Path $path

        Returns the snapshot in the current version, as a table.

    .EXAMPLE
        ConvertTo-Json -InputObject (ConvertTo-MiraSnapshotCurrent -InputObject $table -Path $path) -Depth 12

        Returns the JSON text of the upgraded snapshot, to check it against the schema.

    .OUTPUTS
        System.Collections.IDictionary
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $InputObject,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Path
    )

    [long] $storedVersion = $InputObject['SchemaVersion']
    [hashtable] $errorParameters = @{ Category = 'InvalidData'; TargetObject = $Path }
    if ($storedVersion -gt $script:MiraSnapshotVersion) {
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_VERSION_UNSUPPORTED' -ArgumentList $Path, $storedVersion, $script:MiraSnapshotVersion @errorParameters))
    }
    if ($storedVersion -eq $script:MiraSnapshotVersion) {
        return $InputObject
    }

    for ([int] $version = $storedVersion; $version -lt $script:MiraSnapshotVersion; $version++) {
        if (-not $script:MiraSnapshotMigrations.ContainsKey($version)) {
            [string] $reason = Get-MiraString -Key 'SNAPSHOT_INVALID' -Case 'UnknownVersion' -ArgumentList $version
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_INVALID' -ArgumentList $Path, $reason @errorParameters))
        }
        [string] $command = $script:MiraSnapshotMigrations[$version]
        try {
            $null = & $command -Snapshot $InputObject
        } catch {
            # Every type: the snapshot is not checked yet, so a step can fail on anything in it.
            [string] $detail = ConvertTo-MiraVisibleText -Text $_.Exception.GetBaseException().Message
            [string] $reason = Get-MiraString -Key 'SNAPSHOT_INVALID' -Case 'MigrationFailed' -ArgumentList $version, $detail
            $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_INVALID' -ArgumentList $Path, $reason @errorParameters))
        }
        $InputObject['SchemaVersion'] = $version + 1
    }
    Write-MiraLog -EventCode 'SNAPSHOT_MIGRATED' -ArgumentList $Path, $storedVersion, $script:MiraSnapshotVersion
    $InputObject
}
