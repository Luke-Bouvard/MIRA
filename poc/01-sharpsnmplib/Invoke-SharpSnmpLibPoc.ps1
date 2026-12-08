#Requires -Version 7.4
<#
.SYNOPSIS
    PoC 1 (task P0.4): checks the pinned SharpSnmpLib against the snmpsim lab.

.DESCRIPTION
    Imports the source module, so SharpSnmpLib is loaded through RequiredAssemblies, and checks:

    * the loaded assembly, its version and its use from ForEach-Object -Parallel runspaces;
    * the authentication and privacy providers the assembly offers (reflection);
    * SNMPv2c and SNMPv3 authPriv bulk walks, timed against Net-SNMP snmpbulkwalk;
    * every authentication and privacy pair against snmpsim users, sequential and parallel;
    * how failures surface: timeouts, unreachable addresses, v3 REPORT answers, error responses,
      and whether any exception text contains a community or key;
    * how each SNMP value type converts to text, hex and number.

    The lab is a single snmpsim responder (the launch mode PoC 2 chose) with the hand-written
    devices of poc/02-snmpsim-lab/devices plus devices/types1.snmprec. The SNMPv3 device has
    one USM user per authentication and privacy pair. Its keys are random for each run, live
    only in memory, and reach snmpsim and snmpbulkwalk only as command line arguments.
    snmpsim logs at error level, because it writes keys in clear text at info level. On every
    exit path the script checks that no output file contains a key. Results go to
    <OutputPath>/results.json. Linux only. Uses the limited sudo for the lab interface. Sends
    traffic only to 198.18.0.0/15.

.PARAMETER Repeat
    How often each timed measurement runs. The record uses the median.

.PARAMETER ThrottleLimit
    ThrottleLimit for the parallel runs (plan section 5.11: Snmp.ThrottleLimit is 16).

.PARAMETER OutputPath
    Folder for the data layout, responder logs and results.json.

.PARAMETER KeepNetwork
    Leave mira-lab0 and the blackhole route in place after the run.

.EXAMPLE
    pwsh -NoProfile -File ./poc/01-sharpsnmplib/Invoke-SharpSnmpLibPoc.ps1

    Runs every check, timed measurements three times each.

.EXAMPLE
    pwsh -NoProfile -File ./poc/01-sharpsnmplib/Invoke-SharpSnmpLibPoc.ps1 -Repeat 1 -KeepNetwork

    A quick run that leaves the lab network in place for the next one.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 20)]
    [int] $Repeat = 3,

    [ValidateRange(1, 64)]
    [int] $ThrottleLimit = 16,

    # No whitespace or quotes: Start-Process joins arguments with spaces, so either could inject snmpsim options.
    [ValidatePattern('^[^\s"'']+$')]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../out/poc01'),

    [switch] $KeepNetwork
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

if (-not $IsLinux) { throw 'The SharpSnmpLib PoC runs on Linux only, against the snmpsim lab.' }

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
$responderPath = Join-Path -Path $repositoryRoot -ChildPath '.venv/bin/snmpsim-command-responder'
$pythonPath = Join-Path -Path $repositoryRoot -ChildPath '.venv/bin/python'
$labDevicePath = Join-Path -Path $repositoryRoot -ChildPath 'poc/02-snmpsim-lab/devices'
$ownDevicePath = Join-Path -Path $PSScriptRoot -ChildPath 'devices'
$workerPath = Join-Path -Path $PSScriptRoot -ChildPath 'SnmpWalkWorker.ps1'
$networkCleanupPath = Join-Path -Path $repositoryRoot -ChildPath 'poc/02-snmpsim-lab/Remove-SnmpsimPocNetwork.ps1'
$outputRoot = [System.IO.Path]::GetFullPath($OutputPath)
# The script deletes and rewrites <OutputPath>/lab, so the folder must lie inside out/. The full
# path is checked for whitespace and quotes too: Start-Process joins arguments with spaces.
$outFolder = Join-Path -Path $repositoryRoot -ChildPath 'out'
if (-not $outputRoot.StartsWith($outFolder + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::Ordinal)) {
    throw "OutputPath must be a folder under $outFolder."
}
if ($outputRoot -notmatch '^[^\s"'']+$') { throw 'The full OutputPath must not contain whitespace or quotes.' }
$port = 1161
$labPrefix = '198.18.'
# Plan section 5.11 defaults.
$timeoutMs = 2000
$maxRepetitions = 25
$mib2 = '1.3.6.1.2.1'
$lldp = '1.0.8802.1.1.2'
$system = '1.3.6.1.2.1.1'
$unassigned = '198.18.1.200'

foreach ($tool in @('snmpbulkwalk', 'snmpget')) {
    if (-not (Get-Command -Name $tool -CommandType Application -ErrorAction SilentlyContinue)) { throw "$tool is not installed." }
}
if (-not (Test-Path -LiteralPath $responderPath -PathType Leaf)) {
    throw 'snmpsim is not installed. Run: .venv/bin/pip install --require-hashes -r lab/requirements.txt'
}

function Get-PocRandomKey {
    # A random SNMP secret, 24 characters of base64url. It is never written to disk.
    [OutputType([string])]
    param()
    [Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(18)).Replace('+', '-').Replace('/', '_')
}

function ConvertTo-PocSecureString {
    [OutputType([securestring])]
    param([string] $Text)
    $secure = [securestring]::new()
    foreach ($character in $Text.ToCharArray()) { $secure.AppendChar($character) }
    $secure.MakeReadOnly()
    $secure
}

function Get-PocMedian {
    [OutputType([double])]
    param([double[]] $Value)
    $sorted = @($Value | Sort-Object)
    $middle = [math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { $sorted[$middle] } else { ($sorted[$middle - 1] + $sorted[$middle]) / 2 }
}

function Assert-PocLabAddress {
    param([string] $Address)
    $parsed = $null
    if (-not $Address.StartsWith($labPrefix) -or -not [System.Net.IPAddress]::TryParse($Address, [ref]$parsed)) {
        throw "Address $Address is outside the lab range 198.18.0.0/15."
    }
    if ([int]$Address.Split('.')[1] -notin 18, 19) { throw "Address $Address is outside the lab range 198.18.0.0/15." }
}

function Invoke-PocSudoIp {
    # Runs one of the ip commands the limited sudo allows for the lab interface.
    param([string[]] $ArgumentList)
    & sudo -n ip @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "sudo ip $($ArgumentList -join ' ') failed with exit code $LASTEXITCODE." }
}

function Initialize-PocNetwork {
    param([string[]] $Address)
    $null = & ip link show dev mira-lab0 2>&1
    if ($LASTEXITCODE -ne 0) {
        Invoke-PocSudoIp -ArgumentList @('link', 'add', 'mira-lab0', 'type', 'dummy')
    }
    Invoke-PocSudoIp -ArgumentList @('link', 'set', 'mira-lab0', 'up')
    if (-not (& ip route show '198.18.0.0/15' | Select-String -SimpleMatch -Pattern 'blackhole')) {
        Invoke-PocSudoIp -ArgumentList @('route', 'add', 'blackhole', '198.18.0.0/15')
    }
    $present = (& ip -o -4 addr show dev mira-lab0) -join "`n"
    foreach ($item in $Address) {
        Assert-PocLabAddress -Address $item
        if ($present -notmatch "inet $([regex]::Escape($item))/32 ") {
            Invoke-PocSudoIp -ArgumentList @('addr', 'add', "$item/32", 'dev', 'mira-lab0')
        }
    }
}

function Get-PocUser {
    # One USM user per authentication and privacy pair. Auth and Priv are SharpSnmpLib names,
    # AgentAuth and AgentPriv the snmpsim names. AES192 and AES256 are tested against both key
    # extensions snmpsim offers: Reeder (AES192, AES256) and Blumenthal (AES192BLMT, AES256BLMT).
    $authentication = [ordered]@{ MD5 = 'MD5'; SHA1 = 'SHA'; SHA256 = 'SHA256'; SHA384 = 'SHA384'; SHA512 = 'SHA512' }
    $privacy = [ordered]@{ NONE = 'None'; DES = 'DES'; '3DES' = '3DES'; AES = 'AES'; AES192 = 'AES192'; AES192BLMT = 'AES192'; AES256 = 'AES256'; AES256BLMT = 'AES256' }
    foreach ($auth in $authentication.GetEnumerator()) {
        foreach ($priv in $privacy.GetEnumerator()) {
            [pscustomobject]@{
                User      = "$($auth.Key)-$($priv.Key)".ToLowerInvariant()
                Auth      = $auth.Key
                AgentAuth = $auth.Value
                Priv      = $priv.Value
                AgentPriv = $priv.Key
            }
        }
    }
}

function Build-PocLab {
    # Writes the data layout and returns the responder arguments. One engine serves the v2c
    # devices, selected by transport (PoC 2). A second engine serves the v3 device with every user.
    param([object[]] $V2Device, [object] $V3Device, [object[]] $User, [hashtable] $Key, [string] $Folder)
    if (Test-Path -LiteralPath $Folder) { Remove-Item -LiteralPath $Folder -Recurse -Force }
    $cache = Join-Path -Path $Folder -ChildPath 'cache'
    $v2cFolder = Join-Path -Path $Folder -ChildPath 'data-v2c'
    $v3Folder = Join-Path -Path $Folder -ChildPath 'data-v3'
    $hash = [Convert]::ToHexString([System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::ASCII.GetBytes('public'))).ToLowerInvariant()
    $selected = Join-Path -Path $v2cFolder -ChildPath $hash
    $null = New-Item -ItemType Directory -Path $cache, $selected, $v3Folder
    Set-Content -LiteralPath (Join-Path -Path $v2cFolder -ChildPath 'public.snmprec') -Value '1.3.6.1.2.1.1.5.0|4|unmapped-endpoint'

    $arguments = [System.Collections.Generic.List[string]]::new()
    $arguments.AddRange([string[]]@("--cache-dir=$cache", "--logging-method=file:$(Join-Path -Path $Folder -ChildPath 'responder.log')", '--log-level=error'))
    $arguments.AddRange([string[]]@('--v3-engine-id=auto', "--data-dir=$v2cFolder"))
    $transport = 0
    foreach ($device in $V2Device) {
        Copy-Item -LiteralPath $device.Source -Destination (Join-Path -Path $selected -ChildPath "1.3.6.1.6.1.1.$transport.snmprec")
        $arguments.Add("--agent-udpv4-endpoint=$($device.Address):$port")
        $transport++
    }
    Copy-Item -LiteralPath $V3Device.Source -Destination (Join-Path -Path $v3Folder -ChildPath "1.3.6.1.6.1.1.$transport.snmprec")
    $arguments.AddRange([string[]]@('--v3-engine-id=auto', "--data-dir=$v3Folder"))
    foreach ($entry in $User) {
        $arguments.AddRange([string[]]@("--v3-user=$($entry.User)", "--v3-auth-proto=$($entry.AgentAuth)", "--v3-auth-key=$($Key.Auth)"))
        if ($entry.AgentPriv -ne 'NONE') {
            $arguments.AddRange([string[]]@("--v3-priv-proto=$($entry.AgentPriv)", "--v3-priv-key=$($Key.Priv)"))
        }
    }
    $arguments.Add("--agent-udpv4-endpoint=$($V3Device.Address):$port")
    $arguments.ToArray()
}

function Stop-PocResponder {
    [CmdletBinding(SupportsShouldProcess)]
    param([System.Diagnostics.Process] $Process)
    if ($null -ne $Process -and -not $Process.HasExited -and $PSCmdlet.ShouldProcess("snmpsim process $($Process.Id)", 'Stop')) {
        $Process.Kill()
        $null = $Process.WaitForExit(10000)
    }
}

function Get-PocV2Item {
    param(
        [object] $Device,
        [string[]] $Root = @(),
        [securestring] $Community = $script:publicCommunity,
        [int] $Timeout = $timeoutMs,
        [int] $Repetitions = $maxRepetitions,
        [bool] $Probe = $true,
        [string] $Label = $Device.Name,
        [string] $Address = $Device.Address
    )
    Assert-PocLabAddress -Address $Address
    @{ Label = $Label; Address = $Address; Port = $port; TimeoutMs = $Timeout; MaxRepetitions = $Repetitions; Version = 'V2'; Community = $Community; Probe = $Probe; Root = $Root }
}

function Get-PocV3Item {
    param(
        [string] $User,
        [string] $Auth,
        [string] $Priv,
        [string[]] $Root = @(),
        [securestring] $AuthKey = $script:authKey,
        [securestring] $PrivKey = $script:privKey,
        [int] $Timeout = $timeoutMs,
        [bool] $Probe = $true,
        [string] $Label = $User,
        [string] $Address = $script:v3Device.Address
    )
    Assert-PocLabAddress -Address $Address
    @{
        Label = $Label; Address = $Address; Port = $port; TimeoutMs = $Timeout; MaxRepetitions = $maxRepetitions; Version = 'V3'
        User = $User; Auth = $Auth; AuthKey = $AuthKey; Priv = $Priv; PrivKey = $PrivKey; Probe = $Probe; Root = $Root
    }
}

function Invoke-PocWorker {
    # The two execution paths of Invoke-MiraWorker (plan section 5.6): a plain loop over the
    # stored script block, or ForEach-Object -Parallel with the block rebuilt from its text.
    param([hashtable[]] $Item, [switch] $Parallel)
    if ($Parallel) {
        $text = $script:workerText
        $Item | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
            $worker = [scriptblock]::Create($using:text)
            & $worker -Item $_
        }
    } else {
        foreach ($entry in $Item) { & $script:worker -Item $entry }
    }
}

function Measure-PocWorker {
    # Runs the items $Repeat times and returns the wall time of each run plus the results of each run.
    param([hashtable[]] $Item, [switch] $Parallel)
    foreach ($run in 1..$Repeat) {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $output = @(Invoke-PocWorker -Item $Item -Parallel:$Parallel)
        $watch.Stop()
        [pscustomobject]@{ Ms = [math]::Round($watch.Elapsed.TotalMilliseconds, 1); Results = $output }
    }
}

function Get-PocFingerprint {
    # What must be equal between a sequential and a parallel run of the same item.
    [OutputType([string])]
    param([object] $Result)
    $values = @($Result.Varbinds | ForEach-Object { "$($_.Oid)=$($_.Type):$($_.Hex)$($_.Text)" }) -join ';'
    "$($Result.Label)|$($Result.Outcome)|$($Result.Report)|$($Result.VarbindCount)|$values"
}

function Invoke-PocNetSnmpWalk {
    # One snmpbulkwalk with the same max-repetitions and timeout as the worker. Returns time and OIDs.
    # Past the last object snmpsim sends endOfMibView varbinds that repeat the last OID. Net-SNMP
    # prints each as 'No more variables left in this MIB View'; those lines are not varbinds.
    param([string[]] $ClientArgument, [string] $Address, [string] $Root)
    Assert-PocLabAddress -Address $Address
    $arguments = [string[]]$ClientArgument + @('-On', "-Cr$maxRepetitions", '-t', [string]($timeoutMs / 1000), '-r', '0', "$($Address):$port", $Root)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $output = @(& snmpbulkwalk @arguments 2>&1 | ForEach-Object { [string]$_ })
    $watch.Stop()
    [pscustomobject]@{
        Ms       = [math]::Round($watch.Elapsed.TotalMilliseconds, 1)
        ExitCode = $LASTEXITCODE
        Lines    = $output.Count
        Oids     = @($output | Where-Object { $_ -match '^\.\d' -and $_ -notmatch 'No more variables left' } | ForEach-Object { ($_ -split ' = ', 2)[0].TrimStart('.') })
    }
}

function Wait-PocReady {
    # Probes every device until it answers. Returns the time since $Since in milliseconds.
    param([hashtable[]] $Item, [System.Diagnostics.Stopwatch] $Since, [int] $TimeoutSeconds = 120)
    $pending = [System.Collections.Generic.List[hashtable]]::new()
    $pending.AddRange($Item)
    while ($pending.Count -gt 0) {
        if ($Since.Elapsed.TotalSeconds -gt $TimeoutSeconds) {
            throw "Devices not ready after $TimeoutSeconds s: $(($pending | ForEach-Object { $_.Label }) -join ', ')"
        }
        foreach ($entry in @($pending)) {
            $answer = Invoke-PocWorker -Item $entry
            if ($answer.Outcome -eq 'Ok') {
                $null = $pending.Remove($entry)
            } elseif ($answer.Outcome -eq 'AuthFailed') {
                throw "Device $($entry.Label) rejected the v3 credential: $($answer.Report)"
            }
        }
    }
    [math]::Round($Since.Elapsed.TotalMilliseconds, 0)
}

function Get-PocCaseSummary {
    param([object] $Result)
    [ordered]@{
        Outcome      = $Result.Outcome
        Report       = $Result.Report
        ErrorType    = $Result.ErrorType
        ErrorMessage = $Result.ErrorMessage
        SecretIn     = @($Result.SecretIn)
        VarbindCount = $Result.VarbindCount
        ElapsedMs    = $Result.ElapsedMs
    }
}

# Load SharpSnmpLib the way MIRA does: through RequiredAssemblies of the module manifest.
$moduleName = @('Mira', 'PSMira' | Where-Object { Test-Path -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath "src/$_/$_.psd1") })[0]
$manifestPath = Join-Path -Path $repositoryRoot -ChildPath "src/$moduleName/$moduleName.psd1"
Import-Module -Name $manifestPath -Force
$assembly = [Lextm.SharpSnmpLib.ObjectIdentifier].Assembly
$loadedCount = @([System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq 'SharpSnmpLib' }).Count
$parallelLoad = @(1..4 | ForEach-Object -ThrottleLimit 4 -Parallel {
        [pscustomobject]@{
            Location = [Lextm.SharpSnmpLib.ObjectIdentifier].Assembly.Location
            Runspace = [runspace]::DefaultRunspace.InstanceId
        }
    })
Remove-Module -Name $moduleName -Force
Import-Module -Name $manifestPath -Force
$reloadedCount = @([System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq 'SharpSnmpLib' }).Count

$authInterface = [Lextm.SharpSnmpLib.Security.IAuthenticationProvider]
$privacyInterface = [Lextm.SharpSnmpLib.Security.IPrivacyProvider]
$exported = $assembly.GetExportedTypes()

$results = [ordered]@{
    Date           = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    PowerShell     = $PSVersionTable.PSVersion.ToString()
    Dotnet         = [System.Runtime.InteropServices.RuntimeInformation]::FrameworkDescription
    Os             = (Get-Content -LiteralPath '/etc/os-release' | Where-Object { $_ -like 'PRETTY_NAME=*' }).Split('=', 2)[1].Trim('"')
    Python         = (& $pythonPath -I -c 'import sys; print(sys.version.split()[0])')
    Snmpsim        = (& $pythonPath -I -c 'import importlib.metadata as m; print(", ".join(p + " " + m.version(p) for p in ("snmpsim", "pysnmp", "pyasn1", "cryptography")))')
    NetSnmp        = ((& snmpget --version 2>&1) -join ' ').Trim()
    Cpus           = [System.Environment]::ProcessorCount
    Repeat         = $Repeat
    ThrottleLimit  = $ThrottleLimit
    TimeoutMs      = $timeoutMs
    MaxRepetitions = $maxRepetitions
    Load           = [ordered]@{
        RequiredAssemblies    = @((Import-PowerShellDataFile -LiteralPath $manifestPath).RequiredAssemblies)
        Assembly              = $assembly.FullName
        InformationalVersion  = $assembly.GetCustomAttributes([System.Reflection.AssemblyInformationalVersionAttribute], $false)[0].InformationalVersion
        TargetFramework       = $assembly.GetCustomAttributes([System.Runtime.Versioning.TargetFrameworkAttribute], $false)[0].FrameworkName
        Location              = [System.IO.Path]::GetRelativePath($repositoryRoot, $assembly.Location)
        LoadedCount           = $loadedCount
        ParallelSameAssembly  = @($parallelLoad.Location | Sort-Object -Unique).Count -eq 1 -and $parallelLoad[0].Location -eq $assembly.Location
        ParallelRunspaces     = @($parallelLoad.Runspace | Where-Object { $_ -ne [runspace]::DefaultRunspace.InstanceId } | Sort-Object -Unique).Count
        LoadedCountAfterReimport = $reloadedCount
    }
    Algorithms     = [ordered]@{
        Authentication = @($exported | Where-Object { $authInterface.IsAssignableFrom($_) -and $_.IsClass -and -not $_.IsAbstract } | ForEach-Object { $_.Name } | Sort-Object)
        Privacy        = @($exported | Where-Object { $privacyInterface.IsAssignableFrom($_) -and $_.IsClass -and -not $_.IsAbstract } | ForEach-Object { $_.Name } | Sort-Object)
        AesIsSupported = [Lextm.SharpSnmpLib.Security.AESPrivacyProviderBase]::IsSupported
        DesIsSupported = [Lextm.SharpSnmpLib.Security.DESPrivacyProvider]::IsSupported
    }
}

$script:workerText = Get-Content -LiteralPath $workerPath -Raw
$script:worker = [scriptblock]::Create($script:workerText)
# Wrong is sent in clear text as a v2c community in one failure case, so the scan covers it too.
$key = @{ Auth = (Get-PocRandomKey); Priv = (Get-PocRandomKey); Wrong = (Get-PocRandomKey) }
$script:authKey = ConvertTo-PocSecureString -Text $key.Auth
$script:privKey = ConvertTo-PocSecureString -Text $key.Priv
$script:publicCommunity = ConvertTo-PocSecureString -Text 'public'

$v2Device = @(
    [pscustomobject]@{ Name = 'core1'; Address = '198.18.1.11'; Source = Join-Path -Path $labDevicePath -ChildPath 'core1.snmprec' }
    [pscustomobject]@{ Name = 'dist1'; Address = '198.18.1.12'; Source = Join-Path -Path $labDevicePath -ChildPath 'dist1.snmprec' }
    [pscustomobject]@{ Name = 'dist2'; Address = '198.18.1.13'; Source = Join-Path -Path $labDevicePath -ChildPath 'dist2.snmprec' }
    [pscustomobject]@{ Name = 'printer1'; Address = '198.18.1.14'; Source = Join-Path -Path $labDevicePath -ChildPath 'printer1.snmprec' }
    [pscustomobject]@{ Name = 'types1'; Address = '198.18.1.17'; Source = Join-Path -Path $ownDevicePath -ChildPath 'types1.snmprec' }
)
$script:v3Device = [pscustomobject]@{ Name = 'server1'; Address = '198.18.1.15'; Source = Join-Path -Path $labDevicePath -ChildPath 'server1.snmprec' }
$byName = @{}
foreach ($device in $v2Device) { $byName[$device.Name] = $device }
$users = @(Get-PocUser)

$null = New-Item -ItemType Directory -Path $outputRoot -Force
$labFolder = Join-Path -Path $outputRoot -ChildPath 'lab'
$responder = $null
$json = $null
Initialize-PocNetwork -Address @(@($v2Device | ForEach-Object -MemberName Address) + $script:v3Device.Address)
try {
    $arguments = Build-PocLab -V2Device $v2Device -V3Device $script:v3Device -User $users -Key $key -Folder $labFolder
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $responderParameters = @{
        FilePath               = $responderPath
        ArgumentList           = $arguments
        RedirectStandardOutput = Join-Path -Path $labFolder -ChildPath 'responder.stdout.txt'
        RedirectStandardError  = Join-Path -Path $labFolder -ChildPath 'responder.stderr.txt'
        PassThru               = $true
        # The ShouldProcess target of Start-Process holds every argument, keys included.
        WhatIf                 = $false
        Confirm                = $false
    }
    $responder = Start-Process @responderParameters
    $readyItems = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($device in $v2Device) { $readyItems.Add((Get-PocV2Item -Device $device -Timeout 1000)) }
    $readyItems.Add((Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Timeout 1000))
    $results['Lab'] = [ordered]@{
        Devices   = @(@($v2Device.Name) + $script:v3Device.Name)
        V3Users   = $users.Count
        StartupMs = Wait-PocReady -Item $readyItems.ToArray() -Since $watch
    }
    Write-Information -MessageData "Lab ready: $($results.Lab.Devices.Count) devices, $($users.Count) v3 users." -InformationAction Continue

    # SNMPv2c: MIB-2 walk of core1, against Net-SNMP with the same settings.
    $core = $byName['core1']
    $v2Runs = @(1..$Repeat | ForEach-Object { Invoke-PocWorker -Item (Get-PocV2Item -Device $core -Root $mib2) })
    $v2Net = @(1..$Repeat | ForEach-Object { Invoke-PocNetSnmpWalk -ClientArgument @('-v2c', '-c', 'public') -Address $core.Address -Root $mib2 })
    $lldpNames = Invoke-PocWorker -Item (Get-PocV2Item -Device $core -Root '1.0.8802.1.1.2.1.4.1.1.9')
    $lldpAll = Invoke-PocWorker -Item (Get-PocV2Item -Device $core -Root $lldp)
    $results['V2c'] = [ordered]@{
        Outcome         = $v2Runs[0].Outcome
        Varbinds        = $v2Runs[0].VarbindCount
        WorkerMs        = Get-PocMedian -Value $v2Runs.ElapsedMs
        ProbeMs         = Get-PocMedian -Value $v2Runs.ProbeMs
        WalkMs          = Get-PocMedian -Value $v2Runs.WalkMs
        NetSnmpMs       = Get-PocMedian -Value $v2Net.Ms
        NetSnmpVarbinds = @($v2Net[0].Oids).Count
        NetSnmpLines    = $v2Net[0].Lines
        SameOids        = (@($v2Runs[0].Varbinds.Oid) -join ',') -eq (@($v2Net[0].Oids) -join ',')
        LldpRemSysName  = @($lldpNames.Varbinds.Text)
        LldpVarbinds    = $lldpAll.VarbindCount
    }

    # SNMPv3 authPriv (SHA-1, AES-128): discovery, probe and MIB-2 walk of server1.
    $v3Runs = @(1..$Repeat | ForEach-Object { Invoke-PocWorker -Item (Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Root $mib2) })
    $v3ClientArgument = @('-v3', '-l', 'authPriv', '-u', 'sha1-aes', '-a', 'SHA', '-A', $key.Auth, '-x', 'AES', '-X', $key.Priv)
    $v3Net = @(1..$Repeat | ForEach-Object { Invoke-PocNetSnmpWalk -ClientArgument $v3ClientArgument -Address $script:v3Device.Address -Root $mib2 })
    $results['V3'] = [ordered]@{
        Outcome         = $v3Runs[0].Outcome
        Varbinds        = $v3Runs[0].VarbindCount
        WorkerMs        = Get-PocMedian -Value $v3Runs.ElapsedMs
        DiscoveryMs     = Get-PocMedian -Value $v3Runs.DiscoveryMs
        ProbeMs         = Get-PocMedian -Value $v3Runs.ProbeMs
        WalkMs          = Get-PocMedian -Value $v3Runs.WalkMs
        NetSnmpMs       = Get-PocMedian -Value $v3Net.Ms
        NetSnmpVarbinds = @($v3Net[0].Oids).Count
        NetSnmpLines    = $v3Net[0].Lines
        SameOids        = (@($v3Runs[0].Varbinds.Oid) -join ',') -eq (@($v3Net[0].Oids) -join ',')
    }
    Write-Information -MessageData 'Walks measured. Testing every authentication and privacy pair.' -InformationAction Continue

    # Every pair: probe plus system group walk, once in a loop and $Repeat times in parallel.
    $matrixItems = @(foreach ($entry in $users) { Get-PocV3Item -User $entry.User -Auth $entry.Auth -Priv $entry.Priv -Root $system })
    $matrixSequential = @(Measure-PocWorker -Item $matrixItems)
    $matrixParallel = @(Measure-PocWorker -Item $matrixItems -Parallel)
    $expected = @{}
    foreach ($entry in $matrixSequential[0].Results) { $expected[$entry.Label] = Get-PocFingerprint -Result $entry }
    $mismatches = @(foreach ($run in @($matrixSequential | Select-Object -Skip 1) + $matrixParallel) {
            foreach ($entry in $run.Results) { if ($expected[$entry.Label] -ne (Get-PocFingerprint -Result $entry)) { $entry.Label } }
        })
    $results['Matrix'] = [ordered]@{
        Pairs             = $matrixItems.Count
        SequentialMs      = Get-PocMedian -Value $matrixSequential.Ms
        ParallelMs        = Get-PocMedian -Value $matrixParallel.Ms
        ParallelRunspaces = @($matrixParallel.Results.RunspaceId | Sort-Object -Unique).Count
        Mismatches        = $mismatches
        Results           = @(foreach ($entry in $users) {
                $outcome = $matrixSequential[0].Results | Where-Object { $_.Label -eq $entry.User }
                [ordered]@{ User = $entry.User; Auth = $entry.Auth; AgentPriv = $entry.AgentPriv; Priv = $entry.Priv; Outcome = $outcome.Outcome; Report = $outcome.Report; Varbinds = $outcome.VarbindCount }
            })
    }

    # Which key extension Net-SNMP uses for AES-192 and AES-256 with SHA-1, as a reference for
    # real agents: its plain names against the Reeder and the Blumenthal users, and its C variants.
    Assert-PocLabAddress -Address $script:v3Device.Address
    $results['NetSnmpKeyExtension'] = @(foreach ($pair in @(
                @('sha1-aes192', 'AES192'), @('sha1-aes192', 'AES192C'), @('sha1-aes192blmt', 'AES192'), @('sha1-aes192blmt', 'AES192C'),
                @('sha1-aes256', 'AES256'), @('sha1-aes256', 'AES256C'), @('sha1-aes256blmt', 'AES256'), @('sha1-aes256blmt', 'AES256C'))) {
            $clientArgument = @('-v3', '-l', 'authPriv', '-u', $pair[0], '-a', 'SHA', '-A', $key.Auth, '-x', $pair[1], '-X', $key.Priv, '-On', '-t', '1', '-r', '0', "$($script:v3Device.Address):$port", '1.3.6.1.2.1.1.5.0')
            $output = @(& snmpget @clientArgument 2>&1 | ForEach-Object { [string]$_ })
            [ordered]@{ User = $pair[0]; NetSnmpPriv = $pair[1]; ExitCode = $LASTEXITCODE; Output = ($output | Select-Object -First 1) }
        })

    # Several devices at once: four v2c devices and the v3 device, MIB-2 and LLDP.
    $deviceList = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($name in 'core1', 'dist1', 'dist2', 'types1') { $deviceList.Add((Get-PocV2Item -Device $byName[$name] -Root $mib2, $lldp)) }
    $deviceList.Add((Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Root $mib2, $lldp -Label 'server1'))
    $deviceItems = $deviceList.ToArray()
    $deviceSequential = @(Measure-PocWorker -Item $deviceItems)
    $deviceParallel = @(Measure-PocWorker -Item $deviceItems -Parallel)
    $expected = @{}
    foreach ($entry in $deviceSequential[0].Results) { $expected[$entry.Label] = Get-PocFingerprint -Result $entry }
    $mismatches = @(foreach ($run in @($deviceSequential | Select-Object -Skip 1) + $deviceParallel) {
            foreach ($entry in $run.Results) { if ($expected[$entry.Label] -ne (Get-PocFingerprint -Result $entry)) { $entry.Label } }
        })
    $results['Devices'] = [ordered]@{
        Items        = $deviceItems.Count
        Varbinds     = ($deviceSequential[0].Results | Measure-Object -Property VarbindCount -Sum).Sum
        SequentialMs = Get-PocMedian -Value $deviceSequential.Ms
        ParallelMs   = Get-PocMedian -Value $deviceParallel.Ms
        Mismatches   = $mismatches
    }
    Write-Information -MessageData 'Parallel runs compared. Checking failure paths.' -InformationAction Continue

    # Failure paths, one run each, with a 1 s timeout. The printer1 cases come last: snmpsim
    # sleeps through delayed answers in its only thread even after the client gave up (PoC 2).
    $printer = $byName['printer1']
    $wrongKey = ConvertTo-PocSecureString -Text $key.Wrong
    $cases = [ordered]@{
        V2WrongCommunity           = Get-PocV2Item -Device $core -Root $system -Timeout 1000 -Community $wrongKey
        V2OnV3OnlyDevice           = Get-PocV2Item -Device $script:v3Device -Root $system -Timeout 1000
        V2Unassigned               = Get-PocV2Item -Device $core -Address $unassigned -Root $system -Timeout 1000
        V2EmptySubtree             = Get-PocV2Item -Device $core -Root '1.3.6.1.2.1.47' -Timeout 1000
        V3WrongAuthKey             = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Root $system -Timeout 1000 -AuthKey $wrongKey
        V3WrongAuthKeyWithoutProbe = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Root $system -Timeout 1000 -AuthKey $wrongKey -Probe $false
        V3WrongPrivKey             = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Root $system -Timeout 1000 -PrivKey $wrongKey
        V3WrongPrivKeyWithoutProbe = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Root $system -Timeout 1000 -PrivKey $wrongKey -Probe $false
        V3UnknownUser              = Get-PocV3Item -User 'mira-unknown' -Auth 'SHA1' -Priv 'AES' -Root $system -Timeout 1000
        V3WrongAuthProtocol        = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA256' -Priv 'AES' -Root $system -Timeout 1000
        V3WrongPrivProtocol        = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'DES' -Root $system -Timeout 1000
        V3NoPrivForAuthPrivUser    = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'None' -Root $system -Timeout 1000
        V3PrivForAuthNoPrivUser    = Get-PocV3Item -User 'sha1-none' -Auth 'SHA1' -Priv 'AES' -Root $system -Timeout 1000
        V3Unassigned               = Get-PocV3Item -User 'sha1-aes' -Auth 'SHA1' -Priv 'AES' -Root $system -Timeout 1000 -Address $unassigned
        V2DroppedAnswer            = Get-PocV2Item -Device $printer -Root '1.3.6.1.2.1.25.1' -Timeout 1000
        V2DelayedOneVarbindPerReq  = Get-PocV2Item -Device $printer -Root $system -Timeout 1000 -Repetitions 1
        V2DelayedOneRequest        = Get-PocV2Item -Device $printer -Root $system -Timeout 1000
    }
    $results['Failures'] = [ordered]@{}
    foreach ($case in $cases.GetEnumerator()) {
        $results.Failures[$case.Key] = Get-PocCaseSummary -Result (Invoke-PocWorker -Item $case.Value)
    }
    # Let snmpsim finish the delayed answer the last case gave up on.
    Start-Sleep -Seconds 2

    # An error-status response. SNMPv1 GET of a missing object is the one read-only request
    # that makes snmpsim answer with an error status (noSuchName), so SharpSnmpLib throws
    # ErrorException. MIRA itself never sends SNMPv1.
    $missing = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
    $missing.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new('1.3.6.1.2.1.1.99.0')))
    Assert-PocLabAddress -Address $core.Address
    try {
        $null = [Lextm.SharpSnmpLib.Messaging.Messenger]::Get(
            [Lextm.SharpSnmpLib.VersionCode]::V1,
            [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse($core.Address), $port),
            [Lextm.SharpSnmpLib.OctetString]::new('public'),
            $missing,
            1000)
        $results.Failures['V1ErrorStatus'] = [ordered]@{ Outcome = 'Ok' }
    } catch [System.Management.Automation.MethodInvocationException] {
        $errorException = $_.Exception.InnerException
        $results.Failures['V1ErrorStatus'] = [ordered]@{
            ErrorType             = $errorException.GetType().FullName
            ErrorMessage          = $errorException.Message
            ToStringFirstLine     = ($errorException.ToString() -split "`n")[0].Trim()
            ToStringHasCommunity  = $errorException.ToString().Contains('public')
            Body                  = $errorException.Body.ToString().Replace('public', '<community>')
            BodyHasCommunity      = $errorException.Body.ToString().Contains('public')
        }
    }

    # How each value type converts: Text is ToString(), Utf8 is ToString(UTF8), Hex is
    # ToHexString(), Number the typed value.
    $types = Invoke-PocWorker -Item (Get-PocV2Item -Device $byName['types1'] -Root $mib2)
    $results['Types'] = @($types.Varbinds | ForEach-Object { [ordered]@{ Oid = $_.Oid; Type = $_.Type; Text = $_.Text; Utf8 = $_.Utf8; Hex = $_.Hex; Number = $_.Number } })

    $json = $results | ConvertTo-Json -Depth 8
    Set-Content -LiteralPath (Join-Path -Path $outputRoot -ChildPath 'results.json') -Value $json
} finally {
    try {
        Stop-PocResponder -Process $responder
    } finally {
        try {
            # On every exit path, failed runs included: the keys must not have reached any file
            # the run wrote (logs, stdout, stderr, caches, results.json). Files that contain them
            # are deleted. This runs before the network cleanup, which can throw.
            $secrets = @($key.Auth, $key.Priv, $key.Wrong)
            $files = @(Get-ChildItem -LiteralPath $outputRoot -Recurse -File)
            $leaks = @(@($files | Select-String -SimpleMatch -Pattern $secrets -List | ForEach-Object -MemberName Path) +
                @($files | Where-Object { $path = $_.FullName; @($secrets | Where-Object { $path.Contains($_) }).Count -gt 0 } | ForEach-Object -MemberName FullName)) | Sort-Object -Unique
            foreach ($leak in $leaks) { Remove-Item -LiteralPath $leak -Force }
            if (@($leaks).Count -gt 0) { throw "SNMP keys found in $(@($leaks).Count) output files. They were deleted." }
            Write-Information -MessageData "Key scan: none of $($files.Count) output files contains the SNMP keys." -InformationAction Continue
        } finally {
            if (-not $KeepNetwork) { & $networkCleanupPath -Confirm:$false }
        }
    }
}
$json
