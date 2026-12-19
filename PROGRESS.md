# MIRA progress

The ledger for the agent and the human. Tasks and acceptance criteria live in `docs/plan/MIRA_implementation_plan.md` §9 and §11; this file only tracks their state.

Status: `Todo`, `In progress` (on the task branch), `Done` (set in the task PR, counts once merged), `Blocked` (reason in Notes).
Each task gets its own branch `task/<id>-<slug>` and its own PR.

## Phase gates

| Phase | Gate | Date | Notes |
|---|---|---|---|
| 0 Foundations and PoCs | Passed | 2026-12-14 | CI green on `main` (run 49324938008, Ubuntu and Windows), six PoC records, real hashes for the shipped components in `dependencies.psd1`, no fallback taken, P0.5 plan changes applied in #12 |
| 1 Core infrastructure | Open | | |
| 2 ICMP and local ARP | Open | | |
| 3 SNMP provider | Open | | |
| 4 Lab and first integration test | Open | | |
| 5 Identity and merge | Open | | |
| 6 Storage, history and diff | Open | | |
| 7 Topology | Open | | |
| 8 Report and CSV | Open | | |
| 9 Orchestration and UX | Open | | |
| 10 Documentation and release | Open | | |
| MVP gate (§10) | Open | | |

## Phase 0: Foundations and proofs of concept

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P0.1 | Repository skeleton, `.gitignore`, LICENSE, CHANGELOG, README stub, manifest, module name check | S | Done | `task/p0-1-repo-skeleton` | Human creates the repository and commits the harness first. Extend the existing `.gitignore`, keep its harness lines |
| P0.2 | `build.ps1` (Bootstrap, Fetch, Build, Analyze), `dependencies.psd1` with hashes, notices, `RequiredAssemblies` | M | Done | `task/p0-2-build-script` | Approval prompts for the dependency and analyzer settings files |
| P0.3 | CI workflow, unit job only, placeholder test | S | Done | `task/p0-3-ci-workflow` | Approval prompt for `.github/workflows/`. Human sets required checks afterwards |
| P0.4 | PoC 1 SharpSnmpLib | M | Done | `task/p0-4-sharpsnmplib` | SharpSnmpLib 12.5.8 confirmed, no fallback. Walks run against the PoC 2 lab (see Decisions) |
| P0.5 | PoC 2 snmpsim lab | M | Done | `task/p0-5-snmpsim-lab` | Creates `lab/requirements.txt`, hashed with pip and the PyPI JSON API (see Decisions). One snmpsim responder confirmed |
| P0.6 | PoC 3 ICMP sweep | S | Done | `task/p0-6-icmp-sweep` | Default `Icmp.Method` `PingAsync` as a sliding window, `Icmp.ThrottleLimit` 128 (see Decisions). The human added the timeout route as root |
| P0.7 | PoC 4 report (vis-network, 500 nodes, strict CSP) | M | Done | `task/p0-7-report-vis-network` | vis-network 10.1.5 confirmed, no fallback. Hierarchical layout without physics, every subnet collapsed with endpoints on demand and a subnet list (see Decisions). The human ran the pages in Firefox 161 and Chrome 161 on the host |
| P0.8 | PoC 5 JSON scale | S | Done | `task/p0-8-json-scale` | JSON confirmed, no fallback. 5 000 devices: 16.3 MB and 0.8 s per save, 8.5 s to compare two scans. Schema without `anyOf` or `oneOf`, string dates on read, header-only List with scan id checks, every file created with mode 600 (see Decisions) |
| P0.9 | PoC 6 Pester 6 (coverage, mocks with parallel code) | S | Done | `task/p0-9-pester6` | Pester 6.2.0 confirmed, no fallback. `UnitTest` writes Cobertura coverage of `src/Mira` and fails below 80 % on the core folders. Workers go to `Private/Workers`, outside the gate, because the tracer does not see runspaces. `Run.Parallel` stays off: files share `MIRA_HOME` (see Decisions). Windows coverage from the PR's CI run |

## Phase 1: Core infrastructure

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P1.1 | Data root, `MIRA_HOME` override, restricted permissions | S | Done | `task/p1-1-data-root` | `Get-MiraDataRoot` only resolves the path. `New-MiraDirectory` creates each missing level with mode 700, because .NET sets the mode only on the last folder, and checks each new folder after creation. Its `CONFIG_INVALID` and `STORAGE_FOLDER_UNSAFE` errors and the `STORAGE_ROOT_EXPOSED` warning are inline texts until P1.3 moves them to `New-MiraErrorRecord` and `Mira.Strings.psd1` (see Decisions) |
| P1.2 | Configuration: defaults, deep merge, validation | M | Done | `task/p1-2-configuration` | `Get-MiraConfiguration`, `Test-MiraConfiguration` and `Merge-MiraConfiguration` are private. The limits of every key follow the table in Decisions. The `CONFIG_INVALID` error and the unknown key warning are inline texts until P1.3 moves them to `New-MiraErrorRecord` and `Mira.Strings.psd1` (see Decisions) |
| P1.3 | Event catalog, strings, `New-MiraErrorRecord` | S | Done | `task/p1-3-event-catalog` | `Initialize-MiraModule` loads `Data/events.psd1` and `Mira.Strings.psd1` from the dev loader and the built module. `Get-MiraString` and `New-MiraErrorRecord` replace every inline P1.1 and P1.2 text. Strings entries have nested `Cases`, shared texts use `TEXT_` keys, and the catalog holds only the codes in use (see Decisions). `Strings.Tests.ps1` checks keys, cases and codes in both directions and keeps user-facing text out of `Private/` |
| P1.4 | Logging: queue, `Sync-MiraLog`, redaction, retention | M | Done | `task/p1-4-logging` | `Open-MiraLog` and `Close-MiraLog` keep the log of the running scan in module state, `Write-MiraLog` mirrors at once and enqueues code, case and arguments, `Sync-MiraLog` is the one writer. `Logging.Level` filters the file only. A failed write warns once with `LOG_WRITE_FAILED` and drops the entries. Retention goes by the `yyyyMMdd` folder name and warns with the new code `LOG_PRUNE_FAILED`. One writer per scan: the first write opens the file with `CreateNew` and it stays open until `Close-MiraLog`. After a failed write the rest of the scan only goes to the streams. `Sync-MiraLog` has no `-WhatIf` or `-Confirm` (see Decisions) |
| P1.5 | Atomic file writes and data store lock | S | Done | `task/p1-5-atomic-write-lock` | `Write-MiraFileAtomic` writes a temp file with `CreateNew` and mode 600, flushes it to the disk and moves it with `Move-MiraFile`, which retries on Windows while the target is in use. A failed write or move deletes the temp file and rethrows the .NET error, because Appendix B has no code for it. `Lock-MiraDataStore` keeps `mira.lock` open with `FileShare.None` in module state. `Test-MiraFileInUseError` tells a held file from other I/O errors by its HResult per platform. `Unlock-MiraDataStore` keeps the file. None of them has `-WhatIf` (§4.2) |
| P1.6 | `Invoke-MiraWithRetry` | S | Done | `task/p1-6-retry` | `-RetryCount` and `-BackoffBaseMs` are mandatory, so the defaults stay only in `defaults.psd1`, with the same limits as `Test-MiraConfiguration`. The first retry waits `BackoffBaseMs` (n starts at 0, which matches the 4.75 s in §7.2). Every terminating error is retried, the last one is thrown unchanged, and output of a failed attempt is dropped. A stray `break` or `continue` in the script block is a MIRA bug and throws an `UnreachableException` after one attempt. The verbose stream names only the type of the error. Tests measure the real pauses, because §7.3 does not allow a mock of `Start-Sleep` |
| P1.7 | Factories and format views | M | Done | `task/p1-7-factories-format-views` | The four factories are in `Private/Core/Factories.ps1`. An unknown value is `$null` (also empty text), an unknown list an empty `[string[]]` or `[object[]]`. `DisplayName` is computed, nothing else is derived, sorted or deduplicated. `New-MiraDevice` needs at least one typed alias and one source. Interface `Type` is the number, `AdminStatus` and `OperStatus` are names, as in the PoC 5 schema. `New-MiraScanContext` only builds the object (`ScanId`, `Config`, `Credentials`, `LogQueue`, `Scope`), and `New-MiraScanId` makes the id. Views exist for devices, interfaces and links (see Decisions). 5 000 devices take 0.5 s and 24 000 interfaces 1.2 s to build |
| P1.8 | Scope: `Resolve-MiraScope`, `Test-MiraTargetInScope` | M | Todo | | |
| P1.9 | `New-MiraSnmpCredential` | S | Todo | | |

## Phase 2: ICMP and local ARP providers

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P2.1 | `Register-MiraProvider`, `Invoke-MiraWorker`, provider contract suite | M | Todo | | |
| P2.2 | ICMP provider | M | Todo | | |
| P2.3 | Local ARP provider (Windows, Linux, macOS parsers) | M | Todo | | |

## Phase 3: SNMP provider

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P3.1 | `SnmpWalk` worker | M | Todo | | |
| P3.2 | System, interface, address, forwarding, bridge and entity parsers | M | Todo | | |
| P3.3 | LLDP parsers | M | Todo | | |
| P3.4 | Router ARP parsers | S | Todo | | |
| P3.5 | Vendor profiles | S | Todo | | |
| P3.6 | SNMP provider orchestration | M | Todo | | |

## Phase 4: Lab generator and first integration test

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P4.1 | Lab topology schema and topologies | S | Todo | | |
| P4.2 | `New-MiraLabData.ps1` | L | Todo | | |
| P4.3 | `Start-MiraLab.ps1` and `Stop-MiraLab.ps1` | M | Todo | | |
| P4.4 | Integration job in CI and first integration test | S | Todo | | Approval prompt for the workflow |
| P4.5 | `Export-MiraSnmpFixture.ps1` | S | Todo | | |

## Phase 5: Identity and merge

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P5.1 | Alias normalization and exclusion list | S | Todo | | |
| P5.2 | `Merge-MiraDevice` | L | Todo | | |
| P5.3 | Integration: identities equal `expected.json` | S | Todo | | |

## Phase 6: Storage, history and diff

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P6.1 | Snapshot schema v1, `Register-MiraStorage`, storage contract suite | M | Todo | | |
| P6.2 | JSON storage backend | M | Todo | | |
| P6.3 | Snapshot migration registry | S | Todo | | |
| P6.4 | `Compare-MiraSnapshot` | L | Todo | | |
| P6.5 | `Get-MiraScan`, `Get-MiraDevice`, `Compare-MiraScan` | M | Todo | | |
| P6.6 | Integration: `small` then `small-v2` diff | M | Todo | | |

## Phase 7: Topology

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P7.1 | `New-MiraTopology` | M | Todo | | |
| P7.2 | `Resolve-MiraTopologyLevel` | M | Todo | | |
| P7.3 | Integration: levels equal `expected.json` | S | Todo | | |

## Phase 8: Report and CSV

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P8.1 | `ConvertTo-MiraReportModel` | M | Todo | | |
| P8.2 | Report template, CSS, JS and strings | L | Todo | | |
| P8.3 | `Export-MiraHtmlReport` | M | Todo | | |
| P8.4 | `Export-MiraCsvReport` | S | Todo | | Manual Excel check by the human, noted in the PR |
| P8.5 | `Export-MiraReport` | S | Todo | | |
| P8.6 | Browser tests in CI | M | Todo | | Runs in CI only. Approval prompt for the workflow |

## Phase 9: Orchestration and user experience

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P9.1 | `Start-MiraScan` pipeline | L | Todo | | |
| P9.2 | Credential prompt behaviour | S | Todo | | |
| P9.3 | Progress, verbose messages, remediation texts | M | Todo | | |
| P9.4 | `Get-MiraLog` | S | Todo | | |
| P9.5 | Performance check | S | Todo | | |

## Phase 10: Documentation and MVP release

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| P10.1 | README | M | Todo | | |
| P10.2 | `about_Mira`, help, docs | M | Todo | | |
| P10.3 | Release workflow | S | Todo | | The human pushes the `v1.0.0` tag after the MVP gate |

## Nice-to-haves (locked until the MVP gate is Passed)

| ID | Task | Size | Status | Branch | Notes |
|---|---|---|---|---|---|
| N1 | Comparison with a reference source | | Todo | | |
| N2 | Vendor and device type | | Todo | | |
| N3 | Port map | | Todo | | |
| N4 | Communication map | | Todo | | |
| N5 | HTML launcher | | Todo | | Starts with PoC 7 |
| N6 | Scheduled scans, notifications and metrics | | Todo | | |
| N7 | Remote terminal | | Todo | | |

## Decisions

Answers from the human, newest last.

| Date | Task | Question | Answer |
|---|---|---|---|
| 2026-12-04 | P0.1 | §8.2 lists `FormatsToProcess` (file comes in P1.7) and the dev loader calls `Initialize-MiraModule` (no task creates it), so import fails as written. What does P0.1 do? | Leave both out for now. Later tasks add them, like `RequiredAssemblies` in P0.2 |
| 2026-12-04 | P0.1 | Copyright holder for `LICENSE` and the manifest (§8.2 leaves `<NAAM>` and `<JAAR>` open)? | Luke Bouvard, 2026 |
| 2026-12-04 | P0.1 | Pester 6 is not installed before P0.2 Bootstrap. Tests in P0.1? | No Pester tests in P0.1. The `/verify` import smoke test covers it |
| 2026-12-05 | P0.2 | §8.1 says the merged `Mira.psm1` ends with `Initialize-MiraModule`, which no task has created yet. What does Build do? | Leave the call out, as in the P0.1 dev loader. The task that adds `Initialize-MiraModule` adds the call to the loader and to Build |
| 2026-12-05 | P0.2 | The row lists only Bootstrap, Fetch, Build and Analyze, but every task needs Pester tests and a passing UnitTest. Add UnitTest now? | Yes, minimal: NUnit XML, `FailedContainersCount` check, `tests/expected-test-count.txt`. Tests in `tests/Build` (built module, wrong hash with a pre-seeded cache). Cobertura and the coverage gate wait for P0.9 |
| 2026-12-05 | P0.2 | Pester pin: 6.3.0 (released 2026-12-05) or 6.2.0 (2026-09-09)? | 6.2.0 |
| 2026-12-05 | P0.2 | The SharpSnmpLib nupkg has no license file and the §8.1 Build copy list has neither `LICENSE` nor `THIRD-PARTY-NOTICES.md`, so `out/Mira` would ship the DLL without its notice. What does Build do? | Copy `LICENSE` and `THIRD-PARTY-NOTICES.md` into `out/Mira`. Request the §8.1 change in the PR |
| 2026-12-05 | P0.2 | PSScriptAnalyzer 1.25.0 throws intermittently (thread-safety race). The pin to 1.24.0 was dropped from the Decisions table and `cdn.oneget.org` was allowlisted. Which decision holds? | Stay on 1.25.0 and add a warm-up pass before Analyze. P0.2 resumes |
| 2026-12-05 | P0.2 | The warm-up still crashed or hung in about 4 of 5 Analyze runs. PSUseCorrectCasing in its own pass, then every other rule without it, passed 10 of 10. Which layout? | Split the passes. Findings from both passes count. Stays on 1.25.0 |
| 2026-12-05 | P0.2 | Under load the split still failed 19 of 40 Analyze runs, and the other rules alone crash too (`CommandInfo.ResolveParameter`). Pin 1.24.0, or retry 1.25.0 in a child process? | Pin 1.24.0. The human adds `devopsgallerystorage.blob.core.windows.net` to the allowlist. Claude stress-tests 1.24.0 before pinning and removes the split. P0.2 is Blocked until then |
| 2026-12-05 | P0.2 | PSScriptAnalyzer 1.24.0 crashes as often as 1.25.0 (24 of 40 runs under load), so the 1.24.0 pin fixes nothing. How to go on? | Back to 1.25.0 and fix our scripts: remove the parts that crash. So `Export-ModuleMember` leaves `TestHelpers.psm1` (a test keeps it out of analyzed scripts) and `PSUseCorrectCasing` runs alone before the other rules. 164 of 165 loaded runs passed, against 13 of 30 before |
| 2026-12-05 | P0.2 | Keep the test that bans `Export-ModuleMember` in analyzed scripts? | Claude decides (asked by the human): keep it as a temporary guard. Remove it and the casing pass once a PSScriptAnalyzer release contains pull requests 2206 and 2304 |
| 2026-12-05 | P0.2 | Is `cdn.oneget.org` in the allowlist still needed? | Yes, Microsoft lists it as a required host |
| 2026-12-05 | P0.2 | §2.2 asks for the license text at the pinned tag. Use the commit the SharpSnmpLib nupkg names (`c1d30bd`)? | Yes |
| 2026-12-05 | P0.2 | May `tests/Build` mock build tools outside the §7.3 boundaries? | Claude decides (asked by the human): yes, but only external tools that would use the network, install software or nest Pester (`Invoke-WebRequest`, `Install-PSResource`, `Invoke-ScriptAnalyzer`, `Invoke-Pester`, `Import-Module` for Pester). Module tests keep the two boundaries |
| 2026-12-05 | P0.2 | Do §4.2 and §4.4 apply to `build/` and `lab/` scripts? | Claude decides (asked by the human, who says they mainly apply to module code): only the correctness rules (approved verbs, no aliases or positional parameters, `-LiteralPath` for data paths, `Join-Path` or `[System.IO.Path]` APIs, lists instead of `+=`, `@(...).Count`, validated script parameters, script help, narrow catch blocks that never swallow). Not the module conventions (`New-MiraErrorRecord`, event codes, `ThrowTerminatingError`, `ShouldProcess` beyond the analyzer, help per helper). A script may set `$ErrorActionPreference = 'Stop'` at the top. `[CmdletBinding()]` and `[OutputType()]` are allowed, not required |
| 2026-12-05 | P0.2 | Apply the plan changes requested in the P0.2 PR (§2.2, §4, §6, §7.3, §8.1, §8.2, §9, §12)? | Yes, in a separate docs PR after the P0.2 merge |
| 2026-12-05 | P0.2 | §6 "Tampered dependencies" reads as if the dev modules are hash-checked, but Bootstrap pins them by exact version only. Clarify the plan or pin nupkg hashes? | Clarify the plan. Dev modules stay pinned by exact version, without a hash |
| 2026-12-05 | P0.2 | The P0.2 PR asked to drop the aligned `=` signs from the §8.1 and §8.2 samples because `PSUseConsistentWhitespace` flags them. Drop alignment, or keep it? | Keep aligned `=` signs. Set `IgnoreAssignmentOperatorInsideHashTable = $true` so multi-line hashtables may align. `PSAlignAssignmentStatement` stays off. Aligned variable assignments are still flagged |
| 2026-12-05 | P0.2 | No §9 task creates `Initialize-MiraModule`, yet the loader and `Build` wait for "the task that creates it". Which task owns it? | Claude decides (asked by the human): P1.3 creates it (event catalog and strings) and adds the call to the dev loader and to `Build`. P2.1 adds provider registration, P3.5 vendor profiles and P6.1 storage registration. Recorded in §8.2 and the four task rows |
| 2026-12-05 | P0.2 | `Build` rejects files in `src/Mira/lib/` and `src/Mira/Data/report/vendor/` that `dependencies.psd1` does not name. Keep that as a fixed rule, or narrow it? | Claude decides (asked by the human): keep it. Those folders hold only files `Fetch` extracts, which matches §2.2 (every shipped component is pinned and hash-checked). Our own report files go elsewhere in `Data/report/`. Recorded in §2.2 and §3 |
| 2026-12-05 | P0.3 | §8.3 pins actions by full commit SHA, but Claude cannot look the SHAs up (`gh api`, WebFetch to api.github.com and `git ls-remote` are blocked). Which SHAs? | The human supplied them: `actions/checkout` v7.0.1 `3d3c42e5aac5ba805825da76410c181273ba90b1`, `actions/upload-artifact` v7.0.2 `cf430e030ddbb5b0abf93d22962f4752f3646cd9`. Checked by the human with `git ls-remote 'refs/tags/<tag>*'`: one line per tag, no `^{}` line, so both are lightweight tags and the SHAs are commits |
| 2026-12-05 | P0.3 | P0.3 asks for "a placeholder test". Add a trivial test under `tests/Unit`, or count the existing tests? | Claude decides (asked by the human): no placeholder. The 62 `tests/Build` tests give the unit job real work, and `UnitTest` already runs `tests/Unit` and `tests/Contract` once they hold tests |
| 2026-12-06 | P0.4 | P0.4 needs the snmpsim lab and `lab/requirements.txt` from P0.5 for its v2c and v3 walks. Which order? | P0.5 first. P0.4 then runs both walks against the finished lab |
| 2026-12-06 | P0.5 | The Bash guard blocks every pip resolve or download and uv. How are the transitive hashes for `lab/requirements.txt` produced? | pip only: Claude reads `requires_dist` and the sha256 digests from the pypi.org JSON API, writes `==` pins with `--hash` lines, and `pip install --require-hashes` is the check. No tool outside §2.2 |
| 2026-12-06 | P0.5 | pysnmp lists `cryptography` only as a dev extra, but v3 privacy probably needs it. Add `cryptography`, `cffi` and `pycparser` if v3 authPriv fails without them? | Yes, only if the PoC shows they are needed. Record it in the PoC record and the PR |
| 2026-12-06 | P0.5 | Pin Playwright and pytest in P0.5 as well (§3)? | No. P0.5 pins only the lab. The task that adds the browser tests adds Playwright and pytest |
| 2026-12-06 | P0.5 | snmpsim 1.3.0 (uploaded 2026-12-06) needs pysnmp 7.1.35 (2026-12-05). Pin those, or the previous releases? | snmpsim 1.2.2 (2026-04-26), pysnmp 7.1.34 (2026-11-24) and pyasn1 0.6.5 (2026-10-27) |
| 2026-12-06 | P0.5 | snmpsim 1.2.2 does not start: `snmpsim/utils.py` imports `pysmi` for its banner, but pysmi is only in the `dev` extra. Which pysmi to pin? | Verify the crash (confirmed: `ModuleNotFoundError: No module named 'pysmi'`, `pip check` clean). If snmpsim itself is broken, try snmpsim 1.3.0 (with pysnmp 7.1.35) instead |
| 2026-12-06 | P0.5 | snmpsim 1.3.0 exits without `cryptography` (its default v3 user uses DES privacy). Which cryptography version? | 50.0.2 (2026-09-30), with cffi 2.1.1 (2026-08-03) and pycparser 3.12 (2026-10-22) |
| 2026-12-06 | P0.5 | Which platform wheels does `lab/requirements.txt` hash for cryptography and cffi? | Linux x86_64 and aarch64 manylinux wheels (cffi only cp312), plus the sdist |
| 2026-12-06 | P0.5 | Thirteen cryptography hashes (three glibc baselines, two ABI tags, two architectures) is a lot. How far to narrow? | cp311-abi3 `manylinux_2_34` wheels for x86_64 and aarch64, plus the sdist. Older glibc builds from the sdist |
| 2026-12-08 | P0.5 | When cryptography or cffi fall back to their sdist, pip installs the build requirements without hash checks. Add `--only-binary :all:` to the install command, drop the sdist hashes, or keep it? | Claude decides (asked by the human): drop the sdist hashes. pip then fails closed on a platform without a hashed wheel, and neither the documented command nor CI changes. Replaces "plus the sdist" in the two rows above |
| 2026-12-08 | P0.5 | Apply the plan changes requested in the P0.5 PR (§2.2, §7.2, §8.1) in a separate docs PR after the merge, as for P0.2? | Claude decides (asked by the human): yes. §2.2 gets a note on the snmpsim row, not new rows, because `lab/requirements.txt` holds the full list |
| 2026-12-08 | P0.4 | SharpSnmpLib has 3DES, and it works with SHA-1 and SHA-2. §5.6 forbids MD5 and DES but does not mention 3DES. Should P1.9 offer it? | Claude decides (asked by the human): no. MD5, DES and 3DES are not offered. NIST has disallowed 3DES for encryption since 2024, SNMP only defined it in an expired draft, and devices with 3DES generally have AES-128. Recorded in §5.6 and P1.9 |
| 2026-12-08 | P0.4 | SharpSnmpLib extends AES-192/256 keys only the Reeder way, so SHA-1 with AES-192 or AES-256 fails against Blumenthal agents. Allow the pair and document it, or refuse it in `New-MiraSnmpCredential`? | The human asked whether this weakens security and whether the limit is certain. The source of 12.5.8 and 12.5.9 extends keys only the Reeder way, with no option. Refusing gains no security (the extra key bytes derive from the same 20 SHA-1 bytes either way) and would block Reeder agents such as Cisco. Claude decides (asked by the human): allow the pair, explain the limit in the `SNMP_AUTH_FAILED` remediation and the help, recommend SHA-256 or longer. Recorded in §5.6, §12 and P1.9 |
| 2026-12-08 | P0.4 | Which codes for the v3 reports `usmStatsDecryptionErrors` and `usmStatsUnsupportedSecLevels`, and for a `SocketException` that fails at once? | Claude decides (asked by the human for best practice): all four credential mismatches (unknown user, wrong digest, decryption error, unsupported security level) end as `SNMP_AUTH_FAILED` with the reason in the message, without retries. Unknown engine ID and not in time window trigger one more discovery first. A `SocketException` gets the new code `SNMP_UNREACHABLE`, without retries, because its cause and fix differ from a timeout. Recorded in §5.6, P3.6 and Appendix B |
| 2026-12-08 | P0.4 | Apply the plan changes requested in the P0.4 PR (§5.6, §7.6, §12) in a separate docs PR after the merge, as for P0.2 and P0.5? | Update the plan. Applied in the P0.4 PR itself, together with the three decisions above |
| 2026-12-08 | P0.4 | The P0.4 plan update put a 45-line SharpSnmpLib code sample in §5.6. Keep it, and turn the older samples into prose as well? | No to both. The plan is a guideline for later tasks. Templates, samples and examples that the code will adapt stay. Finished implementation code does not belong there: it costs tokens on every read and is written during the task anyway. §5.6 names the verified calls and points to `poc/01-sharpsnmplib/SnmpWalkWorker.ps1` |
| 2026-12-08 | P0.6 | The lab cannot make an address time out: unassigned addresses hit the blackhole route and fail in about 20 ms, and the limited sudo allows only `/32` addresses and the blackhole route. How does PoC 3 measure dead hosts that time out? | The human adds `ip route add 198.18.64.0/18 dev mira-lab0` once, as root in the container. Unassigned addresses in that /18 go into the dummy interface and time out. The PoC measures fast fail (`198.18.40.0/24`, `198.18.48.0/20`) and timeout (`198.18.65.0/24`, `198.18.80.0/20`). No harness change |
| 2026-12-08 | P0.6 | Default `Icmp.ThrottleLimit`? Sweep time halved with each doubling from 16 to 128 (timeout /20: 192, 96, 48, 24 s) with no missed or false hosts. 128 is the highest value measured | 128 |
| 2026-12-08 | P0.6 | The PoC 3 defaults change §5.6, §5.11 and §12. Apply them in this PR or in a separate docs PR? | In this PR, as for P0.4 |
| 2026-12-08 | P0.6 | Default `Icmp.Method`? Lab /20 at throttle 128: runspaces 25.0 s (dead hosts time out) and 3.3 s (fail fast), PingAsync in batches 33.3 s and 1.5 s, PingAsync as a sliding window 24.2 s and 1.5 s, with the CPU of batches and flat memory. The plan describes PingAsync as batches | `PingAsync`, implemented as a sliding window: up to `Icmp.ThrottleLimit` pings in flight in one runspace, a new ping as soon as one ends. The human first asked whether the pings run in parallel: yes, up to the throttle limit at once. §5.6 and §12 change from batches to the window |
| 2026-12-08 | P0.6 | The plan review found that the §5.6 edit leaves open how `Invoke-MiraWorker` runs the `PingAsync` worker with all targets in one call: the sample and the P2.1 criterion only know per-item workers. How? | All-items mode in P2.1: a worker is registered as per-item or all-items. `Invoke-MiraWorker` calls an all-items worker once, in the caller's runspace, with every item and the throttle limit, and streams its results through the same progress tracking. `Parallel = $false` changes nothing for it. P2.1 builds and tests the mode, P2.2 registers the `PingAsync` worker that way. `Invoke-MiraWorker` stays the single mock boundary |
| 2026-12-11 | P0.7 | The container has no browser libraries, fonts or apt, so PoC 4 cannot render its pages there. Who runs them in a browser? | The human, on the host in Edge or Chrome: opens the generated pages, runs every mode and pastes the results JSON. No Playwright pin and no harness change |
| 2026-12-11 | P0.7 | Is the screenshot in `docs/poc/` needed? (asked by the human) | Yes, as the P0.7 row says. It shows whether a 500-node hierarchical layout and the subnet clusters are readable, which the timings cannot show |
| 2026-12-11 | P0.7 | PoC 4: a hierarchical layout of all 500 nodes is unreadable (one flat line) and takes 10.4 s with physics. vis-network clustering costs 1.2 s at 500 and 86 s at 5 600 nodes (its layout counts hidden nodes, and the cheap path needs an undocumented argument). What does §5.9 say? | Hosts on demand: the hierarchical layout runs without physics, hosts are collapsed into their subnet node and added or removed on double-click with documented DataSet calls. The free layout uses physics with the same collapsed subnets |
| 2026-12-11 | P0.7 | When do a subnet's hosts start collapsed? §5.9 says "for large networks" without a threshold | Always, whatever the network size |
| 2026-12-11 | P0.7 | Apply the PoC 4 plan changes (§5.9 topology and LF before hashing, §7.4, §12, P8.2) in this PR or a separate docs PR? | In this PR, as for P0.4 and P0.6 |
| 2026-12-11 | P0.7 | The P0.7 row says "compare with Cytoscape.js if problems". The slow paths (hierarchical physics, vis-network clustering) were fixed with vis-network settings, so Cytoscape.js was not tested. Waive the comparison? | Yes, waived. vis-network stays |
| 2026-12-11 | P0.7 | P8.2 requires keyboard-accessible controls, but §5.9 only opens a subnet by double-click on the canvas. Which control? | A subnet list next to the topology with an open and close button per subnet, reachable by keyboard. Double-click stays as a shortcut. The §7.4 browser test opens subnets through the list |
| 2026-12-11 | P0.7 | Only endpoints attached to a subnet node start collapsed. Are all other nodes (switches, routers, LLDP-only devices without a subnet) shown from the start? | Yes. Only subnet endpoints collapse. Everything else is visible from the start, including the router that owns a subnet |
| 2026-12-11 | P0.7 | Subnet links connect a subnet node to its endpoints and to its owning router, and Free mode has no levels. How does the report model mark a subnet's endpoints? | Each endpoint node lists the ids of the subnet nodes it belongs to. A node without that list is always visible. P8.1 fixes the field in its golden file |
| 2026-12-12 | P0.8 | PoC 5 at 5 000 devices: save 0.8 s and 16.3 MB per snapshot, one load 4.2 s (Test-Json 2.3 s), diff 0.7 s, two loads plus diff 8.5 s (2.0 s at 1 000). Most of the load time and memory comes from Test-Json and the PowerShell objects, not the file format. Confirm JSON, or schedule the SQLite backend? | Confirm JSON. No fallback |
| 2026-12-12 | P0.8 | The PoC suggests three plan changes: nullable patterned values as type arrays instead of `anyOf` in the schema (one Test-Json error record instead of 36 549), `ConvertFrom-Json -DateKind String` on read (timestamps otherwise change on the next save), and `List` reading only the header and summary (35 ms against 4.2 s per 5 000-device file). Apply them in this PR or only list them? | Apply them in this PR (§5.7, P6.1, P6.2, §12), as for P0.4, P0.6 and P0.7 |
| 2026-12-12 | P0.8 | Security review: the new header-only `List` drops the only check on the `ScanId` in a file, so pruning could pass a planted id such as `../../x` to `Remove`. How does `List` treat a file that does not parse, lacks the header fields, or whose header `ScanId` differs from its file name? | Skip it with a `SNAPSHOT_INVALID` warning and list the rest. `List` takes the id from file names that match the scan id pattern. `Remove` checks the pattern again and that the path stays under `scans/`. In §5.7 and P6.2, this PR |
| 2026-12-12 | P0.8 | "One invalid value gives exactly one schema error" (P6.1) holds only without any `anyOf` or `oneOf`. With `anyOf`, an invalid `PrimaryIp` gives 1 463 records in 200 devices, the first pointing at another device. Widen the §5.7 rule? | Yes: no `anyOf` or `oneOf` in the snapshot schema. Nullable values use type arrays, nullable enums list `null`. In this PR |
| 2026-12-12 | P0.8 | The §5.7 atomic write leaves the temp file at 0644 during the write (umask 0022). Apply `UnixCreateMode` 600 and cleanup on failure to §5.7 and P1.5, plus PoC 5 notes for P1.7 (`@()` for array properties), P6.2 (re-measure type names) and P10.2 (disk use per scan), in this PR or list them? | Apply all in this PR |
| 2026-12-12 | P0.8 | Log files and `mira.lock` do not go through the atomic write, so they have the same 0644 window during creation. Should every file MIRA creates start at mode 600 (P1.1, P1.4, P1.5), or only the atomic write's temp file? Claude recommended every file and folder | Every file and folder: on Unix folders are created with mode 700 and files with 600, set at creation and never changed afterwards. In §5.7, §6, P1.1, P1.4 and P1.5, this PR |
| 2026-12-12 | P0.8 | The human asked for a critical second look at SQLite. Of a 4.2 s load at 5 000 devices, JSON parsing is 0.84 s; Test-Json (2.3 s) and type names (1.0 s) are validation policy and PowerShell. SQLite would win filtered `Get-MiraDevice` and `List` over many scans, but adds native libraries per OS (macOS not in CI), probably slower whole-scan save and load, no memory gain, and risk on network shares. Does the JSON decision stand? | Yes, JSON stays. Revisit SQLite only for history queries across scans, networks past about 10 000 to 20 000 devices, or hundreds of kept scans, with its own native-loading PoC first |
| 2026-12-12 | P0.8 | The security re-review left a nit for P6.2: `^...$` accepts a trailing newline, `-match` and `ValidatePattern` ignore case, and `List` should skip header fields of the wrong type. Fix it in the plan now §5.3 defines the exact check `\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\z`, case-sensitive, through one helper (`\d` also matches Arabic-Indic digits, checked); the schema adds length 25. §4.6 template, §5.7 (`List` skips wrong types, `Read` checks the header id), P6.2 and P6.5 criteria updated |
| 2026-12-12 | P0.9 | §7.5 says `CodeCoverage.Path` lists only the core folders, and also that whole-module coverage is reported. One Pester report cannot give both. How does `UnitTest` measure? | `CodeCoverage.Path` is the whole `src/Mira`. `coverage.xml` (Cobertura) covers every file. The gate sums the line hits of the files under the core folders from that file and fails below 80 %. The whole-module figure is printed for information |
| 2026-12-12 | P0.9 | PoC 6: the Profiler tracer never counts code that runs in `ForEach-Object -Parallel` or `Start-ThreadJob` runspaces, and unit tests mock `Invoke-MiraWorker`, so a worker script block only adds missed lines to its file. §3 puts the SNMP transport in the gated `Private/Snmp`. Where do workers live? | One file per worker in `Private/Workers/<Name>.ps1`, outside the gate. They still count in whole-module coverage, and integration tests cover them. §3, §5.6 and §7.5 updated |
| 2026-12-12 | P0.9 | Apply the PoC 6 plan changes in this PR, as for P0.4 to P0.8 (the two answers above, a §7.3 rule never to pass a script block into `Start-ThreadJob` or a runspace in tests, and the §7.5 and §8.1 gate details)? | Yes, in this PR. The gate passes while the core folders hold no script, and fails when they hold scripts but the report has no lines for them |
| 2026-12-12 | P0.9 | The harness does not allow downloading CI artifacts, so the file names in the Windows `coverage.xml` were not seen. Check the artifact by hand, or make the gate fail on any file name outside `src/Mira/` (one more sentence in §7.5)? | Checked by hand. The human opened `unit-results-windows-latest` of run 48980649282: package `src/Mira`, file `src/Mira/Mira.psm1`, forward slashes, as on Linux. No gate change |
| 2026-12-12 | Gate 0 | The Phase 0 gate report shows every criterion met: CI green on `main` (run 48982663245), six PoC records, real hashes in `dependencies.psd1`, no fallback taken, `/verify` green on `main`. Mark the gate Passed? | Yes. The gate review then found the missing P0.5 plan changes (next row), so the gate waited for docs PR #12, merged 2026-12-14 |
| 2026-12-12 | P0.5 | The gate review found that the P0.5 plan changes approved on 2026-12-08 were never made: §7.2 still leaves the launch mode open, §2.2 has no `cryptography` note, §8.1 `Analyze` does not list `poc`, §12 has no PoC 2 result. Make them in the gate PR, in a separate docs PR first, or after the gate? | A separate docs PR first. The Phase 0 gate PR waits until it is merged |
| 2026-12-12 | P0.7 | The human removed the PoC 4 screenshots as obsolete in PR #9, after the 2026-12-11 answer that they are needed. The P0.7 row and `CHANGELOG.md` still mention them. Restore, take new ones, or waive? | Remove every mention, unless Claude finds them important. Claude does not: the record and its timings carry the decision, and the images showed an outdated layout. The P0.7 criterion drops the screenshot |
| 2026-12-12 | P0.5 | Is `poc/` temporary? (asked by the human) The plan keeps it: §3 lists it, and §5.6 names a PoC script as the reference for the SNMP worker | Claude recommended (asked by the human), and the human agreed: P10.2 removes `poc/`, each PoC record links to its scripts at the last commit that has them, and `Analyze` drops `poc`. Until then `Analyze` checks `poc` |
| 2026-12-12 | P0.5 | Review: dropping `poc` from `Analyze` in P10.2 leaves the PoC 7 scripts of N5 unchecked and removes a build test. Keep `poc` as an `Analyze` target after P10.2? | Yes. P10.2 deletes the folder only, and `Analyze` skips it while it does not exist. P10.2 also links the `CHANGELOG.md` lines that name `poc/` folders to a fixed commit, and points §5.6 at the real worker. This replaces "`Analyze` drops `poc`" in the row above |
| 2026-12-12 | P0.5 | Review: in §7.2 the slow device "drops its answer", which breaks the readiness poll and duplicates the other-community device (`SNMP_TIMEOUT`). What should the slow device do? | Claude decides (asked by the human to evaluate critically): it never answers one record inside a walk, while its probe and `sysName` answer. That walk ends as `SNMP_WALK_PARTIAL` and the device keeps its other data, a path no other lab device tests. P4.2 confirms that a bulk walk over the dropped record gets no answer, because PoC 2 dropped only a GET |
| 2026-12-14 | P0.5 | §6 names "integration test with slow device" as the check for the per-device time budget, but the slow device's failed walk (about 7 s) never reaches the 60 s budget. Add an integration case with a low budget, or drop the budget from the §6 check? | Add the case: P4.4 scans only the slow device with a budget below its failed walk and expects `SNMP_DEVICE_BUDGET_EXCEEDED`. The budget runs inside the worker, so no unit test can reach it |
| 2026-12-14 | P0.5 | A walk that times out after its retries matches two §5.6 rules (`SNMP_TIMEOUT` and `SNMP_WALK_PARTIAL`). Which codes does the device get? | `SNMP_WALK_PARTIAL` only, with the cause in the message. `SNMP_TIMEOUT` keeps one meaning: the device did not answer at all |
| 2026-12-14 | P0.5 | The lab's canary credentials and the integration tests must share one value. Where is it defined: in `lab/`, or in `tests/Helpers` and passed to the lab? | The lab stays a separate test environment that imports nothing from the project, and the module and unit tests never read `lab/`. Claude recommended (asked by the human), and the human agreed: the lab owns its canary credentials in `lab/`, the integration tests read them, and `TestHelpers.psm1` keeps the canary search. The lab never uses MIRA code, so `expected.json` stays an independent oracle |
| 2026-12-14 | P0.5 | The lab may not use MIRA's SharpSnmpLib. Which SNMP client does it use for the readiness poll and the P4.2 checks: pysnmp, already pinned, or the Net-SNMP tools of PoC 2? | pysnmp, through a small Python helper in `lab/`. No new dependency |
| 2026-12-14 | P0.5 | Where do the tests of the lab scripts live, now that the module's unit and contract tests may not read `lab/`? | A new `tests/Lab`, run by `UnitTest` on Windows and Linux with `sudo` and `ip` mocked. P4.1 creates it and moves `tests/Build/LabRequirements.Tests.ps1` there |
| 2026-12-14 | P0.5 | Apply "one problem, one code" beyond walk timeouts: every failure inside a walk ends as `SNMP_WALK_PARTIAL` only, and a device cut off by the time budget gets `SNMP_DEVICE_BUDGET_EXCEEDED` only, keeping the data of finished walks? | Yes, everywhere |
| 2026-12-15 | P1.1 | Add the security review items to P1.1: a wider check of an existing `MIRA_HOME`, and a check of each folder right after it is created? | Yes, in P1.1. The warning also covers write access for others, another owner, and a symbolic link owned by another user. A new folder that is a link, belongs to another user or has group or other bits fails with `STORAGE_FOLDER_UNSAFE` |
| 2026-12-15 | P1.1 | PowerShell appends the command name to `FullyQualifiedErrorId` (`CONFIG_INVALID,Get-MiraDataRoot`). Keep it? | Best practice, chosen by the agent at the human's request: keep `ThrowTerminatingError` and the PowerShell format. The id starts with the event code. Tests compare the part before the first comma. §4.4 wording requested in PR #15 |
| 2026-12-15 | P1.1 | Should P1.3 convert the inline P1.1 errors and warning, and which event codes do they use? | P1.3 converts them. Codes chosen by the agent at the human's request: `CONFIG_INVALID` for a bad `MIRA_HOME` or a missing local data folder, `STORAGE_ROOT_EXPOSED` (Warning) for an existing `MIRA_HOME` that is not private, `STORAGE_FOLDER_UNSAFE` (Error) for a new folder that is not private. Appendix B addition requested in PR #15 |
| 2026-12-15 | P1.1 | Relative or blank `MIRA_HOME`? | Best practice, chosen by the agent at the human's request, following the XDG base directory rules: empty means unset, anything else must be a full path or fails with `CONFIG_INVALID` |
| 2026-12-15 | P1.1 | §5.10 keeps user-facing error text out of code, but §4.2 and §4.6 put an inline `ErrorMessage` on validation attributes. Are validation messages exempt? | The agent's recommendation, taken by the human: private functions keep inline validation messages, because only a MIRA bug reaches them. Public commands take validation messages from `Mira.Strings.psd1`, through a `ValidateScript` helper that throws the localized text. §4.2, §4.6 and §5.10 wording requested in PR #15 |
| 2026-12-15 | P1.1 | May tests mock MIRA's own private functions, and should the plan changes requested in PR #15 be made? | Mocks of own private functions only to test a different function, when the real behaviour cannot be produced or calls must be counted; the function under test is never mocked, and each mocked function has its own tests. All plan changes made in PR #15: §4.2, §4.4, §4.6, §5.3, §5.7, §5.10, §6, §7.3, the P1.1 and P1.3 rows and Appendix B |
| 2026-12-15 | P1.2 | §5.11 asks for range checks but names ranges only for `Snmp.TimeoutMs` and `Snmp.DeviceTimeBudgetSeconds`. Which limits apply to the other keys? | The agent's proposed table, taken by the human: `SchemaVersion` 1; `Parallel` and `Arp.Enabled` Boolean; `Scope.MaxAddresses` 1 to 16777216; `Icmp.Method` `PingAsync`, `Ping` or `TestConnection`; `Icmp.TimeoutMs` 100 to 60000; `Icmp.ThrottleLimit` 1 to 1024; `Snmp.Port` 1 to 65535; `Snmp.ProbeTimeoutMs` 100 to 60000; `Snmp.ProbeThrottleLimit` and `Snmp.ThrottleLimit` 1 to 256; `Snmp.Retries` 0 to 10; `Snmp.BackoffBaseMs` 0 to 10000; `Snmp.MaxRepetitions` 1 to 100; `Snmp.DiscoveryPasses` 1 to 5; `Topology.CoreDevices` zero or more non-empty strings; `Storage.Backend` `Json`; `Storage.SnapshotRetention` 0 to 100000; `Logging.Level` `Debug`, `Information`, `Warning` or `Error`; `Logging.RetentionDays` 1 to 3650; `Report.Formats` one or more of `Html` and `Csv`, `Diff.Properties` one or more of the §5.8 names, no repeats in either. Integers must be whole numbers, not strings. §5.11 wording requested in the P1.2 PR |
| 2026-12-15 | P1.2 | Do the P1.2 texts (`CONFIG_INVALID` per key, `CONFIG_UNKNOWN_KEY`) stay inline until P1.3, like the P1.1 texts? | Yes. Adding them to the P1.3 row is requested in the P1.2 PR |
| 2026-12-15 | P1.2 | What happens to a key MIRA does not know? | Warn with `CONFIG_UNKNOWN_KEY` and its full key path, then leave it out of the merged configuration |
| 2026-12-15 | P1.3 | An event code has one `Message` and one `Remediation`, but `CONFIG_INVALID` has about 20 causes and the storage events build messages from parts. Where do cause-specific texts go in `Mira.Strings.psd1`? | Nested under the event: each event entry has `Message`, `Remediation` and an optional `Cases` table of named entries with `Message` and an optional `Remediation`. Callers name the case. §5.10 and Appendix B wording requested in the P1.3 PR |
| 2026-12-15 | P1.3 | Appendix B gives every code a level and texts, but §5.10 tests that every key in the strings file is used. Which codes go into `events.psd1` and the strings file now? | Only the codes `src/` uses. Each later task adds its own codes. The test in both directions runs from P1.3 on. Appendix B wording requested in the P1.3 PR |
| 2026-12-15 | P1.3 | Where do user-facing texts go that belong to no single event, such as the owner phrase both storage events use and the `ShouldProcess` action of `New-MiraDirectory`? | Top-level keys with the prefix `TEXT_`, next to event codes and `ARGUMENT_` keys: `Message` and optional `Cases`, no entry in `events.psd1`. §5.10 wording requested in the P1.3 PR |
| 2026-12-15 | P1.3 | PSScriptAnalyzer asks `New-MiraErrorRecord` for `ShouldProcess` because of its verb, though it only builds an object in memory. Suppress or add `ShouldProcess`? | Suppress `PSUseShouldProcessForStateChangingFunctions` on that function only, with a justification. The settings file stays unchanged |
| 2026-12-15 | P1.3 | How should the plan describe the strings file after the P1.3 decisions? | All three rules. §5.10: an entry may hold `Cases` (`Message`, optional `Remediation`, a case without one uses the entry's), and a third key group `TEXT_` (`Message` and `Cases`, no `events.psd1` entry). Appendix B: the table lists the planned codes, and each task adds its codes to both files when it first uses them |
| 2026-12-15 | P1.3 | §5.10 says `Import-LocalizedData` does not fall back to `en-US` by itself, but PowerShell 7.6 does. What should §5.10 say? | Correct the text and keep the retry: PowerShell 7.6 falls back to `en-US` itself, and `Initialize-MiraModule` still retries with `-UICulture 'en-US'` as a safeguard |
| 2026-12-15 | P1.3 | May the message of an internal bug error stay inline English? | Yes, named by type: §5.10 adds the message of a `[System.Diagnostics.UnreachableException]`, which only a MIRA bug raises. The inline-text test keeps recognising exactly that type |
| 2026-12-15 | P1.3 | Where do message and remediation go in an error record (§4.4)? | As built: `Exception.Message` holds the message only, `ErrorDetails.Message` the message and the remediation (shown to the user, a message without a closing period gets one), `ErrorDetails.RecommendedAction` the remediation |
| 2026-12-15 | P1.3 | Do the P1.7 factories need a new decision on `ShouldProcess`? | No. General rule in §4.2: a `New-` function that only builds an object in memory suppresses `PSUseShouldProcessForStateChangingFunctions` on that function, with a justification. Functions that write files or change state keep `ShouldProcess`. The settings file stays unchanged |
| 2026-12-15 | P1.3 | How do workers report problems, since they cannot call `Get-MiraString`? | Workers enqueue an event code, an optional case and arguments (plain values, no secrets), never finished text. `Write-MiraLog` and `Sync-MiraLog` in the main runspace build the message with `Get-MiraString`. A raw .NET message may only travel as one argument. The inline-text test then also covers `Private/Workers`. §5.6 and §5.10 |
| 2026-12-18 | P1.4 | The §7.3 example calls `Write-MiraLog` without a scan context, and `New-MiraScanContext` comes in P1.7. Where do the log queue, scan id and log file path live? | Module state. A private function opens the log for a scan id and level and returns the queue (P1.7 puts it in the context), another runs a last sync and clears it. Outside a scan `Write-MiraLog` only mirrors to the streams |
| 2026-12-18 | P1.4 | What does `Logging.Level` filter? | The log file only. Entries below the level are not written. Mirroring to the streams always happens, and the preference variables decide what shows |
| 2026-12-18 | P1.4 | What does `Sync-MiraLog` do when it cannot write the log file? | `LOG_WRITE_FAILED` warning once per scan, with the path, the number of lost entries and the .NET message. The drained entries are dropped (they were already mirrored) and the scan goes on |
| 2026-12-18 | P1.4 | How does retention find the age of a log folder? | From its `yyyyMMdd` name. Only folders under `logs/` whose name is a valid date are removed. Anything else, and links, stay |
| 2026-12-18 | P1.4 | Should `Sync-MiraLog` check that an existing `logs/` or `logs/<day>` folder is private before writing into it? | No. The `STORAGE_ROOT_EXPOSED` warning on the data root is enough, and the writer kept open for the scan closes the swap of the file after the first write |
| 2026-12-18 | P1.4 | Name of the new event code for a log folder that retention cannot remove, or a `logs` folder that is a link or belongs to another user? | `LOG_PRUNE_FAILED` (Warning), after the word the plan uses for `SNAPSHOT_PRUNED`. Added to Appendix B in a separate plan PR |
| 2026-12-18 | P1.4 | A new log folder that is not private stops the sync, and so the scan, with `STORAGE_FOLDER_UNSAFE`. Keep it? | Yes, as §5.7 asks |
| 2026-12-18 | P1.4 | Which log functions support `-WhatIf` and `-Confirm`? | Researched twice, by the agent and by an independent agent, with Microsoft's ShouldProcess guidance and an experiment. Ask once per change the user would recognise, in the command the user runs. `Sync-MiraLog` has no `-WhatIf` or `-Confirm`, because it runs only inside a scan the user approved and would prompt at every sync under `-Confirm`. It calls `New-MiraDirectory` with `-Confirm:$false`. `Open-MiraLog` and `Close-MiraLog` stay without them: one only changes memory, the other is clean-up that must always run. `New-MiraDirectory` and `Remove-MiraExpiredLog` keep them. §4.2 wording in a separate plan PR |
| 2026-12-18 | P1.4 | §5.10 "a single `StreamWriter`": one writer per sync, or one writer object for the whole scan? | One writer object for the whole scan: opened with the first write, closed by `Close-MiraLog` |
| 2026-12-18 | P1.5 | Security review: `Lock-MiraDataStore` opens `mira.lock` with `OpenOrCreate`, which follows a symbolic link planted there in a `MIRA_HOME` that others can write to. It can create an empty file at the link target or lock an existing file, and .NET has no open that refuses links. Check after the open, document it, or keep it? | Keep it, as for log files in P1.4: the `STORAGE_ROOT_EXPOSED` warning on the data root is enough |
| 2026-12-18 | P1.5 | A failed atomic write or move, and a lock failure other than `SCAN_LOCKED`, have no event code in Appendix B. Add a generic `STORAGE_WRITE_FAILED`, or pass the .NET error on? | Claude recommended, and the human agreed: pass the .NET error on after the clean-up. The callers in Phase 6 and Phase 8 wrap it in their own codes |
| 2026-12-18 | P1.5 | §5.7 says the move on Windows is "retried briefly", and Appendix B gives some codes a level. Name the retry window in the plan, make it a configuration key, and give `SCAN_LOCKED` a level in Appendix B? | Claude recommended (asked by the human), and the human agreed: §5.7 says "for about half a second", the exact attempts stay in the code, no configuration key. Appendix B stays unchanged, because levels come from `Data/events.psd1`. Plan wording in a separate plan PR |
| 2026-12-19 | P1.7 | §5.1 lists `New-MiraScanContext (ScanId, log queue)`. Does it create the scan id and open the log, or receive them? | It only builds the object: the caller passes the scan id and the queue of `Open-MiraLog`. P1.7 adds a private `New-MiraScanId` for ids in the §5.3 format |
| 2026-12-19 | P1.7 | What is the "scope checker" that the scan context carries (§5.6)? | The resolved scope as data: a `Scope` property with the result of `Resolve-MiraScope`, `$null` until step 1 of the scan fills it. Providers pass it to `Test-MiraTargetInScope`, the single check (§5.12). P1.8 decides its shape |
| 2026-12-19 | P1.7 | Which format views, with which columns? | `Mira.Device`: DisplayName, PrimaryIp, Role, Level, Model, MacAddresses, Sources. `Mira.Interface`: IfIndex, Name, Alias, AdminStatus, OperStatus, SpeedMbps, MacAddress. `Mira.Link`: SourceId, SourcePort, TargetId, TargetPort, Kind. Control and format characters in device texts show as `\uXXXX`, as in the log. Views for other types come with the tasks that create those types |
| 2026-12-19 | P1.7 | §5.3 wants one helper, `Assert-MiraScanId`, for every scan id check, but no task creates it. Which task adds it, and do `Open-MiraLog` and `New-MiraScanContext` use it? | Chosen by the agent at the human's request: P1.7 adds it and both use it, so the pattern is in one place. Its text is `ARGUMENT_SCAN_ID` in `Mira.Strings.psd1`, also for private functions. Public commands use the same helper from P6.5 on |
| 2026-12-19 | P1.7 | In which form does `Mira.Interface` store `Type`, `AdminStatus` and `OperStatus` (§5.3)? | Chosen by the agent at the human's request, after two independent evaluations with the same result. `Type` is the ifType number, 1 or higher, because IANA keeps adding types. The statuses are names: `Up`, `Down`, `Testing`, and for `OperStatus` also `Unknown`, `Dormant`, `NotPresent`, `LowerLayerDown`, because RFC 2863 fixes both lists. No value is `$null`, never `Unknown`, which is an answer of the device. For P3.2: a status outside the list and a `Type` below 1 become `$null` with one `SNMP_DECODE_ERROR` per device and column, an unfamiliar `Type` is kept |
| 2026-12-19 | none | Make the code as explicit as possible (variable types and the like), with best practices. How far does that go? | Asked by the human after an analysis: a separate branch and PR outside the task list, with the rule in the plan. Claude chose the form: a type is visible once, on the left or as a cast or `::new()` call on the right. Text that can be `$null` stays untyped with an `# Untyped:` reason, because `[string]` turns `$null` into empty text. §4.2 holds the rule, and `tests/Build/ExplicitTypes.Tests.ps1` checks it in `src/`, `build/` and `lab/`. Tests and `poc/` are left as they are |
