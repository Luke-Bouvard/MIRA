Set-StrictMode -Version 3.0

# Shared helpers for every MIRA test file (plan section 7.3). Each test file imports this module in
# its BeforeAll block, so the files stay self-contained under Pester 6 discovery.
# Every function is exported. Export-ModuleMember is not used: it crashes PSScriptAnalyzer at random.

$script:RepositoryRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path

function Get-MiraTestRepositoryRoot {
    <#
    .SYNOPSIS
        Returns the absolute path of the repository root.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $script:RepositoryRoot
}

function Get-MiraTestModuleName {
    <#
    .SYNOPSIS
        Returns the module name: Mira, or PSMira when the module was renamed in P0.1.
    .DESCRIPTION
        Tests read the module name from here and never hard-code it, for example in InModuleScope.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    foreach ($name in @('Mira', 'PSMira')) {
        $manifest = Join-Path -Path $script:RepositoryRoot -ChildPath "src/$name/$name.psd1"
        if (Test-Path -LiteralPath $manifest -PathType Leaf) {
            return $name
        }
    }
    throw "No module manifest found under $(Join-Path -Path $script:RepositoryRoot -ChildPath 'src')."
}

function Import-MiraTestModule {
    <#
    .SYNOPSIS
        Imports the source module from src/ and sets $MiraModuleName in the caller's scope.
    .DESCRIPTION
        Unit and contract tests import the source module so that code coverage maps to the source
        files (plan section 7.3).
    #>
    [CmdletBinding()]
    param()

    $name = Get-MiraTestModuleName
    $manifest = Join-Path -Path $script:RepositoryRoot -ChildPath "src/$name/$name.psd1"
    Import-Module -Name $manifest -Force -Global -ErrorAction Stop
    $PSCmdlet.SessionState.PSVariable.Set('MiraModuleName', $name)
}

function Get-MiraBuiltModulePath {
    <#
    .SYNOPSIS
        Returns the folder of the built module (out/<name>), which may not exist yet.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path -Path $script:RepositoryRoot -ChildPath "out/$(Get-MiraTestModuleName)"
}

function Import-MiraBuiltModule {
    <#
    .SYNOPSIS
        Imports the built module from out/ and sets $MiraModuleName in the caller's scope.
    .DESCRIPTION
        Only the tests in tests/Build use the built module. They fail with a clear message when the
        Build task has not run.
    #>
    [CmdletBinding()]
    param()

    $name = Get-MiraTestModuleName
    $manifest = Join-Path -Path (Get-MiraBuiltModulePath) -ChildPath "$name.psd1"
    if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) {
        throw "Built module not found at $manifest. Run ./build/build.ps1 -Task Build first."
    }
    Import-Module -Name $manifest -Force -Global -ErrorAction Stop
    $PSCmdlet.SessionState.PSVariable.Set('MiraModuleName', $name)
}

function Get-MiraTestSnmpFixture {
    <#
    .SYNOPSIS
        Returns the varbinds of a file in tests/Fixtures/snmp, in the shape the SnmpWalk worker returns.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)] [string] $Name)

    $path = Join-Path -Path $script:RepositoryRoot -ChildPath "tests/Fixtures/snmp/$Name.json"
    , @(Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
}

function Get-MiraTestSnmpOid {
    <#
    .SYNOPSIS
        Returns the oids section of Data/vendors/generic.json: the table that the SNMP parsers take.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $path = Join-Path -Path $script:RepositoryRoot -ChildPath "src/$(Get-MiraTestModuleName)/Data/vendors/generic.json"
    (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable)['oids']
}

function New-MiraTestVarbind {
    <#
    .SYNOPSIS
        Builds one varbind as the SnmpWalk worker returns it. Give Text, or Hex for an OctetString.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding(DefaultParameterSetName = 'Text')]
    [OutputType([pscustomobject])]
    param(
        [string] $Oid = '1.3.6.1.2.1.1.1.0',
        [string] $Type = 'OctetString',
        [Parameter(ParameterSetName = 'Text')] [string] $Text = '',
        [Parameter(Mandatory, ParameterSetName = 'Hex')] [AllowEmptyString()] [string] $Hex
    )

    $bytes = if ($PSCmdlet.ParameterSetName -eq 'Hex') { [byte[]][System.Convert]::FromHexString($Hex) } else { [System.Text.Encoding]::UTF8.GetBytes($Text) }
    [pscustomobject]@{
        Oid  = $Oid
        Type = $Type
        Text = [System.Text.Encoding]::UTF8.GetString([byte[]]@($bytes))
        Hex  = ($Type -eq 'OctetString') ? [System.Convert]::ToHexString([byte[]]@($bytes)) : $null
    }
}

function Invoke-MiraTestSnmpParser {
    <#
    .SYNOPSIS
        Runs an SNMP parser of the module on varbinds, with the OIDs of generic.json. Parameter holds
        the other parameters of the parser.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Varbind,
        [hashtable] $Parameter = @{}
    )

    & (Get-Module -Name (Get-MiraTestModuleName)) {
        param($Command, $Parameters)
        & $Command @Parameters
    } $Name (@{ Varbind = $Varbind; Oid = (Get-MiraTestSnmpOid) } + $Parameter)
}

function New-MiraTestSnapshot {
    <#
    .SYNOPSIS
        Builds a Mira.Snapshot as a scan makes it, sorted, with one device of every kind.
    .DESCRIPTION
        A host with only an address, a router with every property, a switch with an LLDP neighbor whose
        values are partly unknown, and an unmanaged neighbor, with an LLDP link and a subnet link. The
        contact of the router holds characters that are easily damaged. The times come from the scan id.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType('Mira.Snapshot')]
    param([string] $ScanId = '20261230T101500Z-1a2b3c4d')

    & (Get-Module -Name (Get-MiraTestModuleName)) {
        param([string] $ScanId)

        $culture = [System.Globalization.CultureInfo]::InvariantCulture
        $started = [datetime]::ParseExact($ScanId.Substring(0, 15), "yyyyMMdd'T'HHmmss", $culture)
        $startedAt = $started.ToString("yyyy-MM-dd'T'HH:mm:ss.fffffff'Z'", $culture)
        $neighbor = [pscustomobject]@{
            LocalPortNum         = 49
            LocalPortIdSubtype   = 5
            LocalPortId          = 'Te1/1/1'
            LocalPortDescription = $null
            ChassisIdSubtype     = 4
            ChassisId            = '00a0c9000001'
            PortIdSubtype        = $null
            PortId               = 'Gi1/0/1'
            PortDescription      = $null
            SysName              = 'rtr-1'
            SysCapEnabled        = [string[]]@('Router')
        }
        $router = @{
            Id               = 'mac:00a0c9000001'
            Alias            = 'basemac:00a0c9000001', 'chassis:7:rack 4', 'ip:198.18.1.1', 'mac:00a0c9000001'
            Source           = 'Arp', 'Icmp', 'Snmp'
            Name             = 'rtr-1'
            PrimaryIp        = '198.18.1.1'
            IpAddress        = '198.18.1.1', '198.18.10.1'
            Subnet           = '198.18.1.0/24', '198.18.10.0/24'
            MacAddress       = '00a0c9000001'
            ChassisId        = 'rack 4'
            ChassisIdSubtype = 7
            SysObjectId      = '1.3.6.1.4.1.32473.1'
            Description      = "Example Router`r`nVersion 1.0"
            Model            = 'EX-1'
            SerialNumber     = 'SN-1'
            Location         = 'Room "4" \ rack 2'
            Contact          = "<b>noc</b> & caf$([char]0xE9) $([char]::ConvertFromUtf32(0x1F600)) $([char]0x202E)"
            UptimeSeconds    = 42949672
            Role             = 'Router'
            Capability       = 'Bridge', 'Router'
            Interface        = @(
                New-MiraInterface -IfIndex 1 -Name 'Gi1/0/1' -Description 'uplink' -Alias 'to sw-1' -Type 6 -MacAddress '00a0c9000001' -SpeedMbps 1000 -AdminStatus 'Up' -OperStatus 'Up'
                New-MiraInterface -IfIndex 2
            )
            Level            = 0
            LevelName        = 'Core'
            IcmpReachable    = $true
            SnmpReachable    = $true
            SnmpVersion      = 'V3'
            RoundTripMs      = 2
            VendorProfile    = 'generic'
            EventCode        = 'SNMP_DECODE_ERROR'
        }
        $switch = @{
            Id            = 'mac:00a0c9000002'
            Alias         = 'ip:198.18.1.2', 'mac:00a0c9000002'
            Source        = 'Snmp'
            Name          = 'sw-1'
            PrimaryIp     = '198.18.1.2'
            IpAddress     = '198.18.1.2'
            MacAddress    = '00a0c9000002'
            Role          = 'Switch'
            Capability    = 'Bridge'
            LldpNeighbor  = $neighbor
            Level         = 2
            LevelName     = 'Access'
            SnmpReachable = $true
            SnmpVersion   = 'V2c'
        }
        $devices = @(
            New-MiraDevice -Id 'ip:198.18.1.50' -Alias 'ip:198.18.1.50' -Source 'Icmp' -PrimaryIp '198.18.1.50' -IpAddress '198.18.1.50' -IcmpReachable -LastSeen $startedAt
            New-MiraDevice @router -LastSeen $startedAt
            New-MiraDevice @switch -LastSeen $startedAt
            New-MiraDevice -Id 'mac:00a0c9000099' -Alias 'mac:00a0c9000099' -Source 'Lldp' -Role 'Unmanaged' -LastSeen $startedAt
        )
        $links = @(
            New-MiraLink -Id 'link-1' -SourceId 'mac:00a0c9000001' -SourcePort 'Gi1/0/1' -TargetId 'mac:00a0c9000002' -TargetPort 'Te1/1/1' -Kind 'Lldp' -Discovered 'Lldp'
            New-MiraLink -Id 'link-2' -SourceId 'mac:00a0c9000001' -TargetId 'subnet:198.18.1.0/24' -Kind 'Subnet'
        )
        $scan = @{
            ScanId         = $ScanId
            MiraVersion    = '1.0.0'
            StartedAt      = $startedAt
            FinishedAt     = $started.AddSeconds(102.5).ToString("yyyy-MM-dd'T'HH:mm:ss.fffffff'Z'", $culture)
            Scope          = Resolve-MiraScope -Subnet '198.18.1.0/24', '198.18.2.7' -Exclude '198.18.1.128/25' -MaxAddressCount 256
            SnmpCredential = [pscustomobject]@{ PSTypeName = 'Mira.SnmpCredential'; Name = 'lab-v3' }
            SnmpEnabled    = $true
            WarningCount   = 3
            ErrorCount     = 1
            TopologyMode   = 'Hierarchical'
            Device         = $devices
            Link           = $links
        }
        New-MiraSnapshot @scan
    } $ScanId
}

function Save-MiraTestSnapshot {
    <#
    .SYNOPSIS
        Saves a snapshot in the data root of the test and returns its path. The default is the test snapshot.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string] $ScanId = '20261230T101500Z-1a2b3c4d', [object] $Snapshot = (New-MiraTestSnapshot -ScanId $ScanId))

    & (Get-Module -Name (Get-MiraTestModuleName)) {
        param([object] $Snapshot)
        Save-MiraJsonSnapshot -Snapshot $Snapshot
    } $Snapshot
}

function Get-MiraTestErrorMessage {
    <#
    .SYNOPSIS
        Runs the script block and returns the message of the error it throws, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [scriptblock] $ScriptBlock)

    try {
        $null = & $ScriptBlock
    } catch {
        return $_.Exception.Message
    }
    $null
}

function Assert-MiraTestSequence {
    <#
    .SYNOPSIS
        Checks that a collection has the expected items in the expected order.
    .DESCRIPTION
        Should-BeCollection and Should-BeEquivalent of Pester ignore the order, and upper and lower
        case. This function runs Should-BeCollection first, and then compares item by item.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyCollection()] [object] $Actual,
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyCollection()] [object] $Expected
    )

    Should-BeCollection -Actual $Actual -Expected $Expected
    [object[]] $actualItems = @($Actual)
    [object[]] $expectedItems = @($Expected)
    for ($index = 0; $index -lt $expectedItems.Count; $index++) {
        if (-not ($actualItems[$index] -ceq $expectedItems[$index])) {
            [string] $expectedText = @($expectedItems | ForEach-Object -Process { "'$_'" }) -join ', '
            [string] $actualText = @($actualItems | ForEach-Object -Process { "'$_'" }) -join ', '
            throw "Expected the items in the order $expectedText, but got $actualText."
        }
    }
}

function Assert-MiraTestGoldenText {
    <#
    .SYNOPSIS
        Checks that a text is exactly the content of a golden file.
    .DESCRIPTION
        Plan section 7.3: exact and case-sensitive, after both sides got LF line endings, because
        ConvertTo-Json and a checkout can give CRLF on Windows. A difference names the first line
        that differs. The function never changes the golden file.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Actual,
        [Parameter(Mandatory)] [string] $GoldenPath
    )

    [string[]] $actualLines = $Actual.Replace("`r`n", "`n").Split("`n")
    [string[]] $goldenLines = [System.IO.File]::ReadAllText($GoldenPath).Replace("`r`n", "`n").Split("`n")
    for ($index = 0; $index -lt [math]::Max($actualLines.Count, $goldenLines.Count); $index++) {
        [string] $actualLine = $index -lt $actualLines.Count ? $actualLines[$index] : '<end of the text>'
        [string] $goldenLine = $index -lt $goldenLines.Count ? $goldenLines[$index] : '<end of the file>'
        if (-not [string]::Equals($actualLine, $goldenLine, [System.StringComparison]::Ordinal)) {
            throw "Line $($index + 1) differs from $([System.IO.Path]::GetFileName($GoldenPath)). Expected '$goldenLine', but got '$actualLine'."
        }
    }
}

function ConvertTo-MiraTestSecureString {
    <#
    .SYNOPSIS
        Returns the text as a SecureString. Use text that starts with MIRA-CANARY- for secrets.
    .DESCRIPTION
        Adds the characters one by one, because PSScriptAnalyzer does not allow
        ConvertTo-SecureString -AsPlainText.
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Text)

    $secure = [securestring]::new()
    foreach ($character in $Text.ToCharArray()) {
        $secure.AppendChar($character)
    }
    $secure
}

function Invoke-MiraInNewProcess {
    <#
    .SYNOPSIS
        Runs a command inside the module in a new process, where no try block surrounds it.
    .DESCRIPTION
        Pester runs every test inside a try block, and there an error always stops the command. At a
        prompt without a try, PowerShell shows the error and goes on with the next statement. Only a
        separate process shows what the module does then. Returns Output, the text of the command,
        and ErrorId, the id of the last error.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)] [string] $Command)

    $name = Get-MiraTestModuleName
    $manifest = Join-Path -Path $script:RepositoryRoot -ChildPath "src/$name/$name.psd1"
    $code = @"
`$ErrorActionPreference = 'Continue'
Import-Module -Name '$manifest'
`$output = & (Get-Module -Name '$name') { $Command } 2>`$null 3>&1
[pscustomobject]@{ Output = "`$output"; ErrorId = "`$(`$Error[0].FullyQualifiedErrorId)" } | ConvertTo-Json -Compress
"@
    $json = & ([System.Environment]::ProcessPath) -NoProfile -NonInteractive -Command $code
    "$json" | ConvertFrom-Json
}

function Invoke-MiraWithoutUserId {
    <#
    .SYNOPSIS
        Runs one module command in a new process where MIRA cannot find the id of the current user.
    .DESCRIPTION
        Uses Invoke-MiraInNewProcess. Get-MiraCurrentUserId fails there with the
        CONFIG_INVALID error of MIRA (NoTempFolder: no /proc/self/status and no temp folder) or with an
        error of .NET (UnreadableStatus: a status file with mode 000, which only root can read).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Command,
        [Parameter(Mandatory)] [ValidateSet('NoTempFolder', 'UnreadableStatus')] [string] $Failure
    )

    $statusPath = '/nonexistent-mira-test'
    if ($Failure -eq 'UnreadableStatus') {
        $statusPath = [System.IO.Path]::GetTempFileName()
        [System.IO.File]::SetUnixFileMode($statusPath, [System.IO.UnixFileMode]::None)
    }
    try {
        Invoke-MiraInNewProcess -Command "`$env:TMPDIR = '/nonexistent-mira-test'; `$script:MiraProcStatusPath = '$statusPath'; $Command"
    } finally {
        if ($Failure -eq 'UnreadableStatus') { [System.IO.File]::Delete($statusPath) }
    }
}

function Initialize-MiraTestFolder {
    <#
    .SYNOPSIS
        Creates a folder and returns its path. On Unix the folder gets exactly the given mode.
    .DESCRIPTION
        The mode is set after creation, so the umask of the test process cannot change it. Tests
        use it to set up folders with open or private modes.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [ValidatePattern('\A[0-7]{3,4}\z')] [string] $Mode = '700'
    )

    $null = [System.IO.Directory]::CreateDirectory($Path)
    if (-not $IsWindows) {
        [System.IO.File]::SetUnixFileMode($Path, [System.IO.UnixFileMode][System.Convert]::ToInt32($Mode, 8))
    }
    $Path
}

function Write-MiraTestArchive {
    <#
    .SYNOPSIS
        Writes a .nupkg (zip) or .tgz (gzip tar) whose entries hold the given texts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [hashtable] $Entries
    )

    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.ZipFile, System.Formats.Tar
    if ($Path.EndsWith('.tgz')) {
        $file = [System.IO.File]::Create($Path)
        $gzip = [System.IO.Compression.GZipStream]::new($file, [System.IO.Compression.CompressionLevel]::Optimal)
        $writer = [System.Formats.Tar.TarWriter]::new($gzip, [System.Formats.Tar.TarEntryFormat]::Pax, $false)
        try {
            foreach ($name in $Entries.Keys) {
                $entry = [System.Formats.Tar.PaxTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, $name)
                $entry.DataStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($Entries[$name]))
                $writer.WriteEntry($entry)
            }
        } finally {
            $writer.Dispose()
            $gzip.Dispose()
            $file.Dispose()
        }
    } else {
        $zip = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in $Entries.Keys) {
                $stream = $zip.CreateEntry($name).Open()
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($Entries[$name])
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Dispose()
            }
        } finally {
            $zip.Dispose()
        }
    }
}

function Write-MiraTestDependencyFile {
    <#
    .SYNOPSIS
        Writes a dependencies.psd1 shaped like build/dependencies.psd1, with at most one shipped component.
    .DESCRIPTION
        Without Url the file has no shipped component. DevModules defaults to the pinned versions in
        build/dependencies.psd1.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [string] $Url,
        [string] $Sha256,
        [string] $Extract,
        [string] $TargetPath,
        [string[]] $LicenseFiles = @(),
        [string] $Package = 'fake-pkg',
        [hashtable] $DevModules
    )

    if (-not $PSBoundParameters.ContainsKey('DevModules')) {
        $DevModules = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:RepositoryRoot -ChildPath 'build/dependencies.psd1')).DevModules
    }
    $quote = { param($Text) "'" + ([string]$Text).Replace("'", "''") + "'" }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('@{')
    if ($Url) {
        $licenses = (@($LicenseFiles) | ForEach-Object { & $quote $_ }) -join ', '
        $lines.Add('    Fake = @{')
        $lines.Add("        Package = $(& $quote $Package)")
        $lines.Add("        Version = '1.2.3'")
        $lines.Add("        Url = $(& $quote $Url)")
        $lines.Add("        Sha256 = $(& $quote $Sha256)")
        $lines.Add("        Extract = $(& $quote $Extract)")
        $lines.Add("        LicenseFiles = @($licenses)")
        $lines.Add("        License = 'MIT'")
        $lines.Add("        TargetPath = $(& $quote $TargetPath)")
        $lines.Add('    }')
    }
    $lines.Add('    DevModules = @{')
    foreach ($name in @($DevModules.Keys | Sort-Object)) {
        $lines.Add("        $(& $quote $name) = $(& $quote $DevModules[$name])")
    }
    $lines.Add('    }')
    $lines.Add('}')
    Set-Content -LiteralPath $Path -Value $lines -Encoding utf8NoBOM
}

function Initialize-MiraTestRepository {
    <#
    .SYNOPSIS
        Creates a minimal repository under the given folder and returns its root.
    .DESCRIPTION
        build.ps1 finds the repository root from its own folder, so a copy of it in this repository
        works on these files only. The module is named Mira, with the given exports and Public/ files.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Parent,
        [string[]] $Export = @(),
        [string[]] $PublicFile = @()
    )

    $root = Join-Path -Path $Parent -ChildPath ([guid]::NewGuid().ToString('n'))
    $null = New-Item -ItemType Directory -Path "$root/build", "$root/src/Mira/Public", "$root/tests"
    Copy-Item -LiteralPath (Join-Path -Path $script:RepositoryRoot -ChildPath 'build/build.ps1') -Destination "$root/build/build.ps1"
    $exportList = (@($Export) | ForEach-Object { "'$_'" }) -join ', '
    Set-Content -LiteralPath "$root/src/Mira/Mira.psd1" -Encoding utf8NoBOM -Value @(
        '@{'
        "    RootModule = 'Mira.psm1'"
        "    ModuleVersion = '0.1.0'"
        "    FunctionsToExport = @($exportList)"
        '}'
    )
    foreach ($name in @($PublicFile)) {
        Set-Content -LiteralPath "$root/src/Mira/Public/$name.ps1" -Value "function $name { }" -Encoding utf8NoBOM
    }
    foreach ($notice in @('LICENSE', 'THIRD-PARTY-NOTICES.md')) {
        Set-Content -LiteralPath "$root/$notice" -Value 'test notice' -Encoding utf8NoBOM
    }
    Write-MiraTestDependencyFile -Path "$root/build/dependencies.psd1"
    $root
}
