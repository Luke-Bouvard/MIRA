# The JSON storage backend (plan section 5.7): one file scans/<ScanId>.json per scan in the data root.
# Initialize-MiraModule registers it with Register-MiraStorage, whose help describes the four commands
# of a backend. The other functions here are only for this file.

# The schema that Read checks a file against.
[string] $script:MiraSnapshotSchemaPath = Join-Path -Path $ExecutionContext.SessionState.Module.ModuleBase -ChildPath 'Data' -AdditionalChildPath 'schema', 'snapshot.v1.schema.json'

function Get-MiraJsonSnapshotPath {
    <#
    .SYNOPSIS
        Returns the full path of the snapshot file of a scan.

    .DESCRIPTION
        Save, Read and Remove get their path here. The function checks the id (plan section 5.3), and
        then that the path is directly in the folder scans/ of the data root. It compares the text of
        the path and does not look at links. It creates nothing, and the file does not have to exist.

    .PARAMETER ScanId
        The id of the scan.

    .EXAMPLE
        Get-MiraJsonSnapshotPath -ScanId '20261124T101500Z-1a2b3c4d'

        Returns /home/user/.local/share/MIRA/scans/20261124T101500Z-1a2b3c4d.json on Linux.

    .EXAMPLE
        [System.IO.File]::Exists((Get-MiraJsonSnapshotPath -ScanId $ScanId))

        Returns $true when the scan has a snapshot.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId
    )

    try {
        [string] $folder = [System.IO.Path]::GetFullPath((Join-Path -Path (Get-MiraDataRoot) -ChildPath 'scans' -ErrorAction Stop))
        [string] $path = [System.IO.Path]::GetFullPath([System.IO.Path]::Join($folder, "$ScanId.json"))
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if (-not [string]::Equals([System.IO.Path]::GetDirectoryName($path), $folder, [System.StringComparison]::Ordinal)) {
        throw [System.Diagnostics.UnreachableException]::new("The snapshot path '$path' is not in the folder '$folder'.")
    }
    $path
}

function Assert-MiraJsonSnapshotFolder {
    <#
    .SYNOPSIS
        Fails when the folder of the snapshots is a link or belongs to another user.

    .DESCRIPTION
        Save and Remove call this before they change anything in scans/ (plan section 5.7). Through a
        link, or in a folder of another user, MIRA would write or remove files in a place that the
        user did not choose, and that other user could delete or replace the snapshots.

        The function reads the folder without following a link, and changes nothing. It fails with
        STORAGE_FOLDER_UNSAFE. The owner is checked on Linux and macOS only. The mode is not checked:
        Get-MiraDataRoot already warns when other users can reach the data root.

    .PARAMETER Path
        The full path of the folder scans/, which must exist.

    .EXAMPLE
        Assert-MiraJsonSnapshotFolder -Path ([System.IO.Path]::GetDirectoryName($path))

        Returns nothing when the folder is a real folder of the current user.

    .EXAMPLE
        try { Assert-MiraJsonSnapshotFolder -Path $folder } catch { $PSCmdlet.ThrowTerminatingError($_) }

        Stops the calling function when the folder is refused.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Path
    )

    # Stop when the folder or the current user is unknown: outside a try, PowerShell would go on.
    try {
        # Get-Item returns a link itself, and does not follow it.
        [System.IO.DirectoryInfo] $folder = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        [bool] $foreign = -not $IsWindows -and $folder.UnixStat.UserId -ne (Get-MiraCurrentUserId)
    } catch {
        # Every type: an error that no catch matches would let the function go on too.
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if ($folder.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint) -or $foreign) {
        [hashtable] $unsafeParameters = @{
            ArgumentList  = $Path
            Category      = 'SecurityError'
            TargetObject  = $Path
            ExceptionType = [System.UnauthorizedAccessException]
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'STORAGE_FOLDER_UNSAFE' -Case 'ScansNotOwn' @unsafeParameters))
    }
}

function Save-MiraJsonSnapshot {
    <#
    .SYNOPSIS
        Saves the snapshot of a scan as a JSON file and returns its path.

    .DESCRIPTION
        Writes scans/<ScanId>.json in the data root, with the devices and the links sorted by id. The
        file is written with Write-MiraFileAtomic, so a crash never leaves half a snapshot. On Linux
        and macOS new folders get mode 700 and the file mode 600. A file of the same scan is replaced.

        When scans/ is a symbolic link, or on Linux and macOS belongs to another user, the function
        fails with STORAGE_FOLDER_UNSAFE and writes nothing.

        The snapshot itself is not changed. Its scan id is checked again, because it can have changed
        since New-MiraSnapshot made it.

        The function has no -WhatIf or -Confirm, because it runs only inside a scan that the user has
        already approved (plan section 4.2). It logs SNAPSHOT_SAVED.

    .PARAMETER Snapshot
        The Mira.Snapshot to save.

    .EXAMPLE
        $path = Save-MiraJsonSnapshot -Snapshot (New-MiraSnapshot @scan -Device $devices -Link $links)

        Saves a scan.

    .EXAMPLE
        & (Get-MiraStorage -Name $config.Storage.Backend).Save -Snapshot $snapshot

        Saves a scan with the backend of the configuration.

    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('Mira.Snapshot')]
        [pscustomobject] $Snapshot
    )

    # A copy, so the lists of the caller keep their order.
    [pscustomobject] $sorted = $Snapshot.PSObject.Copy()
    foreach ($name in @('Devices', 'Links')) {
        # OrderBy keeps the order of items with the same id. Sort-Object has no ordinal order.
        [object[]] $items = @($Snapshot.$name)
        $sorted.$name = [object[]]@([System.Linq.Enumerable]::OrderBy($items, [System.Func[object, string]] { param([object] $item) $item.Id }, [System.StringComparer]::Ordinal))
    }

    # The catch stops the function, so it never writes in a folder that was refused.
    try {
        # The path first: it checks the scan id before anything is created.
        [string] $path = Get-MiraJsonSnapshotPath -ScanId $Snapshot.ScanId
        New-MiraDirectory -Path (Get-MiraDataRoot) -Confirm:$false
        # Asked again: this reports a root that another user created in between (plan section 5.7).
        $path = Get-MiraJsonSnapshotPath -ScanId $Snapshot.ScanId
        [string] $folder = [System.IO.Path]::GetDirectoryName($path)
        New-MiraDirectory -Path $folder -Confirm:$false
        # New-MiraDirectory accepts a folder that already exists, whatever it is.
        Assert-MiraJsonSnapshotFolder -Path $folder
        Write-MiraFileAtomic -Path $path -Content (ConvertTo-Json -InputObject $sorted -Depth 12)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    Write-MiraLog -EventCode 'SNAPSHOT_SAVED' -ArgumentList $path, $sorted.Devices.Count
    $path
}

function Read-MiraJsonSnapshot {
    <#
    .SYNOPSIS
        Reads the snapshot of a scan from its JSON file.

    .DESCRIPTION
        Checks the file against Data/schema/snapshot.v1.schema.json and returns the snapshot with its
        type names. Times stay text, so the snapshot gives the same file when it is saved again.

        A file of an older schema version is upgraded first, with ConvertTo-MiraSnapshotCurrent. The
        file itself does not change.

        It fails with SNAPSHOT_NOT_FOUND when the scan has no file, and with
        SNAPSHOT_VERSION_UNSUPPORTED when a newer version of MIRA made it. It fails with
        SNAPSHOT_INVALID and the path when the file cannot be read, is not valid, or holds another scan
        than its name says. The message has the first error, with a pointer to the value.

    .PARAMETER ScanId
        The id of the scan.

    .EXAMPLE
        (Read-MiraJsonSnapshot -ScanId '20261124T101500Z-1a2b3c4d').Devices

        Returns the devices of a scan.

    .EXAMPLE
        $snapshot = & (Get-MiraStorage -Name $config.Storage.Backend).Read -ScanId $ScanId

        Reads a scan with the backend of the configuration.

    .OUTPUTS
        Mira.Snapshot
    #>
    [CmdletBinding()]
    [OutputType('Mira.Snapshot')]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId
    )

    try {
        [string] $path = Get-MiraJsonSnapshotPath -ScanId $ScanId
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    [hashtable] $errorParameters = @{ Category = 'InvalidData'; TargetObject = $path }
    try {
        [string] $text = [System.IO.File]::ReadAllText($path)
    } catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] {
        [hashtable] $notFoundParameters = @{
            ArgumentList = @($ScanId, [System.IO.Path]::GetDirectoryName($path))
            Category     = 'ObjectNotFound'
            TargetObject = $ScanId
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_NOT_FOUND' @notFoundParameters))
    } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
        [string] $reason = $_.Exception.GetBaseException().Message
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_INVALID' -Case 'Unreadable' -ArgumentList $path, $reason @errorParameters))
    }

    # Before the schema, which refuses every version but the current one.
    try {
        [System.Nullable[long]] $version = Get-MiraJsonSchemaVersion -Json $text
        if ($null -ne $version -and $version -ne $script:MiraSnapshotVersion) {
            # Tables, so names that differ only in case, as a newer version could have, are no error.
            try {
                [System.Collections.IDictionary] $stored = ConvertFrom-Json -InputObject $text -AsHashtable -DateKind String
            } catch {
                # Every type: ConvertFrom-Json refuses some JSON that JsonDocument reads, such as a very long number.
                [string] $reason = ConvertTo-MiraVisibleText -Text $_.Exception.GetBaseException().Message
                $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_INVALID' -ArgumentList $path, $reason @errorParameters))
            }
            $text = ConvertTo-Json -InputObject (ConvertTo-MiraSnapshotCurrent -InputObject $stored -Path $path) -Depth 12
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    [System.Collections.ArrayList] $schemaErrors = @()
    [bool] $schemaRead = $true
    [bool] $valid = $false
    [hashtable] $testParameters = @{
        # The line break changes nothing in JSON, and lets Test-Json report an empty file: -Json
        # refuses empty text.
        Json          = "$text`n"
        SchemaFile    = $script:MiraSnapshotSchemaPath
        ErrorVariable = 'schemaErrors'
        ErrorAction   = 'SilentlyContinue'
    }
    try {
        $valid = Test-Json @testParameters
        # With a schema that it cannot parse, Test-Json writes an error and still answers $true.
        $schemaRead = -not ($valid -and $schemaErrors.Count -gt 0)
    } catch {
        # Every type: Test-Json throws only when it cannot open the schema.
        Write-Verbose -Message "Reading the schema '$script:MiraSnapshotSchemaPath' failed: $($_.Exception.Message)"
        $schemaRead = $false
    }
    if (-not $schemaRead) {
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_INVALID' -Case 'SchemaDamaged' -ArgumentList $path, $script:MiraSnapshotSchemaPath @errorParameters))
    }
    if (-not $valid) {
        # The message can quote the file, and New-MiraErrorRecord shows it as it is.
        [string] $reason = ConvertTo-MiraVisibleText -Text $schemaErrors[0].Exception.GetBaseException().Message
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_INVALID' -ArgumentList $path, $reason @errorParameters))
    }

    [pscustomobject] $parsed = ConvertFrom-Json -InputObject $text -DateKind String
    if ($parsed.ScanId -cne $ScanId) {
        [string] $reason = Get-MiraString -Key 'SNAPSHOT_INVALID' -Case 'IdMismatch' -ArgumentList $parsed.ScanId
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_INVALID' -ArgumentList $path, $reason @errorParameters))
    }
    ConvertFrom-MiraSnapshot -InputObject $parsed
}

function Get-MiraJsonSchemaVersion {
    <#
    .SYNOPSIS
        Returns the SchemaVersion of the JSON text of a snapshot, or $null when it has none.

    .DESCRIPTION
        Reads it with JsonDocument, which takes a fraction of the time that building the objects takes
        (PoC 5). Text that is not JSON, and a version that is missing or not a whole number of 0 or
        higher, give $null: the check against the schema then says what is wrong.

    .PARAMETER Json
        The text of the snapshot file.

    .EXAMPLE
        Get-MiraJsonSchemaVersion -Json '{ "SchemaVersion": 1 }'

        Returns 1.

    .EXAMPLE
        $null -eq (Get-MiraJsonSchemaVersion -Json 'no JSON')

        Returns $true.

    .OUTPUTS
        System.Int64
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Json
    )

    try {
        [System.Text.Json.JsonDocument] $document = [System.Text.Json.JsonDocument]::Parse($Json, [System.Text.Json.JsonDocumentOptions]::new())
        try {
            Get-MiraJsonHeaderValue -Root $document.RootElement -Name 'SchemaVersion' -Kind Count
        } finally {
            $document.Dispose()
        }
    } catch [System.Text.Json.JsonException], [System.FormatException] {
        Write-Verbose -Message "The snapshot has no usable SchemaVersion: $(ConvertTo-MiraVisibleText -Text $_.Exception.GetBaseException().Message)"
        $null
    }
}

function Get-MiraJsonHeaderValue {
    <#
    .SYNOPSIS
        Returns one value of the header of a snapshot file, after a check of its type.

    .DESCRIPTION
        Get-MiraJsonScanSummary does not check a file against the schema, because that takes seconds
        for a large scan. This function checks the values that it uses. A value that is missing or not
        valid throws a FormatException that names it.

        A list is returned as one object, also with one item or none.

    .PARAMETER Root
        The root of the file.

    .PARAMETER Name
        The name of the value. A dot goes into an object, as in Summary.DevicesFound.

    .PARAMETER Kind
        Text, TextList (a list with only texts) or Count (a whole number, 0 or higher).

    .EXAMPLE
        [string] $startedAt = Get-MiraJsonHeaderValue -Root $document.RootElement -Name 'StartedAt' -Kind Text

        Returns the start of the scan.

    .EXAMPLE
        [string[]] $subnets = Get-MiraJsonHeaderValue -Root $document.RootElement -Name 'Parameters.Subnets' -Kind TextList

        Returns the subnets of the scan.

    .OUTPUTS
        System.String, System.String[] or System.Int64
    #>
    [CmdletBinding()]
    [OutputType([string], [string[]], [long])]
    param(
        [Parameter(Mandatory)]
        [System.Text.Json.JsonElement] $Root,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Name,

        [Parameter(Mandatory)]
        [ValidateSet('Text', 'TextList', 'Count', IgnoreCase = $false)]
        [string] $Kind
    )

    [System.Text.Json.JsonElement] $element = $Root
    [bool] $usable = $true
    foreach ($part in $Name.Split('.')) {
        $child = [System.Text.Json.JsonElement]::new()
        # TryGetProperty throws for anything but an object.
        if ($element.ValueKind -ne [System.Text.Json.JsonValueKind]::Object -or -not $element.TryGetProperty($part, [ref]$child)) {
            $usable = $false
            break
        }
        $element = $child
    }

    if ($usable -and $Kind -ceq 'Text' -and $element.ValueKind -eq [System.Text.Json.JsonValueKind]::String) {
        return $element.GetString()
    }
    [long] $number = 0
    # TryGetInt64 answers $false for a fraction, and throws for anything but a number.
    if ($usable -and $Kind -ceq 'Count' -and $element.ValueKind -eq [System.Text.Json.JsonValueKind]::Number -and $element.TryGetInt64([ref]$number) -and $number -ge 0) {
        return $number
    }
    if ($usable -and $Kind -ceq 'TextList' -and $element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        [System.Text.Json.JsonElement[]] $items = @($element.EnumerateArray())
        if (@($items | Where-Object -FilterScript { $_.ValueKind -ne [System.Text.Json.JsonValueKind]::String }).Count -eq 0) {
            [string[]] $texts = @(foreach ($item in $items) { $item.GetString() })
            # The comma keeps a list with one item a list.
            return , $texts
        }
    }
    throw [System.FormatException]::new((Get-MiraString -Key 'SNAPSHOT_INVALID' -Case 'HeaderField' -ArgumentList $Name))
}

function ConvertFrom-MiraJsonHeader {
    <#
    .SYNOPSIS
        Reads the header of one snapshot file and returns the summary of the scan.

    .DESCRIPTION
        Reads the header fields, Parameters and Summary with JsonDocument, without the schema and
        without building the devices: 35 ms against 4.2 s for a file of 5 000 devices (PoC 5). It does
        not look at the devices, and accepts every SchemaVersion, so the scan history also shows scans
        of a newer MIRA.

        Any problem with the file throws. Get-MiraJsonScanSummary decides what that means.

    .PARAMETER Path
        The full path of the file.

    .PARAMETER ScanId
        The scan id in the name of the file. The file must hold the same id.

    .EXAMPLE
        ConvertFrom-MiraJsonHeader -Path $path -ScanId '20261124T101500Z-1a2b3c4d'

        Returns the Mira.ScanSummary of one scan.

    .EXAMPLE
        (ConvertFrom-MiraJsonHeader -Path $path -ScanId $scanId).DevicesFound

        Returns the number of devices without loading them.

    .OUTPUTS
        Mira.ScanSummary
    #>
    [CmdletBinding()]
    [OutputType('Mira.ScanSummary')]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $Path,

        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId
    )

    [System.IO.FileStream] $stream = [System.IO.File]::OpenRead($Path)
    try {
        [System.Text.Json.JsonDocument] $document = [System.Text.Json.JsonDocument]::Parse($stream, [System.Text.Json.JsonDocumentOptions]::new())
        try {
            [hashtable] $source = @{ Root = $document.RootElement }
            # Not in the summary, but without them the file is no snapshot.
            $null = Get-MiraJsonHeaderValue @source -Name 'SchemaVersion' -Kind Count
            $null = Get-MiraJsonHeaderValue @source -Name 'MiraVersion' -Kind Text
            [string] $headerId = Get-MiraJsonHeaderValue @source -Name 'ScanId' -Kind Text
            if ($headerId -cne $ScanId) {
                throw [System.FormatException]::new((Get-MiraString -Key 'SNAPSHOT_INVALID' -Case 'IdMismatch' -ArgumentList $headerId))
            }
            [hashtable] $lists = @{}
            foreach ($name in @('Parameters.Subnets', 'Parameters.Exclude')) {
                $lists[$name] = Get-MiraJsonHeaderValue @source -Name $name -Kind TextList
                # Commands show these texts, so nothing but a subnet or an address may be in them.
                foreach ($text in $lists[$name]) {
                    if ($null -eq (ConvertFrom-MiraSubnet -Value $text)) {
                        throw [System.FormatException]::new((Get-MiraString -Key 'SNAPSHOT_INVALID' -Case 'HeaderField' -ArgumentList $name))
                    }
                }
            }
            [hashtable] $scan = @{
                ScanId             = $ScanId
                StartedAt          = Get-MiraJsonHeaderValue @source -Name 'StartedAt' -Kind Text
                FinishedAt         = Get-MiraJsonHeaderValue @source -Name 'FinishedAt' -Kind Text
                Subnet             = $lists['Parameters.Subnets']
                Exclude            = $lists['Parameters.Exclude']
                AddressesInScope   = Get-MiraJsonHeaderValue @source -Name 'Summary.AddressesInScope' -Kind Count
                DevicesFound       = Get-MiraJsonHeaderValue @source -Name 'Summary.DevicesFound' -Kind Count
                UnmanagedNeighbors = Get-MiraJsonHeaderValue @source -Name 'Summary.UnmanagedNeighbors' -Kind Count
                SnmpDevices        = Get-MiraJsonHeaderValue @source -Name 'Summary.SnmpDevices' -Kind Count
                WarningCount       = Get-MiraJsonHeaderValue @source -Name 'Summary.WarningCount' -Kind Count
                ErrorCount         = Get-MiraJsonHeaderValue @source -Name 'Summary.ErrorCount' -Kind Count
                TopologyMode       = Get-MiraJsonHeaderValue @source -Name 'Summary.TopologyMode' -Kind Text
                SnapshotPath       = $Path
            }
        } finally {
            $document.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
    New-MiraScanSummary @scan
}

function Get-MiraJsonScanSummary {
    <#
    .SYNOPSIS
        Lists the stored scans, newest first.

    .DESCRIPTION
        Returns a Mira.ScanSummary for every file scans/<ScanId>.json in the data root. The id comes
        from the name of the file, and only a name with a valid scan id counts (plan section 5.7).
        Other files, such as the temp file of a scan that is being saved, are ignored.

        A file that cannot be read, or whose header is not valid or holds another scan id than its
        name, is skipped with a SNAPSHOT_INVALID warning. One bad file never stops the list.

        The devices are not checked, and a snapshot of a newer MIRA is listed too:
        Read-MiraJsonSnapshot can still refuse a scan that is in the list.

        Added, Removed, Changed and the paths of the report, the CSV file and the log are $null.

    .EXAMPLE
        Get-MiraJsonScanSummary | Select-Object -First 1

        Returns the latest scan, and reads no other file.

    .EXAMPLE
        & (Get-MiraStorage -Name $config.Storage.Backend).List

        Lists the scans with the backend of the configuration.

    .OUTPUTS
        Mira.ScanSummary
    #>
    [CmdletBinding()]
    [OutputType('Mira.ScanSummary')]
    param()

    try {
        [string] $folder = [System.IO.Path]::GetFullPath((Join-Path -Path (Get-MiraDataRoot) -ChildPath 'scans' -ErrorAction Stop))
        [string[]] $files = @(if ([System.IO.Directory]::Exists($folder)) { [System.IO.Directory]::GetFiles($folder) })
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    [string[]] $scanIds = @(
        foreach ($file in $files) {
            [string] $name = [System.IO.Path]::GetFileName($file)
            if (-not $name.EndsWith('.json', [System.StringComparison]::Ordinal)) {
                continue
            }
            [string] $id = $name.Substring(0, $name.Length - '.json'.Length)
            try {
                $null = Assert-MiraScanId -Value $id
                $id
            } catch [System.ArgumentException] {
                Write-Verbose -Message "Ignored '$(ConvertTo-MiraVisibleText -Text $file)': its name is not a scan id."
            }
        }
    )
    # Scan ids sort by time.
    [array]::Sort($scanIds, [System.StringComparer]::Ordinal)
    [array]::Reverse($scanIds)
    foreach ($scanId in $scanIds) {
        [string] $path = [System.IO.Path]::Join($folder, "$scanId.json")
        try {
            [pscustomobject] $summary = ConvertFrom-MiraJsonHeader -Path $path -ScanId $scanId
        } catch {
            # Every type: whatever is wrong with one file, the others are listed.
            [hashtable] $logParameters = @{
                ArgumentList = @($path, $_.Exception.GetBaseException().Message)
                Target       = $path
            }
            Write-MiraLog -EventCode 'SNAPSHOT_INVALID' -Case 'Skipped' @logParameters
            continue
        }
        $summary
    }
}

function Remove-MiraJsonSnapshot {
    <#
    .SYNOPSIS
        Removes the snapshot file of one scan.

    .DESCRIPTION
        Removes scans/<ScanId>.json from the data root, and nothing else: the report and the log of
        the scan stay. When the file is a link, only the link is removed.

        The function never removes a file outside the data root. When scans/ itself is a symbolic
        link, or on Linux and macOS belongs to another user, it fails with STORAGE_FOLDER_UNSAFE and
        removes nothing, as Remove-MiraExpiredLog does for logs/.

        It fails with SNAPSHOT_NOT_FOUND when the scan has no file, and returns nothing.

    .PARAMETER ScanId
        The id of the scan.

    .EXAMPLE
        Remove-MiraJsonSnapshot -ScanId '20261124T101500Z-1a2b3c4d'

        Removes the snapshot of one scan.

    .EXAMPLE
        & (Get-MiraStorage -Name $config.Storage.Backend).Remove -ScanId $scan.ScanId -Confirm:$false

        Removes a snapshot with the backend of the configuration, without asking.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId
    )

    try {
        [string] $path = Get-MiraJsonSnapshotPath -ScanId $ScanId
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    [string] $folder = [System.IO.Path]::GetDirectoryName($path)
    # File.Delete says nothing about a file that does not exist.
    if (-not [System.IO.File]::Exists($path)) {
        [hashtable] $notFoundParameters = @{
            ArgumentList = @($ScanId, $folder)
            Category     = 'ObjectNotFound'
            TargetObject = $ScanId
        }
        $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'SNAPSHOT_NOT_FOUND' @notFoundParameters))
    }
    # The catch stops the function, so it never removes a file in a folder that was refused.
    try {
        Assert-MiraJsonSnapshotFolder -Path $folder
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if (-not $PSCmdlet.ShouldProcess($path, (Get-MiraString -Key 'TEXT_ACTION_REMOVE_SNAPSHOT'))) {
        return
    }
    try {
        [System.IO.File]::Delete($path)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
}
