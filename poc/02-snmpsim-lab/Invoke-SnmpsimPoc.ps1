#Requires -Version 7.4
<#
.SYNOPSIS
    PoC 2 (task P0.5): measures the snmpsim lab in its two launch modes.

.DESCRIPTION
    Sets up the lab network (dummy interface mira-lab0, blackhole route for 198.18.0.0/15,
    one /32 per simulated device), builds the snmpsim data layout from the hand-written
    .snmprec files in devices/, and measures two launch modes:

    * Single: one snmpsim-command-responder with one --agent-udpv4-endpoint per device.
      v2c data is selected by transport endpoint (data/<md5(community)>/<transport ID>.snmprec).
      The SNMPv3 device and the device with another community run as extra engines in the
      same process.
    * PerDevice: one responder process per device (the fallback in plan 2.2 and 7.2).

    Each measurement runs -Repeat times and the median is reported. SNMPv3 keys are random,
    live only in memory for the run, and snmpsim logs only at error level, because it writes
    the keys in clear text at info level. Results go to <OutputPath>/results.json.
    Linux only. Uses the limited sudo for the lab interface. Sends traffic only to 198.18.0.0/15.

.PARAMETER Mode
    Launch modes to measure.

.PARAMETER ScaleDeviceCount
    Numbers of extra v2c devices (copies of dist1 on 198.18.2.0/24) for the scale runs.

.PARAMETER Repeat
    How often each measurement runs. The report uses the median.

.PARAMETER OutputPath
    Folder for the data layout, responder logs and results.json.

.PARAMETER KeepNetwork
    Leave mira-lab0 and the blackhole route in place after the run.

.EXAMPLE
    pwsh -NoProfile -File ./poc/02-snmpsim-lab/Invoke-SnmpsimPoc.ps1

    Measures both modes with 20 and 60 extra devices, three times each.

.EXAMPLE
    pwsh -NoProfile -File ./poc/02-snmpsim-lab/Invoke-SnmpsimPoc.ps1 -Mode Single -ScaleDeviceCount 0 -Repeat 1

    A quick check of the single responder with the six hand-written devices only.
#>
[CmdletBinding()]
param(
    [ValidateSet('Single', 'PerDevice')]
    [string[]] $Mode = @('Single', 'PerDevice'),

    [ValidateRange(0, 200)]
    [int[]] $ScaleDeviceCount = @(20, 60),

    [ValidateRange(1, 20)]
    [int] $Repeat = 3,

    # No whitespace or quotes: Start-Process joins arguments with spaces, so either could inject snmpsim options.
    [ValidatePattern('^[^\s"'']+$')]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../out/poc02'),

    [switch] $KeepNetwork
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

if (-not $IsLinux) { throw 'The snmpsim lab PoC runs on Linux only.' }

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
$responderPath = Join-Path -Path $repositoryRoot -ChildPath '.venv/bin/snmpsim-command-responder'
$devicePath = Join-Path -Path $PSScriptRoot -ChildPath 'devices'
$outputRoot = [System.IO.Path]::GetFullPath($OutputPath)
$port = 1161
$labPrefix = '198.18.'
$v3User = 'mirapoc'

foreach ($tool in @('snmpget', 'snmpbulkwalk', 'ping')) {
    if (-not (Get-Command -Name $tool -CommandType Application -ErrorAction SilentlyContinue)) { throw "$tool is not installed." }
}
if (-not (Test-Path -LiteralPath $responderPath -PathType Leaf)) {
    throw 'snmpsim is not installed. Run: .venv/bin/pip install --require-hashes -r lab/requirements.txt'
}

function Get-PocRandomKey {
    # A random SNMPv3 key, 24 characters of base64url. It is never written to disk.
    [OutputType([string])]
    param()
    [Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(18)).Replace('+', '-').Replace('/', '_')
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
    if (-not $Address.StartsWith($labPrefix) -or -not ([ipaddress]$Address -as [ipaddress])) {
        throw "Address $Address is outside the lab range 198.18.0.0/15."
    }
    $second = [int]$Address.Split('.')[1]
    if ($second -notin 18, 19) { throw "Address $Address is outside the lab range 198.18.0.0/15." }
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

function Get-PocDevice {
    # The six hand-written devices plus $Extra copies of dist1 on 198.18.2.0/24.
    # printer2 accepts only the community 'private', a well-known default like 'public'.
    param([int] $Extra)
    $list = [System.Collections.Generic.List[object]]::new()
    $base = @(
        @('core1', '198.18.1.11', $false, 'public'), @('dist1', '198.18.1.12', $false, 'public'),
        @('dist2', '198.18.1.13', $false, 'public'), @('printer1', '198.18.1.14', $false, 'public'),
        @('server1', '198.18.1.15', $true, ''), @('printer2', '198.18.1.16', $false, 'private')
    )
    foreach ($entry in $base) {
        $text = Get-Content -LiteralPath (Join-Path -Path $devicePath -ChildPath "$($entry[0]).snmprec") -Raw
        $list.Add([pscustomobject]@{ Name = $entry[0]; Address = $entry[1]; IsV3 = $entry[2]; Community = $entry[3]; Text = $text })
    }
    $template = Get-Content -LiteralPath (Join-Path -Path $devicePath -ChildPath 'dist1.snmprec') -Raw
    for ($index = 1; $index -le $Extra; $index++) {
        $name = 'scale{0:d3}' -f $index
        $list.Add([pscustomobject]@{ Name = $name; Address = "198.18.2.$index"; IsV3 = $false; Community = 'public'; Text = $template.Replace('dist1', $name) })
    }
    $list
}

function Get-PocCommonArgument {
    param([string] $LogFile, [string] $CacheFolder)
    @("--cache-dir=$CacheFolder", "--logging-method=file:$LogFile", '--log-level=error')
}

function Get-PocV3Argument {
    param([hashtable] $Key)
    @("--v3-user=$v3User", '--v3-auth-proto=SHA', "--v3-auth-key=$($Key.Auth)", '--v3-priv-proto=AES', "--v3-priv-key=$($Key.Priv)")
}

function Build-PocLaunchPlan {
    # Writes the data layout for one mode and returns one entry per responder process.
    param([string] $LaunchMode, [object[]] $Device, [string] $Folder, [hashtable] $Key)
    if (Test-Path -LiteralPath $Folder) { Remove-Item -LiteralPath $Folder -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $Folder
    $cache = Join-Path -Path $Folder -ChildPath 'cache'
    $null = New-Item -ItemType Directory -Path $cache
    $plan = [System.Collections.Generic.List[object]]::new()
    if ($LaunchMode -eq 'Single') {
        $hash = [Convert]::ToHexString([System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::ASCII.GetBytes('public'))).ToLowerInvariant()
        $v2cFolder = Join-Path -Path $Folder -ChildPath 'data-v2c'
        $v3Folder = Join-Path -Path $Folder -ChildPath 'data-v3'
        $selected = Join-Path -Path $v2cFolder -ChildPath $hash
        $null = New-Item -ItemType Directory -Path $selected, $v3Folder
        # public.snmprec registers the community; a request it answers was not mapped to a device.
        Set-Content -LiteralPath (Join-Path -Path $v2cFolder -ChildPath 'public.snmprec') -Value '1.3.6.1.2.1.1.5.0|4|unmapped-endpoint'
        $arguments = [System.Collections.Generic.List[string]]::new()
        $arguments.AddRange([string[]](Get-PocCommonArgument -LogFile (Join-Path -Path $Folder -ChildPath 'responder.log') -CacheFolder $cache))
        $arguments.AddRange([string[]]@('--v3-engine-id=auto', "--data-dir=$v2cFolder"))
        $transport = 0
        foreach ($item in @($Device | Where-Object { $_.Community -eq 'public' })) {
            Set-Content -LiteralPath (Join-Path -Path $selected -ChildPath "1.3.6.1.6.1.1.$transport.snmprec") -Value $item.Text -NoNewline
            $arguments.Add("--agent-udpv4-endpoint=$($item.Address):$port")
            $transport++
        }
        foreach ($item in @($Device | Where-Object { -not $_.IsV3 -and $_.Community -ne 'public' })) {
            # Its own engine, whose data folder registers only its community. Requests with
            # 'public' then find no context and get no answer, as on a real device.
            $otherFolder = Join-Path -Path $Folder -ChildPath "data-$($item.Name)"
            $null = New-Item -ItemType Directory -Path $otherFolder
            Set-Content -LiteralPath (Join-Path -Path $otherFolder -ChildPath "$($item.Community).snmprec") -Value $item.Text -NoNewline
            $arguments.AddRange([string[]]@('--v3-engine-id=auto', "--data-dir=$otherFolder", "--agent-udpv4-endpoint=$($item.Address):$port"))
            $transport++
        }
        foreach ($item in @($Device | Where-Object { $_.IsV3 })) {
            # A second engine with its own USM user and data folder. Transport IDs count on across engines.
            Set-Content -LiteralPath (Join-Path -Path $v3Folder -ChildPath "1.3.6.1.6.1.1.$transport.snmprec") -Value $item.Text -NoNewline
            $arguments.AddRange([string[]]@('--v3-engine-id=auto', "--data-dir=$v3Folder"))
            $arguments.AddRange([string[]](Get-PocV3Argument -Key $Key))
            $arguments.Add("--agent-udpv4-endpoint=$($item.Address):$port")
            $transport++
        }
        $plan.Add([pscustomobject]@{ Name = 'single'; ArgumentList = $arguments.ToArray() })
    } else {
        foreach ($item in $Device) {
            $data = Join-Path -Path $Folder -ChildPath "data-$($item.Name)"
            $null = New-Item -ItemType Directory -Path $data
            $file = if ($item.IsV3) { '1.3.6.1.6.1.1.0.snmprec' } else { "$($item.Community).snmprec" }
            Set-Content -LiteralPath (Join-Path -Path $data -ChildPath $file) -Value $item.Text -NoNewline
            $arguments = [System.Collections.Generic.List[string]]::new()
            $arguments.AddRange([string[]](Get-PocCommonArgument -LogFile (Join-Path -Path $Folder -ChildPath "$($item.Name).log") -CacheFolder $cache))
            $arguments.Add("--data-dir=$data")
            if ($item.IsV3) { $arguments.AddRange([string[]](Get-PocV3Argument -Key $Key)) }
            $arguments.Add("--agent-udpv4-endpoint=$($item.Address):$port")
            $plan.Add([pscustomobject]@{ Name = $item.Name; ArgumentList = $arguments.ToArray() })
        }
    }
    $plan
}

function Invoke-PocResponder {
    # Starts every process of a launch plan and returns the process objects.
    param([object[]] $Plan, [string] $Folder)
    foreach ($entry in $Plan) {
        $parameters = @{
            FilePath               = $responderPath
            ArgumentList           = $entry.ArgumentList
            RedirectStandardOutput = Join-Path -Path $Folder -ChildPath "$($entry.Name).stdout.txt"
            RedirectStandardError  = Join-Path -Path $Folder -ChildPath "$($entry.Name).stderr.txt"
            PassThru               = $true
        }
        Start-Process @parameters
    }
}

function Stop-PocResponder {
    [CmdletBinding(SupportsShouldProcess)]
    param([object[]] $Process)
    foreach ($item in @($Process | Where-Object { $_ })) {
        if (-not $item.HasExited -and $PSCmdlet.ShouldProcess("snmpsim process $($item.Id)", 'Stop')) {
            $item.Kill()
            $null = $item.WaitForExit(10000)
        }
    }
}

function Get-PocClientArgument {
    # snmpget or snmpbulkwalk arguments for one device. Keys come from memory only.
    param([object] $Device, [hashtable] $Key, [double] $Timeout = 2, [int] $Retry = 0, [string] $AuthKey, [string] $PrivKey, [string] $Community)
    Assert-PocLabAddress -Address $Device.Address
    $arguments = [System.Collections.Generic.List[string]]::new()
    if ($Device.IsV3) {
        $auth = if ($AuthKey) { $AuthKey } else { $Key.Auth }
        $priv = if ($PrivKey) { $PrivKey } else { $Key.Priv }
        $arguments.AddRange([string[]]@('-v3', '-l', 'authPriv', '-u', $v3User, '-a', 'SHA', '-A', $auth, '-x', 'AES', '-X', $priv))
    } else {
        $arguments.AddRange([string[]]@('-v2c', '-c', $(if ($Community) { $Community } else { $Device.Community })))
    }
    $arguments.AddRange([string[]]@('-On', '-t', [string]$Timeout, '-r', [string]$Retry, "$($Device.Address):$port"))
    $arguments.ToArray()
}

function Invoke-PocClient {
    # Runs snmpget or snmpbulkwalk once and returns elapsed time, exit code and output.
    param([string] $Tool, [string[]] $ArgumentList, [string[]] $Oid)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $output = @(& $Tool @ArgumentList @Oid 2>&1 | ForEach-Object { [string]$_ })
    $watch.Stop()
    [pscustomobject]@{ Ms = [math]::Round($watch.Elapsed.TotalMilliseconds, 1); ExitCode = $LASTEXITCODE; Output = $output }
}

function Wait-PocReady {
    # Polls sysName on every device until all answer. Returns the time since $Since in milliseconds.
    param([object[]] $Device, [hashtable] $Key, [System.Diagnostics.Stopwatch] $Since, [int] $TimeoutSeconds = 180)
    $pending = [System.Collections.Generic.List[object]]::new()
    $pending.AddRange([object[]]$Device)
    while ($pending.Count -gt 0) {
        if ($Since.Elapsed.TotalSeconds -gt $TimeoutSeconds) {
            throw "Devices not ready after $TimeoutSeconds s: $(($pending | ForEach-Object -MemberName Name) -join ', ')"
        }
        foreach ($item in @($pending)) {
            # printer1 delays sysName on purpose, so it gets a longer timeout.
            $clientTimeout = if ($item.Name -eq 'printer1') { 3 } else { 1 }
            $result = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device $item -Key $Key -Timeout $clientTimeout) -Oid '1.3.6.1.2.1.1.5.0'
            if ($result.ExitCode -eq 0 -and ($result.Output -join ' ') -match "`"$([regex]::Escape($item.Name))`"") {
                $null = $pending.Remove($item)
            } elseif ($result.ExitCode -eq 0) {
                throw "Device $($item.Name) answered with the wrong data: $($result.Output -join ' ')"
            }
        }
    }
    [math]::Round($Since.Elapsed.TotalMilliseconds, 0)
}

function Get-PocMemoryMegabyte {
    # Sum of resident memory of the responder processes, from /proc.
    [OutputType([double])]
    param([object[]] $Process)
    $total = 0
    foreach ($item in $Process) {
        $status = Join-Path -Path '/proc' -ChildPath "$($item.Id)/status"
        $line = Get-Content -LiteralPath $status | Where-Object { $_ -like 'VmRSS:*' }
        $total += [int](($line -split '\s+')[1])
    }
    [math]::Round($total / 1024, 1)
}

function Invoke-PocParallelWalk {
    # Walks all given devices at the same time and returns the wall time in milliseconds.
    param([object[]] $Device, [hashtable] $Key, [string] $Root = '1.3.6.1.2.1')
    $jobs = foreach ($item in $Device) { , ([string[]](Get-PocClientArgument -Device $item -Key $Key -Timeout 5) + $Root) }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $results = $jobs | ForEach-Object -ThrottleLimit 128 -Parallel {
        $output = @(& snmpbulkwalk @_ 2>&1)
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Lines = $output.Count }
    }
    $watch.Stop()
    $failed = @($results | Where-Object { $_.ExitCode -ne 0 })
    if ($failed.Count -gt 0) { throw "$($failed.Count) of $(@($Device).Count) parallel walks failed." }
    [math]::Round($watch.Elapsed.TotalMilliseconds, 0)
}

function Measure-PocStall {
    # Walks core1 while printer1 (delayed records) is walked at the same time.
    param([object] $Core, [object] $Printer, [hashtable] $Key)
    $printerArguments = [string[]](Get-PocClientArgument -Device $Printer -Key $Key -Timeout 10) + '1.3.6.1.2.1.1'
    $job = Start-ThreadJob -ScriptBlock {
        $list = $using:printerArguments
        $null = & snmpbulkwalk @list 2>&1
    }
    Start-Sleep -Milliseconds 150
    $result = Invoke-PocClient -Tool 'snmpbulkwalk' -ArgumentList (Get-PocClientArgument -Device $Core -Key $Key -Timeout 10) -Oid '1.3.6.1.2.1'
    $null = $job | Wait-Job -Timeout 30
    $job | Remove-Job -Force
    $result.Ms
}

function Measure-PocBase {
    # All single-device measurements against a running lab with the six hand-written devices.
    param([object[]] $Device, [hashtable] $Key)
    $byName = @{}
    foreach ($item in $Device) { $byName[$item.Name] = $item }
    $core = $byName['core1']
    $printer = $byName['printer1']
    $server = $byName['server1']
    $other = $byName['printer2']
    $coreArguments = Get-PocClientArgument -Device $core -Key $Key -Timeout 5

    $walks = @(1..$Repeat | ForEach-Object { Invoke-PocClient -Tool 'snmpbulkwalk' -ArgumentList $coreArguments -Oid '1.3.6.1.2.1' })
    $lldpWalk = Invoke-PocClient -Tool 'snmpbulkwalk' -ArgumentList $coreArguments -Oid '1.0.8802.1.1.2.1.4.1.1.9'
    $gets = @(1..$Repeat | ForEach-Object { Invoke-PocClient -Tool 'snmpget' -ArgumentList $coreArguments -Oid '1.3.6.1.2.1.1.5.0' })
    $fast = @($Device | Where-Object { $_.Name -in 'core1', 'dist1', 'dist2', 'server1' })
    $parallel = @(1..$Repeat | ForEach-Object { Invoke-PocParallelWalk -Device $fast -Key $Key })
    $stall = @(1..$Repeat | ForEach-Object { Measure-PocStall -Core $core -Printer $printer -Key $Key })
    $printerArguments = Get-PocClientArgument -Device $printer -Key $Key -Timeout 5
    $delayed = @(1..([math]::Max($Repeat, 5)) | ForEach-Object { Invoke-PocClient -Tool 'snmpget' -ArgumentList $printerArguments -Oid '1.3.6.1.2.1.1.5.0' })

    # A dropped response (wait > 99999 ms) must time out without blocking other devices.
    $dropArguments = Get-PocClientArgument -Device $printer -Key $Key -Timeout 2
    $dropJob = Start-ThreadJob -ScriptBlock {
        $list = $using:dropArguments
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $output = @(& snmpget @list '1.3.6.1.2.1.25.1.1.0' 2>&1 | ForEach-Object { [string]$_ })
        [pscustomobject]@{ Ms = [math]::Round($watch.Elapsed.TotalMilliseconds, 1); ExitCode = $LASTEXITCODE; Output = $output }
    }
    Start-Sleep -Milliseconds 300
    $duringDrop = Invoke-PocClient -Tool 'snmpget' -ArgumentList $coreArguments -Oid '1.3.6.1.2.1.1.5.0'
    $drop = $dropJob | Wait-Job -Timeout 30 | Receive-Job
    $dropJob | Remove-Job -Force

    $v3Good = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device $server -Key $Key) -Oid '1.3.6.1.2.1.1.5.0'
    $wrong = Get-PocRandomKey
    $v3BadAuth = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device $server -Key $Key -AuthKey $wrong) -Oid '1.3.6.1.2.1.1.5.0'
    $v3BadPriv = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device $server -Key $Key -PrivKey $wrong) -Oid '1.3.6.1.2.1.1.5.0'
    $v2cOnV3 = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device ([pscustomobject]@{ Address = $server.Address; IsV3 = $false; Community = 'public' }) -Key $Key -Timeout 1) -Oid '1.3.6.1.2.1.1.5.0'

    $otherRight = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device $other -Key $Key) -Oid '1.3.6.1.2.1.1.5.0'
    $otherPublic = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device $other -Key $Key -Community 'public' -Timeout 1) -Oid '1.3.6.1.2.1.1.5.0'

    $unassigned = [pscustomobject]@{ Address = '198.18.1.200'; IsV3 = $false; Community = 'public' }
    $snmpUnassigned = Invoke-PocClient -Tool 'snmpget' -ArgumentList (Get-PocClientArgument -Device $unassigned -Key $Key -Timeout 2) -Oid '1.3.6.1.2.1.1.5.0'
    $pingAlive = Invoke-PocClient -Tool 'ping' -ArgumentList @('-c', '1', '-W', '1', $core.Address) -Oid @()
    $pingUnassigned = Invoke-PocClient -Tool 'ping' -ArgumentList @('-c', '1', '-W', '1', $unassigned.Address) -Oid @()

    [ordered]@{
        CoreWalkMs           = Get-PocMedian -Value $walks.Ms
        CoreWalkLines        = @($walks[0].Output).Count
        LldpNeighbors        = @($lldpWalk.Output | ForEach-Object { ($_ -split 'STRING: ')[-1].Trim('"') })
        CoreGetMs            = Get-PocMedian -Value $gets.Ms
        ParallelWalk4Ms      = Get-PocMedian -Value $parallel
        CoreWalkDuringSlowMs = Get-PocMedian -Value $stall
        DelayedGetMs         = [ordered]@{ Min = ($delayed.Ms | Measure-Object -Minimum).Minimum; Median = Get-PocMedian -Value $delayed.Ms; Max = ($delayed.Ms | Measure-Object -Maximum).Maximum }
        DroppedGet           = [ordered]@{ Ms = $drop.Ms; ExitCode = $drop.ExitCode; Output = $drop.Output -join ' ' }
        CoreGetDuringDropMs  = $duringDrop.Ms
        V3AuthPriv           = [ordered]@{ ExitCode = $v3Good.ExitCode; Output = $v3Good.Output -join ' ' }
        V3WrongAuthKey       = [ordered]@{ ExitCode = $v3BadAuth.ExitCode; Output = $v3BadAuth.Output -join ' ' }
        V3WrongPrivKey       = [ordered]@{ ExitCode = $v3BadPriv.ExitCode; Output = $v3BadPriv.Output -join ' ' }
        V2cOnV3Device        = [ordered]@{ Ms = $v2cOnV3.Ms; ExitCode = $v2cOnV3.ExitCode; Output = $v2cOnV3.Output -join ' ' }
        OtherCommunityRight  = [ordered]@{ ExitCode = $otherRight.ExitCode; Output = $otherRight.Output -join ' ' }
        OtherCommunityPublic = [ordered]@{ Ms = $otherPublic.Ms; ExitCode = $otherPublic.ExitCode; Output = $otherPublic.Output -join ' ' }
        SnmpUnassigned       = [ordered]@{ Ms = $snmpUnassigned.Ms; ExitCode = $snmpUnassigned.ExitCode; Output = $snmpUnassigned.Output -join ' ' }
        PingAssigned         = [ordered]@{ Ms = $pingAlive.Ms; ExitCode = $pingAlive.ExitCode }
        PingUnassigned       = [ordered]@{ Ms = $pingUnassigned.Ms; ExitCode = $pingUnassigned.ExitCode; Output = $pingUnassigned.Output -join ' ' }
    }
}

$key = @{ Auth = (Get-PocRandomKey); Priv = (Get-PocRandomKey) }
$null = New-Item -ItemType Directory -Path $outputRoot -Force
$results = [ordered]@{
    Date        = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    PowerShell  = $PSVersionTable.PSVersion.ToString()
    Os          = (Get-Content -LiteralPath '/etc/os-release' | Where-Object { $_ -like 'PRETTY_NAME=*' }).Split('=', 2)[1].Trim('"')
    Python      = (& (Join-Path -Path $repositoryRoot -ChildPath '.venv/bin/python') -I -c 'import sys; print(sys.version.split()[0])')
    Snmpsim     = (& (Join-Path -Path $repositoryRoot -ChildPath '.venv/bin/python') -I -c 'import importlib.metadata as m; print(", ".join(p + " " + m.version(p) for p in ("snmpsim", "pysnmp", "pyasn1", "cryptography")))')
    NetSnmp     = ((& snmpget --version 2>&1) -join ' ').Trim()
    Cpus        = [Environment]::ProcessorCount
    Repeat      = $Repeat
    Modes       = [ordered]@{}
}

$maxExtra = ($ScaleDeviceCount + 0 | Measure-Object -Maximum).Maximum
Initialize-PocNetwork -Address @(Get-PocDevice -Extra $maxExtra | ForEach-Object -MemberName Address)
$running = @()
try {
    foreach ($launchMode in $Mode) {
        $modeResult = [ordered]@{}
        $baseDevice = @(Get-PocDevice -Extra 0)
        $folder = Join-Path -Path $outputRoot -ChildPath "$launchMode-base"
        $plan = @(Build-PocLaunchPlan -LaunchMode $launchMode -Device $baseDevice -Folder $folder -Key $key)
        $startups = [System.Collections.Generic.List[double]]::new()
        for ($run = 1; $run -le $Repeat; $run++) {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $running = @(Invoke-PocResponder -Plan $plan -Folder $folder)
            $startups.Add((Wait-PocReady -Device $baseDevice -Key $key -Since $watch))
            if ($run -lt $Repeat) { Stop-PocResponder -Process $running; $running = @() }
        }
        Write-Information -MessageData "$launchMode, $($baseDevice.Count) devices: ready, measuring." -InformationAction Continue
        $modeResult['Base'] = [ordered]@{
            Devices   = $baseDevice.Count
            Processes = $plan.Count
            StartupMs = Get-PocMedian -Value $startups.ToArray()
            MemoryMB  = Get-PocMemoryMegabyte -Process $running
        }
        foreach ($entry in (Measure-PocBase -Device $baseDevice -Key $key).GetEnumerator()) { $modeResult['Base'][$entry.Key] = $entry.Value }
        Stop-PocResponder -Process $running
        $running = @()

        foreach ($extra in @($ScaleDeviceCount | Where-Object { $_ -gt 0 })) {
            $device = @(Get-PocDevice -Extra $extra)
            $folder = Join-Path -Path $outputRoot -ChildPath "$launchMode-$extra"
            $plan = @(Build-PocLaunchPlan -LaunchMode $launchMode -Device $device -Folder $folder -Key $key)
            $startups = [System.Collections.Generic.List[double]]::new()
            for ($run = 1; $run -le $Repeat; $run++) {
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                $running = @(Invoke-PocResponder -Plan $plan -Folder $folder)
                $startups.Add((Wait-PocReady -Device $device -Key $key -Since $watch))
                if ($run -lt $Repeat) { Stop-PocResponder -Process $running; $running = @() }
            }
            Write-Information -MessageData "$launchMode, $($device.Count) devices: ready, measuring." -InformationAction Continue
            $fast = @($device | Where-Object { $_.Name -ne 'printer1' })
            $modeResult["Scale$($device.Count)"] = [ordered]@{
                Devices        = $device.Count
                Processes      = $plan.Count
                StartupMs      = Get-PocMedian -Value $startups.ToArray()
                MemoryMB       = Get-PocMemoryMegabyte -Process $running
                ParallelWalkMs = Get-PocMedian -Value @(1..$Repeat | ForEach-Object { Invoke-PocParallelWalk -Device $fast -Key $key })
                ParallelWalked = $fast.Count
            }
            Stop-PocResponder -Process $running
            $running = @()
        }
        $results.Modes[$launchMode] = $modeResult
    }
    $json = $results | ConvertTo-Json -Depth 6
    Set-Content -LiteralPath (Join-Path -Path $outputRoot -ChildPath 'results.json') -Value $json
} finally {
    Stop-PocResponder -Process $running
    if (-not $KeepNetwork) { & (Join-Path -Path $PSScriptRoot -ChildPath 'Remove-SnmpsimPocNetwork.ps1') -Confirm:$false }
    # On every exit path, failed runs included: the keys must not have reached any file the run
    # wrote (logs, stdout, stderr, caches, results.json). Files that contain them are deleted.
    $files = @(Get-ChildItem -LiteralPath $outputRoot -Recurse -File)
    $leaks = @(@($files | Select-String -SimpleMatch -Pattern $key.Auth, $key.Priv -List | ForEach-Object -MemberName Path) +
        @($files | Where-Object { $_.FullName.Contains($key.Auth) -or $_.FullName.Contains($key.Priv) } | ForEach-Object -MemberName FullName)) | Sort-Object -Unique
    foreach ($leak in $leaks) { Remove-Item -LiteralPath $leak -Force }
    if (@($leaks).Count -gt 0) { throw "SNMPv3 keys found in $(@($leaks).Count) output files. They were deleted." }
    Write-Information -MessageData "Key scan: none of $($files.Count) output files contains the SNMPv3 keys." -InformationAction Continue
}
$json
