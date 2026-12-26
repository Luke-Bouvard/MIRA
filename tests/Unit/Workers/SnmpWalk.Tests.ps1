# Unit tests of the SnmpWalk worker (plan section 5.6). Providers mock Invoke-MiraWorker, and the
# worker's requests are checked against the lab (tests/Integration/SnmpWalk.Tests.ps1). These tests
# read the worker as code, and run it only on paths that end before the first request: a device
# budget that is already spent, and a credential that is refused. No test sends traffic.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:sourcePath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName"
    $script:workerAst = InModuleScope $MiraModuleName { $script:MiraWorkers['SnmpWalk'].ScriptBlock.Ast }
    $script:community = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-community'
    $script:authPassword = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-auth'
    $script:privacyPassword = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-privacy'
    $script:roots = @('1.3.6.1.2.1.1', '1.0.8802.1.1.2.1.4.1.1')

    # A script block that the worker assigns to a variable, such as $ask.
    function Get-TestWorkerBlock {
        param([string] $Name)
        $assignments = @($workerAst.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq "[scriptblock] `$$Name"
                }, $true))
        if ($assignments.Count -ne 1) {
            throw "The worker must assign `$$Name exactly once, as a script block."
        }
        $assignments[0].Right.Expression.ScriptBlock
    }

    # Runs the real worker through Invoke-MiraWorker on one walk item with a spent budget: a budget
    # of 0 s, or one that earlier items of the device used up. Returns the results and the entries
    # the worker queued.
    function Invoke-TestSpentBudget {
        param([pscustomobject] $SnmpCredential, [bool] $Parallel, [long] $ElapsedMs = 0)
        [hashtable] $arguments = @{ SnmpCredential = $SnmpCredential; Parallel = $Parallel; Root = $roots; ElapsedMs = $ElapsedMs }
        InModuleScope $MiraModuleName -Parameters $arguments {
            param([pscustomobject] $SnmpCredential, [bool] $Parallel, [string[]] $Root, [long] $ElapsedMs)
            $config = Get-MiraConfiguration
            $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
            [hashtable] $item = New-MiraSnmpWorkItem -Address '198.18.1.11' -SnmpCredential $SnmpCredential -Config $config -LogQueue $queue -Root $Root -ElapsedMs $ElapsedMs
            if ($ElapsedMs -eq 0) {
                # Below the configured range on purpose: the budget is spent before the first request.
                $item['DeviceTimeBudgetSeconds'] = 0
            }
            [object[]] $results = @(Invoke-MiraWorker -Name 'SnmpWalk' -InputObject $item -ThrottleLimit 2 -Parallel:$Parallel)
            [pscustomobject]@{ Results = $results; Entries = @($queue.ToArray()) }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'SnmpWalk worker' {
    Context 'Code' {
        It 'is registered as a per-item worker' {
            $mode = InModuleScope $MiraModuleName { $script:MiraWorkers['SnmpWalk'].Mode }

            $mode | Should-Be 'PerItem'
        }

        It 'reads exactly the item keys that New-MiraSnmpWorkItem builds' {
            $expected = InModuleScope $MiraModuleName -Parameters @{ Community = $community } {
                param([securestring] $Community)
                $credential = New-MiraSnmpCredential -Community $Community
                $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
                @((New-MiraSnmpWorkItem -Address '198.18.1.11' -SnmpCredential $credential -Config (Get-MiraConfiguration) -LogQueue $queue -Probe).Keys | Sort-Object)
            }
            $members = $workerAst.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.MemberExpressionAst] -and
                    $node.Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $node.Expression.VariablePath.UserPath -eq 'Item'
                }, $true)
            $indexes = $workerAst.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.IndexExpressionAst] -and
                    $node.Target -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $node.Target.VariablePath.UserPath -eq 'Item'
                }, $true)

            $read = @(@($members | ForEach-Object { $_.Member.Value }) + @($indexes | ForEach-Object { $_.Index.Value }) | Sort-Object -Unique)

            Assert-MiraTestSequence -Actual $read -Expected $expected
        }

        It 'calls no function of the module, which parallel runspaces do not have' {
            # Every function the module defines, public and private.
            $functions = @(
                foreach ($file in @(Get-ChildItem -LiteralPath $sourcePath -Include '*.ps1', '*.psm1' -File -Recurse)) {
                    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                    $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object -MemberName Name
                }
            )
            $functions.Count | Should-BeGreaterThan 50
            $calls = $workerAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)

            $used = @($calls | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -in $functions } | Sort-Object -Unique)

            Assert-MiraTestSequence -Actual $used -Expected @()
        }

        It 'queues every log entry with the provider Snmp and the address as target' {
            $entries = @($workerAst.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.HashtableAst] -and
                        @($node.KeyValuePairs | Where-Object { $_.Item1.Extent.Text -eq 'EventCode' }).Count -gt 0
                    }, $true))

            $wrong = @(
                foreach ($entry in $entries) {
                    [hashtable] $pairs = @{}
                    foreach ($pair in $entry.KeyValuePairs) {
                        $pairs[$pair.Item1.Extent.Text] = $pair.Item2.Extent.Text
                    }
                    if ($pairs['Provider'] -ne "'Snmp'" -or $pairs['Target'] -ne '$address') {
                        "line $($entry.Extent.StartLineNumber)"
                    }
                }
            )

            $entries.Count | Should-BeGreaterThan 0
            Assert-MiraTestSequence -Actual $wrong -Expected @()
        }

        It 'reads replies only inside the requests of $send, which catches whatever a malformed reply throws' {
            # A device can make the library throw almost any type (SnmpException, InvalidCastException,
            # ArgumentException, IndexOutOfRangeException), and an error outside $send ends the run.
            # $ask holds the reads that the requests share, so its body counts as inside, and every
            # call of it must be inside.
            $requests = @(
                $workerAst.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.CommandElements[0].Extent.Text -eq '$send'
                    }, $true)
                Get-TestWorkerBlock -Name 'ask'
            )
            $reads = @($workerAst.FindAll({
                        param($node)
                        ($node -is [System.Management.Automation.Language.TypeExpressionAst] -and $node.TypeName.FullName -in @('Lextm.SharpSnmpLib.Messaging.Messenger', 'Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension')) -or
                        ($node -is [System.Management.Automation.Language.CommandAst] -and $node.CommandElements[0].Extent.Text -in @('$convert', '$ask', '$isTrusted'))
                    }, $true))

            $outside = @(
                foreach ($read in $reads) {
                    $inside = @($requests | Where-Object { $_.Extent.StartOffset -le $read.Extent.StartOffset -and $_.Extent.EndOffset -ge $read.Extent.EndOffset })
                    if ($inside.Count -eq 0) {
                        "line $($read.Extent.StartLineNumber)"
                    }
                }
            )
            $try = @($workerAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.TryStatementAst] }, $true))

            $reads.Count | Should-BeGreaterThan 5
            Assert-MiraTestSequence -Actual $outside -Expected @()
            $try.Count | Should-Be 1
            $try[0].CatchClauses[-1].IsCatchAll | Should-BeTrue
        }

        It 'checks every answer with $isTrusted, except the engine discovery and the SNMPv2c probe' {
            # The library accepts an SNMPv3 answer without a signature, and Messenger.BulkWalk, Walk and
            # Get hide the message, so nothing could check it.
            $calls = @($workerAst.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                        ($node.Member.Extent.Text -like 'GetResponse*' -or $node.Expression.Extent.Text -eq '[Lextm.SharpSnmpLib.Messaging.Messenger]')
                    }, $true))
            $ask = Get-TestWorkerBlock -Name 'ask'

            $elsewhere = @(
                foreach ($call in $calls) {
                    if ($call.Extent.StartOffset -lt $ask.Extent.StartOffset -or $call.Extent.EndOffset -gt $ask.Extent.EndOffset) {
                        $call.Member.Extent.Text
                    }
                }
            )

            Assert-MiraTestSequence -Actual @($elsewhere | Sort-Object) -Expected @('Get', 'GetNextDiscovery', 'GetResponse')
            @($ask.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.CommandElements[0].Extent.Text -eq '$isTrusted' }, $true)).Count | Should-Be 1
        }

        It 'gives every text for SharpSnmpLib an encoding, because the default turns characters outside ASCII into ?' {
            $constructors = @($workerAst.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                        $node.Expression.Extent.Text -eq '[Lextm.SharpSnmpLib.OctetString]' -and $node.Member.Extent.Text -eq 'new'
                    }, $true))

            $wrong = @($constructors | Where-Object { $_.Arguments.Count -ne 2 -or $_.Arguments[1].Extent.Text -ne '[System.Text.Encoding]::UTF8' } | ForEach-Object { "line $($_.Extent.StartLineNumber)" })

            $constructors.Count | Should-Be 2
            Assert-MiraTestSequence -Actual $wrong -Expected @()
        }

        It 'reads no .Body anywhere in src/, which holds the community of a response' {
            # The member syntax, and the name as text, as in -ExpandProperty Body or Properties['Body'].
            $reads = @(
                foreach ($file in @(Get-ChildItem -LiteralPath $sourcePath -Include '*.ps1', '*.psm1' -File -Recurse)) {
                    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                    $nodes = $ast.FindAll({
                            param($node)
                            ($node -is [System.Management.Automation.Language.MemberExpressionAst] -and $node.Member.Extent.Text.Trim('''', '"') -eq 'Body') -or
                            ($node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $node.Value -eq 'Body')
                        }, $true)
                    foreach ($node in $nodes) {
                        "$($file.Name):$($node.Extent.StartLineNumber)"
                    }
                }
            )

            Assert-MiraTestSequence -Actual $reads -Expected @()
        }
    }

    Context 'Trust in an SNMPv3 answer' {
        BeforeAll {
            # The check of the worker, run on answers made here. Nothing is sent.
            $script:isTrusted = (Get-TestWorkerBlock -Name 'isTrusted').GetScriptBlock()
            [System.Text.Encoding] $utf8 = [System.Text.Encoding]::UTF8
            $script:userName = [Lextm.SharpSnmpLib.OctetString]::new('monitor', $utf8)
            $script:engines = @{
                Device = [Lextm.SharpSnmpLib.OctetString]::new([byte[]]@(0x80, 0, 0x7E, 0xD9, 5, 1, 2, 3, 4))
                Other  = [Lextm.SharpSnmpLib.OctetString]::new([byte[]]@(0x80, 0, 0x7E, 0xD9, 5, 9, 9, 9, 9))
            }
            $signed = [Lextm.SharpSnmpLib.Security.SHA256AuthenticationProvider]::new([Lextm.SharpSnmpLib.OctetString]::new('MIRA-CANARY-auth', $utf8))
            $guessed = [Lextm.SharpSnmpLib.Security.SHA256AuthenticationProvider]::new([Lextm.SharpSnmpLib.OctetString]::new('MIRA-CANARY-guess', $utf8))
            $privacyKey = [Lextm.SharpSnmpLib.OctetString]::new('MIRA-CANARY-privacy', $utf8)
            $script:providers = @{
                AuthPriv        = [Lextm.SharpSnmpLib.Security.AESPrivacyProvider]::new($privacyKey, $signed)
                AuthNoPriv      = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::new($signed)
                GuessAuthPriv   = [Lextm.SharpSnmpLib.Security.AESPrivacyProvider]::new($privacyKey, $guessed)
                GuessAuthNoPriv = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::new($guessed)
                Nothing         = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair
                # They claim a security level without having a key.
                ClaimAuth       = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair
                ClaimAuthPriv   = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair
            }
            $script:levels = @{ AuthPriv = 3; AuthNoPriv = 1; GuessAuthPriv = 3; GuessAuthNoPriv = 1; Nothing = 0; ClaimAuth = 1; ClaimAuthPriv = 3 }

            # The answer to a GET as the library reads it from the network, for a user of UserLevel.
            function Get-TestAnswer {
                param([string] $Provider, [string] $Engine, [string] $UserLevel)
                # The library accepts any signature for an empty user name.
                $answerUser = ($Provider -like 'Claim*') ? [Lextm.SharpSnmpLib.OctetString]::Empty : $userName
                $list = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
                $list.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new('1.3.6.1.2.1.1.7.0'), [Lextm.SharpSnmpLib.Integer32]::new(2)))
                $one = [Lextm.SharpSnmpLib.Integer32]::new(1)
                $privacy = $providers[$Provider]
                [byte[]] $bytes = if ($Provider -eq 'V2c') {
                    [Lextm.SharpSnmpLib.Messaging.ResponseMessage]::new(77, [Lextm.SharpSnmpLib.VersionCode]::V2, $userName, [Lextm.SharpSnmpLib.ErrorCode]::NoError, 0, $list).ToBytes()
                } else {
                    [Lextm.SharpSnmpLib.Messaging.ResponseMessage]::new(
                        [Lextm.SharpSnmpLib.VersionCode]::V3,
                        [Lextm.SharpSnmpLib.Header]::new([Lextm.SharpSnmpLib.Integer32]::new(77), [Lextm.SharpSnmpLib.Integer32]::new(65507), [Lextm.SharpSnmpLib.Levels]$levels[$Provider]),
                        [Lextm.SharpSnmpLib.SecurityParameters]::new($engines[$Engine], $one, $one, $answerUser, $privacy.AuthenticationProvider.CleanDigest, $privacy.Salt),
                        [Lextm.SharpSnmpLib.Scope]::new($engines[$Engine], [Lextm.SharpSnmpLib.OctetString]::Empty, [Lextm.SharpSnmpLib.ResponsePdu]::new(77, [Lextm.SharpSnmpLib.ErrorCode]::NoError, 0, $list)),
                        $privacy,
                        $true,
                        $null).ToBytes()
                }
                $registry = [Lextm.SharpSnmpLib.Security.UserRegistry]::new()
                $null = $registry.Add($userName, $providers[$UserLevel])
                [Lextm.SharpSnmpLib.Messaging.MessageFactory]::ParseMessages($bytes, $registry)[0]
            }
        }

        It 'gives <Expected> for an answer with <Name>, for a credential with <Credential>' -ForEach @(
            @{ Name = 'signature and encryption'; Credential = 'AuthPriv'; Provider = 'AuthPriv'; Engine = 'Device'; Expected = $true }
            @{ Name = 'only a signature'; Credential = 'AuthNoPriv'; Provider = 'AuthNoPriv'; Engine = 'Device'; Expected = $true }
            @{ Name = 'neither signature nor encryption'; Credential = 'AuthPriv'; Provider = 'Nothing'; Engine = 'Device'; Expected = $false }
            @{ Name = 'neither signature nor encryption'; Credential = 'AuthNoPriv'; Provider = 'Nothing'; Engine = 'Device'; Expected = $false }
            @{ Name = 'only a signature'; Credential = 'AuthPriv'; Provider = 'AuthNoPriv'; Engine = 'Device'; Expected = $false }
            @{ Name = 'the signature of another password'; Credential = 'AuthPriv'; Provider = 'GuessAuthPriv'; Engine = 'Device'; Expected = $false }
            @{ Name = 'the signature of another password'; Credential = 'AuthNoPriv'; Provider = 'GuessAuthNoPriv'; Engine = 'Device'; Expected = $false }
            @{ Name = 'an empty user name that claims signature and encryption'; Credential = 'AuthPriv'; Provider = 'ClaimAuthPriv'; Engine = 'Device'; Expected = $false }
            @{ Name = 'an empty user name that claims a signature'; Credential = 'AuthNoPriv'; Provider = 'ClaimAuth'; Engine = 'Device'; Expected = $false }
            @{ Name = 'the engine id of another device'; Credential = 'AuthPriv'; Provider = 'AuthPriv'; Engine = 'Other'; Expected = $false }
            @{ Name = 'SNMPv2c instead of SNMPv3'; Credential = 'AuthPriv'; Provider = 'V2c'; Engine = 'Device'; Expected = $false }
        ) {
            $answer = Get-TestAnswer -Provider $Provider -Engine $Engine -UserLevel $Credential

            # Without the check, MIRA would use this varbind.
            [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Variables($answer).Count | Should-Be 1
            & $isTrusted -Response $answer -UserName $userName -EngineId $engines['Device'] -SecurityLevel $levels[$Credential] | Should-Be $Expected
        }
    }

    Context 'Spent budget' {
        It 'skips every walk, sends nothing and reports SNMP_DEVICE_BUDGET_EXCEEDED for <Version> with Parallel <Parallel>' -ForEach @(
            @{ Version = 'V2c'; Parallel = $false }
            @{ Version = 'V2c'; Parallel = $true }
            @{ Version = 'V3'; Parallel = $false }
            @{ Version = 'V3'; Parallel = $true }
        ) {
            [hashtable] $credentialParameters = if ($Version -eq 'V2c') {
                @{ Community = $community; Name = 'Lab' }
            } else {
                @{ UserName = 'mira-ro'; AuthProtocol = 'SHA256'; AuthPassword = $authPassword; PrivacyProtocol = 'AES128'; PrivacyPassword = $privacyPassword; Name = 'Lab' }
            }
            $credential = InModuleScope $MiraModuleName -Parameters @{ Parameters = $credentialParameters } { param([hashtable] $Parameters) New-MiraSnmpCredential @Parameters }

            $run = Invoke-TestSpentBudget -SnmpCredential $credential -Parallel $Parallel

            @($run.Results).Count | Should-Be 1
            $result = $run.Results[0]
            Assert-MiraTestSequence -Actual @($result.PSObject.Properties.Name) -Expected @('Address', 'Mode', 'Responded', 'Varbinds', 'Errors', 'IncompleteRoots', 'ElapsedMs', 'ByteCount')
            Should-HaveType -Actual $result.ElapsedMs -Expected ([long])
            Should-HaveType -Actual $result.ByteCount -Expected ([long])
            $result.ByteCount | Should-Be 0
            $result.Address | Should-Be '198.18.1.11'
            $result.Mode | Should-Be 'Walk'
            $result.Responded | Should-BeFalse
            Assert-MiraTestSequence -Actual @($result.Varbinds) -Expected @()
            Assert-MiraTestSequence -Actual @($result.Errors) -Expected @('SNMP_DEVICE_BUDGET_EXCEEDED')
            Assert-MiraTestSequence -Actual @($result.IncompleteRoots) -Expected $roots
            @($run.Entries).Count | Should-Be 1
            $run.Entries[0].EventCode | Should-Be 'SNMP_DEVICE_BUDGET_EXCEEDED'
            $run.Entries[0].Provider | Should-Be 'Snmp'
            $run.Entries[0].Target | Should-Be '198.18.1.11'
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @('198.18.1.11', 0, ($roots -join ', '))
        }

        It 'counts the time that earlier items of the device took, and names the whole budget' {
            $credential = InModuleScope $MiraModuleName -Parameters @{ Community = $community } { param([securestring] $Community) New-MiraSnmpCredential -Community $Community }

            $run = Invoke-TestSpentBudget -SnmpCredential $credential -Parallel $false -ElapsedMs 60000

            Assert-MiraTestSequence -Actual @($run.Results[0].Errors) -Expected @('SNMP_DEVICE_BUDGET_EXCEEDED')
            Assert-MiraTestSequence -Actual @($run.Entries[0].Arguments) -Expected @('198.18.1.11', 60, ($roots -join ', '))
        }

        It 'queues arguments that the log accepts' {
            $credential = InModuleScope $MiraModuleName -Parameters @{ Community = $community } { param([securestring] $Community) New-MiraSnmpCredential -Community $Community }

            $run = Invoke-TestSpentBudget -SnmpCredential $credential -Parallel $false

            # Assert-MiraLogArgument throws for an argument the log refuses, which fails the test.
            InModuleScope $MiraModuleName -Parameters @{ Arguments = $run.Entries[0].Arguments; EventCode = $run.Entries[0].EventCode } {
                param([object[]] $Arguments, [string] $EventCode)
                Assert-MiraLogArgument -ArgumentList $Arguments -EventCode $EventCode
            }
        }
    }

    Context 'Refused credential' {
        It 'fails as a MIRA bug, without the secret, for a <Name> that is not a SecureString' -ForEach @(
            @{ Name = 'community'; Credential = @{ Version = 'V2c'; Community = 'MIRA-CANARY-plain-community' } }
            @{ Name = 'authentication password'; Credential = @{ Version = 'V3'; UserName = 'mira-ro'; SecurityLevel = 'AuthNoPriv'; AuthProtocol = 'SHA256'; AuthPassword = 'MIRA-CANARY-plain-auth' } }
        ) {
            [hashtable] $properties = [ordered]@{
                PSTypeName      = 'Mira.SnmpCredential'
                Name            = 'Plain'
                Version         = $null
                Community       = $null
                UserName        = $null
                SecurityLevel   = $null
                AuthProtocol    = $null
                AuthPassword    = $null
                PrivacyProtocol = $null
                PrivacyPassword = $null
            }
            foreach ($key in $Credential.Keys) {
                $properties[$key] = $Credential[$key]
            }
            $plain = [pscustomobject]$properties

            $thrown = { Invoke-TestSpentBudget -SnmpCredential $plain -Parallel $false } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])

            $thrown.Exception.Message | Should-BeLikeString "*'SnmpWalk'*"
            $thrown.Exception.Message | Should-NotBeLikeString '*MIRA-CANARY*'
            # Every property of each record and its exception, not only the message.
            [string] $errorText = @($global:Error | ForEach-Object { $_ | Format-List -Property * -Force | Out-String; $_.Exception | Format-List -Property * -Force | Out-String }) -join "`n"
            $errorText | Should-NotBeLikeString '*MIRA-CANARY*'
        }

        It 'fails as a MIRA bug for a credential with a privacy protocol but no privacy password' {
            $plain = [pscustomobject][ordered]@{
                PSTypeName      = 'Mira.SnmpCredential'
                Name            = 'Half'
                Version         = 'V3'
                Community       = $null
                UserName        = 'mira-ro'
                SecurityLevel   = 'AuthPriv'
                AuthProtocol    = 'SHA256'
                AuthPassword    = $authPassword
                PrivacyProtocol = 'AES128'
                PrivacyPassword = $null
            }

            { Invoke-TestSpentBudget -SnmpCredential $plain -Parallel $false } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
        }
    }
}
