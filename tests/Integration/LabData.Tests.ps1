# Integration test of the lab itself (plan section 7.2): lab/Start-MiraLab.ps1 and lab/Stop-MiraLab.ps1
# work, the data of lab/New-MiraLabData.ps1 loads in snmpsim, every device answers only the credentials
# that it is meant to accept, and the slow device drops one walk while the others keep answering. The
# client is pysnmp, through lab/snmp_client.py. No MIRA code runs here.
#
# Linux only. Needs snmpsim from lab/requirements.txt in .venv and the limited sudo for mira-lab0.
# Sends SNMP only to the lab range, on mira-lab0. It uses the lab in lab/out, one topology after the
# other. Afterwards it starts the topology that ran before, or stops the lab when none did.
#
# Run it with ./build/build.ps1 -Task IntegrationTest, or alone:
#   Invoke-Pester -Path ./tests/Integration/LabData.Tests.ps1 -Output Detailed

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:labFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab'
    $script:manifestPath = Join-Path -Path $labFolder -ChildPath 'out/lab.manifest.json'

    function Get-TestLabState {
        # What is there of the lab: the /32 addresses on mira-lab0, the blackhole route and the snmpsim
        # processes. Address is $null without the interface. Reads CommandLine once: it becomes $null when a
        # process ends.
        $link = & ip -j addr show | ConvertFrom-Json | Where-Object -Property ifname -CEQ -Value 'mira-lab0'
        [pscustomobject]@{
            Address     = $link ? @($link.addr_info | Where-Object -Property family -CEQ -Value 'inet' | ForEach-Object -Process { "$($_.local)/$($_.prefixlen)" }) : $null
            HasRoute    = [bool]((& ip route show '198.18.0.0/15') -match '\Ablackhole ')
            ResponderId = @(Get-Process | Where-Object -FilterScript { "$($_.CommandLine)".Contains("--cache-dir=$labFolder/out/cache-") } | ForEach-Object -Process { $_.Id })
        }
    }

    $script:earlierTopology = $null
    if ($IsLinux -and (Get-TestLabState).ResponderId.Count -gt 0) {
        $script:earlierTopology = ([System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json).topology
    }
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
    if ($earlierTopology) {
        $null = & "$labFolder/Start-MiraLab.ps1" -Topology $earlierTopology
    } elseif ($IsLinux) {
        & "$labFolder/Stop-MiraLab.ps1"
    }
}

Describe 'lab/Start-MiraLab.ps1 and lab/Stop-MiraLab.ps1' -Skip:(-not $IsLinux) {
    It 'starts, starts again without a second copy, stops completely, and starts again' {
        $null = & "$labFolder/Start-MiraLab.ps1" -Topology small
        $first = Get-TestLabState
        $null = & "$labFolder/Start-MiraLab.ps1" -Topology small
        $second = Get-TestLabState
        & "$labFolder/Stop-MiraLab.ps1"
        $stopped = Get-TestLabState
        $null = & "$labFolder/Start-MiraLab.ps1" -Topology small
        $third = Get-TestLabState

        $wanted = @(([System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json).addresses | ForEach-Object -Process { "$_/32" } | Sort-Object)
        $wanted.Count | Should-Be 39
        foreach ($state in @($first, $second, $third)) {
            Assert-MiraTestSequence -Actual @($state.Address | Sort-Object) -Expected $wanted
            $state.HasRoute | Should-BeTrue
            $state.ResponderId.Count | Should-Be 2
        }
        @($second.ResponderId | Where-Object -FilterScript { $_ -in $first.ResponderId }).Count | Should-Be 0
        $stopped.Address | Should-BeNull
        $stopped.HasRoute | Should-BeFalse
        $stopped.ResponderId.Count | Should-Be 0
    }
}

Describe 'The generated data of <Name> in snmpsim' -Skip:(-not $IsLinux) -ForEach @(
    @{ Name = 'small' }
    @{ Name = 'small-v2' }
    @{ Name = 'small-nolldp' }
) {
    BeforeAll {
        $script:repositoryRoot = Get-MiraTestRepositoryRoot
        $script:binFolder = Join-Path -Path $repositoryRoot -ChildPath '.venv/bin'
        $script:labPath = Join-Path -Path $labFolder -ChildPath 'out'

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

        $topologyPath = Join-Path -Path $repositoryRoot -ChildPath "lab/topologies/$Name.json"
        $generated = & "$labFolder/Start-MiraLab.ps1" -Topology $Name
        $script:manifest = [System.IO.File]::ReadAllText($generated.ManifestPath) | ConvertFrom-Json -AsHashtable
        $script:topology = [System.IO.File]::ReadAllText($topologyPath) | ConvertFrom-Json -AsHashtable
        $script:sets = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repositoryRoot -ChildPath 'lab/credentials.psd1')
        $script:credentials = [ordered]@{}
        foreach ($set in @('scan', 'other')) {
            foreach ($version in @('v3', 'v2c')) { $credentials[$sets[$set][$version]['Name']] = $sets[$set][$version] }
        }
        $script:sysName = '1.3.6.1.2.1.1.5.0'
        $script:entity = '1.3.6.1.2.1.47.1.1.1.1'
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
