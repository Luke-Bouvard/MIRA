# The storage backends of plan section 5.7 by name. Initialize-MiraModule replaces it on every run
# with a registry of the backends in $script:MiraStorageList.
$script:MiraStorages = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)

function Register-MiraStorage {
    <#
    .SYNOPSIS
        Adds a storage backend to the module: the four commands that keep the snapshots of the scans.

    .DESCRIPTION
        A backend is a file Storage/<Name>.ps1 with four private functions (plan section 5.7).
        Initialize-MiraModule registers every backend with this function from one list, once all
        functions of the module are defined, so the commands must exist. Get-MiraStorage gives the
        command names, and the contract suite in tests/Contract checks every registered backend.

        The commands follow from the name:
        * Save, Save-Mira<Name>Snapshot -Snapshot: stores a Mira.Snapshot and returns its full path.
          A snapshot with the same scan id is replaced.
        * Read, Read-Mira<Name>Snapshot -ScanId: returns the Mira.Snapshot as it was saved, with its
          type names. It fails with SNAPSHOT_NOT_FOUND without such a scan, and with SNAPSHOT_INVALID
          and the path when the stored data is not valid. A snapshot of another schema version goes
          through ConvertTo-MiraSnapshotCurrent, which upgrades an older one and fails with
          SNAPSHOT_VERSION_UNSUPPORTED for a newer one.
        * List, Get-Mira<Name>ScanSummary: returns a Mira.ScanSummary per snapshot, newest first.
          One that it cannot read, or that New-MiraScanSummary refuses, such as one that started on
          31 February, is skipped with a SNAPSHOT_INVALID warning.
        * Remove, Remove-Mira<Name>Snapshot -ScanId: removes one snapshot and returns nothing. It
          fails with SNAPSHOT_NOT_FOUND without such a scan.

        Save, Read and Remove check the scan id with Assert-MiraScanId, because it becomes a file
        name. Save too: the id of a snapshot can have changed since New-MiraSnapshot checked it.

        A second backend with the same name, whatever its case, and a command that the module does
        not have are MIRA bugs. The function then throws an UnreachableException and registers
        nothing.

    .PARAMETER Name
        The name of the backend, in PascalCase, as in the setting Storage.Backend.

    .EXAMPLE
        Register-MiraStorage -Name 'Json'

        Registers the backend of Storage/Json.ps1, which has Save-MiraJsonSnapshot,
        Read-MiraJsonSnapshot, Get-MiraJsonScanSummary and Remove-MiraJsonSnapshot.

    .EXAMPLE
        foreach ($storage in $script:MiraStorageList) { Register-MiraStorage @storage }

        Registers every backend of the module, as Initialize-MiraModule does.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[A-Z][A-Za-z0-9]*\z', Options = 'None', ErrorMessage = 'Name "{0}" is not a backend name in PascalCase, such as Json.')]
        [string] $Name
    )

    if ($script:MiraStorages.ContainsKey($Name)) {
        throw [System.Diagnostics.UnreachableException]::new("The storage backend '$Name' is already registered.")
    }
    [pscustomobject] $storage = [pscustomobject]@{
        Name   = $Name
        Save   = 'Save-Mira' + $Name + 'Snapshot'
        Read   = 'Read-Mira' + $Name + 'Snapshot'
        List   = 'Get-Mira' + $Name + 'ScanSummary'
        Remove = 'Remove-Mira' + $Name + 'Snapshot'
    }
    foreach ($command in @($storage.Save, $storage.Read, $storage.List, $storage.Remove)) {
        # The session state of this function is the module's, so private functions are found here.
        if ($null -eq $ExecutionContext.InvokeCommand.GetCommand($command, [System.Management.Automation.CommandTypes]::Function)) {
            throw [System.Diagnostics.UnreachableException]::new("The storage backend '$Name' needs the command '$command', which the module does not have.")
        }
    }
    $script:MiraStorages[$Name] = $storage
}
