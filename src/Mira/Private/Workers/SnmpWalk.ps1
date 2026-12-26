# The SNMP worker (plan section 5.6, PoC 1): probes or walks one device with one credential.
#
# A per-item worker. New-MiraSnmpWorkItem builds its items, with the keys Mode, Address, Port,
# Credential, TimeoutMs, Retries, BackoffBaseMs, MaxRepetitions, DeviceTimeBudgetSeconds,
# MaxVarbindsPerDevice, MaxBytesPerDevice, ElapsedMs, VarbindCount, ByteCount, Root and LogQueue. The
# provider tries several credentials by sending one item per credential, and walks a device with
# several items: ElapsedMs, VarbindCount and ByteCount are what the earlier ones used of the limits of
# the device.
#
# * Probe: one GET for sysObjectID.0, without retries. SNMPv3 first runs an engine discovery.
# * Walk: SNMPv3 runs the same discovery and GET first, with retries, and walks only when the GET
#   gets an answer that MIRA trusts. Then one walk per root: GETBULK requests that each start at the
#   last varbind of the answer before, until a varbind is outside the subtree. Each request of the
#   setup and each walk gets 1 + Retries attempts for a timeout, with a delay of
#   BackoffBaseMs * 2^n plus up to 100 ms of jitter before retry n (plan section 5.11, inlined:
#   module functions are not available here). TimeoutMs applies to each request. The device budget is
#   checked before each walk, each setup request and each retry, and for every varbind that arrives,
#   so a device takes no longer than its budget plus one request. Once it is spent, no further walk or
#   retry starts, the walks that finished keep their data, and SNMP_DEVICE_BUDGET_EXCEEDED names the
#   walks that were skipped, the one cut off included, which logs nothing else and loses its varbinds.
# * Trust: SharpSnmpLib gives an SNMPv3 answer to the caller also when it has no signature or a wrong
#   one, so any device could answer without the password. $ask therefore sends every request but the
#   engine discovery and the SNMPv2c probe, and $isTrusted checks each SNMPv3 answer. An answer that
#   fails the check gives no data and is not retried. A REPORT is exempt, because an agent that
#   refuses a credential cannot sign one, and MIRA takes no data from it. Messenger.BulkWalk is not
#   used: it hides the answers, and it ends without an error on a REPORT (PoC 1).
# * The data limits: a device never gives more than MaxVarbindsPerDevice varbinds or MaxBytesPerDevice
#   bytes. The first varbind above a limit stops the walk, also an endless one. The device keeps all
#   varbinds up to the limit, also those of the walk that was cut off, no further walk starts, and
#   SNMP_DATA_LIMIT_EXCEEDED names the walks that are not complete. The bytes are the encoded size of
#   the names and the values, because a device can make both as long as a datagram. In memory they take
#   about six times as much (measured in P3.6 with values of 60 000 bytes).
#
# Failures, each queued as one log entry and added to Errors (decisions 2026-12-22):
# * The probe, and the v3 setup of a walk, give SNMP_TIMEOUT (no answer: also a wrong v2c
#   community, which agents drop), SNMP_UNREACHABLE (a SocketException, at once, not retried),
#   SNMP_AUTH_FAILED (a REPORT whose usmStats counter names the reason, or that names none, and an
#   answer that MIRA does not trust, not retried) or SNMP_DECODE_ERROR (a malformed reply, not
#   retried). An unknown engine ID or a request outside the time window triggers one more discovery
#   first. No walk runs after such a failure.
# * Inside a walk, a timeout after its retries, a SocketException, an error status of the agent (not
#   retried, because the agent would answer the same), a REPORT, an answer that MIRA does not trust,
#   one without varbinds and a malformed reply give SNMP_WALK_PARTIAL. The other walks still run, and
#   the failed walk keeps none of its varbinds. A REPORT that the request is outside the time window
#   holds the time of the agent, so the walk sends that request once more with it.
# * A malformed reply must never end the run, and the library throws many types for one:
#   SnmpException, InvalidCastException, ArgumentException, IndexOutOfRangeException. So every
#   statement that reads a reply runs inside $send, which catches any type last.
# * The worker keeps only the type, the message and the SocketErrorCode of an exception. It never
#   reads ErrorException.Body: the body is the whole response, including the community.
# * An error status in answer to the probe GET, v2c or v3, means the agent answered: no code, no
#   varbinds, and the walks still run. The library throws ErrorException for the error status of a v2c
#   probe, and for every reply with another message id or type, such as one for another user or a
#   copy of the request. Over SNMPv3 it can only be the second, so it counts as an answer that MIRA
#   does not trust. Over SNMPv2c, where no answer proves anything, both end as an error status.
#
# The result has Address, Mode, Responded (the agent sent at least one answer, a REPORT included),
# Varbinds (Oid, Type, Text and Hex, in the order received), Errors (event codes, each once),
# IncompleteRoots (the roots that failed, were cut off or were skipped), ElapsedMs (the time that this
# item took) and ByteCount (the bytes of the varbinds that the walks of this item returned), both
# without those of earlier items. For an OctetString, Text is the UTF-8 text and Hex the bytes in
# upper case without separators. For TimeTicks, Text is the number of hundredths of a second. Other
# types use ToString(), and Hex is $null.
#
# The secrets become plain text only inside the SharpSnmpLib constructors below, and are never
# assigned to anything that is returned or logged (plan section 5.6). They are sent as UTF-8.
Register-MiraWorker -Name 'SnmpWalk' -ScriptBlock {
    param([hashtable] $Item)

    [System.Diagnostics.Stopwatch] $clock = [System.Diagnostics.Stopwatch]::StartNew()
    [string] $address = $Item.Address
    [pscustomobject] $credential = $Item.Credential
    [bool] $isProbe = $Item.Mode -eq 'Probe'
    [bool] $isV3 = $credential.Version -eq 'V3'
    [string[]] $roots = @($Item.Root)
    [int] $timeoutMs = $Item.TimeoutMs
    [int] $retries = $Item.Retries
    # The budget limits the walks of a device. A probe sends at most four requests, without retries.
    [long] $budgetMs = $isProbe ? [long]::MaxValue : [long]$Item.DeviceTimeBudgetSeconds * 1000 - $Item.ElapsedMs
    [int] $varbindLimit = $Item.MaxVarbindsPerDevice - $Item.VarbindCount
    [long] $byteLimit = $Item.MaxBytesPerDevice - $Item.ByteCount
    # The walk that runs: its varbinds and their size. Report is the engine discovery of SNMPv3, or a
    # later REPORT with the time of the agent. HasAnswer is set by any answer, also in a walk that times
    # out later: the script blocks below can change this table, not the variables of the worker.
    [hashtable] $current = @{ Varbinds = [System.Collections.Generic.List[object]]::new(); Bytes = [long]0; Report = $null; HasAnswer = $false }
    [long] $byteCount = 0
    $varbinds = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $incomplete = [System.Collections.Generic.List[string]]::new()
    [string[]] $skipped = @()
    # DataLimit or SizeLimit when a data limit ended the walks.
    [string] $limitHit = ''
    [bool] $responded = $false
    [bool] $ready = $true

    # NetworkCredential also takes plain text, so a secret that is not a SecureString would pass
    # unnoticed. New-MiraSnmpCredential makes only SecureString values: anything else is a MIRA bug.
    foreach ($secret in @($credential.Community, $credential.AuthPassword, $credential.PrivacyPassword)) {
        if ($null -ne $secret -and $secret -isnot [System.Security.SecureString]) {
            throw [System.Diagnostics.UnreachableException]::new('The SNMP credential holds a secret that is not a SecureString.')
        }
    }
    [bool] $secretMissing = if ($isV3) {
        $null -eq $credential.AuthPassword -or ($null -ne $credential.PrivacyProtocol -and $null -eq $credential.PrivacyPassword)
    } else {
        $null -eq $credential.Community
    }
    if ($secretMissing) {
        throw [System.Diagnostics.UnreachableException]::new('The SNMP credential lacks a secret that its version or protocols need.')
    }

    [scriptblock] $addError = {
        param([string] $Code)
        if (-not $errors.Contains($Code)) {
            $errors.Add($Code)
        }
    }

    # The key or community for SharpSnmpLib. The plain text exists only inside this expression.
    # OctetString from text alone encodes ASCII and turns every other character into ?, so a password
    # such as one with an umlaut could never match. UTF-8 gives the bytes a Net-SNMP agent reads from
    # a UTF-8 configuration file, and leaves ASCII secrets unchanged. RFC 3414 names no encoding, and
    # an agent that stores the key another way (snmpsim uses ISO-8859-1) answers usmStatsWrongDigests.
    [scriptblock] $toOctetString = {
        param([System.Security.SecureString] $Secret)
        [Lextm.SharpSnmpLib.OctetString]::new([System.Net.NetworkCredential]::new('', $Secret).Password, [System.Text.Encoding]::UTF8)
    }

    # One varbind as plain data. ToString() decodes an OctetString as ASCII, which turns every other
    # character into ?, and gives TimeTicks as the text of a TimeSpan (PoC 1).
    [scriptblock] $convert = {
        param([Lextm.SharpSnmpLib.Variable] $Variable)
        [Lextm.SharpSnmpLib.ISnmpData] $data = $Variable.Data
        [string] $type = $data.TypeCode.ToString()
        [pscustomobject]@{
            Oid  = $Variable.Id.ToString()
            Type = $type
            Text = switch ($type) {
                'OctetString' { $data.ToString([System.Text.Encoding]::UTF8) }
                'TimeTicks' { [string]$data.ToUInt32() }
                default { $data.ToString() }
            }
            Hex  = ($type -eq 'OctetString') ? $data.ToHexString() : $null
        }
    }

    # Whether an SNMPv3 answer comes from the device that MIRA talks to and from someone who knows the
    # passwords. The library checks none of this. It only sets IsInvalid for a wrong signature, and an
    # answer without one is not even invalid. It checks the signature with the key of the user that the
    # answer names, and accepts any signature for an empty name, so the name must be the one MIRA sent.
    # The key belongs to one engine ID, so an answer of another engine is signed by another device.
    # The security level is what the answer claims. The library also accepts a signed answer that claims
    # encryption and holds plain data, and keeps nothing that shows it. Only a device with the
    # authentication password can send one.
    [scriptblock] $isTrusted = {
        param(
            [Lextm.SharpSnmpLib.Messaging.ISnmpMessage] $Response,
            [Lextm.SharpSnmpLib.OctetString] $UserName,
            [Lextm.SharpSnmpLib.OctetString] $EngineId,
            [int] $SecurityLevel
        )
        $Response.Version -eq [Lextm.SharpSnmpLib.VersionCode]::V3 -and
        ([int]$Response.Header.SecurityLevel -band $SecurityLevel) -eq $SecurityLevel -and
        -not $Response.Parameters.IsInvalid -and
        $Response.Parameters.UserName.Equals($UserName) -and
        $Response.Parameters.EngineId.Equals($EngineId)
    }

    # Sends one message and reads the answer: Kind is Response, Report, ErrorStatus or Untrusted.
    # Reason is the counter of a REPORT, empty when it names none, or the error status. Only a
    # Response has Variables. GetResponse checks the message id, and none of the rest.
    [scriptblock] $ask = {
        param([Lextm.SharpSnmpLib.Messaging.ISnmpMessage] $Message, [Lextm.SharpSnmpLib.Messaging.ISnmpMessage] $Discovery)
        [Lextm.SharpSnmpLib.Messaging.ISnmpMessage] $response = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($Message, $timeoutMs, $endpoint)
        $current.HasAnswer = $true
        [System.Collections.Generic.IList[Lextm.SharpSnmpLib.Variable]] $received = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Variables($response)
        [pscustomobject] $answer = [pscustomobject]@{ Kind = 'Response'; Reason = ''; Variables = @(); Message = $response }
        if ([Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::TypeCode($response) -eq [Lextm.SharpSnmpLib.SnmpType]::ReportPdu) {
            $answer.Kind = 'Report'
            # A REPORT without a varbind names no reason. Any device can send one, so it is a refusal
            # like the others. The name goes to the log, and a device can make it as long as a datagram.
            $answer.Reason = ($received.Count -gt 0) ? $received[0].Id.ToString() : ''
            if ($answer.Reason.Length -gt 128) {
                $answer.Reason = "$($answer.Reason.Substring(0, 128))..."
            }
            return $answer
        }
        if ($isV3 -and -not (& $isTrusted -Response $response -UserName $name -EngineId $Discovery.Parameters.EngineId -SecurityLevel $securityLevel)) {
            $answer.Kind = 'Untrusted'
            return $answer
        }
        [int] $errorStatus = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Pdu($response).ErrorStatus.ToInt32()
        if ($errorStatus -ne 0) {
            $answer.Kind = 'ErrorStatus'
            # Not a cast: that throws for a number that is no known status. This gives the number then.
            $answer.Reason = [enum]::ToObject([Lextm.SharpSnmpLib.ErrorCode], $errorStatus).ToString()
            return $answer
        }
        $answer.Variables = $received
        $answer
    }

    # Sends one request with the retries and the budget described above. Returns the outcome: Ok
    # with the value, Timeout, Unreachable, ErrorStatus, Untrusted, Malformed or Budget, with the
    # attempts made.
    [scriptblock] $send = {
        param([scriptblock] $Request)
        [int] $attempt = 0
        if ($clock.ElapsedMilliseconds -ge $budgetMs) {
            return [pscustomobject]@{ Outcome = 'Budget'; Value = $null; Attempts = $attempt; Reason = $null; Code = $null }
        }
        while ($true) {
            $attempt++
            try {
                # Untyped: the discovery REPORT or an object, depending on the request.
                $value = & $Request
                return [pscustomobject]@{ Outcome = 'Ok'; Value = $value; Attempts = $attempt; Reason = $null; Code = $null }
            } catch [Lextm.SharpSnmpLib.Messaging.TimeoutException] {
                if ($attempt -gt $retries) {
                    return [pscustomobject]@{ Outcome = 'Timeout'; Value = $null; Attempts = $attempt; Reason = $null; Code = $null }
                }
                [int] $delayMs = [int]($Item.BackoffBaseMs * [math]::Pow(2, $attempt - 1)) + [System.Random]::Shared.Next(0, 101)
                if ($clock.ElapsedMilliseconds + $delayMs -ge $budgetMs) {
                    return [pscustomobject]@{ Outcome = 'Budget'; Value = $null; Attempts = $attempt; Reason = $null; Code = $null }
                }
                Start-Sleep -Milliseconds $delayMs
            } catch [System.Net.Sockets.SocketException] {
                # This machine cannot send to the address, for example without a route. Not retried.
                [System.Net.Sockets.SocketException] $socketError = $_.Exception
                return [pscustomobject]@{ Outcome = 'Unreachable'; Value = $null; Attempts = $attempt; Reason = $socketError.Message; Code = [string]$socketError.SocketErrorCode }
            } catch [Lextm.SharpSnmpLib.Messaging.ErrorException] {
                # Only the message. The Body of this exception holds the whole response, with the community.
                [string] $reason = $_.Exception.Message
                return [pscustomobject]@{ Outcome = $isV3 ? 'Untrusted' : 'ErrorStatus'; Value = $null; Attempts = $attempt; Reason = $reason; Code = $null }
            } catch {
                # A malformed reply. Untyped on purpose: see the header. The type tells a fault of the
                # device from one of MIRA in the log.
                [System.Exception] $malformed = $_.Exception
                while ($malformed -is [System.Management.Automation.MethodInvocationException] -and $null -ne $malformed.InnerException) {
                    $malformed = $malformed.InnerException
                }
                return [pscustomobject]@{ Outcome = 'Malformed'; Value = $null; Attempts = $attempt; Reason = $malformed.Message; Code = $malformed.GetType().Name }
            }
        }
    }

    $endpoint = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse($address), [int]$Item.Port)
    [Lextm.SharpSnmpLib.OctetString] $context = [Lextm.SharpSnmpLib.OctetString]::Empty
    $probeList = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
    $probeList.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new('1.3.6.1.2.1.1.2.0')))
    [Lextm.SharpSnmpLib.VersionCode] $version = [Lextm.SharpSnmpLib.VersionCode]::V2
    [Lextm.SharpSnmpLib.OctetString] $name = $null
    [Lextm.SharpSnmpLib.Security.IPrivacyProvider] $privacy = $null
    [Lextm.SharpSnmpLib.Messaging.ISnmpMessage] $report = $null
    # The flags that an SNMPv3 answer must have: signed, and encrypted when the credential has privacy.
    [int] $securityLevel = [Lextm.SharpSnmpLib.Levels]::Authentication
    if ($isV3) {
        if ($null -ne $credential.PrivacyProtocol) {
            $securityLevel = $securityLevel -bor [int][Lextm.SharpSnmpLib.Levels]::Privacy
        }
        $version = [Lextm.SharpSnmpLib.VersionCode]::V3
        # RFC 3411 defines the user name as UTF-8 text (SnmpAdminString).
        $name = [Lextm.SharpSnmpLib.OctetString]::new([string]$credential.UserName, [System.Text.Encoding]::UTF8)
        [Lextm.SharpSnmpLib.Security.IAuthenticationProvider] $authentication = switch ($credential.AuthProtocol) {
            'SHA1' { [Lextm.SharpSnmpLib.Security.SHA1AuthenticationProvider]::new((& $toOctetString -Secret $credential.AuthPassword)) }
            'SHA256' { [Lextm.SharpSnmpLib.Security.SHA256AuthenticationProvider]::new((& $toOctetString -Secret $credential.AuthPassword)) }
            'SHA384' { [Lextm.SharpSnmpLib.Security.SHA384AuthenticationProvider]::new((& $toOctetString -Secret $credential.AuthPassword)) }
            'SHA512' { [Lextm.SharpSnmpLib.Security.SHA512AuthenticationProvider]::new((& $toOctetString -Secret $credential.AuthPassword)) }
            default { throw [System.Diagnostics.UnreachableException]::new('The SNMP credential has an authentication protocol that MIRA does not offer.') }
        }
        $privacy = if ($null -eq $credential.PrivacyProtocol) {
            [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::new($authentication)
        } else {
            switch ($credential.PrivacyProtocol) {
                'AES128' { [Lextm.SharpSnmpLib.Security.AESPrivacyProvider]::new((& $toOctetString -Secret $credential.PrivacyPassword), $authentication) }
                'AES192' { [Lextm.SharpSnmpLib.Security.AES192PrivacyProvider]::new((& $toOctetString -Secret $credential.PrivacyPassword), $authentication) }
                'AES256' { [Lextm.SharpSnmpLib.Security.AES256PrivacyProvider]::new((& $toOctetString -Secret $credential.PrivacyPassword), $authentication) }
                default { throw [System.Diagnostics.UnreachableException]::new('The SNMP credential has a privacy protocol that MIRA does not offer.') }
            }
        }
    } else {
        $name = & $toOctetString -Secret $credential.Community
    }

    # The probe, and the v3 setup before any walk.
    if ($isProbe -or $isV3) {
        [pscustomobject] $sent = $null
        if (-not $isV3) {
            $sent = & $send -Request {
                [System.Collections.Generic.IList[Lextm.SharpSnmpLib.Variable]] $received = [Lextm.SharpSnmpLib.Messaging.Messenger]::Get($version, $endpoint, $name, $probeList, $timeoutMs)
                [pscustomobject]@{ Kind = 'Response'; Reason = ''; Varbinds = @(foreach ($variable in $received) { & $convert -Variable $variable }) }
            }
        } else {
            [int] $discoveries = 0
            while ($true) {
                if ($null -eq $report) {
                    $sent = & $send -Request { [Lextm.SharpSnmpLib.Messaging.Messenger]::GetNextDiscovery([Lextm.SharpSnmpLib.SnmpType]::GetBulkRequestPdu).GetResponse($timeoutMs, $endpoint) }
                    if ($sent.Outcome -ne 'Ok') {
                        break
                    }
                    $responded = $true
                    $report = $sent.Value
                    $discoveries++
                }
                $sent = & $send -Request {
                    $request = [Lextm.SharpSnmpLib.Messaging.GetRequestMessage]::new(
                        $version,
                        [Lextm.SharpSnmpLib.Messaging.Messenger]::NextMessageId,
                        [Lextm.SharpSnmpLib.Messaging.Messenger]::NextRequestId,
                        $name,
                        $context,
                        $probeList,
                        $privacy,
                        [Lextm.SharpSnmpLib.Messaging.Messenger]::MaxMessageSize,
                        $report)
                    [pscustomobject] $answer = & $ask -Message $request -Discovery $report
                    [pscustomobject]@{ Kind = $answer.Kind; Reason = $answer.Reason; Varbinds = @(foreach ($variable in $answer.Variables) { & $convert -Variable $variable }) }
                }
                # usmStatsUnknownEngineIDs and usmStatsNotInTimeWindows belong to engine discovery:
                # discover once more and send the GET again.
                [bool] $isStale = $sent.Outcome -eq 'Ok' -and $sent.Value.Kind -eq 'Report' -and $sent.Value.Reason -in @('1.3.6.1.6.3.15.1.1.4.0', '1.3.6.1.6.3.15.1.1.2.0')
                if (-not $isStale -or $discoveries -ge 2) {
                    break
                }
                $report = $null
            }
            if ($sent.Outcome -eq 'Ok' -and $sent.Value.Kind -ne 'Response') {
                $sent = [pscustomobject]@{ Outcome = $sent.Value.Kind; Value = $null; Attempts = $sent.Attempts; Reason = $sent.Value.Reason; Code = $null }
            }
        }

        switch ($sent.Outcome) {
            'Ok' {
                $responded = $true
                if ($isProbe) {
                    $varbinds.AddRange([object[]]$sent.Value.Varbinds)
                }
            }
            'ErrorStatus' {
                $responded = $true
            }
            'Malformed' {
                $responded = $true
                $ready = $false
                $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_DECODE_ERROR'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $sent.Reason, $sent.Code, [int]$Item.Port) })
                & $addError -Code 'SNMP_DECODE_ERROR'
            }
            'Timeout' {
                $ready = $false
                [object[]] $timeoutArguments = @($address, $timeoutMs, [string]$credential.Name, [int]$Item.Port, $sent.Attempts)
                if ($sent.Attempts -gt 1) {
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_TIMEOUT'; Case = 'Retried'; Provider = 'Snmp'; Target = $address; Arguments = $timeoutArguments })
                } else {
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_TIMEOUT'; Provider = 'Snmp'; Target = $address; Arguments = $timeoutArguments })
                }
                & $addError -Code 'SNMP_TIMEOUT'
            }
            'Unreachable' {
                $ready = $false
                $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_UNREACHABLE'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $sent.Reason, $sent.Code) })
                & $addError -Code 'SNMP_UNREACHABLE'
            }
            'Untrusted' {
                $responded = $true
                $ready = $false
                $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'UntrustedAnswer'; Provider = 'Snmp'; Target = $address; Arguments = @($address, [string]$credential.Name) })
                & $addError -Code 'SNMP_AUTH_FAILED'
            }
            'Report' {
                $responded = $true
                $ready = $false
                [object[]] $reportArguments = @($address, [string]$credential.Name, $sent.Reason)
                switch ($sent.Reason) {
                    '1.3.6.1.6.3.15.1.1.1.0' { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'UnsupportedSecLevel'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                    '1.3.6.1.6.3.15.1.1.2.0' { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'NotInTimeWindow'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                    '1.3.6.1.6.3.15.1.1.3.0' { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'UnknownUserName'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                    '1.3.6.1.6.3.15.1.1.4.0' { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'UnknownEngineId'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                    '1.3.6.1.6.3.15.1.1.5.0' { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'WrongDigest'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                    '1.3.6.1.6.3.15.1.1.6.0' { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'DecryptionError'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                    '' { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Case = 'EmptyReport'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                    default { $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_AUTH_FAILED'; Provider = 'Snmp'; Target = $address; Arguments = $reportArguments }) }
                }
                & $addError -Code 'SNMP_AUTH_FAILED'
            }
            'Budget' {
                $ready = $false
                $skipped = $roots
            }
        }
    }

    # The walks, each independent: a failed walk keeps none of its varbinds, and the next one runs.
    if ($ready -and -not $isProbe) {
        $current.Report = $report
        for ([int] $index = 0; $index -lt $roots.Count; $index++) {
            [string] $root = $roots[$index]
            # The value of a walk is an object with Kind: Response when it reached its end, the Kind of
            # $ask when an answer ended it, or Empty, Budget, DataLimit or SizeLimit.
            [pscustomobject] $walk = & $send -Request {
                # A retry starts the walk again, so what the failed attempt received does not count.
                $current.Varbinds.Clear()
                $current.Bytes = [long]0
                [Lextm.SharpSnmpLib.ObjectIdentifier] $last = [Lextm.SharpSnmpLib.ObjectIdentifier]::new($root)
                [bool] $hasNewTime = $false
                while ($true) {
                    $start = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
                    $start.Add([Lextm.SharpSnmpLib.Variable]::new($last))
                    [int] $requestId = [Lextm.SharpSnmpLib.Messaging.Messenger]::NextRequestId
                    [Lextm.SharpSnmpLib.Messaging.GetBulkRequestMessage] $request = if ($isV3) {
                        [Lextm.SharpSnmpLib.Messaging.GetBulkRequestMessage]::new(
                            $version,
                            [Lextm.SharpSnmpLib.Messaging.Messenger]::NextMessageId,
                            $requestId,
                            $name,
                            $context,
                            0,
                            [int]$Item.MaxRepetitions,
                            $start,
                            $privacy,
                            [Lextm.SharpSnmpLib.Messaging.Messenger]::MaxMessageSize,
                            $current.Report)
                    } else {
                        [Lextm.SharpSnmpLib.Messaging.GetBulkRequestMessage]::new($requestId, $version, $name, 0, [int]$Item.MaxRepetitions, $start)
                    }
                    [pscustomobject] $answer = & $ask -Message $request -Discovery $current.Report
                    # usmStatsNotInTimeWindows. The engine ID must stay the same, because the REPORT is
                    # not signed and the next answer is checked against it.
                    if ($answer.Kind -eq 'Report' -and $answer.Reason -eq '1.3.6.1.6.3.15.1.1.2.0' -and -not $hasNewTime -and
                        $answer.Message.Parameters.EngineId.Equals($current.Report.Parameters.EngineId)) {
                        if ($clock.ElapsedMilliseconds -ge $budgetMs) {
                            return [pscustomobject]@{ Kind = 'Budget'; Reason = '' }
                        }
                        $hasNewTime = $true
                        $current.Report = $answer.Message
                        continue
                    }
                    if ($answer.Kind -ne 'Response') {
                        return $answer
                    }
                    # The end of the data has a varbind too, so without one the table is not complete.
                    if ($answer.Variables.Count -eq 0) {
                        return [pscustomobject]@{ Kind = 'Empty'; Reason = '' }
                    }
                    foreach ($variable in $answer.Variables) {
                        if ($variable.Data.TypeCode -eq [Lextm.SharpSnmpLib.SnmpType]::EndOfMibView -or -not $variable.Id.ToString().StartsWith("$root.", [System.StringComparison]::Ordinal)) {
                            return $answer
                        }
                        [long] $size = [Lextm.SharpSnmpLib.SnmpDataExtension]::ToBytes($variable.Id).Length + [Lextm.SharpSnmpLib.SnmpDataExtension]::ToBytes($variable.Data).Length
                        if ($clock.ElapsedMilliseconds -ge $budgetMs) {
                            return [pscustomobject]@{ Kind = 'Budget'; Reason = '' }
                        }
                        if ($varbinds.Count + $current.Varbinds.Count -ge $varbindLimit) {
                            return [pscustomobject]@{ Kind = 'DataLimit'; Reason = '' }
                        }
                        if ($byteCount + $current.Bytes + $size -gt $byteLimit) {
                            return [pscustomobject]@{ Kind = 'SizeLimit'; Reason = '' }
                        }
                        $current.Varbinds.Add((& $convert -Variable $variable))
                        $current.Bytes += $size
                        $last = $variable.Id
                    }
                    # The library never advances the time of the agent, so a long walk leaves the time
                    # window again and again. Each answer with data allows one more resend.
                    $hasNewTime = $false
                }
            }
            if ($walk.Outcome -eq 'Ok' -and $walk.Value.Kind -ne 'Response') {
                $walk = [pscustomobject]@{ Outcome = $walk.Value.Kind; Value = $null; Attempts = $walk.Attempts; Reason = $walk.Value.Reason; Code = $null }
            }
            if ($walk.Outcome -in @('Budget', 'DataLimit', 'SizeLimit')) {
                $skipped = $roots[$index..($roots.Count - 1)]
                if ($walk.Outcome -ne 'Budget') {
                    $varbinds.AddRange($current.Varbinds)
                    $byteCount += $current.Bytes
                    $limitHit = $walk.Outcome
                }
                break
            }
            switch ($walk.Outcome) {
                'Ok' {
                    $varbinds.AddRange($current.Varbinds)
                    $byteCount += $current.Bytes
                }
                'Report' {
                    if ($walk.Reason) {
                        $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'Report'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root, $walk.Reason) })
                    } else {
                        $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'EmptyReport'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root) })
                    }
                }
                'Empty' {
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'EmptyAnswer'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root) })
                }
                'Untrusted' {
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'UntrustedAnswer'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root) })
                }
                'Timeout' {
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'Timeout'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root, $timeoutMs, $walk.Attempts) })
                }
                'Unreachable' {
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'Unreachable'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root, $walk.Reason, $walk.Code) })
                }
                'ErrorStatus' {
                    $responded = $true
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'ErrorStatus'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root, $walk.Reason) })
                }
                'Malformed' {
                    $responded = $true
                    $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_WALK_PARTIAL'; Case = 'Malformed'; Provider = 'Snmp'; Target = $address; Arguments = @($address, $root, $walk.Reason, $walk.Code) })
                }
            }
            if ($walk.Outcome -ne 'Ok') {
                $incomplete.Add($root)
                & $addError -Code 'SNMP_WALK_PARTIAL'
            }
        }
    }

    if ($skipped.Count -gt 0) {
        $incomplete.AddRange($skipped)
    }
    if ($limitHit -eq 'DataLimit') {
        $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_DATA_LIMIT_EXCEEDED'; Provider = 'Snmp'; Target = $address; Arguments = @($address, [int]$Item.MaxVarbindsPerDevice, ($skipped -join ', ')) })
        & $addError -Code 'SNMP_DATA_LIMIT_EXCEEDED'
    } elseif ($limitHit -eq 'SizeLimit') {
        $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_DATA_LIMIT_EXCEEDED'; Case = 'Size'; Provider = 'Snmp'; Target = $address; Arguments = @($address, [int]($Item.MaxBytesPerDevice / 1MB), ($skipped -join ', ')) })
        & $addError -Code 'SNMP_DATA_LIMIT_EXCEEDED'
    } elseif ($skipped.Count -gt 0) {
        $Item.LogQueue.Enqueue(@{ EventCode = 'SNMP_DEVICE_BUDGET_EXCEEDED'; Provider = 'Snmp'; Target = $address; Arguments = @($address, [int]$Item.DeviceTimeBudgetSeconds, ($skipped -join ', ')) })
        & $addError -Code 'SNMP_DEVICE_BUDGET_EXCEEDED'
    }

    [pscustomobject]@{
        Address         = $address
        Mode            = [string]$Item.Mode
        Responded       = $responded -or $current.HasAnswer
        Varbinds        = $varbinds.ToArray()
        Errors          = $errors.ToArray()
        IncompleteRoots = $incomplete.ToArray()
        ElapsedMs       = $clock.ElapsedMilliseconds
        ByteCount       = $byteCount
    }
}
