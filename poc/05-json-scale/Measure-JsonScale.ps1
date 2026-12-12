#Requires -Version 7.6
<#
.SYNOPSIS
    PoC 5 (task P0.8): one measurement run for one snapshot size. Writes two snapshots, or reads, validates and compares them.

.DESCRIPTION
    Invoke-JsonScalePoc.ps1 starts this script in a fresh pwsh process for every step, so each step
    pays JIT compilation and assembly loading once, as a scan or a Compare-MiraScan call does.

    Step Write builds two snapshots of -DeviceCount devices with JsonScalePoc.Common.ps1: a scan
    and the next day's scan with known changes. It sorts devices and links by Id, serializes each
    with ConvertTo-Json -Depth 12 and writes it atomically (plan 5.7) to
    <DataPath>/<DeviceCount>/scans/<ScanId>.json. It records the time of each part, the file
    sizes, the size without indentation, any depth-truncation warning and the lowest -Depth that
    serializes a snapshot without warning. The counts a correct diff must find go to expected.json.

    Step Read reads both files the way P6.2 will: text, Test-Json -SchemaFile, ConvertFrom-Json
    -DateKind String, type names restored. Then it compares them with Compare-PocSnapshot (plan 5.8)
    and checks the result against expected.json. It also checks that ConvertTo-Json gives the file
    back byte for byte, times Test-Json on a copy with one invalid device near the end, times
    ConvertFrom-Json without -DateKind, and times reading only the header and summary of each file
    through System.Text.Json.JsonDocument, as List could.

    Writes one compressed JSON line with the results to the output.

.PARAMETER Step
    Write or Read.

.PARAMETER DeviceCount
    Devices per snapshot. One in ten is a switch.

.PARAMETER DataPath
    Folder for the snapshots. A subfolder per device count is created.

.PARAMETER Seed
    Seed of the generator. The same seed gives the same snapshots.

.PARAMETER SchemaPath
    JSON schema used by Test-Json.

.EXAMPLE
    pwsh -NoProfile -File ./poc/05-json-scale/Measure-JsonScale.ps1 -Step Write -DeviceCount 1000 -DataPath ~/.cache/mira-poc05

    Writes two snapshots of 1 000 devices and prints the write timings.

.EXAMPLE
    pwsh -NoProfile -File ./poc/05-json-scale/Measure-JsonScale.ps1 -Step Read -DeviceCount 1000 -DataPath ~/.cache/mira-poc05

    Reads, validates and compares the two snapshots written by the Write step.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Write', 'Read')]
    [string] $Step,

    [Parameter(Mandatory)]
    [ValidateRange(100, 100000)]
    [int] $DeviceCount,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string] $DataPath,

    [int] $Seed = 5,

    [ValidateNotNullOrEmpty()]
    [string] $SchemaPath = (Join-Path -Path $PSScriptRoot -ChildPath 'snapshot.poc.schema.json')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path -Path $PSScriptRoot -ChildPath 'JsonScalePoc.Common.ps1')

$folder = [System.IO.Path]::GetFullPath((Join-Path -Path $DataPath -ChildPath ([string]$DeviceCount)))
$scanFolder = Join-Path -Path $folder -ChildPath 'scans'
$expectedPath = Join-Path -Path $folder -ChildPath 'expected.json'
$referenceId = '20261201T020000Z-{0:x8}' -f (0x0a5c0000 + $Seed)
$differenceId = '20261202T020000Z-{0:x8}' -f (0x0b5c0000 + $Seed)
$referencePath = Join-Path -Path $scanFolder -ChildPath "$referenceId.json"
$differencePath = Join-Path -Path $scanFolder -ChildPath "$differenceId.json"
$utf8 = [System.Text.UTF8Encoding]::new($false)
$stopwatch = [System.Diagnostics.Stopwatch]::new()

function Get-PocElapsedTime {
    [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
}

function Get-PocPeakMemoryMB {
    [math]::Round([System.Diagnostics.Process]::GetCurrentProcess().PeakWorkingSet64 / 1MB)
}

function Get-PocJsonSize {
    param([object] $InputObject, [int] $Depth = 12)
    $utf8.GetByteCount((ConvertTo-Json -InputObject $InputObject -Depth $Depth))
}

function Read-PocSnapshot {
    # Plan 5.7 read path: text, schema check, objects, type names. Returns timings and the snapshot.
    param([string] $Path)
    $stopwatch.Restart()
    $text = [System.IO.File]::ReadAllText($Path, $utf8)
    $readMs = Get-PocElapsedTime
    $stopwatch.Restart()
    $schemaErrors = $null
    $valid = Test-Json -Json $text -SchemaFile $SchemaPath -ErrorVariable schemaErrors -ErrorAction SilentlyContinue
    $validateMs = Get-PocElapsedTime
    $peakAfterValidate = Get-PocPeakMemoryMB
    if (-not $valid) { throw "Schema check failed for ${Path}: $(@($schemaErrors)[0])" }
    $stopwatch.Restart()
    $snapshot = ConvertFrom-Json -InputObject $text -DateKind String
    $parseMs = Get-PocElapsedTime
    $stopwatch.Restart()
    Restore-PocTypeName -Snapshot $snapshot
    $typeNamesMs = Get-PocElapsedTime
    @{
        PeakAfterValidateMB = $peakAfterValidate
        PeakAfterLoadMB     = Get-PocPeakMemoryMB
        Text        = $text
        Snapshot    = $snapshot
        ReadMs      = $readMs
        ValidateMs  = $validateMs
        ParseMs     = $parseMs
        TypeNamesMs = $typeNamesMs
        TotalMs     = $readMs + $validateMs + $parseMs + $typeNamesMs
    }
}

function Read-PocSnapshotHeader {
    # What List needs: the header and Summary, without building objects for devices and links.
    param([string] $Path)
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $document = [System.Text.Json.JsonDocument]::Parse($stream, [System.Text.Json.JsonDocumentOptions]::new())
        try {
            $root = $document.RootElement
            [pscustomobject]@{
                ScanId     = $root.GetProperty('ScanId').GetString()
                StartedAt  = $root.GetProperty('StartedAt').GetString()
                FinishedAt = $root.GetProperty('FinishedAt').GetString()
                Summary    = ConvertFrom-Json -InputObject $root.GetProperty('Summary').GetRawText()
            }
        } finally {
            $document.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
}

$total = [System.Diagnostics.Stopwatch]::StartNew()
if ($Step -eq 'Write') {
    $null = New-Item -ItemType Directory -Path $scanFolder -Force

    $stopwatch.Restart()
    $model = Get-PocNetworkModel -DeviceCount $DeviceCount -Seed $Seed
    $next = Get-PocDifferenceModel -Model $model
    $reference = ConvertTo-PocSnapshot -Model $model -ScanId $referenceId -StartedAt ([datetime]::new(2026, 12, 1, 2, 0, 0, [System.DateTimeKind]::Utc)) -Seed ($Seed + 100)
    $difference = ConvertTo-PocSnapshot -Model $next.Model -ScanId $differenceId -StartedAt ([datetime]::new(2026, 12, 2, 2, 0, 0, [System.DateTimeKind]::Utc)) -Seed ($Seed + 200)
    $generateMs = Get-PocElapsedTime

    $stopwatch.Restart()
    $reference.Devices = @($reference.Devices | Sort-Object -Property Id)
    $reference.Links = @($reference.Links | Sort-Object -Property Id)
    $sortMs = Get-PocElapsedTime
    $difference.Devices = @($difference.Devices | Sort-Object -Property Id)
    $difference.Links = @($difference.Links | Sort-Object -Property Id)

    $depthWarnings = $null
    $stopwatch.Restart()
    $json = ConvertTo-Json -InputObject $reference -Depth 12 -WarningVariable depthWarnings -WarningAction SilentlyContinue
    $serializeMs = Get-PocElapsedTime
    $stopwatch.Restart()
    Write-PocFileAtomic -Path $referencePath -Text $json
    $writeFileMs = Get-PocElapsedTime

    $depthWarningsNext = $null
    $stopwatch.Restart()
    $jsonNext = ConvertTo-Json -InputObject $difference -Depth 12 -WarningVariable depthWarningsNext -WarningAction SilentlyContinue
    $serializeWarmMs = Get-PocElapsedTime
    $stopwatch.Restart()
    Write-PocFileAtomic -Path $differencePath -Text $jsonNext
    $writeFileWarmMs = Get-PocElapsedTime

    $stopwatch.Restart()
    $compressed = ConvertTo-Json -InputObject $reference -Depth 12 -Compress
    $compressMs = Get-PocElapsedTime

    # For information only: plan 5.7 stores plain JSON. GZipStream is part of .NET.
    $stopwatch.Restart()
    $gzipBuffer = [System.IO.MemoryStream]::new()
    $gzip = [System.IO.Compression.GZipStream]::new($gzipBuffer, [System.IO.Compression.CompressionLevel]::Optimal, $true)
    $jsonBytes = $utf8.GetBytes($json)
    $gzip.Write($jsonBytes, 0, $jsonBytes.Length)
    $gzip.Dispose()
    $gzipMs = Get-PocElapsedTime
    $gzipBytes = $gzipBuffer.Length

    # Lowest -Depth without a truncation warning, on a snapshot with one device of each kind.
    $snmpHost = $reference.Devices | Where-Object { $_.Reachability.Snmp -and $_.Role -eq 'Host' } | Select-Object -First 1
    $plainHost = $reference.Devices | Where-Object { -not $_.Reachability.Snmp } | Select-Object -First 1
    $switchDevice = $reference.Devices | Where-Object { $_.Role -eq 'Switch' } | Select-Object -First 1
    $mini = $reference.PSObject.Copy()
    $mini.Devices = @($switchDevice, $snmpHost, $plainHost)
    $mini.Links = @($reference.Links | Select-Object -First 2)
    $minimumDepth = $null
    foreach ($depth in 1..12) {
        $probeWarnings = $null
        $null = ConvertTo-Json -InputObject $mini -Depth $depth -WarningVariable probeWarnings -WarningAction SilentlyContinue
        if (@($probeWarnings).Count -eq 0) { $minimumDepth = $depth; break }
    }

    Set-Content -LiteralPath $expectedPath -Value ($next.Expected | ConvertTo-Json)
    $result = [ordered]@{
        Step                 = 'Write'
        DeviceCount          = $DeviceCount
        Switches             = @($reference.Devices | Where-Object { $_.Role -in 'Switch', 'Router' }).Count
        SnmpHosts            = @($reference.Devices | Where-Object { $_.Role -eq 'Host' -and $_.Reachability.Snmp }).Count
        Interfaces           = [int]($reference.Devices | ForEach-Object { @($_.Interfaces).Count } | Measure-Object -Sum).Sum
        Links                = @($reference.Links).Count
        GenerateMs           = $generateMs
        SortMs               = $sortMs
        SerializeMs          = $serializeMs
        WriteFileMs          = $writeFileMs
        SaveMs               = [math]::Round($sortMs + $serializeMs + $writeFileMs, 1)
        SerializeWarmMs      = $serializeWarmMs
        WriteFileWarmMs      = $writeFileWarmMs
        SerializeCompressMs  = $compressMs
        Bytes                = [System.IO.FileInfo]::new($referencePath).Length
        BytesNext            = [System.IO.FileInfo]::new($differencePath).Length
        CompressedBytes      = $utf8.GetByteCount($compressed)
        GzipBytes            = $gzipBytes
        GzipMs               = $gzipMs
        BytesPerSwitch       = Get-PocJsonSize -InputObject $switchDevice
        BytesPerSnmpHost     = Get-PocJsonSize -InputObject $snmpHost
        BytesPerPlainHost    = Get-PocJsonSize -InputObject $plainHost
        DepthWarnings        = @($depthWarnings).Count + @($depthWarningsNext).Count
        MinimumDepth         = $minimumDepth
        FileMode             = if ($IsWindows) { $null } else { [string][System.IO.File]::GetUnixFileMode($referencePath) }
        PeakMemoryMB         = Get-PocPeakMemoryMB
        TotalMs              = [math]::Round($total.Elapsed.TotalMilliseconds, 1)
    }
} else {
    $expected = Get-Content -LiteralPath $expectedPath -Raw | ConvertFrom-Json -AsHashtable
    $baselineHeap = [System.GC]::GetTotalMemory($true)
    $first = Read-PocSnapshot -Path $referencePath
    $second = Read-PocSnapshot -Path $differencePath

    $stopwatch.Restart()
    $diff = Compare-PocSnapshot -Reference $first.Snapshot -Difference $second.Snapshot
    $diffMs = Get-PocElapsedTime
    $peakAfterDiff = Get-PocPeakMemoryMB
    $found = [ordered]@{
        Added        = @($diff.Added).Count
        Removed      = @($diff.Removed).Count
        Changed      = @($diff.Changed).Count
        LinksAdded   = @($diff.LinksAdded).Count
        LinksRemoved = @($diff.LinksRemoved).Count
    }
    $mismatch = @(foreach ($key in $found.Keys) { if ($found[$key] -ne $expected[$key]) { '{0}: found {1}, expected {2}' -f $key, $found[$key], $expected[$key] } })

    # ConvertTo-Json of what ConvertFrom-Json -DateKind String returned must give the file back.
    $roundTrip = ConvertTo-Json -InputObject $first.Snapshot -Depth 12
    $roundTripIdentical = [string]::Equals($roundTrip, $first.Text, [System.StringComparison]::Ordinal)

    # One invalid device near the end of the array: how long until Test-Json fails, and what it says.
    $last = $first.Snapshot.Devices[-1]
    $role = $last.Role
    $last.Role = 'Toaster'
    $invalidText = ConvertTo-Json -InputObject $first.Snapshot -Depth 12
    $last.Role = $role
    $invalidErrors = $null
    $stopwatch.Restart()
    $invalidValid = Test-Json -Json $invalidText -SchemaFile $SchemaPath -ErrorVariable invalidErrors -ErrorAction SilentlyContinue
    $invalidMs = Get-PocElapsedTime

    $stopwatch.Restart()
    $null = ConvertFrom-Json -InputObject $second.Text
    $parseDefaultMs = Get-PocElapsedTime

    $stopwatch.Restart()
    $header = Read-PocSnapshotHeader -Path $referencePath
    $headerMs = Get-PocElapsedTime
    $stopwatch.Restart()
    $null = Read-PocSnapshotHeader -Path $differencePath
    $headerWarmMs = Get-PocElapsedTime

    # Managed heap that stays in use with both snapshots and the diff loaded, texts released.
    $first.Text = $null
    $second.Text = $null
    $roundTrip = $null
    $invalidText = $null
    $snapshotHeap = [System.GC]::GetTotalMemory($true) - $baselineHeap

    $schemaLibrary = [System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq 'JsonSchema.Net' } | Select-Object -First 1
    $result = [ordered]@{
        Step                 = 'Read'
        DeviceCount          = $DeviceCount
        ReadFileMs           = $first.ReadMs
        ValidateMs           = $first.ValidateMs
        ParseMs              = $first.ParseMs
        TypeNamesMs          = $first.TypeNamesMs
        LoadMs               = $first.TotalMs
        ReadFileWarmMs       = $second.ReadMs
        ValidateWarmMs       = $second.ValidateMs
        ParseWarmMs          = $second.ParseMs
        TypeNamesWarmMs      = $second.TypeNamesMs
        LoadWarmMs           = $second.TotalMs
        DiffMs               = $diffMs
        CompareTotalMs       = [math]::Round($first.TotalMs + $second.TotalMs + $diffMs, 1)
        DiffAdded            = $found.Added
        DiffRemoved          = $found.Removed
        DiffChanged          = $found.Changed
        DiffLinksAdded       = $found.LinksAdded
        DiffLinksRemoved     = $found.LinksRemoved
        DiffAmbiguous        = $diff.AmbiguousMatches
        DiffMatchesExpected  = $mismatch.Count -eq 0
        DiffMismatch         = $mismatch -join '; '
        RoundTripIdentical   = $roundTripIdentical
        InvalidDetected      = -not $invalidValid
        InvalidValidateMs    = $invalidMs
        InvalidErrorCount    = @($invalidErrors).Count
        InvalidFirstError    = if (@($invalidErrors).Count -gt 0) { [string]@($invalidErrors)[0] } else { $null }
        ParseDefaultDateMs   = $parseDefaultMs
        HeaderReadMs         = $headerMs
        HeaderReadWarmMs     = $headerWarmMs
        HeaderDevicesFound   = $header.Summary.DevicesFound
        JsonSchemaNet        = if ($schemaLibrary) { $schemaLibrary.GetName().Version.ToString() } else { $null }
        PeakAfterValidateMB  = $first.PeakAfterValidateMB
        PeakAfterLoadMB      = $first.PeakAfterLoadMB
        PeakAfterSecondMB    = $second.PeakAfterLoadMB
        PeakAfterDiffMB      = $peakAfterDiff
        SnapshotsHeapMB      = [math]::Round($snapshotHeap / 1MB)
        PeakMemoryMB         = Get-PocPeakMemoryMB
        TotalMs              = [math]::Round($total.Elapsed.TotalMilliseconds, 1)
    }
}

[pscustomobject]$result | ConvertTo-Json -Compress -Depth 4
