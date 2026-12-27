# Integration test of the lab itself (plan section 7.2): the data of lab/New-MiraLabData.ps1 loads in
# snmpsim, every device answers only the credentials that it is meant to accept, and the slow device
# drops one walk while the others keep answering. The client is pysnmp, through lab/snmp_client.py. No
# MIRA code runs here.
#
# Linux only. Needs snmpsim from lab/requirements.txt in .venv and the limited sudo for mira-lab0.
# Sends SNMP only to the lab range, on mira-lab0, and removes the lab network afterwards when it
# created it. It starts snmpsim itself, because lab/Start-MiraLab.ps1 comes with P4.3.
#
# Run it by hand until P4.4 adds the IntegrationTest task:
#   Invoke-Pester -Path ./tests/Integration/LabData.Tests.ps1 -Output Detailed

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'The generated data of <Name> in snmpsim' -Skip:(-not $IsLinux) -ForEach @(
    @{ Name = 'small' }
    @{ Name = 'small-v2' }
    @{ Name = 'small-nolldp' }
) {
    BeforeAll {
        # What AfterAll cleans up. Set first, so that it never sees the values of the topology before.
        $script:responders = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        $script:addedAddresses = [System.Collections.Generic.List[string]]::new()
        $script:createdNetwork = $false
        $script:createdRoute = $false

        $script:repositoryRoot = Get-MiraTestRepositoryRoot
        $script:binFolder = Join-Path -Path $repositoryRoot -ChildPath '.venv/bin'
        if (-not (Test-Path -LiteralPath "$binFolder/snmpsim-command-responder-lite" -PathType Leaf)) {
            throw 'snmpsim is not installed. Run: .venv/bin/pip install --require-hashes -r lab/requirements.txt'
        }
        $script:labPath = Join-Path -Path $TestDrive -ChildPath "lab-$Name"
        # Start-Process joins arguments with spaces, so whitespace or quotes could inject snmpsim options.
        if ($labPath -notmatch '\A[^\s"'']+\z') {
            throw "The lab folder $labPath must not contain whitespace or quotes."
        }

        function Invoke-TestSudoIp {
            # One of the ip commands the limited sudo allows for the lab interface.
            param([string[]] $ArgumentList)
            & sudo -n ip @ArgumentList
            if ($LASTEXITCODE -ne 0) {
                throw "sudo ip $($ArgumentList -join ' ') failed with exit code $LASTEXITCODE."
            }
        }

        function Invoke-TestSnmpClient {
            # Runs the requests at the same time, and returns the results by id.
            param([hashtable[]] $Request, [double] $TimeoutSeconds = 2)
            $work = @{ port = $manifest['port']; timeoutSeconds = $TimeoutSeconds; requests = $Request }
            $answer = ConvertTo-Json -InputObject $work -Depth 5 -Compress | & "$binFolder/python" (Join-Path -Path $repositoryRoot -ChildPath 'lab/snmp_client.py')
            if ($LASTEXITCODE -ne 0) {
                throw "lab/snmp_client.py failed with exit code $LASTEXITCODE."
            }
            $answer | ConvertFrom-Json -AsHashtable
        }

        function Invoke-TestResponder {
            # Starts one of the two snmpsim programs and returns its process.
            param([string] $Program, [string] $Log, [string[]] $ArgumentList)
            [hashtable] $processParameters = @{
                FilePath               = "$binFolder/$Program"
                ArgumentList           = @("--cache-dir=$labPath/cache-$Log", "--logging-method=file:$labPath/$Log.log", '--log-level=error') + $ArgumentList
                RedirectStandardOutput = "$labPath/$Log.stdout.txt"
                RedirectStandardError  = "$labPath/$Log.stderr.txt"
                PassThru               = $true
                WhatIf                 = $false
                Confirm                = $false
            }
            Start-Process @processParameters
        }

        $topologyPath = Join-Path -Path $repositoryRoot -ChildPath "lab/topologies/$Name.json"
        $generated = & (Join-Path -Path $repositoryRoot -ChildPath 'lab/New-MiraLabData.ps1') -Topology $topologyPath -OutputPath $labPath
        $script:manifest = [System.IO.File]::ReadAllText($generated.ManifestPath) | ConvertFrom-Json -AsHashtable
        $script:topology = [System.IO.File]::ReadAllText($topologyPath) | ConvertFrom-Json -AsHashtable
        $script:sets = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath 'lab/credentials.psd1')
        $script:credentials = [ordered]@{}
        foreach ($set in @('scan', 'other')) {
            foreach ($version in @('v3', 'v2c')) { $credentials[$sets[$set][$version]['Name']] = $sets[$set][$version] }
        }
        $script:sysName = '1.3.6.1.2.1.1.5.0'
        $script:entity = '1.3.6.1.2.1.47.1.1.1.1'

        # The lab network: one /32 per address on mira-lab0, and the blackhole route, so that an
        # unassigned lab address fails at once.
        $null = & ip link show dev mira-lab0 2>&1
        $script:createdNetwork = $LASTEXITCODE -ne 0
        if ($createdNetwork) {
            Invoke-TestSudoIp -ArgumentList @('link', 'add', 'mira-lab0', 'type', 'dummy')
        }
        Invoke-TestSudoIp -ArgumentList @('link', 'set', 'mira-lab0', 'up')
        $script:createdRoute = -not (& ip route show '198.18.0.0/15' | Select-String -SimpleMatch -Pattern 'blackhole')
        if ($createdRoute) {
            Invoke-TestSudoIp -ArgumentList @('route', 'add', 'blackhole', '198.18.0.0/15')
        }
        # Only what this test adds is removed afterwards.
        $present = (& ip -o -4 addr show dev mira-lab0) -join "`n"
        foreach ($address in $manifest['addresses']) {
            if ($address -notmatch '\A198\.1[89]\.') {
                throw "Address $address is outside the lab range 198.18.0.0/15."
            }
            if ($present -notmatch "inet $([regex]::Escape($address))/32 ") {
                Invoke-TestSudoIp -ArgumentList @('addr', 'add', "$address/32", 'dev', 'mira-lab0')
                $addedAddresses.Add($address)
            }
        }

        # The two processes of plan section 7.2.
        $endpoints = @($manifest['endpoints'] | Where-Object -FilterScript { $_['process'] -ceq 'v2c' })
        [string[]] $liteArguments = @(
            '--v2c-arch'
            "--data-dir=$labPath/$($endpoints[0]['dataPath'])"
            foreach ($endpoint in $endpoints) { "--agent-udpv4-endpoint=$($endpoint['address']):$($manifest['port'])" }
        )
        $responders.Add((Invoke-TestResponder -Program 'snmpsim-command-responder-lite' -Log 'v2c' -ArgumentList $liteArguments))
        [string[]] $fullArguments = @(foreach ($endpoint in @($manifest['endpoints'] | Where-Object -FilterScript { $_['process'] -ceq 'v3' })) {
                # Each of these devices has one address, so one engine per endpoint.
                $user = $credentials[@($endpoint['credentials'] | Where-Object -FilterScript { $_ -clike 'lab-v3*' })[0]]
                '--v3-engine-id=auto', "--data-dir=$labPath/$($endpoint['dataPath'])"
                "--v3-user=$($user['UserName'])", "--v3-auth-proto=$($user['AuthProtocol'])", "--v3-auth-key=$($user['AuthPassword'])"
                "--v3-priv-proto=$($user['PrivacyProtocol'])", "--v3-priv-key=$($user['PrivacyPassword'])"
                "--agent-udpv4-endpoint=$($endpoint['address']):$($manifest['port'])"
            })
        $responders.Add((Invoke-TestResponder -Program 'snmpsim-command-responder' -Log 'v3' -ArgumentList $fullArguments))

        # Ready when every endpoint answers with each credential that it accepts.
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        [hashtable[]] $pending = @(foreach ($endpoint in $manifest['endpoints']) {
                foreach ($credential in $endpoint['credentials']) {
                    @{ id = "$($endpoint['address']) $credential"; address = $endpoint['address']; credential = $credentials[$credential]; get = $sysName }
                }
            })
        while ($pending.Count -gt 0) {
            $stopped = @($responders | Where-Object -Property HasExited)
            if ($clock.Elapsed.TotalSeconds -gt 120 -or $stopped.Count -gt 0) {
                throw "The lab did not get ready: $(@($pending | ForEach-Object -Process { $_['id'] }) -join ', ') did not answer, and $($stopped.Count) of the 2 snmpsim processes stopped."
            }
            $answers = Invoke-TestSnmpClient -Request $pending
            $pending = @($pending | Where-Object -FilterScript { $answers[$_['id']]['status'] -cne 'answer' })
        }
    }

    AfterAll {
        foreach ($process in $responders) {
            if (-not $process.HasExited) { $process.Kill($true) }
            $process.WaitForExit()
        }
        # Every step is tried, so one failure does not leave the rest of the network behind.
        $commands = [System.Collections.Generic.List[string[]]]::new()
        foreach ($address in $addedAddresses) { $commands.Add([string[]]@('addr', 'del', "$address/32", 'dev', 'mira-lab0')) }
        if ($createdRoute) { $commands.Add([string[]]@('route', 'del', 'blackhole', '198.18.0.0/15')) }
        if ($createdNetwork) { $commands.Add([string[]]@('link', 'del', 'mira-lab0')) }
        [string[]] $failures = @(foreach ($command in $commands) {
                try { Invoke-TestSudoIp -ArgumentList $command } catch [System.Management.Automation.RuntimeException] { $_.Exception.Message }
            })
        if ($failures.Count -gt 0) { throw "The lab network was not removed completely. $($failures -join ' ')" }
    }

    It 'answers on every endpoint with exactly the credentials that the device accepts' {
        [hashtable[]] $requests = @(foreach ($endpoint in $manifest['endpoints']) {
                foreach ($credential in $credentials.Keys) {
                    @{ id = "$($endpoint['address']) $credential"; address = $endpoint['address']; credential = $credentials[$credential]; get = $sysName }
                }
            })
        $answers = Invoke-TestSnmpClient -Request $requests

        $requests.Count | Should-Be 64
        [string[]] $wrong = @(foreach ($endpoint in $manifest['endpoints']) {
                $device = $topology['devices'] | Where-Object -FilterScript { $_['name'] -ceq $endpoint['device'] }
                # The oracle is the topology, not the manifest.
                [string[]] $accepted = @(foreach ($version in @('v3', 'v2c')) {
                        if ($device['snmp']['accepts'][$version]) { $sets[$device['snmp']['accepts'][$version]][$version]['Name'] }
                    })
                foreach ($credential in $credentials.Keys) {
                    $answer = $answers["$($endpoint['address']) $credential"]
                    $value = ($answer['status'] -ceq 'answer') ? $answer['varbinds'][0][1] : $null
                    $wanted = ($credential -cin $accepted) ? $device['snmp']['sysName'] : $null
                    if ($value -cne $wanted) { "$($device['name']) $($endpoint['address']) ${credential}: $($answer['status']) $value" }
                }
            })
        $wrong -join '; ' | Should-Be ''
    }

    It 'refuses a wrong SNMPv3 password, and gives no answer to a wrong community or version' {
        [hashtable] $address = @{}
        foreach ($endpoint in $manifest['endpoints']) { $address[$endpoint['device']] = $endpoint['address'] }
        $answers = Invoke-TestSnmpClient -Request @(
            @{ id = 'srv-3'; address = $address['srv-3']; credential = $credentials['lab-v3']; get = $sysName }
            @{ id = 'acc-5'; address = $address['acc-5']; credential = $credentials['lab-v3']; get = $sysName }
            @{ id = 'prn-2'; address = $address['prn-2']; credential = $credentials['lab-v2c']; get = $sysName }
            @{ id = 'dist-1'; address = $address['dist-1']; credential = $credentials['lab-v2c']; get = $sysName }
            @{ id = 'core-1'; address = $address['core-1']; credential = $credentials['lab-v3']; get = $sysName }
        )

        foreach ($name in @('srv-3', 'acc-5')) {
            $answers[$name]['status'] | Should-Be 'error'
            $answers[$name]['message'] | Should-MatchString 'digest'
        }
        foreach ($name in @('prn-2', 'dist-1', 'core-1')) { $answers[$name]['status'] | Should-Be 'timeout' }
    }

    It 'gives every record of every file in a walk' {
        # The two trees of a file. The next test reads the second one of the slow device, in parts.
        [hashtable[]] $requests = @(foreach ($endpoint in $manifest['endpoints']) {
                foreach ($root in (($endpoint['device'] -ceq 'acc-4') ? @('1.0.8802') : @('1.0.8802', '1.3.6'))) {
                    @{ id = "$($endpoint['address']) $root"; address = $endpoint['address']; credential = $credentials[$endpoint['credentials'][0]]; walk = $root }
                }
            })
        $answers = Invoke-TestSnmpClient -Request $requests -TimeoutSeconds 30

        foreach ($endpoint in $manifest['endpoints']) {
            $folder = Join-Path -Path $labPath -ChildPath $endpoint['dataPath']
            $file = @(Get-ChildItem -LiteralPath $folder -Recurse -File -Filter "$($endpoint['transportId']).snmprec")[0]
            [string[]] $oids = @([System.IO.File]::ReadAllLines($file.FullName) | ForEach-Object -Process { ($_ -split '\|')[0] })
            foreach ($root in @('1.0.8802', '1.3.6')) {
                $answer = $answers["$($endpoint['address']) $root"]
                if ($null -eq $answer) { continue }
                $answer['status'] | Should-Be 'answer'
                [string[]] $found = @($answer['varbinds'] | ForEach-Object -Process { $_[0] })
                $found -join ' ' | Should-BeString (@($oids | Where-Object -FilterScript { $_.StartsWith("$root.") }) -join ' ') -CaseSensitive
            }
        }
        $answers.Count | Should-Be 31
    }

    It 'drops only the walk over one record of the slow device, while every other device keeps answering' {
        $slow = @($manifest['endpoints'] | Where-Object -FilterScript { $_['device'] -ceq 'acc-4' })[0]
        # The subtrees that MIRA reads (plan Appendix A) before the dropped one. The last is right before it.
        [string[]] $healthy = @(
            '1.0.8802.1.1.2.1.3', '1.0.8802.1.1.2.1.4.1.1', '1.3.6.1.2.1.1', '1.3.6.1.2.1.2.2.1', '1.3.6.1.2.1.4', '1.3.6.1.2.1.17.1.1', '1.3.6.1.2.1.31.1.1.1',
            "$entity.5", "$entity.11"
        )
        [hashtable[]] $requests = @(
            @{ id = 'dropped'; address = $slow['address']; credential = $credentials['lab-v2c']; walk = "$entity.13" }
            foreach ($root in $healthy) { @{ id = "slow $root"; address = $slow['address']; credential = $credentials['lab-v2c']; walk = $root } }
            foreach ($endpoint in $manifest['endpoints']) {
                if ($endpoint['device'] -cne 'acc-4') {
                    @{ id = $endpoint['address']; address = $endpoint['address']; credential = $credentials[$endpoint['credentials'][0]]; walk = '1.3.6.1.2.1.1' }
                }
            }
        )
        $answers = Invoke-TestSnmpClient -Request $requests -TimeoutSeconds 5

        $answers['dropped']['status'] | Should-Be 'timeout'
        $answers['dropped']['varbinds'].Count | Should-Be 0
        @($answers.Keys | Where-Object -FilterScript { $_ -cne 'dropped' -and $answers[$_]['status'] -cne 'answer' }) -join ', ' | Should-Be ''
        $answers["slow $entity.11"]['varbinds'][0][1] | Should-Be 'LAB000008'
        foreach ($endpoint in $manifest['endpoints']) {
            if ($endpoint['device'] -cne 'acc-4') { $answers[$endpoint['address']]['varbinds'].Count | Should-Be 7 }
        }
    }
}

Describe 'lab/snmp_client.py' -Skip:(-not $IsLinux) {
    It 'sends nothing when one of the addresses is outside the lab range' {
        $root = Get-MiraTestRepositoryRoot
        $credential = @{ Community = 'MIRA-CANARY-client-test' }
        $work = @{
            port = 1161; timeoutSeconds = 1; requests = @(
                @{ id = 'a'; address = '198.18.1.1'; credential = $credential; get = '1.3.6.1.2.1.1.5.0' }
                @{ id = 'b'; address = '192.0.2.1'; credential = $credential; get = '1.3.6.1.2.1.1.5.0' }
            )
        }

        $output = ConvertTo-Json -InputObject $work -Depth 5 -Compress | & "$root/.venv/bin/python" "$root/lab/snmp_client.py" 2>&1

        $LASTEXITCODE | Should-Be 1
        # The message and nothing else: no result for the first address.
        "$output" | Should-BeString '192.0.2.1 is outside the lab range 198.18.0.0/15.' -CaseSensitive
    }
}
