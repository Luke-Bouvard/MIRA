# PoC 1: SharpSnmpLib

Task: P0.4. Date: 2026-12-08.

## Question

Does the pinned SharpSnmpLib work for MIRA, or does the `SnmpWalk` worker need the fallback from §2.2 and §12, Net-SNMP `snmpbulkwalk`? The PoC checks that the assembly loads through `RequiredAssemblies` on Windows and Linux, that SNMPv2c and SNMPv3 authPriv bulk walks work against snmpsim, and that the types are usable inside `ForEach-Object -Parallel` (§5.6). It also lists the authentication and privacy algorithms of the pinned version.

## Setup

* SharpSnmpLib 12.5.8 (`Lextm.SharpSnmpLib`, assembly version 12.5.8.0, built from commit `c1d30bd`, target framework net8.0), from `build/dependencies.psd1` through `Fetch`.
* Linux: Ubuntu 24.04.3 LTS in the dev container, 32 CPUs. PowerShell 7.6.10 on .NET 10.0.15. Python 3.12.3 with snmpsim 1.3.0, pysnmp 7.1.35, pyasn1 0.6.5 and cryptography 50.0.2 from `lab/requirements.txt`. Net-SNMP 5.9.4.pre2 as the reference client.
* Windows: GitHub Actions `windows-latest` (image windows-2025), PowerShell 7.6.10. The CI log does not show the .NET runtime version. There is no lab on Windows (§3, §7.2), so Windows covers loading and parallel use, not walks.
* Lab: one snmpsim responder, the launch mode PoC 2 chose. One engine serves the v2c devices core1, dist1, dist2 and printer1 from `poc/02-snmpsim-lab/devices/`, plus `poc/01-sharpsnmplib/devices/types1.snmprec` with one value of every SNMP type. A second engine serves server1 (SNMPv3) with 40 USM users: every pair of five authentication protocols (MD5, SHA, SHA256, SHA384, SHA512) and eight privacy settings (none, DES, 3DES, AES, AES192, AES192BLMT, AES256, AES256BLMT). The keys are random for each run and are never written to a file. They reach snmpsim and the Net-SNMP tools as command line arguments, so other local users can read them in the process list (PoC 2).
* `poc/01-sharpsnmplib/SnmpWalkWorker.ps1` is shaped like the `SnmpWalk` worker of §5.6: one hashtable in, plain data out, secrets as `SecureString` and converted only inside the worker. It probes `sysObjectID.0` first and then bulk walks each root with `WalkMode.WithinSubtree`. Settings are the §5.11 defaults: `TimeoutMs` 2000, `MaxRepetitions` 25, `ThrottleLimit` 16. The failure cases use a 1 s timeout.
* `poc/01-sharpsnmplib/Invoke-SharpSnmpLibPoc.ps1` imports `src/Mira`, sets up the lab network, starts snmpsim, measures, stops it and removes the network. It runs the worker in a plain loop and through `ForEach-Object -Parallel` with the script block rebuilt from its text, as `Invoke-MiraWorker` will. Walk times and the sequential and parallel runs are medians of three runs. Every other check is a single run. Results go to `out/poc01/results.json`. On every exit path the script checks that no output file contains a key (result: none of 18 files).

  ```bash
  .venv/bin/pip install --require-hashes -r lab/requirements.txt
  pwsh -NoProfile -Command './build/build.ps1 -Task Bootstrap, Fetch'
  pwsh -NoProfile -File ./poc/01-sharpsnmplib/Invoke-SharpSnmpLibPoc.ps1
  ```

* `tests/Build/BuiltModule.Tests.ps1` holds the checks that run on both operating systems in the CI unit job: the existing `loads SharpSnmpLib through RequiredAssemblies` and the new `makes SharpSnmpLib types usable in ForEach-Object -Parallel runspaces`. The new test runs four items in parallel runspaces. Each rebuilds the worker from its text, converts a `SecureString`, and builds an `ObjectIdentifier`, a SHA-1 authentication provider and an AES privacy provider.

## Results

### Loading and parallel use

| Check | Linux (container) | Windows (CI) |
|---|---|---|
| Module import loads `lib/SharpSnmpLib.dll` through `RequiredAssemblies` | Yes, one assembly in the process | Yes: `loads SharpSnmpLib through RequiredAssemblies` passed in the unit job of run 48043762171 on `main` |
| Types usable in `ForEach-Object -Parallel`, worker rebuilt from text, `SecureString` converted in the runspace | Yes: the new test, and every parallel run below | Yes: the new test passed in the unit job of run 48049630977 (this PR, PowerShell 7.6.10) |
| Runspaces see the same assembly as the main runspace | Yes | Yes, checked by the new test in run 48049630977 |
| `Remove-Module`, then `Import-Module` again | Still one assembly loaded | Not checked |

.NET does not unload an assembly, so a rebuilt DLL needs a new PowerShell process.

### Algorithms in SharpSnmpLib 12.5.8

From reflection over the assembly and from probing every pair against snmpsim. The probe sends `GET sysObjectID.0`, then the worker walks the system group (7 varbinds).

* Authentication providers: MD5, SHA-1, SHA-256, SHA-384, SHA-512. **No SHA-224**, which snmpsim offers.
* Privacy providers: DES, 3DES, AES (128), AES-192, AES-256. `AESPrivacyProviderBase.IsSupported` and `DESPrivacyProvider.IsSupported` are true on Linux.
* AES-192 and AES-256 need a key longer than some digests. There are two incompatible ways to extend the key: Reeder (Cisco style) and Blumenthal. SharpSnmpLib implements **Reeder only**. The source confirms it, at the pinned commit `c1d30bd` and in 12.5.9 (released 2026-12-07): `AESPrivacyProviderBase.PasswordToKey` extends a short key only through `TripleDESPrivacyProvider.ExtendShortKey`, which runs password-to-key on the localized key and appends the result. That is the method of the Reeder draft. No property, option or constructor parameter selects another method.
* The extension adds no secret: the extra bytes derive from the 20 SHA-1 bytes in both methods. So Reeder and Blumenthal are equally strong, and only their compatibility differs.

| Privacy (snmpsim name) | MD5 | SHA-1 | SHA-256 | SHA-384 | SHA-512 |
|---|---|---|---|---|---|
| none (authNoPriv) | Ok | Ok | Ok | Ok | Ok |
| DES | Ok | Ok | Ok | Ok | Ok |
| 3DES | Fails: snmpUnknownPDUHandlers | Ok | Ok | Ok | Ok |
| AES | Ok | Ok | Ok | Ok | Ok |
| AES192 (Reeder) | Ok | Ok | Ok | Ok | Ok |
| AES192BLMT (Blumenthal) | Fails: decryption error | **Fails: decryption error** | Ok | Ok | Ok |
| AES256 (Reeder) | Fails: decryption error | Ok | Ok | Ok | Ok |
| AES256BLMT (Blumenthal) | Fails: decryption error | **Fails: decryption error** | Ok | Ok | Ok |

With SHA-256 and longer digests no key extension is needed, so both variants work. MD5 and DES are not offered by MIRA (§5.6, P1.9). The MD5 failures therefore do not matter.

As a reference, the Net-SNMP client against the same users with SHA-1:

| Net-SNMP `-x` | Against the Reeder user | Against the Blumenthal user |
|---|---|---|
| `AES192`, `AES256` | Decryption error | Ok |
| `AES192C`, `AES256C` | Ok | Decryption error |

So SharpSnmpLib's AES-192 and AES-256 match Net-SNMP's `C` (Cisco) variants, not its plain names. The PoC did not test a real agent.

### Walks

| Measurement (median of 3) | SharpSnmpLib worker | Net-SNMP `snmpbulkwalk` |
|---|---|---|
| v2c MIB-2 walk of core1 (40 varbinds) | 24.9 ms (probe 1.5 ms, walk 22.4 ms) | 25.5 ms |
| v3 SHA-1/AES MIB-2 walk of server1 (14 varbinds) | 15.5 ms (discovery 0.7 ms, probe 1.5 ms, walk 13.0 ms) | 21.5 ms |
| Five devices (four v2c, one v3), MIB-2 and LLDP, 169 varbinds | 144 ms in a loop, 141 ms in parallel | not measured |
| All 40 v3 pairs, probe and system group walk | 528 ms in a loop, 534 ms in parallel (16 runspaces) | not measured |

Net-SNMP times include starting the process.

* Both walks return exactly the OIDs Net-SNMP returns. The LLDP walk of core1 finds `dist1` and `dist2` in `lldpRemSysName`.
* **The parallel runs return the same results as the loop**, compared varbind by varbind over three parallel runs each, with no error. snmpsim answers one request at a time (PoC 2), so parallel runs are not faster here. These times show correctness, not MIRA's parallel speed.
* Net-SNMP prints 50 lines for the core1 walk, not 50 varbinds. Past the last object snmpsim sends `endOfMibView` varbinds that repeat the last OID. Net-SNMP prints each as `No more variables left in this MIB View`. SharpSnmpLib stops there and returns the 40 records in the device file. PoC 2 counted 50 varbinds for this walk. That is corrected in its record.
* One engine discovery serves the probe and every walk of the same item.
* `BulkWalk` returns the varbinds in the list it gets. Its return value is not the varbind count.

### Failures

| Case (1 s timeout) | Outcome | Time (single run) |
|---|---|---|
| v2c, wrong community | `Lextm.SharpSnmpLib.Messaging.TimeoutException`: `Request timed out after 1000-ms.` | 1 028 ms |
| v2c to the v3-only device | `TimeoutException` | 1 020 ms |
| v2c, answer dropped by the agent | `TimeoutException` | 1 023 ms |
| v2c, three answers delayed 500 ms each, one varbind per request | Ok, 7 varbinds | 1 515 ms |
| v2c, the same three delays in one request | `TimeoutException` | 1 012 ms |
| v2c or v3 to an unassigned lab address | `System.Net.Sockets.SocketException`: `Invalid argument` | 3 ms, 0.3 ms |
| v2c walk of a subtree the device does not have | Ok, 0 varbinds, no error | 20 ms |
| v3 probe, wrong authentication key | REPORT `usmStatsWrongDigests` | 5 ms |
| v3 probe, wrong authentication protocol (SHA-256 for a SHA-1 user) | REPORT `usmStatsWrongDigests` | 1 ms |
| v3 probe, wrong privacy key | REPORT `usmStatsDecryptionErrors` | 2 ms |
| v3 probe, wrong privacy protocol (DES for an AES user) | REPORT `usmStatsDecryptionErrors` | 1 ms |
| v3 probe, unknown user | REPORT `usmStatsUnknownUserNames` | 1 ms |
| v3 probe, no privacy for an authPriv user | REPORT `usmStatsUnsupportedSecLevels` | 1 ms |
| v3 probe, privacy for an authNoPriv user | `TimeoutException` | 1 016 ms |
| v3 walk without probe, wrong authentication key | **Ok, 0 varbinds, no error** | 2 ms |
| v3 walk without probe, wrong privacy key | **Ok, 0 varbinds, no error** | 1 ms |
| SNMPv1 GET of a missing object (error status `noSuchName`) | `Lextm.SharpSnmpLib.Messaging.ErrorException`: `error in response` | |

* **`BulkWalk` hides SNMPv3 errors.** When the agent answers with a REPORT, the walk ends with an empty list and no exception. The REPORT is only visible when the request is sent as a message: `GetRequestMessage` with `SnmpMessageExtension.GetResponse()`, then a check of the response type for `ReportPdu`. The REPORT varbind names the reason, and `Messenger` has a property for each reason OID.
* **The timeout applies to each request.** A walk can take many times `TimeoutMs` and still succeed. `BulkWalk` has no retries and no overall limit.
* A wrong community, a dropped answer and a v3 credential with privacy against a user without privacy all look like a timeout.
* An unreachable address throws `SocketException` at once instead of `TimeoutException`. The blackhole route in the lab causes this (PoC 2). The PoC did not test other networks.
* **Secrets in exceptions.** No exception message and no `ToString()` contained the community or a key. But `ErrorException.Body.ToString()` contains the v1/v2c community: `Response message: version: V1; public; Response PDU: ...`. MIRA never sends SNMPv1. The v1 GET was the one read-only request that makes snmpsim answer with an error status. The PoC found no read-only way to get an error status over v2c, so the v2c body was not checked.

### Value types

From `types1`. Text is `ToString()`, hex is `ToHexString()`, number is the typed accessor.

| Type | Stored value | `ToString()` | Other accessor |
|---|---|---|---|
| OctetString, ASCII | `types1` | `types1` | hex `747970657331` |
| OctetString, UTF-8 | `élève` | `??l??ve` (ASCII) | `ToString(UTF8)`: `élève` |
| OctetString, MAC | `00 00 5e 00 01 ff` | control characters | hex `00005E0001FF` |
| OctetString, binary | `link\n\0\xff` | `link`, control characters, `?` | hex `6C696E6B0A00FF` |
| OctetString, empty | (empty) | (empty) | hex (empty) |
| ObjectIdentifier | `1.3.6.1.4.1.32473.1.9` | `1.3.6.1.4.1.32473.1.9` | |
| TimeTicks | 123456789 | `14.06:56:07.8900000` | `ToUInt32()`: 123456789 |
| Integer32 | -5 | `-5` | `ToInt32()`: -5 |
| Counter32, Gauge32 | 4294967295 | `4294967295` | `ToUInt32()` |
| Counter64 | 18446744073709551615 | `18446744073709551615` | `ToUInt64()` |
| IPAddress | 198.18.1.17 | `198.18.1.17` | |

## Decision

Confirmed: **SharpSnmpLib 12.5.8 through `RequiredAssemblies`**. The Net-SNMP fallback is not taken. The assembly loads on Linux and, in CI, on Windows. SNMPv2c and SNMPv3 authPriv bulk walks return exactly what Net-SNMP returns, in about the time the Net-SNMP command takes. The types work inside `ForEach-Object -Parallel` with the worker rebuilt from its text, and parallel runs give the same results as a loop. The API matches the shape §5.6 expects: the 11-argument `Messenger.BulkWalk`, `Messenger.GetNextDiscovery` with `Discovery.GetResponse`, and the provider constructors. Every algorithm MIRA needs works: SHA-1 with AES-128 as the minimum, the SHA-2 family, AES-192 and AES-256, with one limit for SHA-1 and the longer AES keys (below). The problems found are workarounds inside the worker, not reasons to change the library: v3 errors need an explicit probe, the community must not be read from `ErrorException.Body`, and text needs an explicit encoding.

## Consequences

For P3.1 (`SnmpWalk` worker), P3.6 (provider) and P1.9 (credentials). `SnmpWalkWorker.ps1` is a starting point for the worker, and the PoC lab for the P3.1 smoke test.

* **v3 probe as a message.** The v3 probe sends `GetRequestMessage` for `sysObjectID.0` and checks for a REPORT before any walk. Discovery runs once per item, and its report serves the probe and the walks. Without the probe a wrong v3 credential looks like a device with empty tables.
* **v3 error mapping.** `usmStatsWrongDigests` and `usmStatsUnknownUserNames` are `SNMP_AUTH_FAILED` as §5.6 says. `usmStatsDecryptionErrors` (wrong privacy key or protocol) and `usmStatsUnsupportedSecLevels` (privacy missing) end as `SNMP_AUTH_FAILED` as well (decided after the PoC, §5.6). A privacy credential against a user without privacy ends as `SNMP_TIMEOUT`.
* **Timeouts and budget.** `TimeoutMs` applies to each request, and `BulkWalk` neither retries nor limits a whole walk. Retries (§5.11) and `Snmp.DeviceTimeBudgetSeconds` are the worker's job. It can check the budget between walks. To stop a walk that is running, `Messenger.BulkWalkAsync` has an overload with a `CancellationToken`. The PoC did not test it.
* **Exceptions.** The worker catches `Lextm.SharpSnmpLib.Messaging.TimeoutException`, `System.Net.Sockets.SocketException` and `Lextm.SharpSnmpLib.Messaging.ErrorException`. It logs only the type and `Exception.Message`, never `ErrorException.Body`, because the body contains the community. A `SocketException` ends as the new code `SNMP_UNREACHABLE` (decided after the PoC, §5.6).
* **Varbind conversion.** `Text` is `ToString(UTF8)` for OctetString and `ToString()` for other types. TimeTicks also needs the number from `ToUInt32()`, because `ToString()` gives a `TimeSpan` format. `Hex` is `ToHexString()` (uppercase, no separators). `endOfMibView` and an absent subtree both end the walk without error.
* **Algorithms for P1.9.** Offer SHA-1, SHA-256, SHA-384 and SHA-512 with AES-128, AES-192 and AES-256, plus authNoPriv with a warning (§5.6). There is no SHA-224. With SHA-1, AES-192 and AES-256 work only with agents that use the Reeder (Cisco) key extension. With SHA-256 and longer they work with both. Decided after the PoC (§5.6): MIRA does not offer 3DES, and it allows SHA-1 with AES-192 or AES-256 and documents the limit.
* Plan changes, applied in the same PR: §5.6 (verified API shape, v3 probe as a message, REPORT reasons and their codes, exception types and what to log, timeout per request, varbind conversion, the algorithm list), §7.6 (a static check that `src/` never reads `.Body` of a SharpSnmpLib exception), §12 (the SharpSnmpLib risk did not occur, and a row for the Reeder limit), the P1.9 and P3.6 rows and Appendix B (`SNMP_UNREACHABLE`).
