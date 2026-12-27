#Requires -Version 7.6
<#
.SYNOPSIS
    Starts a simulated network for the integration tests.
.DESCRIPTION
    Generates the data of a topology with New-MiraLabData.ps1, and then (plan section 7.2):

    1. creates the dummy interface mira-lab0 with one /32 address per device that answers ping, and a
       blackhole route for 198.18.0.0/15, so that every other lab address fails at once;
    2. starts the two snmpsim processes, which go on after this script ends;
    3. waits until every SNMP endpoint answers with each credential that it accepts.

    When the lab already runs, snmpsim is started again with new data, and only the addresses that differ
    are changed. So a second start gives the same lab, and another topology replaces the first one.

    The script runs only on Linux. It needs the packages of lab/requirements.txt, in .venv or on the PATH,
    and uses sudo only for ip commands on mira-lab0 and for the route. sudo must not ask for a password: run
    "sudo -v" first when it does. Before the first of these commands the script checks that every address is
    in 198.18.0.0/15, and that no other route covers a part of that range.

    snmpsim gets the lab credentials as command line arguments and file names, which other users of this
    machine can see. They must be canary values, and the generator checks that.

    After a failed start the logs stay in lab/out. Stop-MiraLab.ps1 cleans up.
.PARAMETER Topology
    The name of a file in lab/topologies, without .json. The topology large has no simulation.
.PARAMETER TimeoutSeconds
    How long the endpoints may take to answer. snmpsim needs about 10 seconds for the small topology.
.OUTPUTS
    An object with Topology, ManifestPath and ExpectedPath.
.EXAMPLE
    ./lab/Start-MiraLab.ps1 -Topology small

    Starts the small lab.
.EXAMPLE
    ./lab/Start-MiraLab.ps1 -Topology small-v2

    Changes a running small lab into its later version, for tests of the scan history.
#>
[CmdletBinding()]
[OutputType([pscustomobject])]
param(
    [ValidatePattern('\A[A-Za-z0-9-]+\z', ErrorMessage = '{0} is not the name of a file in lab/topologies, such as small.')]
    [string] $Topology = 'small',

    [ValidateRange(1, 600)]
    [int] $TimeoutSeconds = 120
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

if (-not $IsLinux) {
    throw 'The lab runs only on Linux, because it needs a dummy network interface.'
}

[string] $script:SysNameOid = '1.3.6.1.2.1.1.5.0'
[hashtable] $script:Program = @{ v2c = 'snmpsim-command-responder-lite'; v3 = 'snmpsim-command-responder' }

function Find-MiraLabProgramFolder {
    # The folder with snmpsim and its Python: .venv, or the PATH, as in CI.
    [OutputType([string])]
    param()
    [string[]] $folders = @(
        Join-Path -Path $PSScriptRoot -ChildPath '../.venv/bin'
        Get-Command -Name $Program['v3'] -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object -Process { [System.IO.Path]::GetDirectoryName($_.Source) }
    )
    foreach ($folder in $folders) {
        [string[]] $missing = @(@($Program.Values) + 'python' | Where-Object -FilterScript { -not (Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath $_) -PathType Leaf) })
        if ($missing.Count -eq 0) { return [System.IO.Path]::GetFullPath($folder) }
    }
    throw 'snmpsim is not installed. Run: .venv/bin/pip install --require-hashes -r lab/requirements.txt'
}

function Test-MiraLabAddress {
    # True for an IPv4 address in 198.18.0.0/15, written in the usual form and without a prefix length.
    [OutputType([bool])]
    param([Parameter(Mandatory)] [string] $Address)
    # Untyped: TryParse fills it.
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$parsed) -or $parsed.ToString() -cne $Address) { return $false }
    [byte[]] $octets = $parsed.GetAddressBytes()
    $octets.Count -eq 4 -and $octets[0] -eq 198 -and $octets[1] -in 18, 19
}

function Invoke-MiraLabIp {
    # One of the ip commands that the limited sudo of the dev container allows.
    [OutputType([System.Void])]
    param([Parameter(Mandatory)] [string[]] $ArgumentList)
    & sudo -n ip @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "sudo ip $($ArgumentList -join ' ') failed with exit code $LASTEXITCODE." }
}

function Sync-MiraLabNetwork {
    # Creates what is missing, and removes the addresses that the topology does not have.
    [OutputType([System.Void])]
    param([Parameter(Mandatory)] [string[]] $Address)
    [string[]] $showAddress = @('-j', 'addr', 'show')
    [string[]] $showRoute = @('route', 'show', '198.18.0.0/15')
    # Untyped: $null means that the interface does not exist.
    $link = & ip @showAddress | ConvertFrom-Json | Where-Object -Property ifname -CEQ -Value 'mira-lab0'
    [string[]] $present = @(if ($link) { $link.addr_info | Where-Object -Property family -CEQ -Value 'inet' | ForEach-Object -Process { "$($_.local)/$($_.prefixlen)" } })
    [string[]] $wanted = @($Address | ForEach-Object -Process { "$_/32" })

    if (-not $link) { Invoke-MiraLabIp -ArgumentList @('link', 'add', 'mira-lab0', 'type', 'dummy') }
    Invoke-MiraLabIp -ArgumentList @('link', 'set', 'mira-lab0', 'up')
    if (-not ((& ip @showRoute) -match '\Ablackhole ')) {
        Invoke-MiraLabIp -ArgumentList @('route', 'add', 'blackhole', '198.18.0.0/15')
    }
    foreach ($item in ($present | Where-Object -FilterScript { $_ -cnotin $wanted })) { Invoke-MiraLabIp -ArgumentList @('addr', 'del', $item, 'dev', 'mira-lab0') }
    foreach ($item in ($wanted | Where-Object -FilterScript { $_ -cnotin $present })) { Invoke-MiraLabIp -ArgumentList @('addr', 'add', $item, 'dev', 'mira-lab0') }
}

function Get-MiraLabArgument {
    # The snmpsim arguments for the endpoints of one process, in the order of the manifest.
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [ValidateSet('v2c', 'v3')] [string] $Process,
        [Parameter(Mandatory)] [object[]] $Endpoint,
        [Parameter(Mandatory)] [int] $Port,
        [Parameter(Mandatory)] [hashtable] $Account,
        [Parameter(Mandatory)] [string] $OutputFolder
    )
    "--cache-dir=$OutputFolder/cache-$Process"
    "--logging-method=file:$OutputFolder/$Process.log"
    # At info level snmpsim logs SNMPv3 passwords in clear text.
    '--log-level=error'
    if ($Process -ceq 'v2c') { '--v2c-arch' }
    [string] $dataPath = ''
    foreach ($item in $Endpoint) {
        # The endpoints of one device follow each other and share one engine.
        if ($item['dataPath'] -cne $dataPath) {
            $dataPath = $item['dataPath']
            if ($Process -ceq 'v3') { '--v3-engine-id=auto' }
            "--data-dir=$OutputFolder/$dataPath"
            if ($Process -ceq 'v3') {
                # The manifest names the SNMPv3 credential first.
                [hashtable] $user = $Account[$item['credentials'][0]]
                "--v3-user=$($user['UserName'])"
                "--v3-auth-proto=$($user['AuthProtocol'])"
                "--v3-auth-key=$($user['AuthPassword'])"
                "--v3-priv-proto=$($user['PrivacyProtocol'])"
                "--v3-priv-key=$($user['PrivacyPassword'])"
            }
        }
        "--agent-udpv4-endpoint=$($item['address']):$Port"
    }
}

function Wait-MiraLabEndpoint {
    # Returns when every request has the right answer. Bound ports are not enough: the first answer can
    # take more than a second.
    [OutputType([System.Void])]
    param(
        [Parameter(Mandatory)] [hashtable[]] $Request,
        [Parameter(Mandatory)] [hashtable] $SysName,
        [Parameter(Mandatory)] [hashtable] $ProcessId,
        [Parameter(Mandatory)] [int] $Port,
        [Parameter(Mandatory)] [int] $TimeoutSeconds,
        [Parameter(Mandatory)] [string] $ProgramFolder,
        [Parameter(Mandatory)] [string] $OutputFolder
    )
    [System.Diagnostics.Stopwatch] $clock = [System.Diagnostics.Stopwatch]::StartNew()
    [string] $python = Join-Path -Path $ProgramFolder -ChildPath 'python'
    [string[]] $clientArguments = @(Join-Path -Path $PSScriptRoot -ChildPath 'snmp_client.py')
    [hashtable[]] $pending = $Request
    while ($true) {
        [hashtable] $work = @{ port = $Port; timeoutSeconds = 1; requests = $pending }
        # Over standard input, so that no credential shows in the process list.
        [string] $json = ConvertTo-Json -InputObject $work -Depth 5 -Compress | & $python @clientArguments
        if ($LASTEXITCODE -ne 0) { throw "lab/snmp_client.py failed with exit code $LASTEXITCODE." }
        [System.Collections.IDictionary] $answers = $json | ConvertFrom-Json -AsHashtable

        foreach ($item in ($pending | Where-Object -FilterScript { $answers[$_['id']]['status'] -ceq 'answer' })) {
            [string] $name = $answers[$item['id']]['varbinds'][0][1]
            if ($name -cne $SysName[$item['address']]) {
                throw "$($item['id']) answers as '$name', not as '$($SysName[$item['address']])', so snmpsim serves the data of another endpoint."
            }
        }
        $pending = @($pending | Where-Object -FilterScript { $answers[$_['id']]['status'] -cne 'answer' })
        if ($pending.Count -eq 0) { return }

        foreach ($process in $ProcessId.Keys) {
            # A process that ended but was not cleaned up yet has no command line.
            if (-not (Get-Process -Id $ProcessId[$process] -ErrorAction SilentlyContinue | Where-Object -Property CommandLine)) {
                throw "The $process process of snmpsim ended before the lab was ready. See $OutputFolder/$process.log and $OutputFolder/$process.output.txt."
            }
        }
        if ($clock.Elapsed.TotalSeconds -gt $TimeoutSeconds) {
            [string] $list = @($pending | ForEach-Object -Process { "$($_['id']) ($($answers[$_['id']]['message']))" }) -join ', '
            throw "The lab was not ready after $TimeoutSeconds seconds. No answer from: $list. See the logs in $OutputFolder."
        }
        Start-Sleep -Milliseconds 200
    }
}

# Everything is checked before a process or the network changes. Only the files in lab/out are new by then.
[string] $programFolder = Find-MiraLabProgramFolder
[string] $topologyPath = Join-Path -Path $PSScriptRoot -ChildPath "topologies/$Topology.json"
[pscustomobject] $generated = & (Join-Path -Path $PSScriptRoot -ChildPath 'New-MiraLabData.ps1') -Topology $topologyPath
[string] $outputFolder = [System.IO.Path]::GetDirectoryName($generated.ManifestPath)
[System.Collections.IDictionary] $manifest = [System.IO.File]::ReadAllText($generated.ManifestPath) | ConvertFrom-Json -AsHashtable
foreach ($address in @($manifest['addresses']) + @($manifest['endpoints'] | ForEach-Object -Process { $_['address'] })) {
    if (-not (Test-MiraLabAddress -Address $address)) { throw "$address is outside the lab range 198.18.0.0/15." }
}
# A route to a part of the range, for example of a VPN, wins over the blackhole route. Probes to unassigned
# lab addresses would then leave this machine.
[string[]] $showRange = @('route', 'show', 'root', '198.18.0.0/15')
[string[]] $foreignRoutes = @(& ip @showRange | Where-Object -FilterScript { $_ -cnotmatch '\Ablackhole 198\.18\.0\.0/15( |\z)' })
if ($foreignRoutes.Count -gt 0) {
    throw "Another route already uses the lab range 198.18.0.0/15: $(@($foreignRoutes | ForEach-Object -Process { $_.Trim() }) -join ', '). Remove it before you start the lab."
}

[hashtable] $sets = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'credentials.psd1')
[hashtable] $account = @{}
# Only these four: the generator has checked that they are canary values.
foreach ($set in @('scan', 'other')) {
    foreach ($version in @('v3', 'v2c')) { $account[$sets[$set][$version]['Name']] = $sets[$set][$version] }
}
[hashtable] $sysName = @{}
foreach ($device in ([System.IO.File]::ReadAllText($topologyPath) | ConvertFrom-Json -AsHashtable)['devices']) {
    if ($device['snmp']) { foreach ($address in $device['snmp']['addresses']) { $sysName[$address] = $device['snmp']['sysName'] } }
}

& (Join-Path -Path $PSScriptRoot -ChildPath 'Stop-MiraLab.ps1') -KeepNetwork
Sync-MiraLabNetwork -Address $manifest['addresses']

[hashtable] $processIds = @{}
foreach ($process in @('v2c', 'v3')) {
    [object[]] $endpoints = @($manifest['endpoints'] | Where-Object -FilterScript { $_['process'] -ceq $process })
    if ($endpoints.Count -eq 0) { continue }
    [hashtable] $argumentParameters = @{
        Process      = $process
        Endpoint     = $endpoints
        Port         = $manifest['port']
        Account      = $account
        OutputFolder = $outputFolder
    }
    # Start-Process would tie snmpsim to this PowerShell process: it copies the output itself, and without
    # redirection snmpsim would hold the output of the caller open. The arguments go as a list, so the
    # shell does not interpret them. setsid keeps snmpsim running when the terminal closes.
    [string[]] $shellArguments = @(
        '-c', 'setsid "$@" > "$0" 2>&1 < /dev/null & echo $!'
        "$outputFolder/$process.output.txt"
        Join-Path -Path $programFolder -ChildPath $Program[$process]
        Get-MiraLabArgument @argumentParameters
    )
    $processIds[$process] = [int](& sh @shellArguments)
    Write-Verbose -Message "Started $($Program[$process]) for $($endpoints.Count) endpoints, process $($processIds[$process])."
}

[hashtable[]] $requests = @(foreach ($endpoint in $manifest['endpoints']) {
        foreach ($name in $endpoint['credentials']) {
            @{ id = "$($endpoint['address']) $name"; address = $endpoint['address']; credential = $account[$name]; get = $SysNameOid }
        }
    })
[hashtable] $waitParameters = @{
    Request        = $requests
    SysName        = $sysName
    ProcessId      = $processIds
    Port           = $manifest['port']
    TimeoutSeconds = $TimeoutSeconds
    ProgramFolder  = $programFolder
    OutputFolder   = $outputFolder
}
Wait-MiraLabEndpoint @waitParameters
Write-Verbose -Message "The lab $Topology is ready: $($manifest['addresses'].Count) addresses and $($manifest['endpoints'].Count) SNMP endpoints."

$generated
