# Integration test of the SnmpWalk worker against the PoC lab: the P3.1 smoke test (plan section
# 5.6, PoC 1 and PoC 2). It runs the real worker through Invoke-MiraWorker, in a loop and in
# parallel runspaces, against snmpsim with the hand-written devices of poc/02-snmpsim-lab and
# poc/01-sharpsnmplib. They have answers that the generated lab does not give.
#
# Linux only. Needs snmpsim from lab/requirements.txt in .venv and the limited sudo for mira-lab0.
# It starts an snmpsim of its own, on addresses of its own, so it runs with and without the lab of
# lab/Start-MiraLab.ps1. Sends SNMP only to 198.18.1.0/24, on mira-lab0. Afterwards it removes the
# addresses that it added, and the lab network only when it created it. The credentials are canary
# values (plan section 7.6). The lab folder under TestDrive holds the community in file names, as
# snmpsim needs (plan section 7.2), so the canary search covers MIRA_HOME, the results, the log
# entries, the streams and $Error, not that folder.
#
# Run it with ./build/build.ps1 -Task IntegrationTest, or alone:
#   Invoke-Pester -Path ./tests/Integration/SnmpWalk.Tests.ps1 -Output Detailed

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'SnmpWalk worker against the PoC lab' -Skip:(-not $IsLinux) {
    BeforeAll {
        $script:repositoryRoot = Get-MiraTestRepositoryRoot
        $responderPath = Join-Path -Path $repositoryRoot -ChildPath '.venv/bin/snmpsim-command-responder'
        if (-not (Test-Path -LiteralPath $responderPath -PathType Leaf)) {
            throw 'snmpsim is not installed. Run: .venv/bin/pip install --require-hashes -r lab/requirements.txt'
        }
        $script:labPath = Join-Path -Path $TestDrive -ChildPath 'lab'
        # Start-Process joins arguments with spaces, so whitespace or quotes could inject snmpsim options.
        if ($labPath -notmatch '\A[^\s"'']+\z') {
            throw "The lab folder $labPath must not contain whitespace or quotes."
        }

        $script:communityText = 'MIRA-CANARY-community-p31'
        $script:authText = 'MIRA-CANARY-auth-p31'
        $script:privacyText = 'MIRA-CANARY-privacy-p31'
        # No secret outside ASCII: snmpsim stores keys as ISO-8859-1 (pyasn1), MIRA sends UTF-8.
        # Addresses that no topology in lab/topologies uses, so these tests run next to the lab. The data
        # of core1, dist1 and types1 names the older addresses of the PoC. MIRA contacts none of those.
        $script:address = @{
            core1    = '198.18.1.111'
            dist1    = '198.18.1.112'
            printer1 = '198.18.1.114'
            server1  = '198.18.1.115'
            types1   = '198.18.1.117'
            # One router on two addresses.
            router1a = '198.18.1.119'
            router1b = '198.18.1.120'
        }
        $script:unassigned = '198.18.1.200'
        $script:malformed = '198.18.1.118'
        $script:deviceFile = @{
            core1    = Join-Path -Path $repositoryRoot -ChildPath 'poc/02-snmpsim-lab/devices/core1.snmprec'
            dist1    = Join-Path -Path $repositoryRoot -ChildPath 'poc/02-snmpsim-lab/devices/dist1.snmprec'
            printer1 = Join-Path -Path $repositoryRoot -ChildPath 'poc/02-snmpsim-lab/devices/printer1.snmprec'
            server1  = Join-Path -Path $repositoryRoot -ChildPath 'poc/02-snmpsim-lab/devices/server1.snmprec'
            types1   = Join-Path -Path $repositoryRoot -ChildPath 'poc/01-sharpsnmplib/devices/types1.snmprec'
        }
        $script:system = '1.3.6.1.2.1.1'
        $script:lldpRemote = '1.0.8802.1.1.2.1.4.1.1'
        $script:mib2 = '1.3.6.1.2.1'
        $script:hostResources = '1.3.6.1.2.1.25'
        $script:allEntries = [System.Collections.Generic.List[hashtable]]::new()
        $script:allResults = [System.Collections.Generic.List[object]]::new()

        function Assert-TestLabAddress {
            param([string] $Address)
            if (-not $Address.StartsWith('198.18.1.')) {
                throw "Address $Address is outside the lab subnet 198.18.1.0/24."
            }
        }

        function Invoke-TestSudoIp {
            # One of the ip commands the limited sudo allows for the lab interface.
            param([string[]] $ArgumentList)
            & sudo -n ip @ArgumentList
            if ($LASTEXITCODE -ne 0) {
                throw "sudo ip $($ArgumentList -join ' ') failed with exit code $LASTEXITCODE."
            }
        }

        function Get-TestRecordOid {
            # The OIDs of a device file under the roots: the oracle for a walk.
            param([string] $Device, [string[]] $Root)
            foreach ($line in @(Get-Content -LiteralPath $deviceFile[$Device])) {
                $oid = $line.Split('|')[0]
                if (@($Root | Where-Object { $oid.StartsWith("$_.") }).Count -gt 0) {
                    $oid
                }
            }
        }

        function Get-TestCredential {
            param([hashtable] $Parameter)
            InModuleScope $MiraModuleName -Parameters @{ Parameter = $Parameter } {
                param([hashtable] $Parameter)
                # An AuthNoPriv credential warns with SNMP_NO_PRIVACY: expected here.
                New-MiraSnmpCredential @Parameter 3> $null
            }
        }

        function Invoke-TestWorker {
            # Runs the worker on one or more addresses with one credential: a probe without Root,
            # else walks. Returns the results, the queued entries and the time taken.
            param(
                [string[]] $Address,
                [pscustomobject] $SnmpCredential,
                [string[]] $Root = @(),
                [hashtable] $Snmp = @{},
                [bool] $Parallel = $false
            )
            foreach ($entry in $Address) {
                Assert-TestLabAddress -Address $entry
            }
            [hashtable] $arguments = @{ Address = $Address; SnmpCredential = $SnmpCredential; Root = $Root; Snmp = $Snmp; Parallel = $Parallel }
            $run = InModuleScope $MiraModuleName -Parameters $arguments {
                param([string[]] $Address, [pscustomobject] $SnmpCredential, [string[]] $Root, [hashtable] $Snmp, [bool] $Parallel)
                $config = Get-MiraConfiguration
                $config['Snmp']['Port'] = 1161
                foreach ($key in $Snmp.Keys) {
                    $config['Snmp'][$key] = $Snmp[$key]
                }
                $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
                [hashtable[]] $items = @(
                    foreach ($entry in $Address) {
                        [hashtable] $itemParameters = @{ Address = $entry; SnmpCredential = $SnmpCredential; Config = $config; LogQueue = $queue }
                        if ($Root.Count -gt 0) {
                            $itemParameters['Root'] = $Root
                        } else {
                            $itemParameters['Probe'] = $true
                        }
                        New-MiraSnmpWorkItem @itemParameters
                    }
                )
                $watch = [System.Diagnostics.Stopwatch]::StartNew()
                [object[]] $results = @(Invoke-MiraWorker -Name 'SnmpWalk' -InputObject $items -ThrottleLimit 16 -Parallel:$Parallel)
                [pscustomobject]@{
                    Results   = @($results | Sort-Object -Property Address)
                    Entries   = @($queue.ToArray())
                    ElapsedMs = $watch.ElapsedMilliseconds
                }
            }
            $allEntries.AddRange([hashtable[]]@($run.Entries))
            $allResults.AddRange([object[]]@($run.Results))
            $run
        }

        # The lab network: one /32 per device on mira-lab0, and the blackhole route, so an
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
        $script:addedAddresses = [System.Collections.Generic.List[string]]::new()
        $present = (& ip -o -4 addr show dev mira-lab0) -join "`n"
        foreach ($entry in $address.Values) {
            Assert-TestLabAddress -Address $entry
            if ($present -notmatch "inet $([regex]::Escape($entry))/32 ") {
                Invoke-TestSudoIp -ArgumentList @('addr', 'add', "$entry/32", 'dev', 'mira-lab0')
                $addedAddresses.Add($entry)
            }
        }

        # A stand-in for a faulty device, which keeps the requests. It listens before the first test and
        # ends with the socket. Mode tells how it answers a datagram:
        # * Bytes: with the bytes in Reply;
        # * Endless: with 25 varbinds under 1.3.6.1.2.1.1.9 that no request saw before, DelayMs later;
        # * Large: the same with one varbind, whose name ends in Suffix and whose value is Value;
        # * ErrorStatus: as Endless, but with the error status genErr;
        # * Report: with an SNMPv3 REPORT whose varbind is ReportOid, also to the engine discovery. An
        #   empty ReportOid gives a REPORT without a varbind;
        # * Script: SNMPv3, the request with number n gets answer n of Answers, and later ones the last.
        #   A REPORT is given by its OID, or OtherEngine for one outside the time window from another
        #   engine. Its engine time is 100 plus n. The other answers are responses with sysName.0 =
        #   scripted and ifNumber.0. With the password: Signed (as the credential v3 asks), SignedOnly
        #   (not encrypted), WrongId (another message id), Inside (without ifNumber.0, so a walk of the
        #   system group goes on), Empty (no varbinds) and Status99 (an unknown error status). Without
        #   it: Guessed (signed with another password), Plain (neither signed nor encrypted), Anonymous
        #   (the same, but it claims both, for an empty user name), Stranger (Plain for another user) and
        #   Echo (the request itself).
        # Silent holds the numbers of the requests that get no answer, in every mode.
        Assert-TestLabAddress -Address $malformed
        if ($present -notmatch "inet $([regex]::Escape($malformed))/32 ") {
            Invoke-TestSudoIp -ArgumentList @('addr', 'add', "$malformed/32", 'dev', 'mira-lab0')
            $addedAddresses.Add($malformed)
        }
        $script:faulty = [hashtable]::Synchronized(@{
                Mode      = 'Bytes'
                Reply     = [byte[]]@()
                DelayMs   = 0
                Suffix    = ''
                Value     = ''
                ReportOid = ''
                Answers   = [string[]]@()
                Silent    = [int[]]@()
                Requests  = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
                Providers = & {
                    [System.Text.Encoding] $utf8 = [System.Text.Encoding]::UTF8
                    $privacyKey = [Lextm.SharpSnmpLib.OctetString]::new($privacyText, $utf8)
                    $signed = [Lextm.SharpSnmpLib.Security.SHA256AuthenticationProvider]::new([Lextm.SharpSnmpLib.OctetString]::new($authText, $utf8))
                    $guessed = [Lextm.SharpSnmpLib.Security.SHA256AuthenticationProvider]::new([Lextm.SharpSnmpLib.OctetString]::new('MIRA-CANARY-guess-p31', $utf8))
                    @{
                        Signed     = [Lextm.SharpSnmpLib.Security.AESPrivacyProvider]::new($privacyKey, $signed)
                        SignedOnly = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::new($signed)
                        Guessed    = [Lextm.SharpSnmpLib.Security.AESPrivacyProvider]::new($privacyKey, $guessed)
                        Plain      = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair
                    }
                }
            })
        $script:faultySocket = [System.Net.Sockets.UdpClient]::new([System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse($malformed), 1161))
        $script:faultyShell = [powershell]::Create().AddScript({
                param($Socket, $State)
                [long] $counter = 0
                while ($true) {
                    $client = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
                    try {
                        $request = $Socket.Receive([ref]$client)
                    } catch {
                        # The test closed the socket.
                        return
                    }
                    $State.Requests.Enqueue([System.Convert]::ToHexString($request))
                    if ($State.Requests.Count -in $State.Silent) {
                        continue
                    }
                    [byte[]] $answer = $State.Reply
                    if ($State.Mode -in @('Endless', 'Large', 'ErrorStatus')) {
                        $message = [Lextm.SharpSnmpLib.Messaging.MessageFactory]::ParseMessages($request, [Lextm.SharpSnmpLib.Security.UserRegistry]::new())[0]
                        $requestId = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Pdu($message).RequestId.ToInt32()
                        $list = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
                        if ($State.Mode -eq 'Large') {
                            $counter++
                            $list.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new("1.3.6.1.2.1.1.9.$counter$($State.Suffix)"), [Lextm.SharpSnmpLib.OctetString]::new($State.Value)))
                        } else {
                            foreach ($number in 1..25) {
                                $counter++
                                $list.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new("1.3.6.1.2.1.1.9.$counter"), [Lextm.SharpSnmpLib.Integer32]::new($number)))
                            }
                        }
                        Start-Sleep -Milliseconds $State.DelayMs
                        $status = ($State.Mode -eq 'ErrorStatus') ? [Lextm.SharpSnmpLib.ErrorCode]::GenError : [Lextm.SharpSnmpLib.ErrorCode]::NoError
                        $answer = [Lextm.SharpSnmpLib.Messaging.ResponseMessage]::new($requestId, [Lextm.SharpSnmpLib.VersionCode]::V2, [Lextm.SharpSnmpLib.OctetString]::new('x'), $status, 0, $list).ToBytes()
                    } elseif ($State.Mode -in @('Report', 'Script')) {
                        [string] $kind = $State.ReportOid
                        if ($State.Mode -eq 'Script') {
                            $kind = $State.Answers[[math]::Min($State.Requests.Count, $State.Answers.Count) - 1]
                        }
                        # The message id is the first INTEGER after the version: 02 01 03 30 xx 02 <length> <id>.
                        $start = [System.Convert]::ToHexString($request).IndexOf('020103') / 2 + 5
                        $messageId = 0
                        foreach ($byte in $request[($start + 2)..($start + 1 + $request[$start + 1])]) { $messageId = $messageId * 256 + $byte }
                        $engineId = [Lextm.SharpSnmpLib.OctetString]::new([byte[]]@(0x80, 0, 0x7E, 0xD9, 5, 1, 2, 3, 4))
                        $list = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
                        $empty = [Lextm.SharpSnmpLib.OctetString]::Empty
                        $one = [Lextm.SharpSnmpLib.Integer32]::new(1)
                        $id = [Lextm.SharpSnmpLib.Integer32]::new($messageId)
                        $size = [Lextm.SharpSnmpLib.Integer32]::new(65507)
                        # The provider and the security level that the answer claims.
                        [hashtable] $shapes = @{
                            Signed     = @('Signed', 3)
                            SignedOnly = @('SignedOnly', 1)
                            WrongId    = @('Signed', 3)
                            Inside     = @('Signed', 3)
                            Empty      = @('Signed', 3)
                            Status99   = @('Signed', 3)
                            Guessed    = @('Guessed', 3)
                            Plain      = @('Plain', 0)
                            Anonymous  = @('Plain', 3)
                            Stranger   = @('Plain', 0)
                        }
                        if ($kind -eq 'Echo') {
                            $answer = $request
                        } elseif ($shapes.ContainsKey($kind)) {
                            if ($kind -ne 'Empty') {
                                $list.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new('1.3.6.1.2.1.1.5.0'), [Lextm.SharpSnmpLib.OctetString]::new('scripted')))
                            }
                            if ($kind -notin @('Empty', 'Inside')) {
                                $list.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new('1.3.6.1.2.1.2.1.0'), $one))
                            }
                            if ($kind -eq 'WrongId') {
                                $id = [Lextm.SharpSnmpLib.Integer32]::new($messageId - 1)
                            }
                            $user = switch ($kind) {
                                'Anonymous' { $empty }
                                'Stranger' { [Lextm.SharpSnmpLib.OctetString]::new('stranger') }
                                default { [Lextm.SharpSnmpLib.OctetString]::new('sha256-aes') }
                            }
                            $status = [System.Enum]::ToObject([Lextm.SharpSnmpLib.ErrorCode], ($kind -eq 'Status99' ? 99 : 0))
                            $provider = $State.Providers[$shapes[$kind][0]]
                            $level = $shapes[$kind][1]
                            $answer = [Lextm.SharpSnmpLib.Messaging.ResponseMessage]::new(
                                [Lextm.SharpSnmpLib.VersionCode]::V3,
                                [Lextm.SharpSnmpLib.Header]::new($id, $size, [Lextm.SharpSnmpLib.Levels]$level),
                                [Lextm.SharpSnmpLib.SecurityParameters]::new($engineId, $one, $one, $user, $provider.AuthenticationProvider.CleanDigest, $provider.Salt),
                                [Lextm.SharpSnmpLib.Scope]::new($engineId, $empty, [Lextm.SharpSnmpLib.ResponsePdu]::new($messageId, $status, 0, $list)),
                                $provider,
                                $true,
                                $null).ToBytes()
                        } else {
                            if ($kind -eq 'OtherEngine') {
                                $kind = '1.3.6.1.6.3.15.1.1.2.0'
                                $engineId = [Lextm.SharpSnmpLib.OctetString]::new([byte[]]@(0x80, 0, 0x7E, 0xD9, 5, 9, 9, 9, 9))
                            }
                            $time = [Lextm.SharpSnmpLib.Integer32]::new(100 + $State.Requests.Count)
                            if ($kind) {
                                $list.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new($kind), [Lextm.SharpSnmpLib.Counter32]::new([long]1)))
                            }
                            $answer = [Lextm.SharpSnmpLib.Messaging.ReportMessage]::new(
                                [Lextm.SharpSnmpLib.VersionCode]::V3,
                                [Lextm.SharpSnmpLib.Header]::new($id, $size, [Lextm.SharpSnmpLib.Levels]0),
                                [Lextm.SharpSnmpLib.SecurityParameters]::new($engineId, $one, $time, $empty, $empty, $empty),
                                [Lextm.SharpSnmpLib.Scope]::new($engineId, $empty, [Lextm.SharpSnmpLib.ReportPdu]::new($messageId, [Lextm.SharpSnmpLib.ErrorCode]::NoError, 0, $list)),
                                [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair,
                                $null).ToBytes()
                        }
                    }
                    $null = $Socket.Send($answer, $answer.Length, $client)
                }
            }).AddArgument($faultySocket).AddArgument($faulty)
        $null = $faultyShell.BeginInvoke()

        # The snmpsim data, laid out as in PoC 1: one engine for the v2c devices, selected by
        # transport, and one engine for the v3 device with three users.
        $cache = Join-Path -Path $labPath -ChildPath 'cache'
        $v2cFolder = Join-Path -Path $labPath -ChildPath 'data-v2c'
        $v3Folder = Join-Path -Path $labPath -ChildPath 'data-v3'
        $hash = [System.Convert]::ToHexString([System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::ASCII.GetBytes($communityText))).ToLowerInvariant()
        $selected = Join-Path -Path $v2cFolder -ChildPath $hash
        $null = New-Item -ItemType Directory -Path $cache, $selected, $v3Folder
        Set-Content -LiteralPath (Join-Path -Path $v2cFolder -ChildPath "$communityText.snmprec") -Value '1.3.6.1.2.1.1.5.0|4|unmapped-endpoint'
        # The router lists both addresses as its own, and the second one in its ARP table, as routers
        # do. snmpsim needs the lines in the order of the OIDs.
        $deviceFile['router1a'] = $deviceFile['router1b'] = Join-Path -Path $labPath -ChildPath 'router1.snmprec'
        Set-Content -LiteralPath $deviceFile['router1a'] -Value @(
            '1.3.6.1.2.1.1.2.0|6|1.3.6.1.4.1.32473.1.9'
            '1.3.6.1.2.1.1.5.0|4|router1'
            '1.3.6.1.2.1.2.2.1.2.1|4|Gi0/1'
            '1.3.6.1.2.1.2.2.1.6.1|4x|020000000901'
            '1.3.6.1.2.1.4.1.0|2|1'
            "1.3.6.1.2.1.4.20.1.1.$($address['router1a'])|64|$($address['router1a'])"
            "1.3.6.1.2.1.4.20.1.1.$($address['router1b'])|64|$($address['router1b'])"
            "1.3.6.1.2.1.4.35.1.4.1.1.4.$($address['router1b'])|4x|020000000901"
        )
        $responderArguments = [System.Collections.Generic.List[string]]::new()
        $responderArguments.AddRange([string[]]@("--cache-dir=$cache", "--logging-method=file:$(Join-Path -Path $labPath -ChildPath 'responder.log')", '--log-level=error'))
        $responderArguments.AddRange([string[]]@('--v3-engine-id=auto', "--data-dir=$v2cFolder"))
        $transport = 0
        foreach ($device in @('core1', 'dist1', 'printer1', 'types1', 'router1a', 'router1b')) {
            Copy-Item -LiteralPath $deviceFile[$device] -Destination (Join-Path -Path $selected -ChildPath "1.3.6.1.6.1.1.$transport.snmprec")
            $responderArguments.Add("--agent-udpv4-endpoint=$($address[$device]):1161")
            $transport++
        }
        Copy-Item -LiteralPath $deviceFile['server1'] -Destination (Join-Path -Path $v3Folder -ChildPath "1.3.6.1.6.1.1.$transport.snmprec")
        $responderArguments.AddRange([string[]]@('--v3-engine-id=auto', "--data-dir=$v3Folder"))
        $responderArguments.AddRange([string[]]@('--v3-user=sha256-aes', '--v3-auth-proto=SHA256', "--v3-auth-key=$authText", '--v3-priv-proto=AES', "--v3-priv-key=$privacyText"))
        $responderArguments.AddRange([string[]]@('--v3-user=sha1-aes', '--v3-auth-proto=SHA', "--v3-auth-key=$authText", '--v3-priv-proto=AES', "--v3-priv-key=$privacyText"))
        $responderArguments.AddRange([string[]]@('--v3-user=sha256-none', '--v3-auth-proto=SHA256', "--v3-auth-key=$authText"))
        $responderArguments.Add("--agent-udpv4-endpoint=$($address['server1']):1161")
        [hashtable] $processParameters = @{
            FilePath               = $responderPath
            ArgumentList           = $responderArguments.ToArray()
            RedirectStandardOutput = Join-Path -Path $labPath -ChildPath 'responder.stdout.txt'
            RedirectStandardError  = Join-Path -Path $labPath -ChildPath 'responder.stderr.txt'
            PassThru               = $true
            # The ShouldProcess target of Start-Process holds every argument, keys included.
            WhatIf                 = $false
            Confirm                = $false
        }
        $script:responder = Start-Process @processParameters

        # The credentials, all from canary values.
        $community = ConvertTo-MiraTestSecureString -Text $communityText
        $authPassword = ConvertTo-MiraTestSecureString -Text $authText
        $privacyPassword = ConvertTo-MiraTestSecureString -Text $privacyText
        $wrong = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-wrong-p31'
        $script:v2c = Get-TestCredential -Parameter @{ Community = $community; Name = 'Lab v2c' }
        $script:v2cWrong = Get-TestCredential -Parameter @{ Community = $wrong; Name = 'Wrong community' }
        [hashtable] $authPriv = @{ UserName = 'sha256-aes'; AuthProtocol = 'SHA256'; AuthPassword = $authPassword; PrivacyProtocol = 'AES128'; PrivacyPassword = $privacyPassword }
        $script:v3 = Get-TestCredential -Parameter $authPriv
        $script:v3Sha1 = Get-TestCredential -Parameter @{ UserName = 'sha1-aes'; AuthProtocol = 'SHA1'; AuthPassword = $authPassword; PrivacyProtocol = 'AES128'; PrivacyPassword = $privacyPassword }
        $script:v3WrongAuth = Get-TestCredential -Parameter @{ UserName = 'sha256-aes'; AuthProtocol = 'SHA256'; AuthPassword = $wrong; PrivacyProtocol = 'AES128'; PrivacyPassword = $privacyPassword }
        $script:v3WrongPrivacy = Get-TestCredential -Parameter @{ UserName = 'sha256-aes'; AuthProtocol = 'SHA256'; AuthPassword = $authPassword; PrivacyProtocol = 'AES128'; PrivacyPassword = $wrong }
        $script:v3UnknownUser = Get-TestCredential -Parameter @{ UserName = 'nobody'; AuthProtocol = 'SHA256'; AuthPassword = $authPassword; PrivacyProtocol = 'AES128'; PrivacyPassword = $privacyPassword }
        $script:v3NoPrivacy = Get-TestCredential -Parameter @{ UserName = 'sha256-aes'; AuthProtocol = 'SHA256'; AuthPassword = $authPassword }
        $script:v3PrivacyForNoPrivacyUser = Get-TestCredential -Parameter @{ UserName = 'sha256-none'; AuthProtocol = 'SHA256'; AuthPassword = $authPassword; PrivacyProtocol = 'AES128'; PrivacyPassword = $privacyPassword }

        # Ready when every device answers a probe. The first answer can take more than 1 s (PoC 2).
        $ready = [System.Diagnostics.Stopwatch]::StartNew()
        $pending = [System.Collections.Generic.List[string]]::new()
        $pending.AddRange([string[]]@('core1', 'dist1', 'printer1', 'types1', 'router1a', 'router1b', 'server1'))
        while ($pending.Count -gt 0) {
            if ($ready.Elapsed.TotalSeconds -gt 120 -or $responder.HasExited) {
                throw "The lab did not get ready: $($pending -join ', ') did not answer."
            }
            foreach ($device in @($pending)) {
                $probeCredential = ($device -eq 'server1') ? $v3 : $v2c
                $probe = InModuleScope $MiraModuleName -Parameters @{ Address = $address[$device]; SnmpCredential = $probeCredential } {
                    param([string] $Address, [pscustomobject] $SnmpCredential)
                    $config = Get-MiraConfiguration
                    $config['Snmp']['Port'] = 1161
                    $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
                    Invoke-MiraWorker -Name 'SnmpWalk' -InputObject (New-MiraSnmpWorkItem -Address $Address -SnmpCredential $SnmpCredential -Config $config -LogQueue $queue -Probe) -ThrottleLimit 1
                }
                if (@($probe.Varbinds).Count -gt 0) {
                    $null = $pending.Remove($device)
                }
            }
        }
    }

    AfterAll {
        if ($null -ne $responder -and -not $responder.HasExited) {
            $responder.Kill()
            $null = $responder.WaitForExit(10000)
        }
        if ($null -ne $faultySocket) {
            $faultySocket.Close()
        }
        if ($null -ne $faultyShell) {
            $faultyShell.Dispose()
        }
        if ($createdNetwork) {
            Invoke-TestSudoIp -ArgumentList @('link', 'del', 'mira-lab0')
        } else {
            foreach ($entry in $addedAddresses) {
                Invoke-TestSudoIp -ArgumentList @('addr', 'del', "$entry/32", 'dev', 'mira-lab0')
            }
        }
        if ($createdRoute) {
            Invoke-TestSudoIp -ArgumentList @('route', 'del', 'blackhole', '198.18.0.0/15')
        }
    }

    Context 'Probe' {
        It 'reads sysObjectID with SNMPv2c' {
            $run = Invoke-TestWorker -Address $address['core1'] -SnmpCredential $v2c

            $result = $run.Results[0]
            $result.Mode | Should-Be 'Probe'
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @()
            @($result.Varbinds).Count | Should-Be 1
            $result.Varbinds[0].Oid | Should-Be '1.3.6.1.2.1.1.2.0'
            $result.Varbinds[0].Type | Should-Be 'ObjectIdentifier'
            @($run.Entries).Count | Should-Be 0
        }

        It 'reads sysObjectID with SNMPv3 <Name>' -ForEach @(
            @{ Name = 'SHA-256 and AES-128'; Credential = 'v3' }
            @{ Name = 'SHA-1 and AES-128, the minimum'; Credential = 'v3Sha1' }
        ) {
            $run = Invoke-TestWorker -Address $address['server1'] -SnmpCredential (Get-Variable -Name $Credential -ValueOnly)

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @()
            $result.Varbinds[0].Text | Should-Be '1.3.6.1.4.1.8072.3.2.10'
        }

        It 'reports SNMP_TIMEOUT for a wrong SNMPv2c community after one attempt within the probe timeout' {
            $run = Invoke-TestWorker -Address $address['core1'] -SnmpCredential $v2cWrong -Snmp @{ ProbeTimeoutMs = 500 }

            $result = $run.Results[0]
            $result.Responded | Should-BeFalse
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_TIMEOUT')
            Assert-MiraTestSequence -Actual @($result.Varbinds) -Expected @()
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].EventCode | Should-Be 'SNMP_TIMEOUT'
            $run.Entries[0].ContainsKey('Case') | Should-BeFalse
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @($address['core1'], 500, 'Wrong community', 1161, 1)
            $run.ElapsedMs | Should-BeLessThan 2000
        }

        It 'reports SNMP_UNREACHABLE at once for an address without a route' {
            $run = Invoke-TestWorker -Address $unassigned -SnmpCredential $v2c

            $result = $run.Results[0]
            $result.Responded | Should-BeFalse
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_UNREACHABLE')
            $run.Entries[0].EventCode | Should-Be 'SNMP_UNREACHABLE'
            $run.Entries[0].Arguments[2] | Should-NotBeEmptyString
            $run.ElapsedMs | Should-BeLessThan 500
        }

        It 'reports SNMP_AUTH_FAILED with the case <Case> for <Name>, after the agent answered' -ForEach @(
            @{ Name = 'a wrong authentication password'; Credential = 'v3WrongAuth'; Case = 'WrongDigest' }
            @{ Name = 'a wrong privacy password'; Credential = 'v3WrongPrivacy'; Case = 'DecryptionError' }
            @{ Name = 'an unknown user'; Credential = 'v3UnknownUser'; Case = 'UnknownUserName' }
            @{ Name = 'a credential without privacy for a user with privacy'; Credential = 'v3NoPrivacy'; Case = 'UnsupportedSecLevel' }
        ) {
            $run = Invoke-TestWorker -Address $address['server1'] -SnmpCredential (Get-Variable -Name $Credential -ValueOnly)

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_AUTH_FAILED')
            Assert-MiraTestSequence -Actual @($result.Varbinds) -Expected @()
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].EventCode | Should-Be 'SNMP_AUTH_FAILED'
            $run.Entries[0].Case | Should-Be $Case
        }

        It 'reports SNMP_TIMEOUT for a credential with privacy against a user without privacy, which snmpsim drops' {
            $run = Invoke-TestWorker -Address $address['server1'] -SnmpCredential $v3PrivacyForNoPrivacyUser -Snmp @{ ProbeTimeoutMs = 500 }

            $result = $run.Results[0]
            # The engine discovery got its REPORT, so the agent did answer.
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_TIMEOUT')
        }
    }

    Context 'Walk' {
        It 'walks every record under the roots with SNMPv2c' {
            $run = Invoke-TestWorker -Address $address['core1'] -SnmpCredential $v2c -Root $system, $lldpRemote

            $result = $run.Results[0]
            $result.Mode | Should-Be 'Walk'
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @()
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @()
            Assert-MiraTestSequence -Actual @($result.Varbinds.Oid | Sort-Object) -Expected @(Get-TestRecordOid -Device 'core1' -Root $system, $lldpRemote | Sort-Object)
            [string[]] $neighbors = @($result.Varbinds | Where-Object { $_.Oid -like '1.0.8802.1.1.2.1.4.1.1.9.*' } | ForEach-Object -MemberName Text | Sort-Object)
            Assert-MiraTestSequence -Actual $neighbors -Expected @('dist1', 'dist2')
        }

        It 'walks every record under the roots with SNMPv3 after the check for a REPORT' {
            $run = Invoke-TestWorker -Address $address['server1'] -SnmpCredential $v3 -Root $mib2

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @()
            Assert-MiraTestSequence -Actual @($result.Varbinds.Oid | Sort-Object) -Expected @(Get-TestRecordOid -Device 'server1' -Root $mib2 | Sort-Object)
        }

        It 'starts no walk when the SNMPv3 check gets a REPORT' {
            $run = Invoke-TestWorker -Address $address['server1'] -SnmpCredential $v3WrongAuth -Root $mib2

            $result = $run.Results[0]
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_AUTH_FAILED')
            Assert-MiraTestSequence -Actual @($result.Varbinds) -Expected @()
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @()
        }

        It 'converts every value type as plan section 5.6 says' {
            $run = Invoke-TestWorker -Address $address['types1'] -SnmpCredential $v2c -Root $mib2

            [hashtable] $byOid = @{}
            foreach ($varbind in $run.Results[0].Varbinds) {
                $byOid[$varbind.Oid] = $varbind
            }
            $byOid['1.3.6.1.2.1.1.4.0'].Type | Should-Be 'OctetString'
            # The French word for pupil, with e-acute and e-grave as code points, so the file stays ASCII.
            $byOid['1.3.6.1.2.1.1.4.0'].Text | Should-Be "$([char]0x00E9)l$([char]0x00E8)ve"
            $byOid['1.3.6.1.2.1.1.4.0'].Hex | Should-Be 'C3A96CC3A87665'
            $byOid['1.3.6.1.2.1.2.2.1.6.1'].Hex | Should-Be '00005E0001FF'
            $byOid['1.3.6.1.2.1.31.1.1.1.18.1'].Hex | Should-Be '6C696E6B0A00FF'
            $byOid['1.3.6.1.2.1.1.6.0'].Text | Should-Be ''
            $byOid['1.3.6.1.2.1.1.6.0'].Hex | Should-Be ''
            $byOid['1.3.6.1.2.1.1.3.0'].Type | Should-Be 'TimeTicks'
            $byOid['1.3.6.1.2.1.1.3.0'].Text | Should-Be '123456789'
            $byOid['1.3.6.1.2.1.1.3.0'].Hex | Should-BeNull
            $byOid['1.3.6.1.2.1.1.2.0'].Text | Should-Be '1.3.6.1.4.1.32473.1.9'
            $byOid['1.3.6.1.2.1.1.7.0'].Text | Should-Be '-5'
            $byOid['1.3.6.1.2.1.2.2.1.10.1'].Text | Should-Be '4294967295'
            $byOid['1.3.6.1.2.1.31.1.1.1.6.1'].Text | Should-Be '18446744073709551615'
            $byOid['1.3.6.1.2.1.4.20.1.1.198.18.1.17'].Text | Should-Be '198.18.1.17'
        }

        It 'gives the same results in parallel runspaces as in a loop' {
            [string[]] $targets = @($address['core1'], $address['dist1'], $address['types1'])

            $loop = Invoke-TestWorker -Address $targets -SnmpCredential $v2c -Root $system, $lldpRemote -Parallel $false
            $parallel = Invoke-TestWorker -Address $targets -SnmpCredential $v2c -Root $system, $lldpRemote -Parallel $true

            @($parallel.Results).Count | Should-Be 3
            # Everything but the time taken.
            ($parallel.Results | Select-Object -ExcludeProperty ElapsedMs | ConvertTo-Json -Depth 5) | Should-Be ($loop.Results | Select-Object -ExcludeProperty ElapsedMs | ConvertTo-Json -Depth 5)
        }

        It 'keeps the other walks and reports SNMP_WALK_PARTIAL when one walk times out after its retries' {
            # snmpsim drops a whole bulk response that holds the dropped record. With 25 repetitions
            # the system walk reads past its subtree into that record, so it would time out too.
            $run = Invoke-TestWorker -Address $address['printer1'] -SnmpCredential $v2c -Root $hostResources, $system -Snmp @{ Retries = 1; MaxRepetitions = 5 }

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @($hostResources)
            Assert-MiraTestSequence -Actual @($result.Varbinds.Oid | Sort-Object) -Expected @(Get-TestRecordOid -Device 'printer1' -Root $system | Sort-Object)
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].Case | Should-Be 'Timeout'
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @($address['printer1'], $hostResources, 2000, 2)
        }

        It 'reports SNMP_WALK_PARTIAL for each walk to an address without a route' {
            $run = Invoke-TestWorker -Address $unassigned -SnmpCredential $v2c -Root $system, $lldpRemote

            $result = $run.Results[0]
            $result.Responded | Should-BeFalse
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @($system, $lldpRemote)
            Assert-MiraTestSequence -Actual @($run.Entries | ForEach-Object { $_.Case }) -Expected @('Unreachable', 'Unreachable')
        }

        It 'stops at the device budget with SNMP_DEVICE_BUDGET_EXCEEDED only, within the budget plus one timeout' {
            # Budget 3 s: the first attempt of the slow walk times out at 2 s, its first retry starts
            # before 3 s and times out at about 4.3 s, and the second retry would start after the budget.
            $run = Invoke-TestWorker -Address $address['printer1'] -SnmpCredential $v2c -Root $hostResources, $system -Snmp @{ DeviceTimeBudgetSeconds = 3 }

            $result = $run.Results[0]
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_DEVICE_BUDGET_EXCEEDED')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @($hostResources, $system)
            Assert-MiraTestSequence -Actual @($result.Varbinds) -Expected @()
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].EventCode | Should-Be 'SNMP_DEVICE_BUDGET_EXCEEDED'
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @($address['printer1'], 3, "$hostResources, $system")
            $run.ElapsedMs | Should-BeLessThan 6000
        }
    }

    Context 'Endless walk' {
        BeforeEach {
            $faulty.Mode = 'Endless'
            $faulty.DelayMs = 0
        }

        AfterEach {
            $faulty.Mode = 'Bytes'
        }

        It 'stops an endless walk at the data limit, keeps the varbinds and starts no further walk, with Parallel <Parallel>' -ForEach @(
            @{ Parallel = $false }
            @{ Parallel = $true }
        ) {
            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v2c -Root $system, $lldpRemote -Snmp @{ MaxVarbindsPerDevice = 1010 } -Parallel $Parallel

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_DATA_LIMIT_EXCEEDED')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @($system, $lldpRemote)
            @($result.Varbinds).Count | Should-Be 1010
            @($result.Varbinds.Oid | Sort-Object -Unique).Count | Should-Be 1010
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].EventCode | Should-Be 'SNMP_DATA_LIMIT_EXCEEDED'
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @($malformed, 1010, "$system, $lldpRemote")
        }

        It 'stops a walk with large <What> at 16 MB, keeps the varbinds and starts no further walk, with Parallel <Parallel>' -ForEach @(
            @{ What = 'values'; Suffix = ''; Value = 'x' * 60000; Parallel = $false }
            @{ What = 'values'; Suffix = ''; Value = 'x' * 60000; Parallel = $true }
            @{ What = 'names'; Suffix = '.100' * 50000; Value = 'x'; Parallel = $false }
        ) {
            $faulty.Mode = 'Large'
            $faulty.Suffix = $Suffix
            $faulty.Value = $Value

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v2c -Root $system, $lldpRemote -Parallel $Parallel

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_DATA_LIMIT_EXCEEDED')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @($system, $lldpRemote)
            # The varbind that crosses the limit is dropped, and it is smaller than 64 KB.
            $result.ByteCount | Should-BeLessThanOrEqual 16777216
            $result.ByteCount | Should-BeGreaterThan (16777216 - 65536)
            @($result.Varbinds).Count | Should-BeGreaterThan 250
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].EventCode | Should-Be 'SNMP_DATA_LIMIT_EXCEEDED'
            $run.Entries[0].Case | Should-Be 'Size'
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @($malformed, 16, "$system, $lldpRemote")
        }

        It 'uses nothing of a walk answer with an error status, and does not retry it' {
            $faulty.Mode = 'ErrorStatus'
            $faulty.Requests.Clear()

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v2c -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
            $run.Entries[0].Case | Should-Be 'ErrorStatus'
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @($malformed, $system, 'GenError')
            $faulty.Requests.Count | Should-Be 1
        }

        It 'stops an endless walk at the device budget, within one request, and drops its varbinds' {
            $faulty.DelayMs = 100

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v2c -Root $system, $lldpRemote -Snmp @{ DeviceTimeBudgetSeconds = 1 }

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_DEVICE_BUDGET_EXCEEDED')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @($system, $lldpRemote)
            Assert-MiraTestSequence -Actual @($result.Varbinds) -Expected @()
            @($run.Entries).Count | Should-Be 1
            $result.ElapsedMs | Should-BeGreaterThanOrEqual 1000
            $result.ElapsedMs | Should-BeLessThan 3000
        }
    }

    Context 'A device that does not answer every request' {
        BeforeEach {
            $faulty.DelayMs = 0
            $faulty.Requests.Clear()
        }

        AfterEach {
            $faulty.Mode = 'Bytes'
            $faulty.Silent = @()
        }

        It 'reports that an SNMPv2c device responded when it stops answering in the middle of a walk' {
            $faulty.Mode = 'Endless'
            # The first request gets data, and the second one and its retry get nothing.
            $faulty.Silent = 2..9

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v2c -Root $system -Snmp @{ TimeoutMs = 500; Retries = 1; BackoffBaseMs = 100 }

            $run.Results[0].Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Entries | ForEach-Object { $_.Case }) -Expected @('Timeout')
            $faulty.Requests.Count | Should-Be 3
        }

        It 'reports that an SNMPv2c device did not respond when no request of a walk gets an answer' {
            $faulty.Silent = 1..9

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v2c -Root $system -Snmp @{ TimeoutMs = 500; Retries = 1; BackoffBaseMs = 100 }

            $run.Results[0].Responded | Should-BeFalse
            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_WALK_PARTIAL')
            $faulty.Requests.Count | Should-Be 2
        }

        It 'walks an SNMPv3 device when <Name> is only answered the second time' -ForEach @(
            # usmStatsUnknownEngineIDs answers the engine discovery.
            @{ Name = 'the engine discovery'; Silent = 1; Answers = @('1.3.6.1.6.3.15.1.1.4.0', '1.3.6.1.6.3.15.1.1.4.0', 'Signed'); Requests = 4 }
            @{ Name = 'the GET before the walks'; Silent = 2; Answers = @('1.3.6.1.6.3.15.1.1.4.0', 'Signed'); Requests = 4 }
        ) {
            $faulty.Mode = 'Script'
            $faulty.Answers = $Answers
            $faulty.Silent = @($Silent)

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system -Snmp @{ TimeoutMs = 500; Retries = 1; BackoffBaseMs = 100 }

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds.Text) -Expected @('scripted')
            Assert-MiraTestSequence -Actual @($run.Entries) -Expected @()
            $faulty.Requests.Count | Should-Be $Requests
        }

        It 'walks an SNMPv3 device after a second engine discovery, when the first GET is refused with <Name>' -ForEach @(
            @{ Name = 'usmStatsNotInTimeWindows'; Reason = '1.3.6.1.6.3.15.1.1.2.0' }
            @{ Name = 'usmStatsUnknownEngineIDs'; Reason = '1.3.6.1.6.3.15.1.1.4.0' }
        ) {
            $faulty.Mode = 'Script'
            $faulty.Answers = @('1.3.6.1.6.3.15.1.1.4.0', $Reason, '1.3.6.1.6.3.15.1.1.4.0', 'Signed')

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds.Text) -Expected @('scripted')
            $faulty.Requests.Count | Should-Be 5
        }

        It 'reports SNMP_TIMEOUT with the case Retried, and starts no walk, when <Name> never gets an answer' -ForEach @(
            @{ Name = 'the engine discovery'; From = 1; Responded = $false; Requests = 3 }
            @{ Name = 'the GET before the walks'; From = 2; Responded = $true; Requests = 4 }
        ) {
            $faulty.Mode = 'Script'
            $faulty.Answers = @(, '1.3.6.1.6.3.15.1.1.4.0')
            $faulty.Silent = $From..9

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system -Snmp @{ TimeoutMs = 500; Retries = 2; BackoffBaseMs = 100 }

            $run.Results[0].Responded | Should-Be $Responded
            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_TIMEOUT')
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].Case | Should-Be 'Retried'
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @($malformed, 500, [string]$v3.Name, 1161, 3)
            $faulty.Requests.Count | Should-Be $Requests
        }
    }

    Context 'Report reasons that snmpsim does not send' {
        It 'reports SNMP_AUTH_FAILED with the case <Case>, after <Requests> requests' -ForEach @(
            @{ Case = 'UnsupportedSecLevel'; ReportOid = '1.3.6.1.6.3.15.1.1.1.0'; Requests = 2 }
            @{ Case = 'NotInTimeWindow'; ReportOid = '1.3.6.1.6.3.15.1.1.2.0'; Requests = 4 }
            @{ Case = 'UnknownEngineId'; ReportOid = '1.3.6.1.6.3.15.1.1.4.0'; Requests = 4 }
            @{ Case = 'EmptyReport'; ReportOid = ''; Requests = 2 }
        ) {
            $faulty.Mode = 'Report'
            $faulty.ReportOid = $ReportOid
            $faulty.Requests.Clear()
            try {
                $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3
            } finally {
                $faulty.Mode = 'Bytes'
            }

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_AUTH_FAILED')
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].Case | Should-Be $Case
            $faulty.Requests.Count | Should-Be $Requests
        }
    }

    Context 'SNMPv3 answers of a device that may not know the password' {
        BeforeAll {
            # The engine discovery is answered by a REPORT with usmStatsUnknownEngineIDs.
            $script:discovery = '1.3.6.1.6.3.15.1.1.4.0'
        }

        BeforeEach {
            $faulty.Mode = 'Script'
            $faulty.Requests.Clear()
        }

        AfterEach {
            $faulty.Mode = 'Bytes'
        }

        It 'reads a device that signs and encrypts its answers' {
            $faulty.Answers = @($discovery, 'Signed')

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds.Text) -Expected @('scripted')
        }

        It 'uses nothing of a probe answer that is <Answer>, and starts no walk after one' -ForEach @(
            @{ Answer = 'Plain' }
            @{ Answer = 'SignedOnly' }
            @{ Answer = 'Guessed' }
            @{ Answer = 'Anonymous' }
            @{ Answer = 'Stranger' }
            @{ Answer = 'WrongId' }
            @{ Answer = 'Echo' }
        ) {
            $faulty.Answers = @($discovery, $Answer)
            $probe = Invoke-TestWorker -Address $malformed -SnmpCredential $v3
            $faulty.Requests.Clear()
            $walk = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            foreach ($run in @($probe, $walk)) {
                $run.Results[0].Responded | Should-BeTrue
                Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
                Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_AUTH_FAILED')
                @($run.Entries).Count | Should-Be 1
                $run.Entries[0].Case | Should-Be 'UntrustedAnswer'
            }
            $faulty.Requests.Count | Should-Be 2
        }

        It 'does not count a credential as working when the engine discovery is answered with <Answer>' -ForEach @(
            @{ Answer = 'WrongId' }
            @{ Answer = 'Echo' }
        ) {
            $faulty.Answers = @(, $Answer)

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_AUTH_FAILED')
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
            $faulty.Requests.Count | Should-Be 1
        }

        It 'walks after a signed answer with an unknown error status, because the credential works' {
            $faulty.Answers = @($discovery, 'Status99', 'Signed')

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds.Text) -Expected @('scripted')
        }

        It 'reports <Case> when a walk answer is <Answer>' -ForEach @(
            @{ Answer = 'Status99'; Case = 'ErrorStatus' }
            @{ Answer = 'Empty'; Case = 'EmptyAnswer' }
            @{ Answer = ''; Case = 'EmptyReport' }
            @{ Answer = 'OtherEngine'; Case = 'Report' }
        ) {
            # The first answer of the walk has data, so the walk stops halfway through the table.
            $faulty.Answers = @($discovery, 'Signed', 'Inside', $Answer)

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($run.Results[0].IncompleteRoots) -Expected @($system)
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Entries | ForEach-Object { $_.Case }) -Expected @($Case)
            $faulty.Requests.Count | Should-Be 4
        }

        It 'uses nothing of a walk answer that is <Answer>, and goes on with the next walk' -ForEach @(
            @{ Answer = 'Plain' }
            @{ Answer = 'SignedOnly' }
            @{ Answer = 'Guessed' }
            @{ Answer = 'Anonymous' }
            @{ Answer = 'Stranger' }
            @{ Answer = 'WrongId' }
            @{ Answer = 'Echo' }
        ) {
            $faulty.Answers = @($discovery, 'Signed', $Answer, 'Signed')

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $lldpRemote, $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($run.Results[0].IncompleteRoots) -Expected @($lldpRemote)
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds.Text) -Expected @('scripted')
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].Case | Should-Be 'UntrustedAnswer'
            $faulty.Requests.Count | Should-Be 4
        }

        It 'reports SNMP_WALK_PARTIAL when the device refuses the user during a walk, not an empty table' {
            # usmStatsUnknownUserNames, as when the user is removed during the scan.
            $faulty.Answers = @($discovery, 'Signed', '1.3.6.1.6.3.15.1.1.3.0')

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($run.Results[0].IncompleteRoots) -Expected @($system)
            Assert-MiraTestSequence -Actual @($run.Entries | ForEach-Object { $_.Case }) -Expected @('Report')
        }

        It 'sends a request of a walk once more when it is outside the time window: <Case>' -ForEach @(
            @{ Case = 'then it goes on'; Last = 'Signed'; Errors = @(); Requests = 4 }
            @{ Case = 'and stops when that fails too'; Last = '1.3.6.1.6.3.15.1.1.2.0'; Errors = @('SNMP_WALK_PARTIAL'); Requests = 4 }
        ) {
            $faulty.Answers = @($discovery, 'Signed', '1.3.6.1.6.3.15.1.1.2.0', $Last)

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected $Errors
            $faulty.Requests.Count | Should-Be $Requests
            # Boots 1 and the engine time of the REPORT that answered request 3, which is 103.
            $faulty.Requests.ToArray()[3] | Should-MatchString '020101020167'
            $faulty.Requests.ToArray()[2] | Should-NotMatchString '020101020167'
        }

        It 'takes a new time again after an answer with data, because a long walk leaves the time window more than once' {
            [string] $outsideWindow = '1.3.6.1.6.3.15.1.1.2.0'
            $faulty.Answers = @($discovery, 'Signed', $outsideWindow, 'Inside', $outsideWindow, 'Signed')

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds.Text) -Expected @('scripted', 'scripted')
            $faulty.Requests.Count | Should-Be 6
        }
    }

    Context 'Malformed reply' {
        It 'reports SNMP_DECODE_ERROR once, without a retry, for a <Version> probe answered with <Name>' -ForEach @(
            @{ Version = 'v2c'; Name = 'text'; Hex = '68656C6C6F20776F726C64' }
            @{ Version = 'v2c'; Name = 'an empty datagram'; Hex = '' }
            @{ Version = 'v2c'; Name = 'a request id of the wrong type'; Hex = '3016020101040141A20E0401010201000201003003020101' }
            @{ Version = 'v2c'; Name = 'a list of varbinds of the wrong type'; Hex = '3015020101040141A20D02010102010002010030020500' }
            @{ Version = 'v3'; Name = 'text'; Hex = '68656C6C6F20776F726C64' }
            @{ Version = 'v3'; Name = 'an empty datagram'; Hex = '' }
        ) {
            $faulty.Reply = [System.Convert]::FromHexString($Hex)
            $faulty.Requests.Clear()
            $credential = ($Version -eq 'v3') ? $v3 : $v2c

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $credential

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_DECODE_ERROR')
            Assert-MiraTestSequence -Actual @($result.Varbinds) -Expected @()
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].EventCode | Should-Be 'SNMP_DECODE_ERROR'
            $run.Entries[0].Arguments[1] | Should-NotBeEmptyString
            $faulty.Requests.Count | Should-Be 1
        }

        It 'refuses a <Version> reply that claims a length of 1 GB, without taking the memory for it' -ForEach @(
            # Not 2 GB: .NET cannot make an array of that size, so the test would never see the memory.
            # A GetResponse with sysDescr.0, whose value has the false length. The other lengths are right.
            @{ Version = 'v2c'; Hex = '3026020101040141A21E0201010201000201003013301106082B0601020101010004844000000041' }
            # The false length is that of the whole message.
            @{ Version = 'v3'; Hex = '308440000000020103300E' }
        ) {
            $faulty.Reply = [System.Convert]::FromHexString($Hex)
            $credential = ($Version -eq 'v3') ? $v3 : $v2c
            [long] $before = [System.GC]::GetTotalAllocatedBytes($true)

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $credential

            ([System.GC]::GetTotalAllocatedBytes($true) - $before) | Should-BeLessThan 100MB
            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_DECODE_ERROR')
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
        }

        It 'takes no data from a <Version> reply with another request id, which the library reports as an error of the agent' -ForEach @(
            @{ Version = 'v2c'; Errors = @() }
            # Over SNMPv3 an answer must prove who sent it, so this one counts as a refusal.
            @{ Version = 'v3'; Errors = @('SNMP_AUTH_FAILED') }
        ) {
            # A GetResponse with request id 1 and sysObjectID.0 = 1.3.6.1.4.1.
            $faulty.Reply = [System.Convert]::FromHexString('3026020101040141A21E020101020100020100301330' + '1106082B0601020101020006052B06010401')
            $credential = ($Version -eq 'v3') ? $v3 : $v2c

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $credential

            $run.Results[0].Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($run.Results[0].Varbinds) -Expected @()
            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected $Errors
        }

        It 'reports SNMP_WALK_PARTIAL with the case Malformed for each walk, and goes on with the next' {
            $faulty.Reply = [System.Text.Encoding]::ASCII.GetBytes('hello world')
            $faulty.Requests.Clear()

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v2c -Root $system, $lldpRemote

            $result = $run.Results[0]
            $result.Responded | Should-BeTrue
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_WALK_PARTIAL')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected @($system, $lldpRemote)
            Assert-MiraTestSequence -Actual @($run.Entries | ForEach-Object { $_.Case }) -Expected @('Malformed', 'Malformed')
            $faulty.Requests.Count | Should-Be 2
        }

        It 'starts no walk after a malformed answer to the SNMPv3 engine discovery' {
            $faulty.Reply = [System.Text.Encoding]::ASCII.GetBytes('hello world')
            $faulty.Requests.Clear()

            $run = Invoke-TestWorker -Address $malformed -SnmpCredential $v3 -Root $system

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_DECODE_ERROR')
            $faulty.Requests.Count | Should-Be 1
        }

        It 'does not end the run for the other devices, with Parallel <Parallel>' -ForEach @(
            @{ Parallel = $false }
            @{ Parallel = $true }
        ) {
            $faulty.Reply = [System.Convert]::FromHexString('3016020101040141A20E0401010201000201003003020101')

            $run = Invoke-TestWorker -Address $malformed, $address['core1'] -SnmpCredential $v2c -Parallel $Parallel

            @($run.Results).Count | Should-Be 2
            $core = $run.Results | Where-Object { $_.Address -eq $address['core1'] }
            Assert-MiraTestSequence -Actual @($core.Errors) -Expected @()
            @($core.Varbinds).Count | Should-Be 1
        }
    }

    Context 'The SNMP provider' {
        BeforeAll {
            # Runs the provider on these addresses, with a v2c and a v3 credential.
            function Invoke-TestLabProvider {
                param([string[]] $Address, [bool] $Parallel)
                foreach ($entry in $Address) {
                    Assert-TestLabAddress -Address $entry
                }
                [hashtable] $arguments = @{ Address = $Address; SnmpCredential = @($v2c, $v3); Parallel = $Parallel }
                $run = InModuleScope $MiraModuleName -Parameters $arguments {
                    param([string[]] $Address, [pscustomobject[]] $SnmpCredential, [bool] $Parallel)
                    $config = Get-MiraConfiguration
                    $config['Snmp']['Port'] = 1161
                    $config['Parallel'] = $Parallel
                    [hashtable] $contextParameters = @{
                        ScanId         = '20261223T120000Z-5a5a5a5a'
                        Config         = $config
                        LogQueue       = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
                        SnmpCredential = $SnmpCredential
                        Scope          = Resolve-MiraScope -Subnet '198.18.1.0/24' -MaxAddressCount 256
                    }
                    $context = New-MiraScanContext @contextParameters
                    [object[]] $devices = @(Invoke-MiraSnmpProvider -Target (New-MiraTarget -Address $Address -Source 'Icmp') -Context $context)
                    [pscustomobject]@{
                        Devices = @($devices | Sort-Object -Property PrimaryIp)
                        Entries = $context.LogQueue.ToArray()
                    }
                }
                $allEntries.AddRange([hashtable[]]@($run.Entries))
                $allResults.AddRange([object[]]@($run.Devices))
                $run
            }
        }

        It 'reads a router in full once, and recognizes its second address in the next pass' {
            $run = Invoke-TestLabProvider -Address $address['router1a'] -Parallel $true

            [object[]] $devices = @($run.Devices | Where-Object { 'Snmp' -cin $_.Sources })
            Assert-MiraTestSequence -Actual @($devices.PrimaryIp) -Expected @($address['router1a'], $address['router1b'])
            Assert-MiraTestSequence -Actual @($devices.Name) -Expected @('router1', 'router1')
            Assert-MiraTestSequence -Actual @($devices[0].Interfaces.Description) -Expected @('Gi0/1')
            Assert-MiraTestSequence -Actual @($devices[1].Interfaces) -Expected @()
            Assert-MiraTestSequence -Actual $devices[1].Aliases -Expected $devices[0].Aliases
            # The agent also speaks SNMPv3 and refuses that credential, which is tried first.
            foreach ($device in $devices) { Assert-MiraTestSequence -Actual $device.Errors -Expected @('SNMP_AUTH_FAILED') }
        }

        It 'reads each device with the credential that works, with Parallel <Parallel>' -ForEach @(
            @{ Parallel = $false }
            @{ Parallel = $true }
        ) {
            [string[]] $targets = @($address['core1'], $address['dist1'], $address['server1'], $unassigned)

            $run = Invoke-TestLabProvider -Address $targets -Parallel $Parallel

            Assert-MiraTestSequence -Actual @($run.Devices.Name) -Expected @('core1', 'dist1', 'server1')
            Assert-MiraTestSequence -Actual @($run.Devices.VendorProfile) -Expected @('generic', 'generic', 'netsnmp')
            Assert-MiraTestSequence -Actual @($run.Devices | ForEach-Object { $_.Reachability.SnmpVersion }) -Expected @('V2c', 'V2c', 'V3')
            foreach ($device in $run.Devices) {
                # The SNMPv2c agents also speak SNMPv3 and refuse that credential, which is tried first.
                [string[]] $refusals = @(if ($device.Reachability.SnmpVersion -ceq 'V2c') { 'SNMP_AUTH_FAILED' })
                Assert-MiraTestSequence -Actual $device.Errors -Expected $refusals
                "ip:$($device.PrimaryIp)" -cin $device.Aliases | Should-BeTrue
            }
            $core = $run.Devices[0]
            Assert-MiraTestSequence -Actual $core.Subnets -Expected @('198.18.1.0/24')
            @($core.Interfaces).Count -gt 0 | Should-BeTrue
            @($core.LldpNeighbors).Count -gt 0 | Should-BeTrue
            $core.Role | Should-Be 'Switch'
            # The address without a host is only logged, once: this machine has no route to it.
            Assert-MiraTestSequence -Actual @($run.Entries | Where-Object { $_.Target -eq $unassigned } | ForEach-Object { $_.EventCode }) -Expected @('SNMP_UNREACHABLE')
        }
    }

    Context 'Encoding' {
        It 'sends a community outside ASCII as UTF-8' {
            # e-acute as a code point, so the file stays ASCII.
            $community = ConvertTo-MiraTestSecureString -Text "MIRA-CANARY-caf$([char]0x00E9)"
            $credential = Get-TestCredential -Parameter @{ Community = $community; Name = 'Lab UTF-8' }
            $faulty.Reply = [byte[]]@()
            $faulty.Requests.Clear()

            $null = Invoke-TestWorker -Address $malformed -SnmpCredential $credential

            [string] $request = @($faulty.Requests.ToArray())[0]
            $request.Contains([System.Convert]::ToHexString([System.Text.Encoding]::UTF8.GetBytes("caf$([char]0x00E9)"))) | Should-BeTrue
        }
    }

    Context 'Secrets' {
        It 'renders every queued entry in the scan log, and no secret reaches the log, the results, the streams or $Error' {
            @($allEntries).Count | Should-BeGreaterThan 10
            [hashtable[]] $entries = $allEntries.ToArray()

            $streams = @(
                InModuleScope $MiraModuleName -Parameters @{ Entries = $entries } {
                    param([hashtable[]] $Entries)
                    $queue = Open-MiraLog -ScanId '20261222T120000Z-5a5a5a5a' -Level 'Debug'
                    try {
                        foreach ($entry in $Entries) {
                            $queue.Enqueue($entry)
                        }
                        Sync-MiraLog
                    } finally {
                        Close-MiraLog
                    }
                } *>&1
            )

            $logFiles = @(Get-ChildItem -LiteralPath $env:MIRA_HOME -Filter '*.jsonl' -File -Recurse)
            $logFiles.Count | Should-Be 1
            $lines = @(Get-Content -LiteralPath $logFiles[0].FullName | ForEach-Object { $_ | ConvertFrom-Json })
            $lines.Count | Should-Be $entries.Count
            @($lines | Where-Object { [string]::IsNullOrWhiteSpace($_.message) }).Count | Should-Be 0
            [string[]] $texts = @(
                @(Get-ChildItem -LiteralPath $env:MIRA_HOME -File -Recurse | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) })
                @($streams | ForEach-Object { "$_" })
                ($allResults | ConvertTo-Json -Depth 6)
                ($entries | ConvertTo-Json -Depth 6)
                # Every property of each record and its exception, not only the message.
                # The width keeps Out-String from splitting a long value over two lines.
                @($global:Error | ForEach-Object { $_ | Format-List -Property * -Force | Out-String -Width 100000; $_.Exception | Format-List -Property * -Force | Out-String -Width 100000 })
            )
            @($texts | Where-Object { $_ -like '*MIRA-CANARY*' }).Count | Should-Be 0
        }
    }
}
