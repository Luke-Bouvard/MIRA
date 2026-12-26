# The SNMP worker (plan section 5.6, PoC 1): probes or walks one device with one credential.
#
# A per-item worker. New-MiraSnmpWorkItem builds its items, with the keys Mode, Address, Port,
# Credential, TimeoutMs, Retries, BackoffBaseMs, MaxRepetitions, DeviceTimeBudgetSeconds,
# MaxVarbindsPerDevice, MaxBytesPerDevice, ElapsedMs, VarbindCount, ByteCount, Root and LogQueue. The
# provider tries several credentials by sending one item per credential, and walks a device with
# several items: ElapsedMs, VarbindCount and ByteCount are what the earlier ones used of the limits of
# the device.
#
# * Probe: one GET for sysObjectID.0, without retries. SNMPv3 first runs an engine discovery and
#   sends the GET as a message, because Messenger.BulkWalk drops a REPORT and returns an empty
#   list: a wrong v3 credential would look like a device with empty tables (PoC 1).
# * Walk: SNMPv3 runs the same discovery and GET first, with retries, and walks only when the GET
#   gets no REPORT. Then one Messenger.BulkWalk (WalkMode.WithinSubtree) per root. Each request of
#   the setup and each walk gets 1 + Retries attempts for a timeout, with a delay of
#   BackoffBaseMs * 2^n plus up to 100 ms of jitter before retry n (plan section 5.11, inlined:
#   module functions are not available here). Messenger.BulkWalk does not retry, and TimeoutMs
#   applies to each of its requests. The device budget is checked before each walk, each setup
#   request and each retry, and for every varbind that arrives, so a device takes no longer than its
#   budget plus one request. Once it is spent, no further walk or retry starts, the walks that
#   finished keep their data, and SNMP_DEVICE_BUDGET_EXCEEDED names the walks that were skipped, the
#   one cut off included, which logs nothing else and loses its varbinds.
# * The data limits: a device never gives more than MaxVarbindsPerDevice varbinds or MaxBytesPerDevice
#   bytes. The first varbind above a limit stops the walk, also an endless one. The device keeps all
#   varbinds up to the limit, also those of the walk that was cut off, no further walk starts, and
#   SNMP_DATA_LIMIT_EXCEEDED names the walks that are not complete. The bytes are the encoded size of
#   the names and the values, because a device can make both as long as a datagram. In memory they take
#   about six times as much (measured in P3.6 with values of 60 000 bytes).
# * Messenger.BulkWalk has no limit of its own. It adds each varbind to the list of the caller, so the
#   worker passes a list that reports every addition, and the handler ends the walk with an exception
#   (tested in P3.6 with an agent that never ends).
#
# Failures, each queued as one log entry and added to Errors (decisions 2026-12-22):
# * The probe, and the v3 setup of a walk, give SNMP_TIMEOUT (no answer: also a wrong v2c
#   community, which agents drop), SNMP_UNREACHABLE (a SocketException, at once, not retried),
#   SNMP_AUTH_FAILED (a REPORT whose usmStats counter names the reason, or that names none, not
#   retried) or SNMP_DECODE_ERROR (a malformed reply, not retried). An unknown engine ID or a
#   request outside the time window triggers one more discovery first. No walk runs after such a
#   failure.
# * Inside a walk, a timeout after its retries, a SocketException, an error status of the agent
#   (ErrorException, not retried, because the agent would answer the same) and a malformed reply
#   give SNMP_WALK_PARTIAL. The other walks still run, and the failed walk keeps none of its
#   varbinds.
# * A malformed reply must never end the run, and the library throws many types for one:
#   SnmpException, InvalidCastException, ArgumentException, IndexOutOfRangeException. So every
#   statement that reads a reply runs inside $send, which catches any type last.
# * The worker keeps only the type, the message and the SocketErrorCode of an exception. It never
#   reads ErrorException.Body: the body is the whole response, including the community.
# * An error status in answer to the probe GET, v2c or v3, means the agent answered: no code, no
#   varbinds, and the walks still run. The library also throws ErrorException for a reply with
#   another request id or message type, so such a reply gives no data and ends the same way.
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
    # The budget limits the walks of a device. A probe sends at most three requests, without retries.
    [long] $budgetMs = $isProbe ? [long]::MaxValue : [long]$Item.DeviceTimeBudgetSeconds * 1000 - $Item.ElapsedMs
    [int] $varbindLimit = $Item.MaxVarbindsPerDevice - $Item.VarbindCount
    [long] $byteLimit = $Item.MaxBytesPerDevice - $Item.ByteCount
    # The walk that runs: its varbinds and their size, and Budget, DataLimit or SizeLimit when the
    # handler of the list ends it.
    [hashtable] $current = @{ Varbinds = [System.Collections.Generic.List[object]]::new(); Bytes = [long]0; StoppedBy = $null }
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

    # Sends one request with the retries and the budget described above. Returns the outcome: Ok
    # with the value, Timeout, Unreachable, ErrorStatus, Malformed, Budget, DataLimit or SizeLimit,
    # with the attempts made.
    [scriptblock] $send = {
        param([scriptblock] $Request)
        [int] $attempt = 0
        if ($clock.ElapsedMilliseconds -ge $budgetMs) {
            return [pscustomobject]@{ Outcome = 'Budget'; Value = $null; Attempts = $attempt; Reason = $null; Code = $null }
        }
        while ($true) {
            $attempt++
            try {
                # Untyped: the discovery REPORT, an object or an array of varbinds, depending on the request.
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
                return [pscustomobject]@{ Outcome = 'ErrorStatus'; Value = $null; Attempts = $attempt; Reason = $reason; Code = $null }
            } catch {
                # The handler of a walk ended it. PowerShell wraps its exception, so the flag tells.
                if ($null -ne $current.StoppedBy) {
                    return [pscustomobject]@{ Outcome = $current.StoppedBy; Value = $null; Attempts = $attempt; Reason = $null; Code = $null }
                }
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
    if ($isV3) {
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
                [pscustomobject]@{ Kind = 'Response'; ReportOid = $null; Varbinds = @(foreach ($variable in $received) { & $convert -Variable $variable }) }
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
                    [Lextm.SharpSnmpLib.Messaging.ISnmpMessage] $response = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($request, $timeoutMs, $endpoint)
                    [System.Collections.Generic.IList[Lextm.SharpSnmpLib.Variable]] $received = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Variables($response)
                    if ([Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::TypeCode($response) -eq [Lextm.SharpSnmpLib.SnmpType]::ReportPdu) {
                        # A REPORT without a varbind names no reason. Any device can send one, so it
                        # is a refusal like the others.
                        [pscustomobject]@{ Kind = 'Report'; ReportOid = ($received.Count -gt 0) ? $received[0].Id.ToString() : ''; Varbinds = @() }
                    } elseif ([Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Pdu($response).ErrorStatus.ToInt32() -ne 0) {
                        # GetResponse does not check the error status, which Messenger.Get turns into
                        # an ErrorException for v2c.
                        [pscustomobject]@{ Kind = 'ErrorStatus'; ReportOid = $null; Varbinds = @() }
                    } else {
                        [pscustomobject]@{ Kind = 'Response'; ReportOid = $null; Varbinds = @(foreach ($variable in $received) { & $convert -Variable $variable }) }
                    }
                }
                if ($sent.Outcome -ne 'Ok' -or $sent.Value.Kind -eq 'Response') {
                    break
                }
                if ($sent.Value.Kind -eq 'ErrorStatus') {
                    $sent = [pscustomobject]@{ Outcome = 'ErrorStatus'; Value = $null; Attempts = $sent.Attempts; Reason = $null; Code = $null }
                    break
                }
                $responded = $true
                [string] $reportOid = $sent.Value.ReportOid
                # usmStatsUnknownEngineIDs and usmStatsNotInTimeWindows belong to engine discovery:
                # discover once more and send the GET again.
                if ($reportOid -in @('1.3.6.1.6.3.15.1.1.4.0', '1.3.6.1.6.3.15.1.1.2.0') -and $discoveries -lt 2) {
                    $report = $null
                    continue
                }
                $sent = [pscustomobject]@{ Outcome = 'Report'; Value = $null; Attempts = $sent.Attempts; Reason = $reportOid; Code = $null }
                break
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
            'Report' {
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
        for ([int] $index = 0; $index -lt $roots.Count; $index++) {
            [string] $root = $roots[$index]
            [pscustomobject] $walk = & $send -Request {
                # A retry starts the walk again, so what the failed attempt received does not count.
                $current.Varbinds.Clear()
                $current.Bytes = [long]0
                $current.StoppedBy = $null
                $list = [System.Collections.ObjectModel.ObservableCollection[Lextm.SharpSnmpLib.Variable]]::new()
                $list.add_CollectionChanged({
                        # $_ is the NotifyCollectionChangedEventArgs, with the varbind that was added.
                        [Lextm.SharpSnmpLib.Variable] $added = $_.NewItems[0]
                        [long] $size = [Lextm.SharpSnmpLib.SnmpDataExtension]::ToBytes($added.Id).Length + [Lextm.SharpSnmpLib.SnmpDataExtension]::ToBytes($added.Data).Length
                        if ($clock.ElapsedMilliseconds -ge $budgetMs) {
                            $current.StoppedBy = 'Budget'
                        } elseif ($varbinds.Count + $current.Varbinds.Count -ge $varbindLimit) {
                            $current.StoppedBy = 'DataLimit'
                        } elseif ($byteCount + $current.Bytes + $size -gt $byteLimit) {
                            $current.StoppedBy = 'SizeLimit'
                        }
                        if ($null -ne $current.StoppedBy) {
                            throw [System.OperationCanceledException]::new()
                        }
                        $current.Varbinds.Add((& $convert -Variable $added))
                        $current.Bytes += $size
                    })
                $null = [Lextm.SharpSnmpLib.Messaging.Messenger]::BulkWalk(
                    $version,
                    $endpoint,
                    $name,
                    $context,
                    [Lextm.SharpSnmpLib.ObjectIdentifier]::new($root),
                    $list,
                    $timeoutMs,
                    [int]$Item.MaxRepetitions,
                    [Lextm.SharpSnmpLib.Messaging.WalkMode]::WithinSubtree,
                    $privacy,
                    $report)
            }
            if ($walk.Outcome -in @('Budget', 'DataLimit', 'SizeLimit')) {
                # A handler that ends a walk was called for a varbind, so the agent answered.
                $responded = $responded -or $null -ne $current.StoppedBy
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
                    $responded = $true
                    $varbinds.AddRange($current.Varbinds)
                    $byteCount += $current.Bytes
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
        Responded       = $responded
        Varbinds        = $varbinds.ToArray()
        Errors          = $errors.ToArray()
        IncompleteRoots = $incomplete.ToArray()
        ElapsedMs       = $clock.ElapsedMilliseconds
        ByteCount       = $byteCount
    }
}
