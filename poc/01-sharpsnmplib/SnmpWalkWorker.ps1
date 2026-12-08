#Requires -Version 7.4
<#
.SYNOPSIS
    PoC 1 (task P0.4): walks one device with one credential and returns plain data.

.DESCRIPTION
    Shaped like the SnmpWalk worker of plan section 5.6. It uses only .NET and SharpSnmpLib
    types, gets everything it needs in one hashtable and returns one [pscustomobject] with
    strings, numbers and booleans. Invoke-SharpSnmpLibPoc.ps1 reads this file as text and
    rebuilds it with [scriptblock]::Create() in every runspace, as Invoke-MiraWorker will.

    Secrets arrive as SecureString and become plain text only here, immediately before the
    SharpSnmpLib objects are built. They are never returned. When an exception text contains
    one, the worker reports where (SecretIn) and returns no message.

    Item keys:
    * Label: echoed in the result.
    * Address, Port, TimeoutMs, MaxRepetitions: target and transport settings. TimeoutMs is
      passed to SharpSnmpLib unchanged.
    * Version: 'V2' or 'V3'.
    * Community (SecureString): v2c only.
    * User, Auth, AuthKey (SecureString), Priv, PrivKey (SecureString): v3 only. Auth is MD5,
      SHA1, SHA256, SHA384 or SHA512. Priv is None, DES, 3DES, AES, AES192 or AES256.
    * Probe (bool): first GET sysObjectID.0. For v3 a REPORT answer ends the item with the
      outcome AuthFailed and the report name.
    * Root (string[]): subtrees to walk with Messenger.BulkWalk, WalkMode.WithinSubtree.

.PARAMETER Item
    The work item described above.

.EXAMPLE
    $worker = [scriptblock]::Create((Get-Content -LiteralPath ./poc/01-sharpsnmplib/SnmpWalkWorker.ps1 -Raw))
    & $worker -Item @{ Label = 'core1'; Address = '198.18.1.11'; Port = 1161; TimeoutMs = 2000; MaxRepetitions = 25; Version = 'V2'; Community = $community; Probe = $true; Root = @('1.3.6.1.2.1') }

    Walks MIB-2 on the lab device core1 with SNMPv2c.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [hashtable] $Item
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

$watch = [System.Diagnostics.Stopwatch]::StartNew()
$result = [ordered]@{
    Label         = $Item.Label
    Address       = $Item.Address
    Outcome       = 'Ok'
    Report        = $null
    DiscoveryMs   = $null
    ProbeMs       = $null
    WalkMs        = $null
    ElapsedMs     = $null
    VarbindCount  = 0
    Varbinds      = @()
    ErrorType     = $null
    ErrorMessage  = $null
    SecretIn      = @()
    RunspaceId    = [runspace]::DefaultRunspace.InstanceId.ToString()
    ThreadId      = [System.Environment]::CurrentManagedThreadId
}
$secrets = [System.Collections.Generic.List[string]]::new()
$sysObjectId = '1.3.6.1.2.1.1.2.0'
# usmStats counters (RFC 3414) that an agent sends back in a REPORT PDU.
$reportNames = @{
    '1.3.6.1.6.3.15.1.1.1.0' = 'UnsupportedSecLevels'
    '1.3.6.1.6.3.15.1.1.2.0' = 'NotInTimeWindows'
    '1.3.6.1.6.3.15.1.1.3.0' = 'UnknownUserNames'
    '1.3.6.1.6.3.15.1.1.4.0' = 'UnknownEngineIDs'
    '1.3.6.1.6.3.15.1.1.5.0' = 'WrongDigests'
    '1.3.6.1.6.3.15.1.1.6.0' = 'DecryptionErrors'
}

try {
    # NetworkCredential also accepts a plain string, so a plain secret would pass unnoticed.
    foreach ($secretKey in 'Community', 'AuthKey', 'PrivKey') {
        if ($Item.ContainsKey($secretKey) -and $null -ne $Item[$secretKey] -and $Item[$secretKey] -isnot [securestring]) {
            throw [System.ArgumentException]::new("Item key $secretKey must be a SecureString.")
        }
    }
    $endpoint = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse($Item.Address), $Item.Port)
    $context = [Lextm.SharpSnmpLib.OctetString]::Empty
    $probeList = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
    $probeList.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new($sysObjectId)))

    if ($Item.Version -eq 'V3') {
        $version = [Lextm.SharpSnmpLib.VersionCode]::V3
        $name = [Lextm.SharpSnmpLib.OctetString]::new([string]$Item.User)
        $authText = [System.Net.NetworkCredential]::new('', $Item.AuthKey).Password
        $secrets.Add($authText)
        $authPhrase = [Lextm.SharpSnmpLib.OctetString]::new($authText)
        $auth = switch ($Item.Auth) {
            'MD5' { [Lextm.SharpSnmpLib.Security.MD5AuthenticationProvider]::new($authPhrase) }
            'SHA1' { [Lextm.SharpSnmpLib.Security.SHA1AuthenticationProvider]::new($authPhrase) }
            'SHA256' { [Lextm.SharpSnmpLib.Security.SHA256AuthenticationProvider]::new($authPhrase) }
            'SHA384' { [Lextm.SharpSnmpLib.Security.SHA384AuthenticationProvider]::new($authPhrase) }
            'SHA512' { [Lextm.SharpSnmpLib.Security.SHA512AuthenticationProvider]::new($authPhrase) }
            default { throw [System.ArgumentException]::new("Unknown authentication protocol '$($Item.Auth)'.") }
        }
        if ($Item.Priv -eq 'None') {
            $privacy = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::new($auth)
        } else {
            $privText = [System.Net.NetworkCredential]::new('', $Item.PrivKey).Password
            $secrets.Add($privText)
            $privPhrase = [Lextm.SharpSnmpLib.OctetString]::new($privText)
            $privacy = switch ($Item.Priv) {
                'DES' { [Lextm.SharpSnmpLib.Security.DESPrivacyProvider]::new($privPhrase, $auth) }
                '3DES' { [Lextm.SharpSnmpLib.Security.TripleDESPrivacyProvider]::new($privPhrase, $auth) }
                'AES' { [Lextm.SharpSnmpLib.Security.AESPrivacyProvider]::new($privPhrase, $auth) }
                'AES192' { [Lextm.SharpSnmpLib.Security.AES192PrivacyProvider]::new($privPhrase, $auth) }
                'AES256' { [Lextm.SharpSnmpLib.Security.AES256PrivacyProvider]::new($privPhrase, $auth) }
                default { throw [System.ArgumentException]::new("Unknown privacy protocol '$($Item.Priv)'.") }
            }
        }

        # Engine discovery: one unauthenticated request, answered with a REPORT that carries the
        # engine ID, boots and time. The same report serves the probe and every walk.
        $step = [System.Diagnostics.Stopwatch]::StartNew()
        $discovery = [Lextm.SharpSnmpLib.Messaging.Messenger]::GetNextDiscovery([Lextm.SharpSnmpLib.SnmpType]::GetBulkRequestPdu)
        $report = $discovery.GetResponse($Item.TimeoutMs, $endpoint)
        $result.DiscoveryMs = [math]::Round($step.Elapsed.TotalMilliseconds, 1)

        if ($Item.Probe) {
            $step.Restart()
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
            $response = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($request, $Item.TimeoutMs, $endpoint)
            $result.ProbeMs = [math]::Round($step.Elapsed.TotalMilliseconds, 1)
            if ([Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::TypeCode($response) -eq [Lextm.SharpSnmpLib.SnmpType]::ReportPdu) {
                $reportOid = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Variables($response)[0].Id.ToString()
                $result.Outcome = 'AuthFailed'
                $result.Report = if ($reportNames.ContainsKey($reportOid)) { $reportNames[$reportOid] } else { $reportOid }
            }
        }
    } else {
        $version = [Lextm.SharpSnmpLib.VersionCode]::V2
        $communityText = [System.Net.NetworkCredential]::new('', $Item.Community).Password
        $secrets.Add($communityText)
        $name = [Lextm.SharpSnmpLib.OctetString]::new($communityText)
        $privacy = $null
        $report = $null
        if ($Item.Probe) {
            $step = [System.Diagnostics.Stopwatch]::StartNew()
            $null = [Lextm.SharpSnmpLib.Messaging.Messenger]::Get($version, $endpoint, $name, $probeList, $Item.TimeoutMs)
            $result.ProbeMs = [math]::Round($step.Elapsed.TotalMilliseconds, 1)
        }
    }

    $step = [System.Diagnostics.Stopwatch]::StartNew()
    $list = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
    # A v3 walk after a REPORT would only return nothing (BulkWalk drops reports), so it is skipped.
    $roots = if ($result.Outcome -eq 'Ok') { @($Item.Root) } else { @() }
    foreach ($root in $roots) {
        $null = [Lextm.SharpSnmpLib.Messaging.Messenger]::BulkWalk(
            $version,
            $endpoint,
            $name,
            $context,
            [Lextm.SharpSnmpLib.ObjectIdentifier]::new($root),
            $list,
            $Item.TimeoutMs,
            $Item.MaxRepetitions,
            [Lextm.SharpSnmpLib.Messaging.WalkMode]::WithinSubtree,
            $privacy,
            $report)
    }
    $result.WalkMs = [math]::Round($step.Elapsed.TotalMilliseconds, 1)

    $result.Varbinds = @(foreach ($variable in $list) {
            $data = $variable.Data
            $type = $data.TypeCode
            $number = switch ($type.ToString()) {
                'Integer32' { [string]$data.ToInt32() }
                'Counter32' { [string]$data.ToUInt32() }
                'Gauge32' { [string]$data.ToUInt32() }
                'TimeTicks' { [string]$data.ToUInt32() }
                'Counter64' { [string]$data.ToUInt64() }
                default { $null }
            }
            $isOctetString = $type -eq [Lextm.SharpSnmpLib.SnmpType]::OctetString
            [pscustomobject]@{
                Oid    = $variable.Id.ToString()
                Type   = $type.ToString()
                Text   = $data.ToString()
                Utf8   = if ($isOctetString) { $data.ToString([System.Text.Encoding]::UTF8) } else { $null }
                Hex    = if ($isOctetString) { $data.ToHexString() } else { $null }
                Number = $number
            }
        })
    $result.VarbindCount = @($result.Varbinds).Count
} catch {
    $exception = $_.Exception
    while ($exception -is [System.Management.Automation.MethodInvocationException] -and $null -ne $exception.InnerException) {
        $exception = $exception.InnerException
    }
    $result.ErrorType = $exception.GetType().FullName
    $result.Outcome = switch ($result.ErrorType) {
        'Lextm.SharpSnmpLib.Messaging.TimeoutException' { 'Timeout' }
        'System.Net.Sockets.SocketException' { 'SocketError' }
        default { 'Error' }
    }
    $texts = [ordered]@{ Message = $exception.Message; ToString = $exception.ToString(); Body = '' }
    if ($exception -is [Lextm.SharpSnmpLib.Messaging.ErrorException] -and $null -ne $exception.Body) {
        $texts.Body = $exception.Body.ToString()
    }
    $result.SecretIn = @(foreach ($key in $texts.Keys) {
            foreach ($secret in $secrets) {
                if ($secret.Length -gt 0 -and $texts[$key].Contains($secret)) {
                    $key
                    break
                }
            }
        })
    $result.ErrorMessage = if ($result.SecretIn -contains 'Message') { $null } else { $exception.Message }
} finally {
    $result.ElapsedMs = [math]::Round($watch.Elapsed.TotalMilliseconds, 1)
    $secrets.Clear()
}
[pscustomobject]$result
