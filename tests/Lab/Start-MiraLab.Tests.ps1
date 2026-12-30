# Tests of lab/Start-MiraLab.ps1 and lab/Stop-MiraLab.ps1 (plan section 7.2). They run a copy of lab/ under
# TestDrive. The functions sudo and ip simulate the network, and small shell scripts stand in for the
# snmpsim programs and for Python, so no test changes the real network or sends anything.
# tests/Integration/LabData.Tests.ps1 runs the real ones.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:labSource = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab'
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'The lab scripts outside Linux' -Skip:$IsLinux {
    It '<_> refuses to run' -ForEach @('Start-MiraLab.ps1', 'Stop-MiraLab.ps1') {
        $path = Join-Path -Path $labSource -ChildPath $_
        { & $path } | Should-Throw -ExceptionMessage '*only on Linux*'
    }
}

Describe 'The lab scripts' -Skip:(-not $IsLinux) {
    BeforeAll {
        # Both replace the real commands: PowerShell finds a function before a program.
        function sudo {
            # Changes the simulated network, and fails like the kernel when a thing is there twice or not at all.
            $text = $args -join ' '
            $network.Calls.Add($text)
            $done = $false
            if ($network.Refuse -and $text -clike $network.Refuse) {
                $done = $false
            } elseif ($text -ceq '-n ip link add mira-lab0 type dummy') {
                $done = -not $network.Link
                $network.Link = $true
            } elseif ($text -ceq '-n ip link set mira-lab0 up') {
                $done = $network.Link
            } elseif ($text -ceq '-n ip link del mira-lab0') {
                $done = $network.Link
                $network.Link = $false
                $network.Addresses.Clear()
            } elseif ($text -ceq '-n ip route add blackhole 198.18.0.0/15') {
                $done = -not $network.Route
                $network.Route = $true
            } elseif ($text -ceq '-n ip route del blackhole 198.18.0.0/15') {
                $done = $network.Route
                $network.Route = $false
            } elseif ($text -cmatch '\A-n ip addr add (198\.1[89]\.[0-9]+\.[0-9]+)/32 dev mira-lab0\z') {
                $done = $network.Link -and -not $network.Addresses.Contains($Matches[1])
                if ($done) { $network.Addresses.Add($Matches[1]) }
            } elseif ($text -cmatch '\A-n ip addr del (198\.1[89]\.[0-9]+\.[0-9]+)/32 dev mira-lab0\z') {
                $done = $network.Addresses.Remove($Matches[1])
            }
            $global:LASTEXITCODE = $done ? 0 : 2
        }

        function ip {
            # Shows the simulated network in the output format of iproute2.
            $global:LASTEXITCODE = 0
            switch -CaseSensitive ($args -join ' ') {
                '-j addr show' {
                    $links = @(
                        @{ ifname = 'lo'; addr_info = @(@{ family = 'inet'; local = '127.0.0.1'; prefixlen = 8 }) }
                        if ($network.Link) {
                            @{
                                ifname    = 'mira-lab0'
                                addr_info = @(
                                    foreach ($address in $network.Addresses) { @{ family = 'inet'; local = $address; prefixlen = 32 } }
                                    @{ family = 'inet6'; local = 'fe80::1'; prefixlen = 64 }
                                )
                            }
                        }
                    )
                    ConvertTo-Json -InputObject $links -Depth 5 -Compress
                }
                'route show 198.18.0.0/15' { if ($network.Route) { 'blackhole 198.18.0.0/15 ' } }
                # Also shows the routes to a part of the range.
                'route show root 198.18.0.0/15' {
                    if ($network.Route) { 'blackhole 198.18.0.0/15 ' }
                    if ($network.ForeignRoute) { $network.ForeignRoute }
                }
                default { throw "The test does not know: ip $_" }
            }
        }

        function Get-TestJson {
            param([string] $Path)
            [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
        }

        function Write-TestProgram {
            param([string] $Name, [string] $Text)
            $path = Join-Path -Path $binFolder -ChildPath $Name
            [System.IO.File]::WriteAllText($path, "#!/bin/sh`n$($Text.Replace("`r`n", "`n"))`n")
            & chmod 755 $path
        }

        function Write-TestAnswer {
            # What the stand-in for Python answers: every endpoint gives the name of its device, for every
            # credential. Change alters the answers first. The ids are those of Start-MiraLab.ps1.
            param([string[]] $Topology = @('small', 'small-v2'), [scriptblock] $Change = {})
            $answers = @{}
            foreach ($name in $Topology) {
                foreach ($device in (Get-TestJson -Path "$labFolder/topologies/$name.json")['devices']) {
                    if (-not $device['snmp']) { continue }
                    foreach ($address in $device['snmp']['addresses']) {
                        foreach ($credential in @('lab-v3', 'lab-v2c', 'lab-v3-other', 'lab-v2c-other')) {
                            $answers["$address $credential"] = @{ status = 'answer'; message = ''; varbinds = @(, @('1.3.6.1.2.1.1.5.0', $device['snmp']['sysName'])) }
                        }
                    }
                }
            }
            & $Change $answers
            [System.IO.File]::WriteAllText("$binFolder/answers.json", (ConvertTo-Json -InputObject $answers -Depth 6 -Compress))
        }

        function Get-TestResponder {
            # The running stand-ins for snmpsim of this test. Reads CommandLine once: it becomes $null when a
            # process ends.
            @(Get-Process | Where-Object -FilterScript { "$($_.CommandLine)".Contains("$binFolder/snmpsim-command-responder") })
        }

        function Wait-TestResponder {
            # Both stand-ins for snmpsim have written their files. Start-MiraLab.ps1 does not wait for that,
            # because the stand-in for Python answers at once.
            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            foreach ($program in @('snmpsim-command-responder', 'snmpsim-command-responder-lite')) {
                while (-not (Test-Path -LiteralPath "$binFolder/$program.ready")) {
                    if ($clock.Elapsed.TotalSeconds -gt 30) { throw "The stand-in $program did not start." }
                    Start-Sleep -Milliseconds 20
                }
            }
        }

        function Get-TestArgument {
            # The arguments that a stand-in for snmpsim received.
            param([string] $Program)
            Wait-TestResponder
            [System.IO.File]::ReadAllLines("$binFolder/$Program.arguments")
        }

        function Use-TestManifestAddress {
            # Makes the generator of the copy write another address into the manifest.
            param([string] $Old, [string] $New)
            Move-Item -LiteralPath "$labFolder/New-MiraLabData.ps1" -Destination "$labFolder/Original.ps1"
            [System.IO.File]::WriteAllText("$labFolder/New-MiraLabData.ps1", @"
param([string] `$Topology)
`$result = & "`$PSScriptRoot/Original.ps1" -Topology `$Topology
[System.IO.File]::WriteAllText(`$result.ManifestPath, [System.IO.File]::ReadAllText(`$result.ManifestPath).Replace('$Old', '$New'))
`$result
"@)
        }

        $script:testNumber = 0
    }

    BeforeEach {
        $script:testNumber++
        $script:testRoot = Join-Path -Path $TestDrive -ChildPath "repository $testNumber"
        $script:labFolder = Join-Path -Path $testRoot -ChildPath 'lab'
        $script:binFolder = Join-Path -Path $testRoot -ChildPath '.venv/bin'
        $script:outFolder = Join-Path -Path $labFolder -ChildPath 'out'
        $null = New-Item -ItemType Directory -Path $labFolder, $binFolder
        foreach ($item in @('Start-MiraLab.ps1', 'Stop-MiraLab.ps1', 'New-MiraLabData.ps1', 'credentials.psd1', 'snmp_client.py', 'schema', 'topologies')) {
            Copy-Item -LiteralPath (Join-Path -Path $labSource -ChildPath $item) -Destination $labFolder -Recurse
        }
        $script:start = Join-Path -Path $labFolder -ChildPath 'Start-MiraLab.ps1'
        $script:stop = Join-Path -Path $labFolder -ChildPath 'Stop-MiraLab.ps1'
        $script:network = [pscustomobject]@{
            Link = $false; Route = $false; ForeignRoute = ''; Refuse = ''
            Addresses = [System.Collections.Generic.List[string]]::new(); Calls = [System.Collections.Generic.List[string]]::new()
        }

        # They end by themselves after a minute, also when a test cannot stop them.
        foreach ($program in @('snmpsim-command-responder', 'snmpsim-command-responder-lite')) {
            Write-TestProgram -Name $program -Text @'
printf '%s\n' "$@" > "$0.arguments"
for option in "$@"; do
    case "$option" in
        --cache-dir=*) mkdir -p "${option#--cache-dir=}" ;;
        --logging-method=file:*) : > "${option#--logging-method=file:}" ;;
    esac
done
: > "$0.ready"
i=0
while [ "$i" -lt 60 ]; do sleep 1; i=$((i + 1)); done
'@
        }
        Write-TestProgram -Name 'python' -Text @'
printf '%s\n' "$@" > "$0.arguments"
cat > "$0.input"
cat "$(dirname "$0")/answers.json"
'@
        Write-TestAnswer
    }

    AfterEach {
        Get-TestResponder | ForEach-Object -Process { $_.Kill() }
    }

    Context 'Start-MiraLab.ps1' {
        It 'sets up the network of the topology and returns the paths of the results' {
            $result = & $start -Topology small

            $manifest = Get-TestJson -Path $result.ManifestPath
            $result.Topology | Should-Be 'small'
            $result.ManifestPath | Should-BeString "$outFolder/lab.manifest.json" -CaseSensitive
            Test-Path -LiteralPath $result.ExpectedPath -PathType Leaf | Should-BeTrue
            Assert-MiraTestSequence -Actual $network.Calls[0..2] -Expected @(
                '-n ip link add mira-lab0 type dummy', '-n ip link set mira-lab0 up', '-n ip route add blackhole 198.18.0.0/15'
            )
            $network.Addresses.Count | Should-Be 39
            Assert-MiraTestSequence -Actual @($network.Addresses) -Expected $manifest['addresses']
        }

        It 'starts both snmpsim programs with the endpoints in the order of the manifest' {
            $result = & $start -Topology small

            $manifest = Get-TestJson -Path $result.ManifestPath
            @(Get-TestResponder).Count | Should-Be 2
            foreach ($case in @(@{ Process = 'v2c'; Program = 'snmpsim-command-responder-lite' }, @{ Process = 'v3'; Program = 'snmpsim-command-responder' })) {
                $arguments = Get-TestArgument -Program $case.Program
                $wanted = @($manifest['endpoints'] | Where-Object -FilterScript { $_['process'] -ceq $case.Process } | ForEach-Object -Process { "--agent-udpv4-endpoint=$($_['address']):1161" })
                Assert-MiraTestSequence -Actual @($arguments | Where-Object -FilterScript { $_ -clike '--agent-udpv4-endpoint=*' }) -Expected $wanted
                # At info level snmpsim logs SNMPv3 passwords.
                $arguments -ccontains '--log-level=error' | Should-BeTrue
                $arguments -ccontains "--logging-method=file:$outFolder/$($case.Process).log" | Should-BeTrue
                $arguments -ccontains "--cache-dir=$outFolder/cache-$($case.Process)" | Should-BeTrue
            }
        }

        It 'gives each SNMPv3 device its own engine, data and user' {
            $null = & $start -Topology small

            $lite = Get-TestArgument -Program 'snmpsim-command-responder-lite'
            @($lite | Where-Object -FilterScript { $_ -clike '--data-dir=*' -or $_ -clike '--v*' }) -join ' ' | Should-BeString "--v2c-arch --data-dir=$outFolder/snmpsim/v2c" -CaseSensitive
            $full = Get-TestArgument -Program 'snmpsim-command-responder'
            $devices = @((Get-TestJson -Path "$labFolder/topologies/small.json")['devices'] | Where-Object -FilterScript { $_['snmp'] -and $_['snmp']['accepts'].Contains('v3') })
            foreach ($device in $devices) {
                $first = [array]::IndexOf($full, "--data-dir=$outFolder/snmpsim/v3/$($device['name'])")
                $password = ($device['snmp']['accepts']['v3'] -ceq 'scan') ? 'MIRA-CANARY-lab-v3-auth' : 'MIRA-CANARY-lab-v3-other-auth'
                Assert-MiraTestSequence -Actual $full[($first - 1)..($first + 6)] -Expected @(
                    '--v3-engine-id=auto', "--data-dir=$outFolder/snmpsim/v3/$($device['name'])", '--v3-user=mira-lab', '--v3-auth-proto=SHA256', "--v3-auth-key=$password"
                    '--v3-priv-proto=AES128', '--v3-priv-key=MIRA-CANARY-lab-v3-privacy', "--agent-udpv4-endpoint=$($device['snmp']['addresses'][0]):1161"
                )
            }
        }

        It 'asks every endpoint for its name with each credential that it accepts, over standard input' {
            $result = & $start -Topology small

            $manifest = Get-TestJson -Path $result.ManifestPath
            $wanted = @(foreach ($endpoint in $manifest['endpoints']) { foreach ($credential in $endpoint['credentials']) { "$($endpoint['address']) $credential" } })
            $work = Get-TestJson -Path "$binFolder/python.input"
            Assert-MiraTestSequence -Actual @($work['requests'] | ForEach-Object -Process { "$($_['address']) $($_['credential']['Name'])" }) -Expected $wanted
            @($work['requests'] | Where-Object -FilterScript { $_['get'] -cne '1.3.6.1.2.1.1.5.0' }).Count | Should-Be 0
            $work['port'] | Should-Be 1161
            (Get-TestArgument -Program 'python') -join ' ' | Should-BeString "$labFolder/snmp_client.py" -CaseSensitive
        }

        It 'shows no password or community, also with -Verbose' {
            $output = & $start -Topology small -Verbose *>&1 | Out-String

            $output | Should-MatchString 'lab.manifest.json'
            $output.Contains('MIRA-CANARY') | Should-BeFalse
        }

        It 'does not add an address or a process twice when the lab already runs' {
            $null = & $start -Topology small
            $before = @(Get-TestResponder | ForEach-Object -Process { $_.Id })
            $network.Calls.Clear()

            $null = & $start -Topology small

            Assert-MiraTestSequence -Actual @($network.Calls) -Expected @('-n ip link set mira-lab0 up')
            $network.Addresses.Count | Should-Be 39
            $after = @(Get-TestResponder | ForEach-Object -Process { $_.Id })
            $after.Count | Should-Be 2
            @($after | Where-Object -FilterScript { $_ -in $before }).Count | Should-Be 0
        }

        It 'changes only the addresses that differ when it starts another topology' {
            $null = & $start -Topology small
            $network.Calls.Clear()

            $result = & $start -Topology small-v2

            $wanted = (Get-TestJson -Path $result.ManifestPath)['addresses']
            Assert-MiraTestSequence -Actual @($network.Addresses | Sort-Object) -Expected @($wanted | Sort-Object)
            $network.Calls.Count | Should-BeLessThan 10
        }

        It 'starts again after a stop' {
            $null = & $start -Topology small
            & $stop

            $null = & $start -Topology small

            $network.Addresses.Count | Should-Be 39
            $network.Route | Should-BeTrue
            @(Get-TestResponder).Count | Should-Be 2
        }

        It 'changes nothing when the <Where> hold <New>' -ForEach @(
            # 198.18.10.101 is a host without SNMP, 198.18.1.11 a switch.
            @{ Where = 'addresses'; Old = '"198.18.10.101"'; New = '"192.0.2.1"' }
            @{ Where = 'addresses'; Old = '"198.18.10.101"'; New = '"198.17.255.255"' }
            @{ Where = 'addresses'; Old = '"198.18.10.101"'; New = '"198.20.0.0"' }
            @{ Where = 'addresses'; Old = '"198.18.10.101"'; New = '"198.18.10.101/8"' }
            @{ Where = 'addresses'; Old = '"198.18.10.101"'; New = '"198.18.2571"' }
            @{ Where = 'endpoints'; Old = '"address": "198.18.1.11"'; New = '"address": "192.0.2.1"' }
        ) {
            Use-TestManifestAddress -Old $Old -New $New

            { & $start -Topology small } | Should-Throw -ExceptionMessage '*outside the lab range 198.18.0.0/15*'

            # Otherwise the case would not test what it says.
            [System.IO.File]::ReadAllText("$outFolder/lab.manifest.json").Contains($New) | Should-BeTrue
            $network.Calls.Count | Should-Be 0
            @(Get-TestResponder).Count | Should-Be 0
        }

        It 'accepts an address in the upper half of the lab range' {
            Use-TestManifestAddress -Old '"198.18.10.101"' -New '"198.19.255.254"'

            $null = & $start -Topology small

            $network.Addresses.Contains('198.19.255.254') | Should-BeTrue
        }

        It 'changes nothing when another route covers a part of the lab range' {
            # It would win over the blackhole route, so a probe could leave this machine.
            $network.ForeignRoute = '198.18.0.0/16 dev tun0 scope link '

            { & $start -Topology small } | Should-Throw -ExceptionMessage '*198.18.0.0/16 dev tun0*'

            $network.Calls.Count | Should-Be 0
            @(Get-TestResponder).Count | Should-Be 0
        }

        It 'uses only the credentials that the generator has checked' {
            $path = "$labFolder/credentials.psd1"
            $extra = "extra = @{ v3 = @{ Name = 'lab-v3'; UserName = 'mira-lab'; AuthProtocol = 'SHA256'; AuthPassword = 'MIRA-CANARY-unchecked'; PrivacyProtocol = 'AES128'; PrivacyPassword = 'MIRA-CANARY-unchecked' } }"
            [System.IO.File]::WriteAllText($path, [System.IO.File]::ReadAllText($path).Replace('    other = @{', "    $extra`n    other = @{"))
            (Import-PowerShellDataFile -LiteralPath $path).ContainsKey('extra') | Should-BeTrue

            $null = & $start -Topology small

            (Get-TestArgument -Program 'snmpsim-command-responder') -join ' ' | Should-NotMatchString 'unchecked'
        }

        It 'refuses the topology <Name>' -ForEach @(
            @{ Name = 'large'; Message = '*never simulated*' }
            @{ Name = '../topologies/small'; Message = '*name of a file in lab/topologies*' }
            @{ Name = 'missing'; Message = '*missing.json*' }
        ) {
            { & $start -Topology $Name } | Should-Throw -ExceptionMessage $Message
            $network.Calls.Count | Should-Be 0
        }

        It 'says how to install snmpsim when it is missing' {
            Remove-Item -LiteralPath "$binFolder/snmpsim-command-responder-lite"

            { & $start -Topology small } | Should-Throw -ExceptionMessage '*pip install --require-hashes -r lab/requirements.txt*'

            $network.Calls.Count | Should-Be 0
        }

        It 'refuses to run without .venv, also when snmpsim is on the PATH' {
            # Another snmpsim could have another version than the pinned one.
            $otherFolder = Join-Path -Path $testRoot -ChildPath 'python-bin'
            Move-Item -LiteralPath $binFolder -Destination $otherFolder
            $previousPath = $env:PATH
            try {
                $env:PATH = "$otherFolder$([System.IO.Path]::PathSeparator)$previousPath"
                { & $start -Topology small } | Should-Throw -ExceptionMessage '*python3 -m venv .venv*'
            } finally {
                $env:PATH = $previousPath
            }
            $network.Calls.Count | Should-Be 0
        }

        It 'stops with the command that sudo refused, and starts no snmpsim' {
            $network.Refuse = '-n ip route add *'

            { & $start -Topology small } | Should-Throw -ExceptionMessage '*sudo ip route add blackhole 198.18.0.0/15 failed with exit code 2*'

            @(Get-TestResponder).Count | Should-Be 0
        }

        It 'names the endpoints that do not answer in time, without a secret' {
            Write-TestAnswer -Change { param($answers) $answers['198.18.1.2 lab-v2c'] = @{ status = 'timeout'; message = 'No SNMP response received'; varbinds = @() } }

            $failure = { & $start -Topology small -TimeoutSeconds 1 } | Should-Throw -ExceptionMessage '*198.18.1.2 lab-v2c*No SNMP response received*'

            "$failure".Contains('198.18.1.12') | Should-BeFalse
            "$failure".Contains('MIRA-CANARY') | Should-BeFalse
        }

        It 'stops when an endpoint answers with the name of another device' {
            Write-TestAnswer -Change { param($answers) $answers['198.18.1.2 lab-v2c']['varbinds'][0][1] = 'unmapped-endpoint' }

            { & $start -Topology small } | Should-Throw -ExceptionMessage '*198.18.1.2 lab-v2c*unmapped-endpoint*'
        }

        It 'names the log when snmpsim ends before the lab is ready' {
            Write-TestProgram -Name 'snmpsim-command-responder' -Text 'echo "cannot bind" >&2; exit 1'
            Write-TestAnswer -Change { param($answers) foreach ($answer in $answers.Values) { $answer['status'] = 'timeout' } }

            { & $start -Topology small } | Should-Throw -ExceptionMessage "*$outFolder/v3.output.txt*"

            [System.IO.File]::ReadAllText("$outFolder/v3.output.txt") | Should-MatchString 'cannot bind'
        }
    }

    Context 'Stop-MiraLab.ps1' {
        It 'ends snmpsim and removes its logs and caches and the network, but keeps the generated data' {
            $null = & $start -Topology small
            Wait-TestResponder
            foreach ($name in @('v2c.log', 'v3.log', 'v2c.output.txt', 'v3.output.txt', 'cache-v2c', 'cache-v3')) { Test-Path -LiteralPath "$outFolder/$name" | Should-BeTrue }
            $network.Calls.Clear()

            & $stop

            @(Get-TestResponder).Count | Should-Be 0
            Assert-MiraTestSequence -Actual @(Get-ChildItem -LiteralPath $outFolder | Sort-Object -Property Name | ForEach-Object -Process { $_.Name }) -Expected @('expected.json', 'lab.manifest.json', 'snmpsim')
            Assert-MiraTestSequence -Actual @($network.Calls) -Expected @('-n ip route del blackhole 198.18.0.0/15', '-n ip link del mira-lab0')
        }

        It 'does nothing when no lab runs, also a second time' {
            & $stop
            & $stop

            $network.Calls.Count | Should-Be 0
        }

        It 'keeps the network with -KeepNetwork' {
            $null = & $start -Topology small
            $network.Calls.Clear()

            & $stop -KeepNetwork

            $network.Calls.Count | Should-Be 0
            @(Get-TestResponder).Count | Should-Be 0
        }

        It 'leaves a process alone that only mentions the snmpsim of this lab' {
            $other = [System.Diagnostics.Process]::Start('sh', [string[]]@('-c', "sleep 20; : $binFolder/snmpsim-command-responder --cache-dir=$outFolder/cache-v3"))
            try {
                & $stop
                $other.HasExited | Should-BeFalse
            } finally {
                $other.Kill($true)
            }
        }

        It 'goes on when a process ends while it looks for snmpsim' {
            # PowerShell reads the command line again each time, and gives $null once the process has ended.
            $ended = [System.Diagnostics.Process]::Start('true')
            $ended.WaitForExit()
            $reads = [System.Collections.Generic.List[int]]::new()
            $commandLine = "snmpsim-command-responder --cache-dir=$outFolder/cache-v3"
            $getter = { $reads.Add(1); if ($reads.Count -eq 1) { $commandLine } }.GetNewClosure()
            $process = [pscustomobject]@{ Id = $ended.Id } | Add-Member -MemberType ScriptProperty -Name CommandLine -Value $getter -PassThru
            Mock -CommandName Get-Process -MockWith { $process }

            & $stop

            Should -Invoke -CommandName Get-Process -Times 1
            $network.Calls.Count | Should-Be 0
        }

        It 'leaves an snmpsim that belongs to something else alone' {
            $other = Start-Process -FilePath "$binFolder/snmpsim-command-responder" -ArgumentList "--cache-dir=$TestDrive/other/cache-v3" -PassThru
            $null = & $start -Topology small

            & $stop

            Assert-MiraTestSequence -Actual @(Get-TestResponder | ForEach-Object -Process { $_.Id }) -Expected @($other.Id)
        }
    }
}
