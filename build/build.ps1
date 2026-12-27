#Requires -Version 7.6
<#
.SYNOPSIS
    Builds, checks and tests the MIRA module.
.DESCRIPTION
    Plain PowerShell build script (plan section 8.1). It runs the given tasks in the order given:

    Bootstrap  Installs the pinned Pester and PSScriptAnalyzer from the PowerShell Gallery if missing.
    Fetch      Downloads the shipped components into .cache/, verifies their SHA-256 hash against
               build/dependencies.psd1 and extracts the needed files and their license texts. Every
               TargetPath must lie under src/<module>/.
    Build      Creates out/<module>/ with one merged root module, the manifest, data, help, lib/ and
               the fetched report files. Checks that FunctionsToExport matches the files in Public/,
               and that every fetched file still matches the hash-checked package in the cache and
               sits in a folder with no file that build/dependencies.psd1 does not name.
    Analyze    Runs PSScriptAnalyzer with build/PSScriptAnalyzerSettings.psd1 on src, build, lab, poc
               and tests. Fails on any Error or Warning. PSUseCorrectCasing runs in its own pass first,
               to avoid a race in PSScriptAnalyzer.
    UnitTest   Runs Pester on tests/Unit, tests/Contract, tests/Build and tests/Lab, and writes NUnit
               XML and Cobertura line coverage of src/<module> to out/test-results. Fails on a failed
               test, a failed container, fewer tests than the unit line of tests/expected-test-count.txt,
               or line coverage below 80 % on the core folders of plan section 7.5. Prints the
               whole-module coverage.
    IntegrationTest
               Runs Pester on tests/Integration against the running lab, and writes NUnit XML to
               out/test-results. Needs ./lab/Start-MiraLab.ps1 -Topology small first, on Linux. Fails on
               a failed test, a failed container, or fewer tests than the integration line of
               tests/expected-test-count.txt. Some tests restart the lab, with other topologies too.
               Afterwards the topology that ran before runs again.

    Fetch and Bootstrap are the only tasks that use the network. IntegrationTest sends packets only to
    the lab range 198.18.0.0/15, which exists only on this machine.
.PARAMETER Task
    One or more tasks, run in the order given.
.PARAMETER DependencyFile
    The file with pinned versions and hashes. Defaults to build/dependencies.psd1.
.PARAMETER CachePath
    The download cache for Fetch. Defaults to .cache/ in the repository root.
.PARAMETER Offline
    Fetch uses only files already in the cache and fails when one is missing.
.EXAMPLE
    ./build/build.ps1 -Task Bootstrap, Fetch

    Installs the pinned development modules and fetches the shipped components. Run once per machine.
.EXAMPLE
    ./build/build.ps1 -Task Build, Analyze, UnitTest

    Builds out/Mira, runs the analyzer and the unit, contract and build tests. The coverage report
    is out/test-results/coverage.xml.
.EXAMPLE
    ./lab/Start-MiraLab.ps1 -Topology small
    ./build/build.ps1 -Task IntegrationTest

    Starts the simulated lab and runs the integration tests against it.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Bootstrap', 'Fetch', 'Build', 'Analyze', 'UnitTest', 'IntegrationTest')]
    [string[]] $Task,

    [ValidateNotNullOrEmpty()]
    [string] $DependencyFile = (Join-Path -Path $PSScriptRoot -ChildPath 'dependencies.psd1'),

    [ValidateNotNullOrEmpty()]
    [string] $CachePath = (Join-Path -Path $PSScriptRoot -ChildPath '../.cache'),

    [switch] $Offline
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (-not $PSBoundParameters.ContainsKey('InformationAction')) {
    $InformationPreference = 'Continue'
}

[string] $script:RepositoryRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '..'))
[string] $script:DependencyPath = [System.IO.Path]::GetFullPath($DependencyFile)
[string] $script:CacheFolder = [System.IO.Path]::GetFullPath($CachePath)
[string[]] $script:ComponentKeys = @('Package', 'Version', 'Url', 'Sha256', 'Extract', 'License', 'TargetPath')
# Plan section 7.5: the line coverage target and the core folders it applies to, under src/<module>.
# Worker script blocks live in Private/Workers, outside the gate: they run in other runspaces,
# which the coverage tracer does not see (PoC 6).
[int] $script:CoverageTarget = 80
[string[]] $script:CoverageFolders = @('Private/Scope', 'Private/Identity', 'Private/Diff', 'Private/Topology', 'Private/Snmp', 'Private/Arp', 'Providers')

function Get-MiraBuildDependency {
    # Reads the dependency file once.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    if (-not (Test-Path -LiteralPath $script:DependencyPath -PathType Leaf)) {
        throw "Dependency file not found: $script:DependencyPath"
    }
    Import-PowerShellDataFile -LiteralPath $script:DependencyPath
}

function Get-MiraBuildComponent {
    # Returns the shipped components (entries with a Url), sorted by name, after checking their keys.
    # Every path that comes from the dependency file stays inside src/<module>/ or the cache.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([hashtable] $Dependency)

    [string] $fileName = [System.IO.Path]::GetFileName($script:DependencyPath)
    [string] $moduleRoot = [System.IO.Path]::GetFullPath("src/$(Get-MiraBuildModuleName)", $script:RepositoryRoot) + [System.IO.Path]::DirectorySeparatorChar
    $names = [string[]]@($Dependency.Keys | Where-Object -FilterScript { $Dependency[$_] -is [hashtable] -and $Dependency[$_].ContainsKey('Url') })
    [array]::Sort($names, [System.StringComparer]::Ordinal)
    foreach ($name in $names) {
        [hashtable] $entry = $Dependency[$name]
        foreach ($key in $script:ComponentKeys) {
            if (-not $entry.ContainsKey($key) -or [string]::IsNullOrWhiteSpace([string]$entry[$key])) {
                throw "${fileName}: entry '$name' has no value for $key."
            }
        }
        if ([string]$entry.Sha256 -notmatch '^[0-9a-fA-F]{64}$') {
            throw "${fileName}: entry '$name' has Sha256 '$($entry.Sha256)'. Expected 64 hexadecimal characters (a SHA-256 hash)."
        }
        if ([string]$entry.Package -notmatch '^[A-Za-z0-9._-]+$') {
            throw "${fileName}: entry '$name' has Package '$($entry.Package)'. Use only letters, digits, '.', '_' and '-'."
        }
        [string] $url = [string]$entry.Url -f $entry.Version
        if (-not $url.StartsWith('https://', [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "${fileName}: entry '$name' has Url '$url'. Only https:// downloads are allowed."
        }
        [string] $urlFileName = [System.IO.Path]::GetFileName(([uri]$url).AbsolutePath)
        if ($urlFileName -notmatch '^[A-Za-z0-9._-]+$' -or $urlFileName -in @('.', '..')) {
            throw "${fileName}: entry '$name' has Url '$url', which does not end in a file name."
        }
        [string] $targetPath = [System.IO.Path]::GetFullPath([string]$entry.TargetPath, $script:RepositoryRoot)
        if (-not $targetPath.StartsWith($moduleRoot, [System.StringComparison]::Ordinal)) {
            throw "${fileName}: entry '$name' has TargetPath '$($entry.TargetPath)'. It must be a file under $(Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $moduleRoot)/."
        }

        # Archive entry name -> destination: the file to extract, then its license texts next to it.
        $entries = [ordered]@{}
        $entries[[string]$entry.Extract] = $targetPath
        [string[]] $licenseFiles = if ($entry.ContainsKey('LicenseFiles')) { @($entry.LicenseFiles) } else { @() }
        foreach ($license in $licenseFiles) {
            $entries[[string]$license] = Join-Path -Path ([System.IO.Path]::GetDirectoryName($targetPath)) -ChildPath "$($entry.Package).$([System.IO.Path]::GetFileName([string]$license))"
        }
        [pscustomobject]@{
            Name       = $name
            Package    = [string]$entry.Package
            Version    = [string]$entry.Version
            Url        = $url
            FileName   = $urlFileName
            Sha256     = ([string]$entry.Sha256).ToLowerInvariant()
            TargetPath = $targetPath
            Entries    = $entries
        }
    }
}

function Get-MiraBuildFileHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([string] $Path)

    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-MiraBuildMismatchMessage {
    # The message for a package whose SHA-256 does not match the dependency file.
    [CmdletBinding()]
    [OutputType([string])]
    param([pscustomobject] $Component, [string] $Actual, [string] $Remedy)

    "Fetch: SHA-256 mismatch for $($Component.Package) $($Component.Version) ($($Component.FileName)). " +
    "Expected $($Component.Sha256) from $([System.IO.Path]::GetFileName($script:DependencyPath)), got $Actual. $Remedy " +
    'Change the hash only after checking the package against the publisher''s own metadata (plan section 8.1).'
}

function Get-MiraBuildCachedArchive {
    # Returns the path of the cached package after checking its hash, or $null when it is not cached.
    [CmdletBinding()]
    [OutputType([string])]
    param([pscustomobject] $Component)

    [string] $cached = Join-Path -Path $script:CacheFolder -ChildPath $Component.FileName
    if (-not (Test-Path -LiteralPath $cached -PathType Leaf)) { return $null }
    [string] $actual = Get-MiraBuildFileHash -Path $cached
    if ($actual -ne $Component.Sha256) {
        throw (Get-MiraBuildMismatchMessage -Component $Component -Actual $actual -Remedy "The cached file $cached does not match: delete it to download it again.")
    }
    $cached
}

function Get-MiraBuildModuleName {
    # The module folder under src/: Mira, or PSMira if it was renamed in P0.1.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    [string] $source = Join-Path -Path $script:RepositoryRoot -ChildPath 'src'
    [System.IO.DirectoryInfo[]] $found = @(Get-ChildItem -LiteralPath $source -Directory | Where-Object -FilterScript {
            Test-Path -LiteralPath (Join-Path -Path $_.FullName -ChildPath "$($_.Name).psd1") -PathType Leaf
        })
    if ($found.Count -ne 1) {
        throw "Expected exactly one module folder with a manifest under $source, found $($found.Count)."
    }
    $found[0].Name
}

function Import-MiraBuildDevModule {
    # Imports the exact development module version pinned in the dependency file.
    [CmdletBinding()]
    param([string] $Name)

    $version = [string](Get-MiraBuildDependency).DevModules[$Name]
    if (-not (Get-Module -ListAvailable -Name $Name | Where-Object -FilterScript { $_.Version -eq [version]$version })) {
        throw "$Name $version is not installed. Run ./build/build.ps1 -Task Bootstrap first."
    }
    Import-Module -Name $Name -RequiredVersion $version -Force -ErrorAction Stop
}

function Get-MiraBuildRelativePath {
    # Path relative to Root with forward slashes, for comments, messages and sorting.
    [CmdletBinding()]
    [OutputType([string])]
    param([string] $Root, [string] $Path)

    [System.IO.Path]::GetRelativePath($Root, $Path).Replace('\', '/')
}

function Expand-MiraBuildArchive {
    # Extracts the given entries (entry name -> destination path) from a .nupkg/.zip or .tgz file.
    # Writes temporary files first, so a missing entry leaves no destination half written.
    [CmdletBinding()]
    param([string] $Path, [System.Collections.Specialized.OrderedDictionary] $Entry, [string] $Label)

    [hashtable] $temporary = @{}
    foreach ($name in $Entry.Keys) {
        $null = New-Item -ItemType Directory -Path ([System.IO.Path]::GetDirectoryName($Entry[$name])) -Force
        $temporary[$name] = "$($Entry[$name]).partial"
    }
    try {
        if ($Path.EndsWith('.tgz') -or $Path.EndsWith('.tar.gz')) {
            Add-Type -AssemblyName System.Formats.Tar
            [System.IO.FileStream] $file = [System.IO.File]::OpenRead($Path)
            $gzip = [System.IO.Compression.GZipStream]::new($file, [System.IO.Compression.CompressionMode]::Decompress)
            $reader = [System.Formats.Tar.TarReader]::new($gzip)
            try {
                while ($null -ne ([System.Formats.Tar.TarEntry] $tarEntry = $reader.GetNextEntry())) {
                    if ($Entry.Contains($tarEntry.Name) -and $tarEntry.EntryType -in @('RegularFile', 'V7RegularFile')) {
                        $tarEntry.ExtractToFile($temporary[$tarEntry.Name], $true)
                    }
                }
            } finally {
                $reader.Dispose()
                $gzip.Dispose()
                $file.Dispose()
            }
        } else {
            Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.ZipFile
            [System.IO.Compression.ZipArchive] $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
            try {
                foreach ($name in $Entry.Keys) {
                    [System.IO.Compression.ZipArchiveEntry] $zipEntry = $zip.GetEntry($name)
                    if ($null -ne $zipEntry) {
                        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($zipEntry, $temporary[$name], $true)
                    }
                }
            } finally {
                $zip.Dispose()
            }
        }
        [string[]] $missing = @($Entry.Keys | Where-Object -FilterScript { -not (Test-Path -LiteralPath $temporary[$_] -PathType Leaf) })
        if ($missing.Count -gt 0) {
            throw "$Label has no entry $(($missing | ForEach-Object -Process { "'$_'" }) -join ', '). Check Extract and LicenseFiles in $([System.IO.Path]::GetFileName($script:DependencyPath))."
        }
        foreach ($name in $Entry.Keys) {
            Move-Item -LiteralPath $temporary[$name] -Destination $Entry[$name] -Force
        }
    } finally {
        foreach ($leftover in $temporary.Values) {
            if (Test-Path -LiteralPath $leftover) { Remove-Item -LiteralPath $leftover -Force }
        }
    }
}

function Invoke-MiraBuildBootstrap {
    [CmdletBinding()]
    param()

    [hashtable] $modules = (Get-MiraBuildDependency).DevModules
    foreach ($name in @($modules.Keys | Sort-Object)) {
        $version = [string]$modules[$name]
        if (Get-Module -ListAvailable -Name $name | Where-Object -FilterScript { $_.Version -eq [version]$version }) {
            Write-Information -MessageData "$name $version is already installed."
            continue
        }
        Write-Information -MessageData "Installing $name $version from the PowerShell Gallery."
        [hashtable] $installParameters = @{
            Name            = $name
            Version         = "[$version]"
            Repository      = 'PSGallery'
            TrustRepository = $true
            Scope           = 'CurrentUser'
            ErrorAction     = 'Stop'
        }
        Install-PSResource @installParameters
    }
}

function Invoke-MiraBuildFetch {
    [CmdletBinding()]
    param()

    [pscustomobject[]] $components = @(Get-MiraBuildComponent -Dependency (Get-MiraBuildDependency))
    foreach ($component in $components) {
        [string] $label = "$($component.FileName) for $($component.Package) $($component.Version)"
        [string] $cached = Get-MiraBuildCachedArchive -Component $component
        if ($cached) {
            Write-Information -MessageData "Using cached $label (SHA-256 verified)."
        } else {
            if ($Offline) {
                throw "Fetch: $label is not in the cache ($script:CacheFolder) and -Offline is set."
            }
            $null = New-Item -ItemType Directory -Path $script:CacheFolder -Force
            $cached = Join-Path -Path $script:CacheFolder -ChildPath $component.FileName
            [string] $partial = "$cached.partial"
            Write-Information -MessageData "Downloading $label from $($component.Url)."
            try {
                Invoke-WebRequest -Uri $component.Url -OutFile $partial -MaximumRedirection 5 -ErrorAction Stop
                [string] $actual = Get-MiraBuildFileHash -Path $partial
                if ($actual -ne $component.Sha256) {
                    throw (Get-MiraBuildMismatchMessage -Component $component -Actual $actual -Remedy 'The download was deleted.')
                }
                Move-Item -LiteralPath $partial -Destination $cached -Force
            } finally {
                if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
            }
            Write-Information -MessageData "Downloaded $label (SHA-256 verified)."
        }

        Expand-MiraBuildArchive -Path $cached -Entry $component.Entries -Label "Fetch: $label"
        foreach ($destination in $component.Entries.Values) {
            Write-Information -MessageData "  -> $(Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $destination)"
        }
    }
}

function Test-MiraBuildFetchedFile {
    # Fails unless every fetched file matches its entry in the hash-checked cached package, and the
    # folders of the fetched files hold nothing else (plan section 6: SHA-256 check at build).
    [CmdletBinding()]
    param([pscustomobject[]] $Component)

    $allowed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $folders = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    [string] $scratch = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "mira-build-$([guid]::NewGuid().ToString('n'))"
    try {
        foreach ($item in $Component) {
            [string] $label = "$($item.FileName) for $($item.Package) $($item.Version)"
            [string] $cached = Get-MiraBuildCachedArchive -Component $item
            if (-not $cached) {
                throw "Build: $label is not in the cache ($script:CacheFolder), so the fetched files cannot be checked. Run ./build/build.ps1 -Task Fetch first."
            }
            # Extract the same entries again into a scratch folder and compare them with the fetched files.
            $fresh = [ordered]@{}
            [int] $index = 0
            foreach ($name in $item.Entries.Keys) {
                $fresh[$name] = Join-Path -Path $scratch -ChildPath "$($item.Name)/$index"
                $index++
            }
            Expand-MiraBuildArchive -Path $cached -Entry $fresh -Label "Build: $label"
            foreach ($name in $item.Entries.Keys) {
                [string] $fetched = $item.Entries[$name]
                $null = $allowed.Add($fetched)
                $null = $folders.Add([System.IO.Path]::GetDirectoryName($fetched))
                if ((Get-MiraBuildFileHash -Path $fetched) -ne (Get-MiraBuildFileHash -Path $fresh[$name])) {
                    throw "Build: $(Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $fetched) does not match '$name' in $($item.FileName). Run ./build/build.ps1 -Task Fetch to extract it again."
                }
            }
        }
    } finally {
        if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
    }
    [string] $dependencyName = [System.IO.Path]::GetFileName($script:DependencyPath)
    foreach ($folder in $folders) {
        foreach ($file in @(Get-ChildItem -LiteralPath $folder -Recurse -File -Force | Where-Object -FilterScript { $_.Name -ne '.gitkeep' })) {
            if (-not $allowed.Contains($file.FullName)) {
                throw "Build: $(Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $file.FullName) is not named in $dependencyName, so it would ship unchecked. Delete it."
            }
        }
    }
}

function Copy-MiraBuildTree {
    # Copies a folder recursively, without the .gitkeep placeholders.
    [CmdletBinding()]
    param([string] $Source, [string] $Destination)

    if (-not (Test-Path -LiteralPath $Source -PathType Container)) { return }
    foreach ($file in @(Get-ChildItem -LiteralPath $Source -Recurse -File -Force | Where-Object -FilterScript { $_.Name -ne '.gitkeep' })) {
        [string] $target = Join-Path -Path $Destination -ChildPath ([System.IO.Path]::GetRelativePath($Source, $file.FullName))
        $null = New-Item -ItemType Directory -Path ([System.IO.Path]::GetDirectoryName($target)) -Force
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    }
}

function Invoke-MiraBuildBuild {
    [CmdletBinding()]
    param()

    [string] $moduleName = Get-MiraBuildModuleName
    [string] $source = Join-Path -Path $script:RepositoryRoot -ChildPath "src/$moduleName"
    [string] $output = Join-Path -Path $script:RepositoryRoot -ChildPath "out/$moduleName"
    [string] $manifestPath = Join-Path -Path $source -ChildPath "$moduleName.psd1"
    [hashtable] $manifest = Import-PowerShellDataFile -LiteralPath $manifestPath

    # Fetched components and required assemblies must be present and unchanged before anything is written.
    [pscustomobject[]] $components = @(Get-MiraBuildComponent -Dependency (Get-MiraBuildDependency))
    foreach ($component in $components) {
        foreach ($fetched in $component.Entries.Values) {
            if (-not (Test-Path -LiteralPath $fetched -PathType Leaf)) {
                throw "Build: $($component.Package) file $(Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $fetched) is missing. Run ./build/build.ps1 -Task Fetch first."
            }
        }
    }
    if ($components.Count -gt 0) { Test-MiraBuildFetchedFile -Component $components }
    [string[]] $assemblies = if ($manifest.ContainsKey('RequiredAssemblies')) { @($manifest.RequiredAssemblies) } else { @() }
    foreach ($assembly in $assemblies) {
        if (-not (Test-Path -LiteralPath (Join-Path -Path $source -ChildPath $assembly) -PathType Leaf)) {
            throw "Build: RequiredAssemblies entry '$assembly' is missing in src/$moduleName. Run ./build/build.ps1 -Task Fetch first."
        }
    }

    # FunctionsToExport must list exactly the files in Public/ (plan section 8.1).
    [string] $publicFolder = Join-Path -Path $source -ChildPath 'Public'
    $publicNames = [string[]]@(Get-ChildItem -LiteralPath $publicFolder -Filter '*.ps1' -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object -Process { $_.BaseName })
    $exportNames = [string[]]@($manifest.FunctionsToExport | Where-Object -FilterScript { $_ })
    [array]::Sort($publicNames, [System.StringComparer]::Ordinal)
    [array]::Sort($exportNames, [System.StringComparer]::Ordinal)
    if (($publicNames -join "`n") -cne ($exportNames -join "`n")) {
        [string] $onlyManifest = @($exportNames | Where-Object -FilterScript { $_ -cnotin $publicNames }) -join ', '
        [string] $onlyPublic = @($publicNames | Where-Object -FilterScript { $_ -cnotin $exportNames }) -join ', '
        throw "Build: FunctionsToExport in $moduleName.psd1 does not match the files in Public/. Only in the manifest: [$onlyManifest]. Only in Public/: [$onlyPublic]."
    }

    if (Test-Path -LiteralPath $output) {
        Remove-Item -LiteralPath $output -Recurse -Force
    }
    $null = New-Item -ItemType Directory -Path $output -Force

    # One merged root module: strict mode first, then every source file in a fixed order.
    # Initialize-MiraModule runs last, once every function is defined (plan section 8.2).
    $merged = [System.Text.StringBuilder]::new()
    $null = $merged.AppendLine('Set-StrictMode -Version 3.0')
    foreach ($folder in @('Private', 'Providers', 'Storage', 'Public')) {
        [string] $folderPath = Join-Path -Path $source -ChildPath $folder
        if (-not (Test-Path -LiteralPath $folderPath -PathType Container)) { continue }
        [pscustomobject[]] $files = @(Get-ChildItem -LiteralPath $folderPath -Filter '*.ps1' -File -Recurse | ForEach-Object -Process {
                [pscustomobject]@{ Relative = (Get-MiraBuildRelativePath -Root $source -Path $_.FullName); FullName = $_.FullName }
            })
        $relativeNames = [string[]]@($files | ForEach-Object -Process { $_.Relative })
        [array]::Sort($relativeNames, [System.StringComparer]::Ordinal)
        foreach ($relative in $relativeNames) {
            [pscustomobject] $file = $files | Where-Object -FilterScript { $_.Relative -ceq $relative }
            $null = $merged.AppendLine().AppendLine("# Source: $relative")
            $null = $merged.AppendLine([System.IO.File]::ReadAllText($file.FullName).TrimEnd())
        }
    }
    $null = $merged.AppendLine().AppendLine('Initialize-MiraModule')
    [string] $rootModule = Join-Path -Path $output -ChildPath "$moduleName.psm1"
    [System.IO.File]::WriteAllText($rootModule, $merged.ToString().Replace("`r`n", "`n"), [System.Text.UTF8Encoding]::new($false))

    Copy-Item -LiteralPath $manifestPath -Destination $output
    # The license texts travel with every copy of the shipped components (decision 2026-12-05).
    foreach ($notice in @('LICENSE', 'THIRD-PARTY-NOTICES.md')) {
        Copy-Item -LiteralPath (Join-Path -Path $script:RepositoryRoot -ChildPath $notice) -Destination $output
    }
    foreach ($folder in @('Formats', 'Data', 'en-US', 'lib')) {
        Copy-MiraBuildTree -Source (Join-Path -Path $source -ChildPath $folder) -Destination (Join-Path -Path $output -ChildPath $folder)
    }
    Write-Information -MessageData "Built $(Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $output) with $($exportNames.Count) exported functions."
}

function Invoke-MiraBuildAnalyze {
    [CmdletBinding()]
    param()

    Import-MiraBuildDevModule -Name PSScriptAnalyzer
    [string] $settingsPath = Join-Path -Path $PSScriptRoot -ChildPath 'PSScriptAnalyzerSettings.psd1'
    [hashtable] $fileSettings = Import-PowerShellDataFile -LiteralPath $settingsPath
    $targetPaths = [string[]]@(foreach ($target in @('src', 'tests', 'build', 'lab', 'poc')) {
            [string] $targetPath = Join-Path -Path $script:RepositoryRoot -ChildPath $target
            if (Test-Path -LiteralPath $targetPath -PathType Container) { $targetPath }
        })

    # Two passes (decision 2026-12-05). PSScriptAnalyzer 1.24 and 1.25 share command metadata between
    # rules that run in parallel, which is not thread-safe (PSScriptAnalyzer issues 1708 and 1351).
    # PSUseCorrectCasing then fails at random with NullReferenceException when it runs beside other
    # rules, so it runs alone first and the second pass runs every other rule. The other crash path,
    # Export-ModuleMember, is kept out of the analyzed scripts (tests/Build/Analyze.Tests.ps1).
    # Remove both workarounds once a PSScriptAnalyzer release contains its pull requests 2206 and 2304.
    [hashtable] $casingSettings = @{
        Severity     = $fileSettings.Severity
        IncludeRules = @('PSUseCorrectCasing')
        Rules        = @{ PSUseCorrectCasing = $fileSettings.Rules.PSUseCorrectCasing }
    }
    [hashtable] $otherSettings = $fileSettings.Clone()
    $otherSettings.ExcludeRules = @('PSUseCorrectCasing')
    # Build and lab scripts may write to the host; module, test and PoC code may not (plan section 8.1).
    [hashtable] $scriptSettings = $fileSettings.Clone()
    $scriptSettings.ExcludeRules = @('PSUseCorrectCasing', 'PSAvoidUsingWriteHost')

    [object[]] $passes = @(
        foreach ($targetPath in $targetPaths) { , @($targetPath, $casingSettings) }
        foreach ($targetPath in $targetPaths) {
            [string] $target = Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $targetPath
            , @($targetPath, $(if ($target -in @('build', 'lab')) { $scriptSettings } else { $otherSettings }))
        }
    )
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($pass in $passes) {
        foreach ($finding in @(Invoke-ScriptAnalyzer -Path $pass[0] -Recurse -Settings $pass[1])) {
            if ($finding) { $results.Add($finding) }
        }
    }
    foreach ($finding in $results) {
        [string] $where = Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $finding.ScriptPath
        Write-Information -MessageData "$($finding.Severity) $($finding.RuleName) ${where}:$($finding.Line) $($finding.Message)"
    }
    [object[]] $blocking = @($results | Where-Object -FilterScript { [string]$_.Severity -in @('Error', 'Warning', 'ParseError') })
    if ($blocking.Count -gt 0) {
        throw "Analyze: $($blocking.Count) findings with severity Error or Warning."
    }
    Write-Information -MessageData "Analyze: no Error or Warning ($($results.Count) Information findings)."
}

function Format-MiraBuildPercent {
    # Covered lines as a percentage with one decimal, rounded down, so a value below the target
    # never shows as the target.
    [CmdletBinding()]
    [OutputType([string])]
    param([int] $Covered, [int] $Valid)

    ([math]::Floor($Covered * 1000.0 / $Valid) / 10).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Measure-MiraBuildCoverage {
    # Plan section 7.5: reads the Cobertura report and checks the line coverage of the core folders
    # against the target. Returns the problems for UnitTest and one line of information.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $CoverageFile,
        [Parameter(Mandatory)] [string] $ModuleName
    )

    $problems = [System.Collections.Generic.List[string]]::new()
    [string] $reportName = Get-MiraBuildRelativePath -Root $script:RepositoryRoot -Path $CoverageFile
    if (-not (Test-Path -LiteralPath $CoverageFile -PathType Leaf)) {
        $problems.Add("$reportName was not written")
        return [pscustomobject]@{ Problems = $problems.ToArray(); Message = $null }
    }

    # Pester writes only a byte order mark when no script was analyzed (PoC 6). ReadAllText drops it.
    [System.Xml.XmlElement[]] $classes = @()
    if ([System.IO.File]::ReadAllText($CoverageFile).Trim().Length -gt 0) {
        # The report names a DTD file. Never resolve or load it.
        $settings = [System.Xml.XmlReaderSettings]::new()
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
        $settings.XmlResolver = $null
        [System.Xml.XmlReader] $reader = [System.Xml.XmlReader]::Create($CoverageFile, $settings)
        try {
            $document = [System.Xml.XmlDocument]::new()
            $document.Load($reader)
            $classes = @($document.SelectNodes('/coverage/packages/package/classes/class'))
        } catch [System.Xml.XmlException] {
            $problems.Add("$reportName is not a readable Cobertura report ($($_.Exception.Message))")
            return [pscustomobject]@{ Problems = $problems.ToArray(); Message = $null }
        } finally {
            $reader.Dispose()
        }
    }

    [string[]] $corePrefixes = @($script:CoverageFolders | ForEach-Object -Process { "src/$ModuleName/$_/" })
    [hashtable] $core = @{ Covered = 0; Valid = 0 }
    [hashtable] $module = @{ Covered = 0; Valid = 0 }
    foreach ($class in $classes) {
        [string] $fileName = $class.GetAttribute('filename')
        [System.Xml.XmlElement[]] $lines = @($class.SelectNodes('lines/line'))
        [int] $covered = @($lines | Where-Object -FilterScript { [int]$_.GetAttribute('hits') -gt 0 }).Count
        $module.Covered += $covered
        $module.Valid += $lines.Count
        if (@($corePrefixes | Where-Object -FilterScript { $fileName.StartsWith($_, [System.StringComparison]::Ordinal) }).Count -gt 0) {
            $core.Covered += $covered
            $core.Valid += $lines.Count
        }
    }

    [string] $moduleSource = [System.IO.Path]::Combine($script:RepositoryRoot, 'src', $ModuleName)
    [System.IO.FileInfo[]] $coreScripts = @(foreach ($folder in $script:CoverageFolders) {
            [string] $path = [System.IO.Path]::Combine($moduleSource, $folder)
            if (Test-Path -LiteralPath $path -PathType Container) {
                Get-ChildItem -LiteralPath $path -Filter '*.ps1' -File -Recurse
            }
        })

    [int] $target = $script:CoverageTarget
    if ($core.Valid -gt 0) {
        [string] $corePercent = Format-MiraBuildPercent -Covered $core.Covered -Valid $core.Valid
        [string] $coreText = "core paths $corePercent % ($($core.Covered) of $($core.Valid) lines, target $target %)"
        if ($core.Covered * 100 -lt $target * $core.Valid) {
            $problems.Add("line coverage of the core paths is $corePercent % ($($core.Covered) of $($core.Valid) lines), below the target of $target % (plan section 7.5)")
        }
    } elseif ($coreScripts.Count -gt 0) {
        [string] $coreText = 'core paths without lines'
        $problems.Add("$reportName has no lines for the $($coreScripts.Count) scripts under the core paths; check CodeCoverage.Path")
    } else {
        [string] $coreText = "core paths hold no script yet, so the $target % gate has nothing to check"
    }
    [string] $moduleText = if ($module.Valid -gt 0) {
        "whole module $(Format-MiraBuildPercent -Covered $module.Covered -Valid $module.Valid) % ($($module.Covered) of $($module.Valid) lines)"
    } else {
        'whole module without lines'
    }
    [pscustomobject]@{
        Problems = $problems.ToArray()
        Message  = "UnitTest line coverage: $coreText; $moduleText. Report: $reportName."
    }
}

function Get-MiraBuildExpectedCount {
    # The lowest number of tests that a test task must run (plan section 7.3). The file has one line per
    # task: '120 unit' and '30 integration' (decision 2026-12-27).
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] [string] $TaskName,
        [Parameter(Mandatory)] [ValidateSet('unit', 'integration')] [string] $Kind
    )

    [string] $countFile = Join-Path -Path $script:RepositoryRoot -ChildPath 'tests/expected-test-count.txt'
    [string[]] $lines = @(if (Test-Path -LiteralPath $countFile -PathType Leaf) { [System.IO.File]::ReadAllLines($countFile) })
    [string[]] $counts = @($lines | Where-Object -FilterScript { $_ -cmatch "\A\d+ $Kind\z" })
    if ($counts.Count -ne 1) {
        throw "${TaskName}: tests/expected-test-count.txt must exist and hold one line such as '120 $Kind' (plan section 7.3)."
    }
    [int]$counts[0].Split(' ')[0]
}

function Get-MiraBuildTestConfiguration {
    # The Pester configuration that the test tasks share: the folders to run, and NUnit XML in out/test-results.
    [CmdletBinding()]
    [OutputType([PesterConfiguration])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $Folder,
        [Parameter(Mandatory)] [string] $ResultFile
    )

    [string] $resultsFolder = [System.IO.Path]::Combine($script:RepositoryRoot, 'out', 'test-results')
    $null = New-Item -ItemType Directory -Path $resultsFolder -Force
    [PesterConfiguration] $configuration = New-PesterConfiguration
    $configuration.Run.Path = $Folder
    $configuration.Run.PassThru = $true
    $configuration.TestResult.Enabled = $true
    $configuration.TestResult.OutputFormat = 'NUnitXml'
    $configuration.TestResult.OutputPath = Join-Path -Path $resultsFolder -ChildPath $ResultFile
    $configuration.Output.Verbosity = 'Normal'
    $configuration
}

function Measure-MiraBuildTestResult {
    # Guards against failed and silently missing tests (plan section 7.3). Returns the problems and the
    # number of tests that ran.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        # [object], not [Pester.Run]: the build tests replace Invoke-Pester and return an object of their own.
        [Parameter(Mandatory)] [object] $Result,
        [Parameter(Mandatory)] [int] $ExpectedCount
    )

    # Skipped tests were discovered and reached, so they count. Tests in a failed container do not.
    [int] $executedCount = $Result.TotalCount - $Result.NotRunCount
    [string[]] $problems = @(
        if ($Result.Result -ne 'Passed') { "result is $($Result.Result) ($($Result.FailedCount) failed tests)" }
        if ($Result.FailedContainersCount -gt 0) { "$($Result.FailedContainersCount) test files or blocks failed to run" }
        if ($executedCount -lt $ExpectedCount) { "$executedCount tests ran, tests/expected-test-count.txt expects at least $ExpectedCount" }
    )
    [pscustomobject]@{ Problems = $problems; ExecutedCount = $executedCount }
}

function Invoke-MiraBuildUnitTest {
    [CmdletBinding()]
    param()

    Import-MiraBuildDevModule -Name Pester
    [int] $expectedCount = Get-MiraBuildExpectedCount -TaskName UnitTest -Kind unit
    $paths = [string[]]@(foreach ($folder in @('tests/Unit', 'tests/Contract', 'tests/Build', 'tests/Lab')) {
            [string] $path = Join-Path -Path $script:RepositoryRoot -ChildPath $folder
            if (Test-Path -LiteralPath $path -PathType Container) { $path }
        })
    [PesterConfiguration] $configuration = Get-MiraBuildTestConfiguration -Folder $paths -ResultFile 'unit-tests.xml'

    # A report left by an earlier run must never pass the gate.
    [string] $coverageFile = [System.IO.Path]::Combine($script:RepositoryRoot, 'out', 'test-results', 'coverage.xml')
    if (Test-Path -LiteralPath $coverageFile) {
        Remove-Item -LiteralPath $coverageFile -Force
    }
    [string] $moduleName = Get-MiraBuildModuleName
    # Plan section 7.5: line coverage of the whole source module with the Profiler tracer, so the
    # report maps to the files under src/. Unit and contract tests import the source module.
    $configuration.CodeCoverage.Enabled = $true
    $configuration.CodeCoverage.UseBreakpoints = $false
    $configuration.CodeCoverage.Path = @([System.IO.Path]::Combine($script:RepositoryRoot, 'src', $moduleName))
    $configuration.CodeCoverage.OutputFormat = 'Cobertura'
    $configuration.CodeCoverage.OutputPath = $coverageFile
    $configuration.CodeCoverage.ReportRoot = $script:RepositoryRoot

    [pscustomobject] $tests = Measure-MiraBuildTestResult -Result (Invoke-Pester -Configuration $configuration) -ExpectedCount $expectedCount
    [pscustomobject] $coverage = Measure-MiraBuildCoverage -CoverageFile $coverageFile -ModuleName $moduleName
    if ($null -ne $coverage.Message) {
        Write-Information -MessageData $coverage.Message
    }
    [string[]] $problems = @($tests.Problems) + @($coverage.Problems)
    if ($problems.Count -gt 0) {
        throw "UnitTest: $($problems -join '; ')."
    }
    Write-Information -MessageData "UnitTest: $($tests.ExecutedCount) tests ran (expected at least $expectedCount)."
}

function Invoke-MiraBuildIntegrationTest {
    [CmdletBinding()]
    param()

    if (-not (Test-Path -LiteralPath (Join-Path -Path $script:RepositoryRoot -ChildPath 'lab/out/lab.manifest.json') -PathType Leaf)) {
        throw 'IntegrationTest: lab/out/lab.manifest.json is missing, so the lab was never started. Run ./lab/Start-MiraLab.ps1 -Topology small first (Linux only).'
    }
    Import-MiraBuildDevModule -Name Pester
    [int] $expectedCount = Get-MiraBuildExpectedCount -TaskName IntegrationTest -Kind integration
    [string] $folder = [System.IO.Path]::Combine($script:RepositoryRoot, 'tests', 'Integration')
    [PesterConfiguration] $configuration = Get-MiraBuildTestConfiguration -Folder $folder -ResultFile 'integration-tests.xml'

    [pscustomobject] $tests = Measure-MiraBuildTestResult -Result (Invoke-Pester -Configuration $configuration) -ExpectedCount $expectedCount
    if ($tests.Problems.Count -gt 0) {
        throw "IntegrationTest: $($tests.Problems -join '; ')."
    }
    Write-Information -MessageData "IntegrationTest: $($tests.ExecutedCount) tests ran (expected at least $expectedCount)."
}

foreach ($name in $Task) {
    Write-Information -MessageData "==> $name"
    switch ($name) {
        'Bootstrap' { Invoke-MiraBuildBootstrap }
        'Fetch' { Invoke-MiraBuildFetch }
        'Build' { Invoke-MiraBuildBuild }
        'Analyze' { Invoke-MiraBuildAnalyze }
        'UnitTest' { Invoke-MiraBuildUnitTest }
        'IntegrationTest' { Invoke-MiraBuildIntegrationTest }
    }
}
