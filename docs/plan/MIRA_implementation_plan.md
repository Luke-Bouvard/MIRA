# MIRA Implementation Plan

Implementation plan for **MIRA: Mapping, Inventory, Reporting & Analysis**, a PowerShell 7.6 module for network discovery, inventory, topology and change reporting.

This plan is written for a coding agent. It is based on the approved project proposal, which is not part of the repository: everything the agent needs from it is in this plan.

---

## 0. How to use this plan

### 0.1 Source of truth

1. **This plan is the single source of truth.** It defines scope, technology choices, quality targets, architecture, contracts, phases, tests and acceptance criteria.
2. **Gaps and contradictions go to the human.** Where this plan is ambiguous, incomplete or contradicts itself, stop and ask instead of choosing. The answer is recorded, and the plan is updated through a pull request when the answer changes it.
3. **PoC records** in `docs/poc/` (created in Phase 0) may replace a provisional choice, but only through the fallback named in this plan, and only after the record is written.

### 0.2 Working rules for the agent

* Work **phase by phase, in order**. Do not start a phase before the previous phase meets its acceptance criteria.
* **No nice-to-have work before the MVP gate (§10) is passed.**
* Every task ends with: code, tests, passing `./build/build.ps1 -Task Analyze, UnitTest` (after a one-time `Bootstrap, Fetch`), updated help, and a `CHANGELOG.md` entry under `Unreleased`.
* One branch and one pull request per task, named `task/<id>-<slug>` (`task/p3-2-snmp-parsers`) and created from an up-to-date `main`. Small commits with Conventional Commit messages (`feat:`, `fix:`, `test:`, `docs:`, `build:`, `refactor:`, `chore:`), merge through the pull request with green CI. The next task starts from `main` after that merge.
* **Never send scan traffic (ICMP, SNMP, TCP probes) outside the lab range** (`198.18.0.0/15`, see §7.2) during development or tests. Unit tests send no traffic at all. Downloads by `Bootstrap` and `Fetch` from the PowerShell Gallery, NuGet and npm are the only other network use.
* **Never write credentials** to files, logs, test output, snapshots, reports or commit history, including in tests. Use the canary secret described in §7.6.
* Do not add dependencies beyond the list in §2.2. Anything else needs human approval.

### 0.3 Definition of done for any task

* Behaviour matches the acceptance criteria of the task.
* Unit tests cover the new logic, including at least one failure path.
* PSScriptAnalyzer reports no Error or Warning with the repository settings.
* Public functions have complete comment-based help with at least two examples.
* No new `Write-Host`, aliases, positional parameters in module code, or `+=` on arrays in loops.
* Docs updated where behaviour visible to the user changed.

---

## 1. Product summary

MIRA scans the subnets a sysadmin specifies, builds an inventory, merges data from several sources into one identity per device, draws a hierarchical topology from LLDP, stores a JSON snapshot per scan and shows what changed between scans. Output is a self-contained offline HTML report plus a CSV export. It needs no server, database, agent or installer: PowerShell 7.6 plus one module folder.

### 1.1 MVP scope

| # | Capability | Plan phase |
|---|---|---|
| M1 | Discovery inside given subnets: parallel ICMP sweep, local ARP/neighbor table, router ARP tables over SNMP | P2, P3, P9 |
| M2 | SNMP v2c and v3: name, model, OS description, interfaces, uptime, LLDP neighbors | P3 |
| M3 | One identity per device (LLDP chassis ID or MAC, IP as last resort), all sources merged on it | P5 |
| M4 | History: JSON snapshot per scan with version field, comparison between any two scans (default: the last two of the same scope, §5.8) | P6 |
| M5 | Self-contained HTML report with interactive topology, search, filter, changes; CSV export; hierarchical levels from LLDP with fallback to free layout | P7, P8 |
| M6 | Throttling, timeouts, structured logging, comment-based help, Pester tests, CI | P1, all |

### 1.2 Nice-to-haves, strictly after the MVP and in this order

1. Comparison with a reference source (CSV, then AD)
2. Vendor and device type (IEEE OUI list, JSON rules, icons)
3. Port map (switch MAC tables, uplinks filtered)
4. Communication map (open ports, active TCP connections via PSRemoting)
5. HTML launcher (temporary localhost web server, one-time token)
6. Scheduled scans (webhook notifications, Prometheus textfile metrics)
7. Remote terminal (WinRM or SSH session to an inventory device)

### 1.3 Non-goals

* MIRA **never changes anything on network devices**. No SNMP SET, no CLI commands sent by MIRA.
* No IPv6 discovery in the MVP. The data model must not prevent it later: addresses are stored as strings, parsed with `[System.Net.IPAddress]`, and never stored as integers.
* No always-on service, no database server, no cloud component.
* No monitoring (interface counters, alerts on thresholds).

---

## 2. Fixed decisions

The agent must not change these without human approval.

### 2.1 Platform and principles

| Decision | Value |
|---|---|
| Runtime | PowerShell **7.6 LTS** minimum, `CompatiblePSEditions = 'Core'`, Windows, Linux, macOS |
| Design principle | Native PowerShell and .NET first, external component only where building it costs more work or risk |
| Object model | `PSCustomObject` with type names (`Mira.*`), **no PowerShell classes** |
| Strict mode | `Set-StrictMode -Version 3.0` in module scope (pinned, not `Latest`) |
| Storage | JSON snapshot per scan, versioned schema |
| Diff | Hashtable on identity, not `Compare-Object` |
| Output | Self-contained offline HTML + CSV |
| Network devices | Read-only |
| License | MIT for MIRA, permissive licenses only for components |
| Naming | Approved verbs, noun prefix `Mira` (`Start-MiraScan`) |

### 2.2 Dependencies (complete list)

| Component | Role | Shipped? | License | Fallback if PoC fails |
|---|---|---|---|---|
| SharpSnmpLib (`Lextm.SharpSnmpLib`) | SNMP v1/v2c/v3 | Yes, `lib/` via `RequiredAssemblies` | MIT | Net-SNMP CLI (`snmpbulkwalk`) behind the same transport function |
| vis-network | Topology rendering in report | Yes, embedded in report | Apache-2.0 or MIT (used under MIT) | Cytoscape.js (MIT) |
| Pester 6 | Tests | No (dev) | Apache-2.0 | none |
| PSScriptAnalyzer | Lint | No (dev) | MIT | none |
| PSResourceGet | Install pinned dev modules | No (in-box in 7.6) | MIT | none |
| snmpsim (lextudio) | SNMP lab simulator; its pysnmp is also the lab's SNMP client (§7.2). It exits without `cryptography`, which neither snmpsim nor pysnmp declares, so `lab/requirements.txt` pins `cryptography` with its hashes, like every other lab package (PoC 2) | No (dev, Python) | BSD-2-Clause | One `snmpsim` process per device |
| GitHub Actions | CI/CD | No | n/a | none |
| Playwright for Python + pytest | Headless browser test of the HTML report, Linux integration job only | No (dev, Python, in `lab/requirements.txt`) | Apache-2.0 (Playwright), MIT (pytest) | Manual report check per release |
| ActiveDirectory module | Nice-to-have 1 only, optional at runtime | No (RSAT) | Windows component | n/a |
| SecretManagement + SecretStore | Nice-to-have 6 only | No (user installs) | MIT | n/a |

`HttpListener`, `Ping`, `TcpClient`, `RandomNumberGenerator` and similar are part of .NET, and `ConvertTo-Json`, `ConvertFrom-Json` and `Test-Json` are part of PowerShell. They need no approval.

Shipped components are **downloaded at build time** in a pinned version, verified against a stored SHA-256 hash, and listed with their license text in `THIRD-PARTY-NOTICES.md`. They are not committed to Git. `src/Mira/lib/` and `src/Mira/Data/report/vendor/` hold only the files `Fetch` extracts: `Build` rejects any other file there, so our own report files go elsewhere in `Data/report/`. If a package contains no license file (NuGet packages often carry only a license expression), the license text is taken from the project's repository at the pinned tag and its source URL is recorded. When the package names the source commit it was built from, the license text may come from that commit instead of the tag.

---

## 3. Repository layout

```text
MIRA/
├── src/
│   └── Mira/
│       ├── Mira.psd1                  # manifest (source of truth for exports)
│       ├── Mira.psm1                  # dev loader; build replaces it with a merged file
│       ├── Public/                    # one exported function per file, file name = function name
│       ├── Private/
│       │   ├── Core/                  # config, paths, logging, errors, retry, file IO, locking
│       │   ├── Scope/                 # CIDR parsing, allow-list, exclusions
│       │   ├── Snmp/                  # MIB parsers and SNMP helpers (the SnmpWalk worker is in Workers/)
│       │   ├── Arp/                   # local ARP parsers and Get-MiraLocalNeighborRaw (§5.6)
│       │   ├── Identity/              # alias normalization, merge (union-find)
│       │   ├── Topology/              # links, levels
│       │   ├── Diff/                  # snapshot comparison
│       │   ├── Workers/               # one worker script block per file (§5.6), outside the coverage gate (§7.5)
│       │   └── Report/                # report model, HTML and CSV writers
│       ├── Providers/                 # one entry point per provider: Icmp.ps1, Arp.ps1, Snmp.ps1 (helpers in Private/<Area>/)
│       ├── Storage/                   # Json.ps1 (+ later Sqlite.ps1)
│       ├── Formats/Mira.format.ps1xml
│       ├── en-US/
│       │   ├── about_Mira.help.txt
│       │   └── Mira.Strings.psd1      # event messages and remediation texts
│       ├── Data/
│       │   ├── defaults.psd1          # default configuration
│       │   ├── events.psd1            # event code catalog (level per code)
│       │   ├── schema/
│       │   │   ├── snapshot.v1.schema.json
│       │   │   └── vendor-profile.v1.schema.json
│       │   ├── vendors/               # generic.json, netsnmp.json, ...
│       │   └── report/
│       │       ├── template.html
│       │       ├── report.css
│       │       ├── report.js
│       │       ├── strings/en-US.json  # report UI texts, one file per language
│       │       └── vendor/            # vis-network.min.js and its license (filled by Fetch, git-ignored, nothing else)
│       └── lib/                       # SharpSnmpLib.dll (filled by Fetch, git-ignored, nothing else)
├── tests/
│   ├── Unit/                          # mirrors src/Mira structure
│   ├── Lab/                           # tests of the lab scripts, no running lab (§7.1)
│   ├── Integration/                   # runs against the snmpsim lab
│   ├── Browser/                       # pytest + Playwright tests of the generated report, conftest.py (Linux CI only)
│   ├── Contract/                      # shared contract suites for providers and storage
│   ├── Build/                         # checks on the built module in out/Mira
│   ├── Fixtures/                      # recorded SNMP walks, ARP outputs, snapshots
│   └── Helpers/                       # TestHelpers.psm1 (module import, builders, canary search, lab guard)
├── lab/
│   ├── schema/topology.v1.schema.json # checks the files in topologies/
│   ├── topologies/                    # small.json, small-v2.json, small-nolldp.json, large.json
│   ├── credentials.psd1               # lab credentials: §7.6 canary values only (§7.2)
│   ├── New-MiraLabData.ps1            # topology JSON → .snmprec + expected.json
│   ├── snmp_client.py                 # the SNMP client of the lab (§7.2)
│   ├── Start-MiraLab.ps1              # Linux only, uses sudo for the dummy interface
│   ├── Stop-MiraLab.ps1
│   └── requirements.txt               # snmpsim and Playwright pinned with hashes
├── build/
│   ├── build.ps1                      # tasks: Bootstrap, Fetch, Build, Analyze, UnitTest, IntegrationTest, Package
│   ├── dependencies.psd1              # pinned versions and SHA-256 hashes
│   └── PSScriptAnalyzerSettings.psd1
├── docs/
│   ├── architecture.md
│   ├── extending.md                   # how to add a provider, storage backend, vendor profile
│   ├── configuration.md
│   ├── troubleshooting.md
│   └── poc/                           # one record per proof of concept
├── poc/                               # PoC scripts referenced by docs/poc (not shipped, not in coverage; PoC 1 to 6 removed in P10.2)
├── .github/workflows/ci.yml
├── .github/workflows/release.yml
├── README.md
├── CHANGELOG.md                       # Keep a Changelog format
├── LICENSE                            # MIT
├── THIRD-PARTY-NOTICES.md
└── .gitignore                         # out/, .cache/, src/Mira/lib/, src/Mira/Data/report/vendor/
```

---

## 4. Coding standards (PowerShell 7 best practices)

These rules are enforced by PSScriptAnalyzer where possible and by review otherwise. They follow the PoshCode PowerShell Practice and Style Guide.

§4 targets module code in `src/`. Scripts in `build/` and `lab/` follow only these rules from §4: approved verbs, no aliases or positional parameters, visible types and splatting of long calls (§4.2), `-LiteralPath` for data paths, `Join-Path` or `[System.IO.Path]` APIs, lists instead of `+=`, `@(...).Count`, validated script parameters, script help, and narrow `catch` blocks that never swallow. The module conventions (`New-MiraErrorRecord`, event codes, `ThrowTerminatingError`, `ShouldProcess` beyond what the analyzer requires, help for every helper function) do not apply to them. A script may set `$ErrorActionPreference = 'Stop'` at the top. `[CmdletBinding()]` and `[OutputType()]` are allowed there, not required.

### 4.1 Naming

* Approved verbs only (`Get-Verb`), for private functions too. Examples: `Resolve-`, `ConvertFrom-`, `ConvertTo-`, `Merge-`, `Compare-`, `Protect-`, `Lock-`, `Sync-`. Never `Build-`, `Create-`, `Generate-`.
* Singular nouns with prefix `Mira`: `Get-MiraDevice`, not `Get-MiraDevices`.
* Parameters in PascalCase, singular unless the parameter is a collection by nature (`-Subnet` accepts `[string[]]`).
* Type names: `Mira.Device`, `Mira.Interface`, `Mira.Link`, `Mira.Snapshot`, `Mira.ScanSummary`, `Mira.ScanDiff`, `Mira.DeviceChange`, `Mira.PropertyChange`, `Mira.SnmpCredential`, `Mira.ScanContext`, `Mira.Scope`, `Mira.Target`, `Mira.LogEntry`.
* Event codes: `UPPER_SNAKE_CASE`, prefixed by area (`SNMP_TIMEOUT`).

### 4.2 Functions

* Every function has `[CmdletBinding()]`. Every function that returns output declares `[OutputType()]`.
* Functions that write files or change state use `SupportsShouldProcess` and call `$PSCmdlet.ShouldProcess()`. `Start-MiraScan` and `Export-MiraReport` included (they write files). `-WhatIf` on `Start-MiraScan` must send **no network traffic** and only describe the planned scan.
* Ask once for each change the user would recognise, in the command the user runs. `-WhatIf` and `-Confirm` reach the private functions of the module through `$WhatIfPreference` and `$ConfirmPreference`, so under `-Confirm` every nested `ShouldProcess` prompts again, and "Yes to All" does not carry over to the next call (checked in P1.4).
  * A private helper that runs only inside an operation the user has already approved, such as `Sync-MiraLog` during a scan, has no `SupportsShouldProcess`. Calls from such code to a function that has it, such as `New-MiraDirectory`, pass `-Confirm:$false`. That does not override `-WhatIf`.
  * Clean-up that must always run, such as `Close-MiraLog`, has no `SupportsShouldProcess`, so it cannot be skipped.
  * A function that only changes state in memory, such as `Open-MiraLog`, has none either.
  * Functions that are also used on their own, such as `New-MiraDirectory` and `Remove-MiraExpiredLog`, keep it.
* A `New-` function that only builds an object in memory (`New-MiraErrorRecord`, the factories of §4.3) has no `ShouldProcess`. PSScriptAnalyzer still asks for it because of the verb, so the function suppresses that one rule with a justification: `[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]`. A `New-` function that writes files or changes state keeps `ShouldProcess`. `build/PSScriptAnalyzerSettings.psd1` stays unchanged.
* Validate every parameter: `[ValidateNotNullOrEmpty()]`, `[ValidateRange()]`, `[ValidateSet()]`, `[ValidatePattern()]`, `[ValidateScript()]`.
  * In private functions, `[ValidatePattern()]` and `[ValidateScript()]` get a clear inline `ErrorMessage`. Only a MIRA bug reaches them, so the text is for developers (§5.10).
  * In public commands, the user sees the message, so it is localized. `[ValidateScript({ Assert-MiraScanId -Value $_ })]` calls a private `Assert-Mira*` helper that returns `$true` or throws the text from `en-US/Mira.Strings.psd1`. PowerShell shows that text after "Cannot validate argument on parameter 'ScanId'." The helper serves every check of the same value, so the rule and its message live in one place.
* Use `begin/process/end` for pipeline input. Collect into `[System.Collections.Generic.List[object]]`, never `$array += $item`.
* Return objects, never formatted text. Formatting lives in `Mira.format.ps1xml`.
* No `Write-Host` anywhere in `src/`. Use `Write-Verbose`, `Write-Information`, `Write-Warning`, `Write-Progress`, `Write-Error`.
* No aliases, full parameter names, no positional arguments in module code. The same goes for a script block called with `&`: `& $quote -Text $value`.
* Splat a call with four or more parameters when its line is longer than about 120 characters: put the parameters in a typed table, named after what it holds, directly above the call. A shorter call stays on one line, and so does a call that is long only because of one text or because it is part of a pipeline. Never continue a line with a backtick. Review checks this rule.
  * A constant `-EventCode`, `-Case` or `-Key` stays on the command, because `tests/Unit/Strings.Tests.ps1` reads it there.
  * Calls that share parameters can share one table, with what differs on the command. Such a call may stay longer than 120 characters.

  ```powershell
  [hashtable] $errorParameters = @{
      ArgumentList = $resolved
      Category     = 'ObjectNotFound'
      TargetObject = $resolved
  }
  $PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' @errorParameters))
  ```

* Make every type visible, once. `tests/Build/ExplicitTypes.Tests.ps1` checks in `src/`, `build/` and `lab/` that a type or a reason is there, how types are spelled, and that arguments are named. Review checks the rest: whether the type or the reason is right.
  * Every parameter has a type, also in script blocks. One that must receive a `[ref]` as it is stays untyped, with an `# Untyped:` reason: every type, also `[object]`, replaces the reference with its value.
  * The first assignment of a variable declares its type: `[string] $path = Join-Path -Path $folder -ChildPath 'scan.json'`. When the right side already names the type, as a cast or a `::new()` call does, the left side does not repeat it. PowerShell has no place for the type of a `foreach` variable.
  * A type on a variable converts the value, it does not check it: `[string]` turns `$null` into empty text and joins a list into one text, and `[int]` rounds 2.7 to 3. Text that can be `$null` for "unknown" therefore stays untyped, with the reason on the line above: `# Untyped: $null means there is no name.` A number that can be unknown is `[System.Nullable[int]]` or `[System.Nullable[long]]`.
  * A number or a `[bool]` reads as 0 or `$false` when the call that sets it fails. `ThrowTerminatingError` stops only the function that calls it: without a `try` around the call, the caller goes on with the next statement. So a value that a security check depends on, such as the user id 0 of root, is set inside a `try` with a `catch` for every type that stops the function: an error that no `catch` matches lets the function go on too.
  * `[object]` is only for a value that can have several types, such as one the code checks with `-is`, and for types internal to PowerShell, such as that of `UnixStat`. Any other use has a comment with the reason.
  * One spelling per type. These go by their short name: `[string]`, `[char]`, `[byte]`, `[int]`, `[long]`, `[double]`, `[decimal]`, `[bool]`, `[object]`, `[enum]`, `[array]`, `[type]`, `[guid]`, `[datetime]`, `[datetimeoffset]`, `[timespan]`, `[version]`, `[uri]`, `[math]`, `[regex]`, `[hashtable]`, `[scriptblock]`, `[switch]`, `[pscustomobject]`, `[ref]` and `[ordered]`. Other .NET types get their full name with `System.`, and types of a library keep their own name, such as `[PesterConfiguration]`. Attributes are not covered. Exception: `-is` needs `[System.Management.Automation.PSCustomObject]`, because `[pscustomobject]` stands for `PSObject` there and matches other wrapped values too.
* Use `$null = ...` instead of `| Out-Null` in hot paths.
* Use `[string]::Replace()` or `.Replace()` for literal replacement. Use `-replace` only for real regex work (its replacement string treats `$1` specially).
* Use `-LiteralPath` for paths that come from data.
* Use `Join-Path` and `[System.IO.Path]` APIs, never hard-coded separators.
* Dictionaries keyed by identifiers use `[System.Collections.Generic.Dictionary[string,object]]::new([System.StringComparer]::OrdinalIgnoreCase)`. Exception: aliases (§5.4) are compared with `Ordinal`, also in sets, because the chassis ids `ETH0` and `eth0` can belong to different devices.

### 4.3 Objects under strict mode 3.0

* Strict mode 3.0 also throws on `.Count` or `.Length` of a single object. Always count with `@($value).Count`.
* Strict mode throws on access to a property that does not exist. Every `Mira.*` object is created by a **factory function** (`New-MiraDevice`, `New-MiraInterface`, ...) that sets **all** properties, using `$null` or empty arrays for unknown values.
* Objects are created with `[pscustomobject]@{ PSTypeName = 'Mira.Device'; ... }`.
* When objects are read back from JSON the type name is lost. `ConvertFrom-MiraSnapshot` restores it with `$obj.PSTypeNames.Insert(0, 'Mira.Device')`, which is the same list as `$obj.PSObject.TypeNames` and much faster (11 ms against 649 ms for 5 000 devices, `docs/poc/05-json-scale.md`), and fills any property missing in older snapshots (via migration, §5.8).
* Persisted JSON uses the PowerShell property names as they are (PascalCase) everywhere in the snapshot. The log format (§5.10) and the report model (§5.9) are separate formats with their own lowercase/camelCase names, produced explicitly.
* No `ScriptProperty` type extensions on persisted data: they do not round-trip through JSON. Computed values (such as `DisplayName`) are stored as plain properties.

### 4.4 Errors

* Non-terminating, per-target problems: `Write-Error -ErrorRecord (New-MiraErrorRecord ...)` or a log entry, and continue.
* Fatal problems (invalid configuration, scan locked, missing library): `$PSCmdlet.ThrowTerminatingError((New-MiraErrorRecord ...))`. Public commands catch terminating errors from private functions and rethrow them with their own `$PSCmdlet.ThrowTerminatingError()`, so the user sees the error coming from the command they ran, not from an internal function.
* `ErrorRecord.FullyQualifiedErrorId` starts with the event code. PowerShell appends the name of the command that raised it, as in `SCAN_LOCKED,Start-MiraScan`, so tests compare the part before the first comma.
* A check across several parameters of a public command, such as `-PrivacyProtocol` without `-PrivacyPassword`, does not fit in a validation attribute. The command does it first and throws an `ArgumentException` with `$PSCmdlet.ThrowTerminatingError()`, category `InvalidArgument`. The text comes from an `ARGUMENT_` key (§5.10), and that key is the error id, as in `ARGUMENT_SNMP_PRIVACY,New-MiraSnmpCredential`. `New-MiraErrorRecord` is only for event codes.
* `New-MiraErrorRecord` fills three texts from `en-US/Mira.Strings.psd1`: `Exception.Message` holds the message only, so a caller can join several messages into one; `ErrorDetails.Message` holds the message and the remediation, and is what PowerShell shows to the user (a message without a closing period gets one before the remediation); `ErrorDetails.RecommendedAction` holds the remediation.
* A call that must succeed before the next statement, such as `New-MiraDirectory` before a write, sits in a `try` whose untyped `catch` rethrows with `$PSCmdlet.ThrowTerminatingError($_)`. Without it the function goes on after the refusal (§4.2).
* Never set `$ErrorActionPreference` globally in module code. Use `-ErrorAction Stop` on the specific call inside `try`. The one exception is `Invoke-MiraWorker`: it sets `'Stop'` in the child scope that runs a worker and in each parallel runspace, never in its own scope (§5.6).
* `catch` blocks catch the narrowest exception type that makes sense, and never swallow silently: every `catch` logs or rethrows.

### 4.5 Comment-based help

Every public function has `.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER` for each parameter, at least two `.EXAMPLE` blocks with an explanation line, `.INPUTS`, `.OUTPUTS`, `.NOTES` (if relevant) and `.LINK`. The module also ships `about_Mira` (`Get-Help about_Mira`) with concepts, configuration and security guidance.

### 4.6 Template for a public function

```powershell
function Get-MiraDevice {
    <#
    .SYNOPSIS
        Gets devices from a MIRA scan.

    .DESCRIPTION
        Reads the snapshot of a scan and returns its devices as Mira.Device objects.
        Without -ScanId the most recent completed scan is used.

    .PARAMETER ScanId
        The id of the scan to read, as shown by Get-MiraScan.

    .PARAMETER Name
        Filters on device name. Wildcards are supported.

    .EXAMPLE
        Get-MiraDevice -Name 'core*'

        Gets all devices whose name starts with "core" from the latest scan.

    .EXAMPLE
        Get-MiraScan -First 1 | Get-MiraDevice | Where-Object -Property Level -EQ 0

        Gets the core devices of the latest scan through the pipeline.

    .INPUTS
        System.String

    .OUTPUTS
        Mira.Device

    .LINK
        Start-MiraScan
    #>
    [CmdletBinding()]
    [OutputType('Mira.Device')]
    param(
        [Parameter(ValueFromPipelineByPropertyName)]
        [ValidateScript({ Assert-MiraScanId -Value $_ })]
        [string] $ScanId,

        [Parameter()]
        [SupportsWildcards()]
        [ValidateNotNullOrEmpty()]
        [string] $Name = '*'
    )

    process {
        [pscustomobject] $snapshot = Read-MiraSnapshot -ScanId $ScanId
        foreach ($device in $snapshot.Devices) {
            if ($device.DisplayName -like $Name) {
                $device
            }
        }
    }
}
```

---

## 5. Architecture

### 5.1 Scan pipeline

```text
Start-MiraScan -Subnet 10.0.0.0/24
 │
 ├─ 0 Prepare    Get-MiraConfiguration, Lock-MiraDataStore, New-MiraScanId, Open-MiraLog, New-MiraScanContext,
 │                remember the id of the previous completed scan of the same scope (§5.8, needed by step 8)
 ├─ 1 Scope      Resolve-MiraScope: CIDR → targets, exclusions, size limit, allow-list
 ├─ 2 ICMP       Invoke-MiraIcmpProvider        (parallel, throttled)
 ├─ 3 Local ARP  Invoke-MiraArpProvider         (Windows: Get-NetNeighbor, Linux: ip -4 -j neigh show, macOS: arp -an)
 ├─ 4 SNMP       Invoke-MiraSnmpProvider        pass 1: alive + ARP-known addresses
 │                                              pass 2: new in-scope addresses from router ARP tables
 ├─ 5 Merge      Merge-MiraDevice               identity resolution (§5.4)
 ├─ 6 Topology   New-MiraTopology               LLDP links + Resolve-MiraTopologyLevel (§5.5)
 ├─ 7 Persist    Save-MiraSnapshot              storage contract (§5.7), atomic write
 ├─ 8 Diff       Compare-MiraSnapshot           against that scan, skipped without one (§5.8)
 ├─ 9 Report     Export-MiraHtmlReport, Export-MiraCsvReport (§5.9)
 └─ 10 Finish    Sync-MiraLog, Unlock-MiraDataStore, return Mira.ScanSummary
```

The order of step 0 matters: the lock is taken before the log is opened, because `Lock-MiraDataStore` creates and checks the data root that the log is written in. Between the two, MIRA checks the folders `scans/` and `logs/` when they exist. A link, or on Linux and macOS a folder of another user, stops the scan with `STORAGE_FOLDER_UNSAFE` before anything is sent (§5.7). Without this, the save in step 7 would refuse the folder only after the whole scan, and the result would be lost. `New-MiraScanContext` only builds the object, from the id of `New-MiraScanId` and the queue that `Open-MiraLog` returns. Step 1 fills its `Scope`.

Every step runs through one helper of `Start-MiraScan`, as a span in tracing: the caller opens and closes it, the step adds its own events. The helper updates `Write-Progress` (Id 1, activity "MIRA scan", status such as "Step 4 of 10: SNMP", percentage), writes `STEP_STARTED` and, when the step finished, `STEP_COMPLETED` with the step and `durationMs`. It records the outcome in `finally` with a success flag, because Ctrl+C does not reach a `catch`. A step that throws ends the scan with `SCAN_FAILED`, which names the step; a stopped step ends it with `SCAN_CANCELLED`. The steps log their own settings and results: the providers `ICMP_STARTED` and `ICMP_COMPLETED`, `ARP_*` and `SNMP_*`, the other steps events such as `SNAPSHOT_SAVED` and `REPORT_WRITTEN`. They never write progress Id 1. The duration of `STEP_COMPLETED` is the time of the step; a provider's own duration covers its sweep alone. The whole body runs in `try/finally` so that the lock is released, the log is flushed and `Write-Progress -Completed` runs even after Ctrl+C. A cancelled scan writes `SCAN_CANCELLED` and **no snapshot**.

### 5.2 Public commands (MVP)

| Command | Purpose | Key parameters | Output |
|---|---|---|---|
| `Start-MiraScan` | Run a scan | `-Subnet` (mandatory, pipeline), `-Exclude`, `-SnmpCredential`, a switch that allows SNMPv2c (see below), `-NoSnmp`, `-NoReport`, `-Open`, `-ConfigPath`, `-WhatIf`, `-Confirm` | `Mira.ScanSummary` |
| `New-MiraSnmpCredential` | Build a credential object for v2c or v3 | parameter sets `V2c` (`-Community`) and `V3` (`-UserName`, `-AuthProtocol`, `-AuthPassword`, `-PrivacyProtocol`, `-PrivacyPassword`), and an optional `-Name` in both (default: the user name for v3, `V2c` for v2c). The protocols have no default. One privacy parameter without the other is an error | `Mira.SnmpCredential` |
| `Get-MiraScan` | List or get scans | `-ScanId`, `-First` | `Mira.ScanSummary` |
| `Get-MiraDevice` | Devices of a scan | `-ScanId`, `-Name`, `-IPAddress`, `-Level` | `Mira.Device` |
| `Compare-MiraScan` | Diff between any two scans | `-ReferenceScanId`, `-DifferenceScanId` (default: the last two of the same scope, §5.8) | `Mira.ScanDiff` |
| `Export-MiraReport` | (Re)generate report for a scan | `-ScanId`, `-CompareToScanId`, `-Format Html,Csv`, `-Path`, `-Open`, `-UseCulture`, `-Language` | `System.IO.FileInfo` |
| `Get-MiraLog` | Read structured log | `-ScanId`, `-Level`, `-EventCode` | `Mira.LogEntry` |

Behaviour of `Start-MiraScan` without `-SnmpCredential`:

* Interactive session, decided by a private, mockable `Test-MiraInteractive` (host is `ConsoleHost`, `[Console]::IsInputRedirected` is false, and `pwsh` was not started with `-NonInteractive`; `[Environment]::UserInteractive` is not used because it is always true outside Windows): prompt once for an SNMPv3 credential, with its secrets through `Read-Host -AsSecureString`. An empty user name skips SNMP. MIRA never asks for an SNMPv2c community on its own.
* Non-interactive: continue without SNMP and log `SNMP_NO_CREDENTIAL` as a warning.
* `-NoSnmp`: skip SNMP silently.

**SNMPv2c is never a default.** It sends the community without encryption, to every address of the scope where SNMPv3 does not work. So `Start-MiraScan` uses it only when both of these are given:

* **An explicit request**: a switch, such as `-AllowSnmpV2c`. P9.1 chooses the name. An SNMPv2c credential without the switch is an error before the scan sends anything. Leaving the credential out silently would look as if its devices had been scanned.
* **A confirmation before the scan sends anything.** Its text says where the community goes, that it is not encrypted, and to use a community that can only read. `-Confirm:$false` together with the switch answers it beforehand, for scheduled scans (N6). A scan that cannot ask and has only the switch stops with an error before it sends anything.

### 5.3 Data model

All objects are created by factory functions in `Private/Core/Factories.ps1`, except `Mira.SnmpCredential`: the public command `New-MiraSnmpCredential` is its factory. Property order below is the order in JSON.

**`Mira.Device`**

| Property | Type | Notes |
|---|---|---|
| `Id` | string | Stable identity key (§5.4), for example `mac:00a0c9123456` |
| `Aliases` | string[] | All identifiers, typed: `chassis:...`, `basemac:...`, `mac:...`, `ip:...` |
| `DisplayName` | string | `Name`, else `PrimaryIp` |
| `Name` | string | `sysName`, else `lldpLocSysName`. For an unmanaged neighbor `lldpRemSysName` |
| `PrimaryIp` | string | IP that answered SNMP, else ICMP-alive IP, else lowest |
| `IpAddresses` | string[] | Sorted numerically. Every real address of the device, also outside the scope. Only those in scope become `ip:` aliases, and MIRA contacts no other |
| `Subnets` | string[] | The IPv4 subnets on the interfaces of the device, such as `198.18.10.0/24`, from the address and netmask pairs of `ipAddrTable`. Netmasks with gaps, `/32` and loopback are left out |
| `MacAddresses` | string[] | Normalized `aabbccddeeff`, virtual and multicast removed |
| `ChassisId` | string | Normalized; MAC subtype converted to MAC form |
| `ChassisIdSubtype` | int | LLDP subtype (4 = MAC, 7 = local, ...) |
| `SysObjectId` | string | |
| `Description` | string | `sysDescr` |
| `Model` | string | ENTITY-MIB chassis model (see below), else vendor profile regex on `sysDescr` |
| `SerialNumber` | string | ENTITY-MIB chassis serial (see below) |
| `Location`, `Contact` | string | `sysLocation`, `sysContact` |
| `UptimeSeconds` | long | From `sysUpTime` (TimeTicks / 100) |
| `Role` | string | `Router`, `Switch`, `Host`, `Unmanaged` (LLDP placeholder, never contacted), `Unknown`. The SNMP provider sets it with the rules below |
| `Capabilities` | string[] | From `sysServices` and the device's own LLDP capabilities (`lldpLocSysCapEnabled`), with the names of the LLDP-MIB: `Other`, `Repeater`, `Bridge`, `WlanAccessPoint`, `Router`, `Telephone`, `DocsisCableDevice`, `StationOnly`. `sysServices` gives `Repeater` (layer 1), `Bridge` (layer 2) and `Router` (layer 3); its other layers give nothing |
| `Interfaces` | `Mira.Interface[]` | |
| `LldpNeighbors` | object[] | Neighbor entries (see below), resolved into links in step 6 (§5.1) |
| `Level` | int? | 0 core, 1 distribution, 2 access, 3+ endpoint, `$null` if flat |
| `LevelName` | string | `Core`, `Distribution`, `Access`, `Endpoint`, `$null` |
| `Reachability` | object | `Icmp` (bool), `Snmp` (bool), `SnmpVersion` (string), `RoundTripMs` (int?) |
| `VendorProfile` | string | Name of the profile used |
| `Sources` | string[] | `Icmp`, `Arp`, `Snmp`, `RouterArp`, `Lldp` |
| `Errors` | string[] | Event codes that hit this device in this scan |
| `LastSeen` | string | ISO 8601 UTC: the start of the scan that saw the device. `Merge-MiraDevice` sets it (§5.4); partial devices of providers leave it `$null` |

* **Role.** The first rule that fits a device that answered SNMP:
  1. `Router`: `ipForwarding = 1` **and** a layer 3 signal (`sysServices` bit or LLDP router capability), because Linux hosts with Docker also forward.
  2. `Switch`: the capability `Bridge`, without `WlanAccessPoint` and `Telephone`, which bridge too.
  3. `Host`: the device sent `sysServices` or LLDP capabilities.
  4. `Unknown`: it sent neither.
* **Chassis.** A switch stack can list several chassis (class 3) in ENTITY-MIB. The one with the lowest `entPhysicalIndex` that has a model or a serial number gives both values, so they always belong together. A value that is empty, only spaces or only `FF` bytes (a memory chip that was never filled) counts as missing. Spaces at the end are removed.
* **Values that cannot be read.** Any number or address from SNMP that cannot be read or is out of range becomes `$null`, with one `SNMP_DECODE_ERROR` per device and column. The one exception is an interface address (`MacAddress` below). For text, see "Text from devices" in §5.6.
* **LLDP neighbors.** An entry of `LldpNeighbors` has `LocalPortNum`, `LocalPortIdSubtype`, `LocalPortId`, `LocalPortDescription`, `ChassisIdSubtype`, `ChassisId`, `PortIdSubtype`, `PortId`, `PortDescription`, `SysName` and `SysCapEnabled` (string[], the names of `Capabilities`). The parser joins the local port from `lldpLocPortTable`, because the device has no other place for that table.
  * A neighbor of which only some values can be read is kept. Local port number 0 becomes `$null` with `SNMP_DECODE_ERROR`. A number above 4096, the highest in the MIB, is kept, because some devices use their ifIndex.
  * Rows that differ only in `timeMark` are one neighbor. Each value comes from the newest row that has it, and an id and its subtype always come from the same row.
* **LLDP chassis and port ids** are read by their subtype:
  * a MAC address (chassis 4, port 3) as lowercase 12-hex. Anything else with that subtype becomes `$null` with `SNMP_DECODE_ERROR`;
  * a network address (chassis 5, port 4) as IPv4 or IPv6 text, when its family and length fit;
  * every other id as text, or as its bytes in lowercase hex when it is not valid UTF-8 or holds control characters. Shown with `�`, different ids would become equal and the merge could join two devices.
  * An id of only spaces and a chassis id of only `FF` bytes count as missing. A port id of `FF` bytes is kept, because it can be a binary port number. An id of more than 255 bytes, the limit of the MIB, becomes `$null` with `SNMP_DECODE_ERROR`.
  * Without a usable subtype, the subtype is `$null` and the id is read as text or hex.

**`Mira.Interface`**: `IfIndex`, `Name` (`ifName`), `Description` (`ifDescr`), `Alias` (`ifAlias`), `Type` (`ifType`), `MacAddress`, `SpeedMbps` (`ifHighSpeed`), `AdminStatus`, `OperStatus`.

* `Type` is the ifType number, 1 or higher. An unfamiliar number is kept, because IANA keeps adding types.
* The statuses are names, because RFC 2863 fixes both lists. `AdminStatus`: `Up`, `Down`, `Testing`. `OperStatus`: the same three, `Unknown`, `Dormant`, `NotPresent`, `LowerLayerDown`.
* A value the device did not give is `$null`, never `Unknown`, which is an answer of the device. A status outside its list and a `Type` below 1 also become `$null`, with one `SNMP_DECODE_ERROR` per device and column.
* `MacAddress` is `$null` for an `ifPhysAddress` that is not a MAC address. RFC 2863 leaves the format to the type of interface, and IP over InfiniBand has 20 bytes, so this gives `SNMP_DECODE_ERROR` only on Ethernet interfaces (`Type` 6). The bridge address must always be a MAC address, so there it always does.

**`Mira.Link`**: `Id`, `SourceId`, `SourcePort`, `TargetId`, `TargetPort`, `Kind` (`Lldp` or `Subnet`), `Discovered` (event source).

**`Mira.ScanSummary`**: `ScanId`, `StartedAt`, `FinishedAt`, `DurationSeconds`, `Subnets`, `Exclude`, `AddressesInScope`, `DevicesFound` (scanned devices, placeholders excluded), `UnmanagedNeighbors`, `SnmpDevices`, `Added`, `Removed`, `Changed`, `WarningCount`, `ErrorCount`, `TopologyMode` (`Hierarchical` or `Free`), `SnapshotPath`, `ReportPath`, `CsvPath`, `LogPath`. In `Get-MiraScan`, `Added`, `Removed` and `Changed` are `$null`, because the diff runs after the snapshot is saved (§5.1).

**`Mira.ScanDiff`**: `ReferenceScanId`, `DifferenceScanId`, `Added` (`Mira.DeviceChange[]`), `Removed`, `Changed`, `LinksAdded`, `LinksRemoved`.

**`Mira.DeviceChange`**: `ChangeType` (`Added`, `Removed`, `Changed`), `DeviceId`, `DisplayName`, `Properties` (`Mira.PropertyChange[]`).

**`Mira.PropertyChange`**: `Name`, `Old`, `New`. It has a type name so that its table view can show control characters from a device as text.

**`Mira.SnmpCredential`**: `Name`, `Version` (`V2c`, `V3`), `Community` (SecureString), `UserName`, `SecurityLevel` (`AuthPriv`, `AuthNoPriv`), `AuthProtocol`, `AuthPassword` (SecureString), `PrivacyProtocol`, `PrivacyPassword` (SecureString). The format view shows only `Name`, `Version`, `UserName`, `SecurityLevel`.

**`Mira.ScanContext`**: `ScanId`, `Config`, `Credentials` (`Mira.SnmpCredential[]`, in the order of the user; the SNMP provider tries SNMPv3 before SNMPv2c, §5.6), `LogQueue`, `Scope` (the `Mira.Scope` of `Resolve-MiraScope`, `$null` until step 1 of the scan). It lives in memory for one scan and is never written to a file, because it holds the credentials.

**`Mira.Target`**: `Address` (IPv4 address as text) and `Source`, how the address was found: `Scope` for an address listed from `-Subnet` (`Get-MiraScopeAddress`), else `Icmp`, `Arp` or `RouterArp`, as in `Device.Sources`. Made by `New-MiraTarget -Address -Source`, one target per address in the given order. It holds no credential and no config, so a target may go into a work item as it is.

**Scan id** format: `yyyyMMddTHHmmssZ-xxxxxxxx` (UTC timestamp plus 8 random lowercase hex characters). It sorts chronologically, so "latest" needs no extra index. Code checks a scan id with exactly `\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\z`, case-sensitive (`-cmatch`, or `ValidatePattern` with `Options = 'None'`), through one private helper, `Assert-MiraScanId` (§4.2). `^` and `$` would also accept a trailing newline, `-match` and `ValidatePattern` ignore case by default, and `\d` also matches digits of other scripts such as Arabic-Indic (PoC 5 review). The snapshot schema, where `\z` is not portable JSON Schema, adds `minLength` and `maxLength` 25 to the pattern, because Test-Json's `$` accepts a trailing newline as well.

### 5.4 Identity resolution (MVP M3)

This is core logic and has a coverage target (§7.5).

**Aliases.** Providers attach typed aliases to each partial device:

| Alias | Strength | Origin |
|---|---|---|
| `chassis:<subtype>:<value>` (MAC subtype becomes `mac:`) | Strong, unless the evidence contradicts it (see below) | `lldpLocChassisId` |
| `basemac:<mac>` | Strong | `dot1dBaseBridgeAddress` |
| `mac:<mac>` | Strong | `ifPhysAddress`, ARP tables |
| `ip:<address>` | Weak | ICMP, ARP, SNMP `ipAddrTable` |

**Normalization.** MACs become lowercase 12-hex without separators. Excluded from identity (never used as alias): all zeros, broadcast, multicast (least significant bit of first octet set), VRRP `00005e0001xx` and `00005e0002xx`, HSRP `00000c07acxx`, HSRPv2 `00000c9ffxxx`, GLBP `0007b400xxxx`. Locally administered MACs (second-least significant bit of the first octet) are normal strong aliases inside one scan, but are ignored when comparing `MacAddresses` between scans. Do not exclude them from identity.

A chassis id becomes an alias only when its subtype and its value are both known (§5.3). Network addresses that several devices can share are also excluded from identity: unspecified (`0.0.0.0`, `::`), loopback, multicast and broadcast. A chassis id of the network address subtype (5) that is not a readable IP address gives no alias either, because MIRA cannot tell whether other devices share it. `ChassisId` still shows the id as the device sent it.

**A chassis id that is not a MAC address is only a name**, such as the interface name `eth0`, and different devices can have the same one. So MIRA compares the evidence before such an id joins two results:

* Two results contradict each other when both list MAC addresses and share none. When one of them lists no MAC address, they contradict each other when both list addresses of their own and share none. Addresses that several devices can share (above) are no evidence.
* Without a contradiction the id merges like any strong alias. When an id belongs to different devices, it merges nothing in that scan, and MIRA logs one warning (`IDENTITY_CHASSIS_CONFLICT`).
* The topology (§5.5) and the comparison of scans (§5.8) use the same check.

**Merge algorithm** (`Merge-MiraDevice`, union-find over partial devices):

1. Union two partials when they share a **strong** alias. `mac:` and `basemac:` with the same address match each other. A chassis id that is not a MAC address must pass the check above.
2. IP rule, applied after step 1 and per IP in sorted order so the result never depends on input order:
   * components **with** strong aliases that share an IP are never merged on that IP; if there are several, log `IDENTITY_IP_CONFLICT`;
   * a component **without** strong aliases (for example an ICMP-only partial) joins the single strong component that has the IP; if several strong components have it, it joins the one that owns the IP, otherwise it stays separate. The conflict is logged in both cases. A component owns an IP when one of its partials with the source `Snmp` has that `ip:` alias: the device answered on the IP or lists it in its own `ipAddrTable`. A host that is only in the ARP table of a router (`RouterArp`) does not own its IP;
   * components without strong aliases that share an IP are merged with each other.
3. Property precedence when merging: SNMP over ARP over ICMP. Collections (IPs, MACs, subnets, sources, errors) are unioned and sorted. A router on several addresses gives one full SNMP result, and results without `Interfaces`, `Model` and other details for its other addresses (§5.6), so each value comes from a result that has it.
4. Primary id: a chassis id that is a MAC address over `basemac` over the lowest interface `mac` over ARP `mac` over any other `chassis` over `ip`. Any other chassis id counts only for a device without a MAC address: otherwise two devices could get the same `Id`, or an `Id` could change between scans.
5. Output is deterministic: devices sorted by `Id`, all arrays sorted. Same input gives byte-identical JSON.
6. `LastSeen` of every merged device comes from the mandatory parameter `-LastSeen`: the start of the scan, the UTC time in the scan id, as in `ScanSummary.StartedAt`. `Start-MiraScan` passes it. The merge never reads the clock, so step 5 holds, and one scan gives one `LastSeen` to all its devices: history is kept per scan (§5.8), so a finer time per device would add nothing.

A router answering on two IPs is merged through its `ipAddrTable` aliases and its chassis ID. A host seen only by ICMP and by a router ARP entry is merged on IP, then carries the MAC from the ARP entry.

### 5.5 Topology (MVP M5)

**Links** (`New-MiraTopology`):

* For each device with LLDP data: each entry of `LldpNeighbors` yields a link from the local port to the remote chassis. The entry already holds the local port, which the parser resolved through `lldpLocPortTable` (§5.3). `LocalPortNum` is **not** assumed to equal `ifIndex`.
* The remote chassis is resolved through the alias index. A chassis id that belongs to different devices (§5.4) counts as unknown. If unknown, MIRA creates a placeholder device with `Role = 'Unmanaged'`, `Sources = @('Lldp')`, name from `lldpRemSysName`. Placeholders are never contacted.
* Links are deduplicated: A→B and B→A on the same port pair become one link (key: sorted `deviceId:port` pair).
* MVP has no port map, so endpoints are attached to **subnet nodes** (`Kind = 'Subnet'`). Subnets come from the `Subnets` of routers (§5.3) that overlap the scope; addresses not covered by any router subnet fall back to the CIDR the user gave. Each subnet node is linked to the router that owns it. Nice-to-have 3 later replaces this with real switch-port links.

**Levels** (`Resolve-MiraTopologyLevel`):

1. Infrastructure nodes: devices with LLDP links whose LLDP capabilities include bridge or router, or whose `sysServices` has layer 2 or 3. Neighbors advertising only telephone, station or WLAN access point capability are endpoints.
2. Per connected component, choose the core: devices listed in config `Topology.CoreDevices` (match on name, IP or id), else the node with the highest LLDP degree; ties go to `Role = Router`, then the lowest `Id`.
3. Breadth-first search from the core: depth 0 is `Core`, depth 1 nodes that have further infrastructure neighbors are `Distribution`, all other infrastructure nodes are `Access`.
4. Subnet nodes get level `maxInfraLevel + 1`, endpoints `maxInfraLevel + 2`.
5. If there are no LLDP links at all, every `Level` is `$null`, `TopologyMode` is `Free`, `TOPOLOGY_FLAT` is logged, and the report uses vis-network's physics layout.

### 5.6 Providers and the provider contract

A provider is a private function `Invoke-Mira<Name>Provider` in `Providers/<Name>.ps1`. The file only defines the function. `Initialize-MiraModule` registers every provider from one list, `$script:MiraProviderList`, in the order of the scan (§5.1, §8.2), into a new registry, and keeps the old registry when a registration fails:

```powershell
[hashtable[]] $script:MiraProviderList = @(
    @{ Name = 'Icmp'; Phase = 'Discovery'; Order = 10; Command = 'Invoke-MiraIcmpProvider' }
)
# In Initialize-MiraModule, for each entry:
Register-MiraProvider @provider
```

`Register-MiraProvider` refuses, as a MIRA bug, a second provider with the same name, a command other than `Invoke-Mira<Name>Provider` or one the module does not have, and a second provider with the same phase and order. `Get-MiraProvider` lists the providers by phase and order. The rule for registries: one whose entry is code registers in its own file at load (workers, below); one whose entry is data about a function registers in `Initialize-MiraModule` from a list, because the order is a choice about the whole scan (providers, storage in §5.7). §5.1 passes results from step to step (SNMP pass 1 takes the ICMP and ARP results), so P9.1 decides whether `Start-MiraScan` loops over `Get-MiraProvider` or calls the steps itself; the contract suite uses the registry either way.

**Contract** (verified by `tests/Contract/Provider.Contract.Tests.ps1`, run against every registered provider with mocked transport):

* Input: `-Target <Mira.Target[]>` (address plus how it was found) and `-Context <Mira.ScanContext>` (scan id, effective config, credentials, log queue, resolved scope; §5.3). The scope is data: a provider passes it to `Test-MiraTargetInScope`, the single check (§5.12).
* Output: zero or more `Mira.Device` partials, created with `New-MiraDevice`, with every property present, `Sources` containing the provider name, and at least one alias. The one exception for `Sources`: a host that the SNMP provider only read from a router ARP table has just `RouterArp`, because it never answered SNMP. `LastSeen` stays `$null`: the merge sets it (§5.4).
* Must never return an alias or a MAC address that §5.4 excludes from identity, because one such alias would join different devices. The merge does not check it again. The one exception is the address where MIRA found the device: it always gives an `ip:` alias, also a loopback address in scope.
* Must never contact an address for which `Test-MiraTargetInScope` returns `$false`.
* Must never throw for a single failing target. Each per-target failure is logged with the address as `target`. A provider returns a device only for a target that gave evidence of a host: an echo reply, an ARP entry, an SNMP response or report. When it does, the event code of the failure goes into that device's `Errors`. A target that never answered gives no device, also when its probe failed: a failure never creates a device, because a device made for an error would count as found, and would show as added and removed in the diff whenever the dead host changes state. A provider that reads a table instead of probing, such as the local ARP provider, has the same kind of failure: an entry it cannot fully read still shows a host, so it gives a device with the event code in `Errors`.
* Logs its own settings and results (for example `ICMP_STARTED` and `ICMP_COMPLETED`). The step around it, with its progress Id 1 and its `STEP_*` entries, belongs to `Start-MiraScan` (§5.1).
* Must honour `Context.Config.<Provider>.ThrottleLimit` and timeout settings, and `Enabled` where its section has one: with `$false` the provider reads nothing, contacts nothing, returns nothing and logs nothing.
* Must not write files or output anything except `Mira.Device` objects.

The suite reads one fixture per provider from `tests/Contract/Providers/<Name>.ps1`, and fails when a registered provider has no fixture. A fixture names the provider, the config it merges over the defaults, the throttle limits and timeouts the provider must pass on, a fake transport behind the `Invoke-MiraWorker` mock (and behind `Get-MiraLocalNeighborRaw` for a provider that reads the local table), an in-scope address that fails, whether that failure still gives a device, and the sources its devices must have. `Dummy.ps1` holds a dummy provider named `Lldp`, which the fixture defines and registers itself, so the suite ran before the first real provider: `Lldp` is a valid source of `New-MiraDevice` that no provider registers, because LLDP data comes from the SNMP provider. Each case runs with `Parallel` on and off.

**Parallel execution model.** `ForEach-Object -Parallel` runs script blocks in separate runspaces. Four facts shape the design:

* Module functions are **not available** in those runspaces, so a worker cannot call `Write-MiraLog` or any other private function.
* Pester **mocks do not reach** those runspaces, so code inside a worker cannot be mocked, and the coverage tracer does not count it (PoC 6, `docs/poc/06-pester6.md`).
* A `ScriptBlock` **cannot be passed** with `$using:` into `-Parallel` (PowerShell refuses it, because script blocks are bound to the runspace that created them). `Start-ThreadJob` accepts one without a warning, but the block keeps the caller's session state on another thread: in PoC 6 such a job hung for good when it called a mocked command.
* Every item **pays a dispatch cost** that depends on the working directory, whatever the throttle limit: PoC 3 measured 0.7 ms per item from a local folder and 3.9 ms from a slow mount. PowerShell sets each task's location to the caller's, and the process working directory counts as well. That suits the SNMP probe and walks (hundreds of devices), not tens of thousands of ICMP targets.

Therefore:

* Each worker is a self-contained script block in its own file `Private/Workers/<Name>.ps1` (one ICMP worker per `Icmp.Method`, `SnmpWalk`, later `TcpProbe`). The file registers it at load with `Register-MiraWorker -Name <Name> [-AllItems] -ScriptBlock { ... }`, and `$script:MiraWorkers` keeps the script block and its mode. Unit tests mock `Invoke-MiraWorker`, so worker files sit outside the coverage gate (§7.5) and integration tests cover them. Workers use only .NET APIs (`System.Net.NetworkInformation.Ping`, SharpSnmpLib types) and return **plain data** (`[pscustomobject]` with strings and numbers). SharpSnmpLib types are available in every runspace because `RequiredAssemblies` loads the assembly process-wide (verified in PoC 1).
* Every work item is a hashtable that carries everything the worker needs (address, timeouts, port, credential, log queue), so workers need no `$using:` except for the worker source text.
* One private function runs all workers: `Invoke-MiraWorker -Name <worker> -InputObject <items> -ThrottleLimit <n> [-Parallel]`, with a throttle limit of 1 to 1024, the widest range in §5.11 (`Icmp.ThrottleLimit`). Providers pass `-Parallel:$Context.Config.Parallel`. With `-Parallel` it passes the worker's **source text** and recreates the script block inside each runspace with `[scriptblock]::Create()`. Without it, so with config `Parallel = $false`, it calls the stored script block in a plain loop, which helps debugging.
* A worker is registered as **per-item** (the default) or **all-items** (`-AllItems`). A per-item worker has an `Item` parameter and no `ThrottleLimit`; an all-items worker has `Item`, for the array of items, and `ThrottleLimit`. `Register-MiraWorker` checks the param block against the mode. `Invoke-MiraWorker` calls an all-items worker once, in the caller's runspace, with every item and the throttle limit, and streams its results through the same progress tracking. `-Parallel` changes nothing for it. The sample below shows the per-item path.
* A worker reports the failures of a target as data and log entries. A worker that throws is a MIRA bug: `Invoke-MiraWorker` fails with an `UnreachableException` that names the worker and the type of the error, never its message (a conversion error quotes the value, which can be a secret), in every mode. Workers run with `$ErrorActionPreference = 'Stop'` and their error stream merged into their output, so an error a worker writes without throwing (a `Write-Error`, a cmdlet without `-ErrorAction Stop` or with `-ErrorAction Continue`) ends the same way and never reaches the error stream with its message.
* PowerShell keeps every error it raises in `$Error` of the session, also one that is caught, with its full message. At the end of each run, also a failed one, `Invoke-MiraWorker` removes every record added during the run from `$global:Error`, newest first, down to the newest record from before the run. Inside module code `$Error` is a separate variable, so it must be `$global:Error`. Records from before the run stay, and an error that reaches the caller is recorded again where it is caught. Results stream to the caller during the run, so records that the caller's pipeline adds in that time are removed too. A parallel runspace keeps its own `$Error`, which ends with the runspace.
* The ICMP worker for `Icmp.Method = 'PingAsync'` (the default) is the all-items worker. It keeps up to `Icmp.ThrottleLimit` `SendPingAsync` calls in flight and starts the next as soon as one ends (PoC 3). `TestConnection` and `Ping` use per-item workers.
* `Invoke-MiraWorker` is the **mock boundary**: unit and contract tests mock it and return fixture data, so provider logic is fully testable without network or runspaces. The workers themselves are covered by integration tests against the lab.
* Parsing and object creation happen in the main runspace in pure, unit-tested functions (`ConvertFrom-MiraSnmpSystem`, `ConvertFrom-MiraLldpRemoteTable`, ...).
* Workers report log events by enqueueing hashtables into the `ConcurrentQueue[hashtable]` they received in their item. The main runspace drains it (§5.10). An entry carries an event code, an optional case and arguments, never finished text: the main runspace builds the message from `en-US/Mira.Strings.psd1` (§5.10). A .NET exception message travels as one argument.
* Progress is updated in a downstream `ForEach-Object` in the main runspace that counts streamed results.

```powershell
function Invoke-MiraWorker {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ $script:MiraWorkers.ContainsKey($_) }, ErrorMessage = 'Unknown worker "{0}".')]
        [string] $Name,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable[]] $InputObject,

        [Parameter(Mandatory)]
        [ValidateRange(1, 1024)]
        [int] $ThrottleLimit,

        [Parameter()]
        [switch] $Parallel,

        [Parameter()]
        [string] $Activity = $Name
    )

    [int] $total = $InputObject.Count
    if ($total -eq 0) {
        return
    }

    # Counts results as they stream in, so progress and log syncs happen during the run.
    # Left out here: the all-items path and the UnreachableException for a worker that throws.
    [hashtable] $state = @{ Done = 0; SinceSync = [System.Diagnostics.Stopwatch]::StartNew() }
    [scriptblock] $track = {
        process {
            $state.Done++
            if ($state.Done % 32 -eq 0 -or $state.Done -eq $total) {
                [hashtable] $progressParameters = @{
                    Id              = 2
                    ParentId        = 1
                    Activity        = $Activity
                    Status          = "$($state.Done) / $total"
                    PercentComplete = [math]::Min(100, [int]($state.Done * 100 / $total))
                }
                Write-Progress @progressParameters
            }
            if ($state.SinceSync.ElapsedMilliseconds -ge 500) {
                Sync-MiraLog
                $state.SinceSync.Restart()
            }
            $_
        }
    }

    [scriptblock] $block = $script:MiraWorkers[$Name].ScriptBlock
    if ($Parallel) {
        [string] $workerText = $block.ToString()
        $InputObject | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
            [scriptblock] $worker = [scriptblock]::Create($using:workerText)
            & $worker -Item $_
        } | & $track
    }
    else {
        $InputObject | ForEach-Object -Process { & $block -Item $_ } | & $track
    }

    Write-Progress -Id 2 -ParentId 1 -Activity $Activity -Completed
    Sync-MiraLog
}
```

ICMP worker for the `Ping` method, per item:

```powershell
Register-MiraWorker -Name 'IcmpPing' -ScriptBlock {
    param([hashtable] $Item)

    $ping = [System.Net.NetworkInformation.Ping]::new()
    try {
        [System.Net.NetworkInformation.PingReply] $reply = $ping.Send([System.Net.IPAddress]$Item.Address, [int]$Item.TimeoutMs)
        [bool] $alive = $reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success
        [pscustomobject]@{
            Address     = $Item.Address
            Alive       = $alive
            RoundTripMs = if ($alive) { [int]$reply.RoundtripTime } else { $null }
            Error       = $null
        }
    }
    catch {
        [string] $reason = $_.Exception.GetBaseException().Message
        $Item.LogQueue.Enqueue(@{ EventCode = 'ICMP_ERROR'; Provider = 'Icmp'; Target = $Item.Address; Arguments = @($Item.Address, $reason) })
        [pscustomobject]@{ Address = $Item.Address; Alive = $false; RoundTripMs = $null; Error = $reason }
    }
    finally {
        $ping.Dispose()
    }
}
```

`Icmp.Method` supports `'TestConnection' | 'Ping' | 'PingAsync'`. The default is `'PingAsync'` with `Icmp.ThrottleLimit` 128 (PoC 3, `docs/poc/03-icmp-sweep.md`). `PingAsync` is a sliding window, not batches: a batch waits for its slowest ping, so batches took a third longer when dead hosts time out. `Test-Connection -TimeoutSeconds` only accepts whole seconds, so `Icmp.TimeoutMs` is rounded up for that method. On Linux without `CAP_NET_RAW`, .NET starts the system `ping` once per ping and passes it the timeout in whole seconds, but it applies `Icmp.TimeoutMs` itself: with 300 ms, `Ping` and `PingAsync` reported dead hosts after 300 ms (PoC 3).

All three ICMP workers return `Address`, `Alive`, `RoundTripMs` and `Error`: the message of a ping that threw, else `$null`. A ping that throws counts as no answer, and its worker queues `ICMP_ERROR` per address without a `Level`, so the catalog's Debug level applies. Per-address entries alone would make a machine where ping does not work look like an empty network, so the provider also warns once per sweep: `ICMP_ERROR` at Warning, case `AllFailed` when every ping threw, else `SomeFailed`, with the number of errors, the number of addresses and the first error. No warning when nothing answered and nothing threw, because networks that block ping would raise it. No preflight ping either: it would contact an address outside the scope.

**Local ARP provider details** (P2.3).

* `Invoke-MiraArpProvider` reads the IPv4 neighbor table of this machine once and contacts no address. It returns a device for each target in scope that has a usable entry: aliases `ip:` and `mac:`, source `Arp`. A MAC address that §5.4 excludes, such as that of a VRRP gateway, is left out, so that device has only its `ip:` alias. An address with two MAC addresses gives two devices, and the merge decides (§5.4). When no target is in scope it reads nothing.
* `Get-MiraLocalNeighborRaw` (`Private/Arp`) is the mock boundary (§7.3). It runs `Get-NetNeighbor -AddressFamily IPv4` on Windows, `ip -4 -j neigh show` on Linux and `arp -an` on macOS, and hands the output on unchanged, so the parsers do all the reading. It calls `NetTCPIP\Get-NetNeighbor` by its module name and takes `ip` and `arp` from the system folders before `PATH`, so an alias, a function or a program of the user with the same name never runs.
* The parsers drop entries in a state without an answer (Windows `Unreachable` and `Incomplete`, by name or number; Linux `FAILED` and `INCOMPLETE`; macOS `(incomplete)`), addresses from `224.0.0.0` up, entries without a link-layer address or with all zeros, and broadcast and multicast MACs. An entry whose link-layer address is not a 48-bit MAC, such as a tunnel neighbor, still gives a device, with only its `ip:` alias and `ARP_READ_FAILED` (case `Entry`, Debug) in `Errors`.
* A table that cannot be read (command missing, an exit code other than 0, output the parser cannot read) gives `ARP_READ_FAILED` at Warning, and a platform other than Windows, Linux and macOS gives `ARP_UNSUPPORTED_PLATFORM`. The provider then returns no device and the scan goes on. A MIRA bug (`UnreachableException`) is not turned into a warning.

**SNMP provider details.**

* All reads except the probe are subtree walks, including scalar groups, so there is one transport code path. The worker sends the GETBULK requests of a walk itself, for v2c and v3, until a varbind is outside the subtree. It does not use `Messenger.BulkWalk`, which hides the answers and so the checks they need. The probe is a single GET (see the SharpSnmpLib calls below).
* **Probe first, cheaply.** Most addresses in a network are hosts without SNMP. Each candidate first gets a single `sysObjectID` request per credential with `Snmp.ProbeTimeoutMs` (default 1000) and **no retries**, at `Snmp.ProbeThrottleLimit` (default 64). Only devices that answer get the full walks, with normal timeouts, retries and the lower `Snmp.ThrottleLimit`.
* **Credential order.** All SNMPv3 credentials are tried first, then the SNMPv2c ones, each kind in the order of the user. The first one that works is used for that device, so an address that accepts SNMPv3 never receives a community.
  * An address that cannot be reached (`SNMP_UNREACHABLE`) is not tried with further credentials.
  * A device keeps the code of a credential that it refused, also when a later one works. A device that refuses SNMPv3 and is then read over SNMPv2c therefore has `SNMP_AUTH_FAILED` in `Errors`.
  * Each extra credential multiplies probe time on silent hosts and may trigger authentication-failure alarms, so the docs recommend one credential per scan.
* A wrong v2c community looks exactly like a timeout (agents drop such requests silently), so it is reported as `SNMP_TIMEOUT` with a remediation that mentions the community. Only v3 can report `SNMP_AUTH_FAILED`. A network without SNMP looks the same, so when no address of a scan answered SNMP at all, MIRA logs `SNMP_TIMEOUT` once at Warning (case `NoAnswer`).
* **Reading order.** A device is read in steps, because what to read depends on what it already said: the system group with the OIDs of `generic.json`, which selects the vendor profile; the identity (own addresses, MAC addresses, bridge address, LLDP chassis id and capabilities); everything else, with the ARP table last, so a device that reaches a limit loses the least important data.
* **One full read per device.** A router answers on each of its addresses, each time with all of its tables. After the identity step, MIRA reads it in full on one address only.
  * Two addresses are one device when the same credential works on both, both sides list each other's address, and both list the same MAC address, which is not one that devices can share (§5.4).
  * The other addresses give a device with only the system group and the identity, and `SNMP_SAME_DEVICE` is logged. `Merge-MiraDevice` joins them.
  * When the full read fails, one other address is read in full.
  * A device that does not list its own addresses is read in full on each of them.
  * **Known limit.** Over SNMPv2c, a hostile device that answers on an address of a router and copies its identity can hide that router. SNMPv2c does not prove who answers. The rule about the credential protects a router that is read over SNMPv3.
* **v3 report reasons.** A v3 agent that rejects a request answers with a REPORT whose first varbind is a `usmStats` counter (RFC 3414) that names the reason. Four reasons mean the credential does not match the device. Each ends as `SNMP_AUTH_FAILED` with the reason in the message: `usmStatsUnknownUserNames` (user name), `usmStatsWrongDigests` (authentication key or protocol), `usmStatsDecryptionErrors` (privacy key or protocol) and `usmStatsUnsupportedSecLevels` (security level). They are not retried, because a retry fails the same way and only raises the device's failure counters. `usmStatsUnknownEngineIDs` and `usmStatsNotInTimeWindows` belong to engine discovery: the worker discovers once more and retries, and only a second such report ends as `SNMP_AUTH_FAILED`. snmpsim drops a request with privacy for a user without privacy, so in the lab that case ends as `SNMP_TIMEOUT` (PoC 1). All this is for the setup (discovery and probe GET). Inside a walk a REPORT ends that walk, with one exception: a walk can outlast the time window of the agent, so after `usmStatsNotInTimeWindows` from the same engine the worker sends the request once more with the time from that REPORT. Each answer with data allows this once again.
* **Trust in v3 answers.** The library does not prove who answers: it returns an answer with a wrong signature or none, and with an empty user name it accepts any signature. The worker therefore uses the data of an answer only when all of this holds:
  * it is an SNMPv3 message;
  * it is marked as signed, and also as encrypted when the credential has privacy;
  * the library did not mark it as invalid (`IsInvalid`, a wrong signature);
  * it names the user that MIRA sent;
  * it comes from the engine that the discovery found.

  The answer to every v3 request goes through this one check, except to the discovery, which cannot be signed. An answer that fails gives no data and is not retried. In the setup it ends as `SNMP_AUTH_FAILED` and no walk runs, inside a walk as `SNMP_WALK_PARTIAL`. A REPORT is exempt, because an agent that refuses a credential cannot sign one, and MIRA takes no device data from it.

  Two known limits:
  * An answer that is marked as encrypted but holds plain data passes, because the library does not give the worker the bytes it received. The answer must still have a valid signature, so its sender needs the authentication password or the key made from it.
  * The worker does not check the engine time of an answer. An old signed answer that someone recorded therefore passes when it is sent again and both its message id and its request id match. Both ids start at a random value in each process, so a match is very unlikely.
* Each walk is independent with retries and backoff (§5.11). A failed walk logs `SNMP_WALK_PARTIAL` and the scan continues. Every failure inside a walk (a timeout after its retries, a socket error, an error status, a REPORT, an answer that fails the trust check, an answer without a varbind, a malformed reply) ends as `SNMP_WALK_PARTIAL` only, with the cause in the message. One problem gets one code: `SNMP_TIMEOUT` means that the probe got no answer, and `SNMP_UNREACHABLE` that the probe failed at once.
* `Snmp.TimeoutMs` applies to each request, not to a whole walk, and the library does not retry. The worker therefore runs the retries, the backoff and the device time budget itself.
* Per-device time budget (`Snmp.DeviceTimeBudgetSeconds`, default 60). Exceeded: `SNMP_DEVICE_BUDGET_EXCEEDED` only. The worker checks the budget before each walk, each request of the v3 setup (discovery and probe GET) and each retry, and for every varbind that arrives, because a walk can be endless. So a device takes no longer than its budget plus one request timeout. Once the budget is spent it starts no further walk or retry, the device keeps the data of the walks that finished, and the message names the walks it skipped. The walk that was cut off loses its data and does not also log `SNMP_WALK_PARTIAL`.
* **Data limits per device.** Data from the network is untrusted, so its size is limited. The limits are far above real values, keep the data already read, and log `SNMP_DATA_LIMIT_EXCEEDED` (Warning) once per device:
  * `Snmp.MaxVarbindsPerDevice` (default 100 000), about 30 000 ARP entries (calculated: no large router was available).
  * 16 MB of received data, fixed: the encoded size of names and values, because one value can hold 64 KB.
  * 4 096 LLDP neighbors, fixed: the rest is left out. Each neighbor repeats the text of its local port, so a small answer could otherwise fill the snapshot.
  * The first two also stop a walk while it runs, even an endless one, and no further walk starts. The walk that was cut off keeps its data up to the limit.
  * **Known limits.** The ARP entries of a router and the MAC addresses per IP address have no limit of their own. The memory of a whole scan has none either: one hostile host on many addresses can add up the limits per address.
* Router ARP tables are walked on every device with `ipForwarding = 1`. Entries outside scope are dropped and counted (`TARGET_OUT_OF_SCOPE`, one summary entry per router, not one per address).
  * The older `ipNetToMediaTable` counts, and is walked, only when `ipNetToPhysicalTable` has no IPv4 row at all, because some routers list only IPv6 there. Reading both would halve the number of hosts that fit in the data limit. Rows of the two tables are never mixed, so an old row cannot bring back a host that the new table marks as gone.
  * Entries that the router marks as invalid (type or state) or incomplete (state) are dropped. RFC 4293 lets a router keep invalid entries in the table, so a reader must check for them.
  * Entries without a link-layer address or with all zeros, and those with a broadcast or multicast MAC, are dropped, as in the local ARP provider. An entry whose link-layer address is not a MAC address, such as on InfiniBand or a tunnel, still shows a host: it is kept without a MAC, with `SNMP_DECODE_ERROR`.
* **Discovery passes.** Pass 2 probes the hosts that only the routers know. It works in three steps:
  1. Collect: pass 1 finishes on every device, so the ARP tables of all routers are in.
  2. Choose: join those tables into one list. Keep each address that is in scope and was not probed in an earlier pass, once, however many routers or MAC addresses list it. Two gateways of the same network list the same hosts, and a faulty or hostile router can list one address thousands of times.
  3. Probe the addresses on that list, and walk the devices that answer.

  A pass can find new routers, so a next pass repeats these steps. `Snmp.DiscoveryPasses` (default 2) is the highest number of passes. When no address is left to probe, no further pass runs.
* **Exceptions.** The worker catches `Lextm.SharpSnmpLib.Messaging.TimeoutException` (`SNMP_TIMEOUT`), `System.Net.Sockets.SocketException` (`SNMP_UNREACHABLE`) and `Lextm.SharpSnmpLib.Messaging.ErrorException` (see the end of this point). Inside a walk each of them ends as `SNMP_WALK_PARTIAL` instead (see above). The worker keeps only the exception type and `Exception.Message`. It never reads `ErrorException.Body`: the body is the whole response, including the v1/v2c community. A `SocketException` comes at once, without waiting for the timeout, when this machine cannot send to the address (for example no route). It is not retried, and the message names its `SocketErrorCode`. The library throws `ErrorException` for the error status of a v2c probe, and for every reply with another message id or type. Neither gives data. Over v3 it can only be the second, also for another user or a failed decryption, so there it counts as an answer that fails the trust check. Over v2c, where no answer proves anything, both count as an error status.
* **Malformed replies.** For a reply it cannot read, the library throws many types: `SnmpException`, `InvalidCastException`, `ArgumentException` and `IndexOutOfRangeException` among them. One faulty device must not end the scan, so every statement that reads a reply runs under a last, untyped `catch`. It is not retried. The probe and the v3 setup end as `SNMP_DECODE_ERROR`, a walk as `SNMP_WALK_PARTIAL`, both with the exception type and message.
* **Work items.** `New-MiraSnmpWorkItem` (`Private/Snmp`) is the one place that builds them, for a probe or for walks of a list of roots. An item holds one address and one credential, so the provider tries several credentials with one probe item each. A device is read with several walk items, and its budget and data limits are for all of them together. So an item also holds `MaxVarbindsPerDevice` and `MaxBytesPerDevice`, and what the earlier items used: `ElapsedMs`, `VarbindCount` and `ByteCount`.
* **Worker output** is one plain object per item: `Address`, `Mode` (`Probe` or `Walk`), `Responded`, `Varbinds`, `Errors` (event codes, each once), `IncompleteRoots` (the roots that failed, were cut off or were skipped), and `ElapsedMs` and `ByteCount` of this item alone. `Responded` is true when anything answered, also a discovery report, an error status or a malformed reply. A varbind is `@{ Oid; Type; Text; Hex }`. `OctetString` values store both printable text and hex, so MAC addresses and chassis IDs are never mangled. For `OctetString`, `Text` is `ToString([System.Text.Encoding]::UTF8)`, because `ToString()` decodes ASCII and turns every other character into `?`, and `Hex` is `ToHexString()` (upper case, no separators). For `TimeTicks`, `Text` is `ToUInt32()` in hundredths of a second, because `ToString()` gives a `TimeSpan` text. Other types use `ToString()`.
* **Text from devices.** SNMP does not send the encoding of a text. The parsers use the UTF-8 text of the worker, so bytes that are not valid UTF-8 stay `�`: MIRA does not guess another encoding. LLDP chassis and port ids are the exception (§5.3). NUL bytes at the end are removed. Text of more than 4096 characters is cut there and ends in `...`, so a faulty or hostile device cannot fill the snapshot and the report. The MIBs allow at most 255 characters, so no normal value comes near the limit.
* Secrets are converted from `SecureString` to plain text **inside the worker, immediately before building the SharpSnmpLib objects**, using `[System.Net.NetworkCredential]::new('', $secure).Password`, and never assigned to anything that is returned or logged. Secrets and the v3 user name are sent as UTF-8, because `OctetString` built from text alone encodes ASCII and turns every other character into `?`.

**SharpSnmpLib calls.** `Private/Workers/SnmpWalk.ps1` is the reference. `docs/poc/01-sharpsnmplib.md` has the details of the library, but the PoC worker does not check who answers, so do not copy its walks:

* v2c probe: `Messenger.Get` for `sysObjectID.0`.
* v3: one engine discovery per work item (`Messenger.GetNextDiscovery` with `GetBulkRequestPdu`, then `GetResponse`). Its report serves every request of that item. A walk item repeats the discovery and the probe GET, with retries, and walks only when that GET gets an answer that passes the trust check.
* v3 probe: a `GetRequestMessage` for `sysObjectID.0`, sent with `SnmpMessageExtension.GetResponse()`. The worker checks the answer for a `ReportPdu` first, then for trust.
* Walks: one `GetBulkRequestMessage` after another, each from the last varbind of the answer before, sent and checked in the same way. For v3 it also takes the privacy provider and the discovery report.
* Credentials: one `<Algorithm>AuthenticationProvider` and one privacy provider (`AESPrivacyProvider`, `AES192PrivacyProvider`, `AES256PrivacyProvider`, or `DefaultPrivacyProvider` for `AuthNoPriv`), built from `OctetString` keys right after the `SecureString` conversion.

**Minimum v3 support: SHA-1 authentication with AES-128 privacy.** On top of that, MIRA offers what the pinned SharpSnmpLib version supports (PoC 1): SHA-256, SHA-384 and SHA-512 authentication (SharpSnmpLib has no SHA-224), and AES-192 and AES-256 privacy. MD5, DES and 3DES are **not offered**. 3DES works in SharpSnmpLib, but NIST has disallowed it for encryption since 2024 (64-bit blocks), SNMP only ever defined it in an expired draft, and devices that offer it generally offer AES-128 too. `AuthNoPriv` is allowed: `New-MiraSnmpCredential` makes it when both privacy parameters are left out, and warns with `SNMP_NO_PRIVACY`. `NoAuthNoPriv` is not supported.

**SHA-1 with AES-192 or AES-256.** These keys are longer than the 20 bytes SHA-1 gives, so the agent extends the key, in one of two incompatible ways: Reeder (used by Cisco; Net-SNMP `AES192C` and `AES256C`) or Blumenthal (Net-SNMP `AES192` and `AES256`). SharpSnmpLib implements Reeder only (PoC 1, confirmed in the source of 12.5.8 and 12.5.9). Against a Blumenthal agent the pair fails with `usmStatsDecryptionErrors`. MIRA allows the pair anyway. Refusing it would gain no security, because the extra key bytes derive from the same 20 bytes either way, and it would block Reeder agents, where the pair works. The `SNMP_AUTH_FAILED` remediation names this case. The docs and the `New-MiraSnmpCredential` help recommend SHA-256 or longer: those digests need no key extension, so they work with both kinds of agent.

**Vendor profiles** (`Data/vendors/*.json`, validated against `vendor-profile.v1.schema.json` at load). Adding a vendor is adding one file. An example for a vendor that does not exist:

```json
{
  "schemaVersion": 1,
  "name": "example",
  "match": { "sysObjectIdPrefixes": ["1.3.6.1.4.1.32473."] },
  "priority": 10,
  "extraWalks": ["1.3.6.1.4.1.32473.9"],
  "fields": {
    "Model": { "sysDescrRegex": "^Example (?<value>[^,]+)," }
  },
  "oids": { "entPhysicalModelName": "1.3.6.1.4.1.32473.2.1" }
}
```

* **Required** are `schemaVersion`, `name`, `match` and `priority`. The name is the file name without `.json`.
* **`generic.json`** defines the standard-MIB behaviour. It has priority 0 and an empty `sysObjectIdPrefixes`, so it matches every device. Every other profile has at least one prefix, and each prefix includes a vendor number: `1.3.6.1.4.1.<number>` or longer. A short prefix such as `1.3` would take over the devices of every vendor.
* **OIDs.** The `oids` section of `generic.json` holds the OIDs of Appendix A that code reads, by name, for example `"sysName": "1.3.6.1.2.1.1.5.0"`: a scalar with its `.0`, a table column without an index. A task that reads a new OID adds it. The `oids` of another profile replace those of `generic.json` by name or add to them, so a vendor file lists only what differs. The parsers get the result as a parameter.
* **Selection.** A prefix matches whole numbers of the `sysObjectID`: `1.3.6.1.4.1.8072.` does not match `1.3.6.1.4.1.80721.1`. Of the profiles that match, the one with the highest priority wins, then the one with the longest matching prefix, then the first name in alphabetical order.
* **Model.** The regex runs on `sysDescr` only when ENTITY-MIB gives no model, and its group `value` is the model. `sysDescr` is untrusted, so the regex runs in the .NET mode without backtracking and stops after one second. Lookarounds and backreferences do not work in that mode and make the profile invalid. A regex that reaches the limit gives no model, with one `VENDOR_PROFILE_INVALID` warning (case `SlowRegex`), and is not used again until the next import. Every match uses a new regex object: in this mode .NET does not keep to the limit when an object is used again after a timeout (measured in P3.5).
* **`netsnmp.json`** (prefix `1.3.6.1.4.1.8072.`, priority 10) has no `Model`. The `sysDescr` of a Linux host holds the kernel release, so every kernel update would show as a changed model (§5.8).
* **Invalid files.** An invalid profile of a vendor is skipped with a `VENDOR_PROFILE_INVALID` warning, which names the file and the first problem, and does not stop the module from loading. `generic.json` and the schema are parts of the module. When one of them is missing or invalid, the import stops with a `VENDOR_PROFILE_INVALID` error and advice, so a loaded module always has a profile. Without `generic.json` MIRA cannot read devices over SNMP. Without a readable schema nothing is checked, because `Test-Json` then reports every file as valid.

### 5.7 Storage and the storage contract

* Data root: `$env:MIRA_HOME` if set and not empty (tests always set it to a `TestDrive:` path), else `[Environment]::GetFolderPath('LocalApplicationData')` joined with `MIRA`. On Linux this resolves to `~/.local/share/MIRA`, on macOS to `~/Library/Application Support/MIRA`. `MIRA_HOME` must be a full path, as the XDG base directory rules ask of their variables: a relative path fails with `CONFIG_INVALID`, because the data root, its history and its lock would move with the current folder.
* Layout: `scans/<ScanId>.json`, `reports/<ScanId>.html` and `.csv`, `logs/<yyyyMMdd>/<ScanId>.jsonl`, `mira.lock`, optional `mira.config.psd1`.
* On Linux and macOS every folder MIRA creates gets mode `700` and every file `600`: snapshots, reports, logs and `mira.lock`. The mode is set when the folder or file is created (`[System.IO.Directory]::CreateDirectory` with a `UnixFileMode`, `FileStreamOptions.UnixCreateMode`) and never changed afterwards. A mode set after creation leaves a window in which a new file is 0644 under umask 0022 (PoC 5). `CreateDirectory` applies the mode only to the last folder of the path and creates missing parents as 0755, so `New-MiraDirectory` creates each missing level on its own, from the top down (P1.1). On Windows the per-user `LocalApplicationData` ACL already restricts access. Snapshots and reports contain the full network layout.
* **Atomic writes**: create a temp file in the same directory, on Unix with mode 600 (`FileMode.CreateNew`), write it, then `[System.IO.File]::Move($tmp, $path, $true)`. `File.WriteAllText` would create the temp file as 0644 and leave it open to other users during the write. A failed write or move deletes the temp file. A crash never leaves a half-written snapshot. On Windows the move is retried for about half a second if another process holds the target open. The exact number of attempts stays in the code, and there is no configuration key.
* MIRA never changes a folder that already exists. When `MIRA_HOME` names an existing folder that is not private, MIRA on Unix warns once per path and session with `STORAGE_ROOT_EXPOSED`. Not private means: other users can read or write it, another user owns it, or a symbolic link on the way to it, at any hop of a chain, belongs to another user. Owners are named with their user id, because an id without a passwd entry has no name. `about_Mira` says that the parent folders of `MIRA_HOME` and macOS ACLs are not checked.
* **Check after create**: `CreateDirectory` also succeeds when the folder, or a link with its name, already exists. In a shared parent such as `/tmp`, another user can create it between MIRA's existence check and the create. So right after creating a folder, MIRA reads it without following links. If it is a link, belongs to another user or has any group or other bit, MIRA fails with `STORAGE_FOLDER_UNSAFE`. Code that writes under the data root first creates the root with `New-MiraDirectory -Path (Get-MiraDataRoot)` and then calls `Get-MiraDataRoot` again, so a root that another user created in between is reported before the first write.
* **Lock**: `Lock-MiraDataStore` opens `mira.lock` with `FileShare.None`, creating it with mode 600 on Unix. A second scan fails fast with `SCAN_LOCKED`.
* **Retention**: `Storage.SnapshotRetention` (0 = keep all). Pruning happens after a successful save and never deletes the two latest scans of each scope (§5.8), so a scan keeps its reference when the user scans several subnets in turn. The setting counts the scans of all scopes together: the newest N stay, plus the two latest of each scope, so more than N can stay. Only snapshots are removed, not reports or logs.

**Storage contract** (`Initialize-MiraModule` registers the backend of `Storage/Json.ps1` with `Register-MiraStorage -Name 'Json'`, from a list as for providers, §5.6 and §8.2): `Save` (snapshot object → path), `Read` (scan id → snapshot), `List` (→ summaries, newest first), `Remove` (scan id). The names of the four commands follow from the name of the backend: `Save-MiraJsonSnapshot`, `Read-MiraJsonSnapshot`, `Get-MiraJsonScanSummary` and `Remove-MiraJsonSnapshot`. `Save`, `Read` and `Remove` check the scan id (§5.3). `Read` and `Remove` fail with `SNAPSHOT_NOT_FOUND` when there is no such scan. The shared suite `tests/Contract/Storage.Contract.Tests.ps1` runs against every registered backend, so a later SQLite backend is accepted when it passes the same suite.

**Snapshot format**:

```json
{
  "SchemaVersion": 1,
  "ScanId": "20261124T101500Z-1a2b3c4d",
  "MiraVersion": "1.0.0",
  "StartedAt": "2026-11-24T10:15:00.0000000Z",
  "FinishedAt": "2026-11-24T10:16:42.1234567Z",
  "Parameters": { "Subnets": ["198.18.1.0/24"], "Exclude": [], "SnmpEnabled": true, "CredentialNames": ["lab-v2c"] },
  "Summary": { "AddressesInScope": 254, "DevicesFound": 55, "UnmanagedNeighbors": 1, "SnmpDevices": 15, "WarningCount": 2, "ErrorCount": 0, "TopologyMode": "Hierarchical" },
  "Devices": [],
  "Links": []
}
```

* `WarningCount` and `ErrorCount` count up to the save.
* Serialized with `ConvertTo-Json -Depth 12`. A test asserts no depth-truncation warning on the largest fixture.
* Validated on read with `Test-Json -SchemaFile Data/schema/snapshot.v1.schema.json`. Invalid: `SNAPSHOT_INVALID` with the file path and the first schema error.
* The schema uses no `anyOf` or `oneOf`. A nullable value is a type array (`"type": ["string", "null"]`, plus `pattern` where needed), a nullable enum lists `null` among its values. For an invalid file Test-Json writes an error record for every failed branch, even where another branch passed: 36 549 records for one bad value in 5 000 devices, and for a bad pattern the first record points at another device. Without branches every error points at the invalid value, with a JSON pointer (PoC 5). A value that breaks two rules gives two errors, such as a scan id with a wrong pattern and a wrong length. The schema has no `uniqueItems` either: that took 1.5 s for a list of 8 000 items, and one device can send up to 100 000 values.
* Parsed with `ConvertFrom-Json -DateKind String`, so timestamps stay strings and a loaded snapshot serializes back to the same bytes. By default they become `DateTime` and change format on the next save (PoC 5).
* `List` reads only the header fields, `Parameters` (for the scope, §5.8) and `Summary` of each file, for example through `System.Text.Json.JsonDocument`, without the schema check and without building device objects: 35 ms against 4.2 s for a full load of 5 000 devices (PoC 5). The scan id comes from the file name, and only names whose id passes the scan id check (§5.3) count. A file that does not parse, lacks a header field, has one of the wrong type, or whose header `ScanId` differs from its name is skipped with a `SNAPSHOT_INVALID` warning, and the rest are listed. One bad file never stops `List` or retention. A snapshot with a newer `SchemaVersion` is listed when its header is readable, and only `Read` refuses it (§5.8). `Read` also requires the header `ScanId` to equal the requested id. `Remove` checks the id again (§5.3) and that the full path stays under `scans/`, so retention can never delete outside it. `Save` and `Remove` fail with `STORAGE_FOLDER_UNSAFE` when `scans/` is a link, or on Linux and macOS belongs to another user. Through a link the files would land in a place that the user did not choose, and another owner could delete or replace them. `Read` and `List` do not check this.
* `Parameters` never contains credentials, only whether SNMP was enabled and which credential **names** were used.

### 5.8 History and diff (MVP M4)

* **Which scans are compared.** Comparing scans of different subnets shows every device as removed or added, which says nothing about the network. So the reference of a scan is the most recent earlier completed scan of the **same scope**: the same set of `Parameters.Subnets` and the same set of `Parameters.Exclude`. Order and repeats do not matter. One private helper finds it for every command:
  * `Start-MiraScan` and `Export-MiraReport` without `-CompareToScanId` use it. Without a reference there is no diff: MIRA logs `DIFF_NO_REFERENCE`, and the report says that this is the first scan of this scope.
  * `Compare-MiraScan` without ids takes the latest scan and its reference. With only `-DifferenceScanId` it takes the reference of that scan.
  * Scans that the user names are always compared. When their scopes differ, MIRA warns with `DIFF_SCOPE_MISMATCH` that devices can show as added or removed only because the scope changed.
* `Compare-MiraSnapshot` builds a dictionary of reference devices by `Id` and by every strong alias.
* Matching order for each device of the newer scan: same `Id`; else a shared strong alias. A chassis id that is not a MAC address counts for both only when the evidence does not contradict it (§5.4). Else, only if the device has no strong alias, the same IP with a reference device that also has no strong alias. Several candidates: the one with most shared aliases, plus `DIFF_AMBIGUOUS_MATCH`.
* A host that changed IP but kept its MAC is **Changed**, not Removed plus Added.
* Compared properties (logical keys, configurable in `Diff.Properties`): `Name`, `Model`, `Description`, `SerialNumber`, `IpAddresses` (as set), `MacAddresses` (as set, locally administered ignored), `Interfaces` (set of interface names), `Level`, `Neighbors` (set of neighbor ids from links), `SnmpReachable` (`Reachability.Snmp`). Never compared: `UptimeSeconds`, `RoundTripMs`, `LastSeen`.
* When a device gave SNMP data in only one of the scans, `SnmpReachable` shows that. Values and list items that are only missing from the scan without that data are not reported. Anything new is. When the device answered in both scans, every difference is reported.
* A lower `UptimeSeconds` on a matched device adds a synthetic property change `Rebooted`.
* Links are compared by link key (§5.5). Before links and `Neighbors` are compared, a device id of the reference scan becomes the id of the device that it matches in the newer scan. The key is built from the two ends, so the `Id` of a link is not read.
* **Migration**: `ConvertTo-MiraSnapshotCurrent` upgrades older `SchemaVersion`s step by step through a registry of migration functions (`v1 → v2`, ...). A snapshot with a newer `SchemaVersion` than the module supports fails with `SNAPSHOT_VERSION_UNSUPPORTED` and a message to update MIRA. Even with only v1 existing, the mechanism is implemented and tested with a synthetic v0 fixture.

### 5.9 Report (MVP M5)

**Model.** `ConvertTo-MiraReportModel` (pure function) produces a camelCase model for JavaScript: `meta`, `strings` (UI texts from `Data/report/strings/<culture>.json`), `nodes` (id, label, level, group, tooltip fields, and for an endpoint the ids of the subnet nodes it belongs to), `edges`, `devices` (table rows), `changes`, `errors`. Report code never reads snapshots directly.

**Template.** `Data/report/template.html` with four literal placeholders, replaced with `.Replace()`:

| Placeholder | Content |
|---|---|
| `<!--MIRA:CSP-->` | `<meta http-equiv="Content-Security-Policy" ...>` with script hashes |
| `/*MIRA:VIS*/` | `vis-network.min.js` |
| `/*MIRA:APP*/` | `report.js` |
| `{{MIRA_DATA}}` | Report model JSON, inside `<script type="application/json" id="mira-data">` |

**Injection safety**:

* Model JSON is produced with `ConvertTo-Json -Depth 12 -Compress -EscapeHandling EscapeHtml`, so `<`, `>`, `&`, `'` and `"` inside strings are written as Unicode escapes (`\u003c`, `\u003e`, `\u0026`, ...). A device named `</script><script>alert(1)</script>` cannot close the data block.
* `report.js` reads the block with `JSON.parse(document.getElementById('mira-data').textContent)` and writes every value with `textContent` or `document.createTextNode`. `innerHTML`, `insertAdjacentHTML`, `eval` and `new Function` are forbidden (a unit test greps `report.js` for them).
* vis-network tooltips are built as DOM elements filled with `textContent`, not HTML strings.
* **Content Security Policy**: `default-src 'none'; script-src 'sha256-<vis>' 'sha256-<app>'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'`. Hashes are computed at render time:

  ```powershell
  [byte[]] $bytes = [System.Text.Encoding]::UTF8.GetBytes($scriptText)
  [string] $hash = [System.Convert]::ToBase64String([System.Security.Cryptography.SHA256]::HashData($bytes))
  ```

  The hash is computed over the exact text placed between `<script>` and `</script>` after all replacements, as UTF-8 without BOM; any later change to that text breaks the hash, which a test checks. Line endings in both scripts are converted to LF (CRLF first, then a lone CR) before they are hashed and embedded: the HTML parser does the same before the browser hashes a script, so a `report.js` checked out with CRLF on Windows would otherwise be blocked (PoC 4). A unit test embeds a `report.js` with CRLF and one with a lone CR and checks that the CSP holds the hash of the LF text. The `application/json` data block is not executed, so it needs no hash. The report therefore cannot load or send anything over the network, even if injection slipped through. PoC 4 confirmed that vis-network 10.1.5 runs under this policy in Firefox and Chrome: it uses no `eval`, its one `Function` constructor call (a core-js fallback) never runs in a browser, it injects its CSS through a `<style>` element and it loads nothing (`docs/poc/04-report.md`).

**Topology** (PoC 4, `docs/poc/04-report.md`):

* `TopologyMode = 'Hierarchical'`: hierarchical layout `direction: 'UD'` with `level` per node and physics off. With physics, vis-network needed about 10 s to settle 500 nodes. The levels alone give the layout.
* `TopologyMode = 'Free'`: vis-network's physics layout.
* Endpoints attached to a subnet node (§5.5) start collapsed in both modes, whatever the network size. They and their edges stay out of the vis-network `DataSet`, and the subnet node shows their count. Every other node is shown from the start, including the router that owns a subnet. `report.js` knows the endpoints from the model, where each endpoint node lists the ids of its subnet nodes, not from the edges: a subnet node is also linked to its owning router, and the free layout has no levels. A layout of every endpoint is unreadable at 500 nodes (one flat row) and took 38 s for a generated topology the size of the `large` lab (500 switches and 5 000 endpoints in 100 subnets).
* A subnet list next to the topology has an open and close button per subnet, reachable with the keyboard. A double-click on a subnet node does the same. Opening adds the subnet's endpoints and their edges to the `DataSet`, closing removes them. An endpoint linked to several subnet nodes is added once and stays while any of its subnets is open.
* vis-network's own clustering is not used: its hierarchical layout still counts the nodes hidden in clusters, and a single layout refresh for several clusters needs an argument that vis-network does not document.

**Features**: header with scan metadata and counts, topology (above), device table with free-text search and filters (level, role, source, subnet, changed only), changes panel (added, removed, changed with old and new values, or that this is the first scan of this scope, §5.8), errors panel (the `Errors` of each device, such as an SNMP authentication failure or a partial walk, and the warnings and errors of the scan log, such as `ICMP_ERROR` `AllFailed`). Timestamps are stored in UTC and shown in the viewer's local time.

**CSV export**:

* One row per device, flat columns (`Id`, `DisplayName`, `PrimaryIp`, `IpAddresses` joined with `; `, `MacAddresses`, `Model`, `Description`, `Level`, `Role`, `Sources`, `LastSeen`, `ChangeType`).
* Every text value goes through `Protect-MiraCsvValue`: values starting with `=`, `+`, `-`, `@`, tab or carriage return are prefixed with `'`.
* `ConvertTo-Csv -UseQuotes Always`, UTF-8 with BOM (so Excel shows accents correctly), delimiter from `-UseCulture` (semicolon in Belgian Excel) or comma by default.

### 5.10 Logging

* Format: JSON Lines, one object per line: `ts` (ISO 8601 UTC), `level`, `scanId`, `event`, `message`, and optional `target`, `provider`, `durationMs`, `data`.
* **One writer**: `Write-MiraLog` and workers only enqueue into a `ConcurrentQueue[hashtable]`. `Sync-MiraLog` drains the queue into one `StreamWriter` for the whole scan (UTF-8 without BOM, LF line ends). It runs between phases, every 500 ms inside long phases (from the progress loop), and in the `finally` block.
* **The log of a scan** is module state (P1.4). `Open-MiraLog -ScanId -Level` starts it and returns the queue, which the scan context and every work item carry. `Close-MiraLog` runs a last sync and closes the file, in the `finally` block of the scan, also when that sync fails. Outside a scan `Write-MiraLog` only mirrors to the streams.
* **The file**: `logs/<yyyyMMdd>/<ScanId>.jsonl`, with the UTC date of the scan id. The first write opens it with `CreateNew` (mode 600 on Unix, §5.7), so a file or link already there under that name fails instead of being followed. It stays open until `Close-MiraLog`, so later lines go to the file MIRA created, whatever happens to its name. Every sync flushes. When the file cannot be opened or written, MIRA warns once with `LOG_WRITE_FAILED`, drops the entries and goes on. The file is not opened again by its name, so the rest of the scan only goes to the streams. A new log folder that is not private still stops the scan with `STORAGE_FOLDER_UNSAFE` (§5.7). So does an existing `logs/` that is a link, or on Linux and macOS belongs to another user: the first write checks it, as `Save` does for `scans/` (added in P9.1). After that, or any other error before the file is open, the file is not opened again in that scan: a later sync would find the refused folder in place and write in it.
* `Logging.Level` filters the file only: entries below it are not written, and they are still mirrored.
* Mirroring to streams: `Debug` → `Write-Debug`, `Information` → `Write-Verbose`, `Warning` → `Write-Warning`, `Error` → `Write-Error` (non-terminating). `Write-MiraLog` mirrors at once, `Sync-MiraLog` mirrors the entries of workers. Control and format characters (`\p{Cc}`, `\p{Cf}`) in arguments and the target are shown as `\uXXXX`, in the streams and in the file, so a device name cannot drive or reorder the terminal.
* Redaction (defense in depth): `data` keys matching `(?i)pass|secret|community|token|key|credential` are replaced by `"[redacted]"`, also in nested sections, lists and dictionary pairs. An exception in `data` becomes its type and message, without the stack trace. Any other object that is not a section, list, string, number, Boolean, enum, date, time span or GUID becomes its type name, and data nested deeper than 8 levels becomes `"[truncated]"`. The canary test (§7.6) is the real guarantee.
* Event catalog: `Data/events.psd1` maps each code to a default level. Messages and remediation texts live in `en-US/Mira.Strings.psd1`, loaded with `Import-LocalizedData`. A unit test asserts every code used in `src/` exists in both files. Both files hold only the codes in use: each task adds its codes to both files when it first uses them (Appendix B lists the planned codes).
* Strings file layout. Top-level keys are of three kinds: event codes, `ARGUMENT_` keys (below) and `TEXT_` keys for texts that belong to no single event, such as a phrase that several events share or a `ShouldProcess` action. Every entry has a `Message`; event codes and `ARGUMENT_` keys also have a `Remediation`. An entry may hold `Cases`: named variants, each with a `Message` and an optional `Remediation`. A case without a `Remediation` uses the one of its entry. Cases also hold the parts a message is built from, without a closing period. `TEXT_` entries have a `Message` and optional `Cases`, no `Remediation`, and no entry in `Data/events.psd1`. Texts are .NET format strings (`{0}`, a literal brace written twice). Code reads them with `Get-MiraString -Key <key> [-Case <name>] [-Part Message|Remediation] -ArgumentList ...`, always with constant key and case, so the unit test can find every use.
* **Workers** (§5.6) cannot call `Get-MiraString`. They enqueue an event code, an optional case and arguments (plain values, never secrets), never finished text. Arguments of every log entry may only be text, numbers, Booleans, enums, dates, time spans, GUIDs or addresses: `Assert-MiraLogArgument` refuses anything else, such as an exception or an object, as a MIRA bug, because its text can hold a stack trace or a secret. `Write-MiraLog` and `Sync-MiraLog` build the message in the main runspace. A raw .NET exception message may only travel as one argument. The check for inline text also covers `Private/Workers`.
* **Localization** (English only for now, structure ready for more languages):
  * User-facing text (event messages, remediation texts, warnings, errors, prompts, validation messages of public commands, report UI) never appears inline in code. Debug and verbose messages meant for developers, validation messages of private functions (§4.2), and the message of a `[System.Diagnostics.UnreachableException]`, which only a MIRA bug raises (such as a missing strings key), may stay inline English. Validation texts sit in `en-US/Mira.Strings.psd1` under keys that start with `ARGUMENT_`, for example `ARGUMENT_SCAN_ID`, with `Message` and `Remediation` like an event. They are not event codes and have no entry in `Data/events.psd1`.
  * Strings live in `en-US/Mira.Strings.psd1` and are loaded with `Import-LocalizedData -BindingVariable`. It looks for the current `$PSUICulture` folder (and its parent culture, such as `nl` for `nl-BE`). PowerShell 7.6 then falls back to `en-US` by itself (checked in P1.3); `Initialize-MiraModule` still retries with `-UICulture 'en-US'` when the first call fails, as a safeguard. Adding Dutch later means adding `nl-BE/Mira.Strings.psd1` and `nl-BE/about_Mira.help.txt`, with no code change.
  * The report reads its UI texts from `Data/report/strings/<culture>.json`, embedded at render time. `Export-MiraReport` gets a `-Language` parameter (default: current UI culture, falling back to `en-US`).
  * Command help (`Get-Help`) stays English comment-based help. Do not add platyPS.
  * A unit test asserts every key in `en-US/Mira.Strings.psd1` is used and every key used exists, so a future translation has a complete, checked key list.
* Retention: log folders older than `Logging.RetentionDays` (default 30) are removed after a scan (`Remove-MiraExpiredLog`). The age comes from the `yyyyMMdd` folder name, not from its time stamps: with 30, the folder of 30 days ago stays and the one of 31 days ago goes. Names that are not dates, files and links under `logs/` stay. When `logs` itself is a link or, on Unix, belongs to another user, nothing is removed. That refusal and a folder that cannot be removed give `LOG_PRUNE_FAILED` (Warning).

### 5.11 Configuration, retries and timeouts

`Data/defaults.psd1`:

```powershell
@{
    SchemaVersion = 1
    Parallel      = $true
    Scope         = @{ MaxAddresses = 65536 }
    Icmp          = @{ Method = 'PingAsync'; TimeoutMs = 1000; ThrottleLimit = 128 }
    Arp           = @{ Enabled = $true }
    Snmp          = @{
        Port                    = 161
        ProbeTimeoutMs          = 1000
        ProbeThrottleLimit      = 64
        TimeoutMs               = 2000
        Retries                 = 2
        BackoffBaseMs           = 250
        MaxRepetitions          = 25
        ThrottleLimit           = 16
        DeviceTimeBudgetSeconds = 60
        MaxVarbindsPerDevice    = 100000
        DiscoveryPasses         = 2
    }
    Topology      = @{ CoreDevices = @() }
    Storage       = @{ Backend = 'Json'; SnapshotRetention = 0 }
    Logging       = @{ Level = 'Information'; RetentionDays = 30 }
    Report        = @{ Formats = @('Html', 'Csv') }
    Diff          = @{ Properties = @('Name', 'Model', 'Description', 'SerialNumber', 'IpAddresses', 'MacAddresses', 'Interfaces', 'Level', 'Neighbors', 'SnmpReachable') }
}
```

* User overrides: `mira.config.psd1` in the data root, or `-ConfigPath`. Loaded with `Import-PowerShellDataFile` (no code execution), deep-merged over defaults. `Get-MiraConfiguration` returns a `[hashtable]`, not a `Mira.*` object: it is internal and has the shape of the file.
* `Test-MiraConfiguration` validates types and ranges and reports the full key path in errors (`Snmp.TimeoutMs must be between 100 and 60000, got 0`). Invalid config is fatal: `CONFIG_INVALID`. The limits:

| Key | Accepts |
|---|---|
| `SchemaVersion` | 1 |
| `Parallel`, `Arp.Enabled` | Boolean |
| `Scope.MaxAddresses` | 1 to 16777216 |
| `Icmp.Method` | `PingAsync`, `Ping` or `TestConnection` |
| `Icmp.TimeoutMs`, `Snmp.ProbeTimeoutMs`, `Snmp.TimeoutMs` | 100 to 60000 |
| `Icmp.ThrottleLimit` | 1 to 1024 |
| `Snmp.Port` | 1 to 65535 |
| `Snmp.ProbeThrottleLimit`, `Snmp.ThrottleLimit` | 1 to 256 |
| `Snmp.Retries` | 0 to 10 |
| `Snmp.BackoffBaseMs` | 0 to 10000 |
| `Snmp.MaxRepetitions` | 1 to 100 |
| `Snmp.DeviceTimeBudgetSeconds` | 1 to 3600. 0 is invalid, so a typo cannot turn the budget off |
| `Snmp.MaxVarbindsPerDevice` | 1000 to 10000000. 0 is invalid, for the same reason |
| `Snmp.DiscoveryPasses` | 1 to 5 |
| `Topology.CoreDevices` | Zero or more texts that are not empty |
| `Storage.Backend` | `Json` |
| `Storage.SnapshotRetention` | 0 to 100000 |
| `Logging.Level` | `Debug`, `Information`, `Warning` or `Error` |
| `Logging.RetentionDays` | 1 to 3650 |
| `Report.Formats` | One or more of `Html` and `Csv`, no repeats |
| `Diff.Properties` | One or more of the names in the defaults above, no repeats |

* Integers must be whole numbers, not text such as `'2000'`. A list setting also accepts a single value.
* A key MIRA does not know gives a `CONFIG_UNKNOWN_KEY` warning with its full key path and is left out of the merged configuration. It does not make the configuration invalid.
* Text given where a number, a Boolean or a section belongs is named in the error by its type only, never by its value: it could be a secret in the wrong place.
* SNMP throttle is deliberately lower than ICMP throttle to avoid overloading weak devices.
* `Arp.Enabled = $false` is honoured by the ARP provider itself (§5.6): it reads nothing and logs nothing, as `-NoSnmp` skips SNMP silently.
* `Invoke-MiraWithRetry`: attempts = 1 + `Retries`, delay `BackoffBaseMs * 2^n` plus random jitter of up to 100 ms. Inside parallel workers the same logic is inlined (module functions are not available there).

### 5.12 Scope and allow-list

* `Resolve-MiraScope` accepts IPv4 CIDR (`10.0.0.0/24`) and single addresses. Invalid input fails parameter validation with an example of valid input (`ARGUMENT_SUBNET`, §5.10), not with an event code.
* A subnet whose address is not the network address, such as `10.0.0.5/24`, is refused. The message names both likely meanings, `10.0.0.0/24` and `10.0.0.5`, so a typo cannot widen a scan.
* `-Subnet` refuses a subnet that holds `224.0.0.0` or a higher address (multicast, reserved and broadcast), because one ping there can reach many hosts. `-Exclude` accepts them.
* Network and broadcast addresses are excluded for prefixes shorter than /31.
* `-Exclude` removes addresses and subnets, in the same notation as `-Subnet`.
* More addresses than `Scope.MaxAddresses`, counted after the exclusions, fails with `SCOPE_TOO_LARGE` and tells the user how to raise the limit. There is no `-Force` that bypasses it silently.
* When the exclusions leave no address, the scan runs and contacts nothing.
* `Test-MiraTargetInScope` is the **single** check used by every provider. The merge does not check again, because it contacts nothing and gets only results of the providers. Router ARP entries outside scope are ignored.

---

## 6. Security model (summary)

| Threat | Measure | Verified by |
|---|---|---|
| Credentials leak to disk or logs | SecureString in memory only, converted inside workers just before use, never in snapshot/log/report, redaction | Canary test (§7.6) |
| SNMPv2c community sniffed, or received by a hostile host in the scope | SNMPv3 is the default and is tried first; v2c needs an explicit switch and a confirmation (§5.2), and logs `SNMP_V2C_IN_USE` once per scan as information; docs recommend SNMPv3 authPriv with read-only accounts | Unit tests for the order, the switch, the confirmation and the log entry; docs review |
| A host poses as an SNMPv3 device without knowing the password | Every SNMPv3 answer is checked before its data is used (§5.6, with two known limits). SNMPv2c has no such proof: a known limit | False answers in unit and integration tests (§7.6) |
| Malicious device names (XSS) | `EscapeHandling EscapeHtml`, `textContent` only, strict CSP with hashes | Injection tests (P8) |
| Malicious device names (CSV formulas) | `Protect-MiraCsvValue` | Unit tests (P8) |
| Scanning outside permission | Explicit subnets, size limit, allow-list check in every provider, `-WhatIf` | Contract tests, scope tests |
| Overloading weak devices | Low SNMP throttle, per-device time budget, bulk size limit | Config tests, integration test with slow device |
| Network layout exposed via files | Data root restricted to the user: on Unix folders 700 and files 600, set when they are created; each new folder checked right after creation; a `MIRA_HOME` that is not private reported (§5.7) | Unit tests on Linux |
| Tampered dependencies | Shipped components (§2.2): pinned version and SHA-256 check in `Fetch`; `Build` re-checks every fetched file against the hash-checked package in the cache and rejects files in their folders that `dependencies.psd1` does not name. Dev modules (Pester, PSScriptAnalyzer): pinned exact version from the PowerShell Gallery, no hash check, never shipped. Python lab packages: `pip --require-hashes`. Actions pinned by commit SHA | `Fetch`, `Build` and `pip` fail on a hash mismatch |
| `SecureString` not encrypted on Linux/macOS | Documented in `about_Mira`; emphasis on least privilege (read-only SNMP accounts) | Docs |

---

## 7. Testing strategy

### 7.1 Layers

| Layer | Location | Runs on | Network | Purpose |
|---|---|---|---|---|
| Unit | `tests/Unit` | Windows + Linux CI | none, all transport mocked | Parsing, identity, diff, topology, report model, config, scope, logging |
| Contract | `tests/Contract` | Windows + Linux CI | none | Every provider and storage backend meets its contract |
| Build | `tests/Build` | Windows + Linux CI | none | The built module loads, exports exactly the public commands, and runs a mocked smoke scan |
| Lab | `tests/Lab` | Windows + Linux CI | none, `sudo` and `ip` mocked | The lab scripts: topology schema, generator output, `lab/requirements.txt` hashes, the guards of `Start-MiraLab.ps1` |
| Integration | `tests/Integration` | Linux CI | lab range only | End-to-end scans against snmpsim |
| Browser | `tests/Browser` | Linux CI (integration job) | none (opens a local report file) | Generated report works in a real browser |
| Performance (informational) | `tests/Performance` | Manual / nightly | none (generated data) or lab | Timings recorded, not gating |

### 7.2 The lab (snmpsim)

* **A separate test environment**: the lab imports nothing from `src/` or `tests/`, and neither the module nor its unit and contract tests read `lab/`. Only lab-based tests and tools read the lab's data and credentials (`lab/credentials.psd1`, `lab/topologies/`, `lab/out/` with `lab.manifest.json` and `expected.json`): the tests of the lab scripts in `tests/Lab`, the integration, browser and performance tests, `build.ps1 -Task IntegrationTest` and the fixture exporter (P4.5). `Analyze` and its check in `tests/Build` only lint the lab scripts as code. Because the lab never uses MIRA code, `expected.json` stays an independent oracle. The lab owns its credentials. They are §7.6 canary values, defined in `lab/credentials.psd1`, and `lab.manifest.json` holds their names only. That includes the wrong v3 password of the `SNMP_AUTH_FAILED` case. Before the first scan, the lab-based tests fail if a credential they read does not start with `MIRA-CANARY-`: otherwise the canary search would pass without checking anything. The lab is still required: the MVP gate (§10) and the integration tests depend on it.
* **Address range**: `198.18.0.0/15` (RFC 2544 benchmarking range), so lab traffic can never collide with real networks. Subnets: `198.18.1.0/24` management, `198.18.10.0/24` to `198.18.12.0/24` users, `198.18.20.0/24` servers.
* **Linux network setup** (`lab/Start-MiraLab.ps1`, needs `sudo`):

  ```bash
  sudo ip link add mira-lab0 type dummy
  sudo ip link set mira-lab0 up
  sudo ip route add blackhole 198.18.0.0/15          # unassigned lab addresses fail fast
  sudo ip addr add 198.18.1.1/32 dev mira-lab0        # one /32 per simulated alive address
  ```

  Assigned addresses answer ping, unassigned ones are unreachable. This simulates alive and dead hosts realistically.
* **Python packages**: `lab/requirements.txt` is installed in `.venv` in the repository root, in the dev container and in CI (§8.3). The lab scripts and tests look for snmpsim and Python only there, never on the PATH.
* **SNMP devices**: snmpsim binds to `<deviceIp>:1161` (unprivileged port; MIRA's `Snmp.Port` is set to 1161 in integration tests). Two processes serve the whole lab, so that a device answers only the SNMP versions it is meant to speak. Both programs are part of the pinned snmpsim package. The normal one refuses SNMPv3 also on a device that has only a community, so there every v2c device would end with `SNMP_AUTH_FAILED`. One process per device, the fallback of PoC 2 (`docs/poc/02-snmpsim-lab.md`), is not used.
  * **SNMPv2c-only devices**: one `snmpsim-command-responder-lite --v2c-arch` process, with one `--agent-udpv4-endpoint` per device. It never answers SNMPv3. Its community is the §7.6 canary community; PoC 2 used `public` only as an example, and the lab community never falls back to it. Each endpoint has its own file, named by its transport ID, in a folder named after the community that it accepts, in plain text: `<community>/<transport ID>.snmprec`. The device that accepts only another community has its file in the folder of that community. There is no catch-all `<community>.snmprec` in this process: with one, that device would answer the lab community too. Without one, an endpoint without data never answers, so a mapping error shows in the readiness poll.
  * **Devices with SNMPv3**: one `snmpsim-command-responder` process, with one engine and one data folder per device. An SNMPv3-only device has no community data. A device that also accepts SNMPv2c has it in the layout of this program: `<community>.snmprec` registers the community and holds a single `sysName = unmapped-endpoint` record, and the endpoint's file is under `<md5(community)>/`.
  * In each process, endpoints are numbered in command line order, from 0 and across engines, so the generator and `Start-MiraLab.ps1` use the same order. A router that answers on two addresses gets two endpoints with the same data.
  * v3 keys reach snmpsim as command line arguments and communities as data file and folder names, and other local users can see both. Lab credentials are therefore only §7.6 canary values, never real ones. `Start-MiraLab.ps1` passes them as an argument array and never writes its command line to output.
  * Both processes run with `--log-level=error`, because at info level snmpsim logs SNMPv3 keys in clear text. Each has its own log (`--logging-method=file:`) and index cache (`--cache-dir`) under `lab/out/`, as in PoC 2: cache file names and error messages contain communities. `Stop-MiraLab.ps1` stops both processes and removes these files.
  * The lab is ready when every endpoint answers a GET of `sysName` with each credential that it accepts, polled with a timeout, as in PoC 2. The lab's SNMP client is pysnmp, already pinned in `lab/requirements.txt`, through a small Python helper, `lab/snmp_client.py`; the lab never uses MIRA's SharpSnmpLib. The P4.2 checks below use the same helper. Bound ports are not enough: the first answer can take more than 1 s.
  * Each process answers one request at a time, and a delayed answer blocks every device in it. The slow device therefore never answers one record inside a walk (`wait` above 99999 ms), which blocks nothing. Its probe and `sysName` answer at once, so the readiness poll passes. The walk over that record times out after its retries and logs `SNMP_WALK_PARTIAL` (§5.6), and the device keeps the data of its other walks. That is a different path from the other-community device, which never answers and ends as `SNMP_TIMEOUT`. A trial with hand-written data (2026-12-26) showed that a bulk walk over the dropped record gets no answer in the SNMPv2c-only process either, and that another device keeps answering meanwhile. P4.2 confirms both with the generated data. If they do not hold, stop and ask. snmpsim drops the whole bulk response that would hold that record, and a bulk request reads up to `Snmp.MaxRepetitions` records past the end of its subtree. In the P3.1 smoke test a healthy walk next to the record timed out that way. The generator therefore keeps the record out of reach of every other walk, for example in the last subtree of the device file, with more than `Snmp.MaxRepetitions` records between it and the previous walk. A separate integration case runs the SNMP provider on only the slow device, with `Snmp.DeviceTimeBudgetSeconds` set to 3: below the start of the failed walk's last retry (about 4.75 s with the §5.11 defaults), so the budget runs out before the walk ends. It expects `SNMP_DEVICE_BUDGET_EXCEEDED` only (§5.6), and the provider must return within the budget plus one `Snmp.TimeoutMs` and a small margin, so the budget really stops the requests. Unit tests only cover a budget that is spent before the first request. This case tests a running walk through the provider, and `tests/Integration/SnmpWalk.Tests.ps1` tests one in the worker alone. No record answers late, and `deviation` is not used: it fails on Python 3.12. A device that must answer slowly but still answer needs its own process, and that needs the human's approval.
* **Generator** `lab/New-MiraLabData.ps1 -Topology lab/topologies/small.json -OutputPath lab/out` produces:
  * the snmpsim data in the layout above, with one `.snmprec` file per endpoint (system group, ifTable, ifXTable, ipAddrTable, ipForwarding, LLDP local and remote tables, bridge base address, ENTITY-MIB chassis entries, router ARP tables);
  * `lab.manifest.json` (addresses to assign, endpoints, credentials **names** only);
  * `expected.json`: the oracle for integration tests (expected devices, merged identities, LLDP links, levels, subnets, counts). It has no subnet links until P7.1 defines which devices get one, and P8.6 adds the numbers of rendered nodes and edges (§7.4).
* **`small` topology** (MVP gate: at least 50 simulated devices over several subnets):

  | Kind | Count | Notes |
  |---|---|---|
  | Core switch | 1 | LLDP to both distribution switches |
  | Distribution switch | 2 | |
  | Access switch | 6 | |
  | Router / firewall | 1 | `ipForwarding = 1`, ARP table with every other device of the lab, as on a real router, answers SNMP on two IPs, VRRP virtual MAC entry for the gateway. Without its ARP entry, the server that gives no SNMP data would also show as an unmanaged neighbor |
  | Linux server (net-snmp profile, LLDP) | 3 | |
  | Printer (SNMP, no LLDP) | 2 | |
  | Hosts answering ping | 20 | |
  | Hosts only in router ARP (ping blocked) | 20 | |
  | **Total** | **55** | 4 user/server subnets plus management |

  SNMP versions: most SNMP devices speak only SNMPv2c, and some, at least two, only SNMPv3 (authPriv). The topology file names the versions of each device. One more device accepts both: it must be read over SNMPv3, without `SNMP_AUTH_FAILED`. One more refuses the SNMPv3 credential of the scan and accepts the community: it must be read in full over SNMPv2c, with `SNMP_AUTH_FAILED` in `Errors` (§5.6).

  Edge cases built in: one device with a malicious `sysName` (`</script><img src=x onerror=alert(1)>` and `=HYPERLINK("http://x","y")`), one slow device that never completes one walk (see above) and must end with `SNMP_WALK_PARTIAL` only, or with `SNMP_DEVICE_BUDGET_EXCEEDED` only in the run with a low budget, one device that only accepts another community (must end as `SNMP_TIMEOUT`, see §5.6), one SNMPv3-only device with a wrong password configured in the test credential (also from `lab/credentials.psd1`, `SNMP_AUTH_FAILED` and no SNMP data), one LLDP neighbor that is not scanned (placeholder path, reported as an unmanaged neighbor and not counted in the 55).
* **`small-v2` topology** for history tests: one host removed, one host added, one host with a new IP but the same MAC, a printer with a new `sysDescr` (firmware), a server with a lower uptime (reboot), one access switch moved to the other distribution switch.
* **`small-nolldp` topology**: `small` with all LLDP data removed, to prove the free-layout fallback.
* **`large` topology** (500 switches, 5 000 hosts) is only generated as a snapshot (no live simulation) for performance tests of merge, diff, topology and report. The generator writes it as plain JSON without MIRA code. P9.5 adds this, because it is the first task that uses the snapshot, and the schema that checks it comes in P6.1. Until then the generator refuses `large.json`. The performance test loads it through MIRA's storage, which checks it against the snapshot schema.

### 7.3 Unit test conventions (Pester 6)

* Pester 6 runs discovery per file: **every test file is self-contained**. It imports the module in `BeforeAll` through `tests/Helpers/TestHelpers.psm1`, sets `$env:MIRA_HOME` to a `TestDrive:` folder, and restores the previous value in `AfterAll`.
* Unit and contract tests import the **source** module (`src/Mira/Mira.psd1`), so code coverage maps to the source files. A separate small suite (`tests/Build`) imports the **built** module and checks loading, exports, formats and one smoke scan with mocked workers.
* The module name is read from the helper (`Mira`, or `PSMira` if renamed in P0.1), never hard-coded in `InModuleScope`.
* Use the new `Should-*` assertions for new tests (for example `Should-Be`, `Should-BeEquivalent`, `Should-HaveType`). Pass collections with `-Actual` when their type matters, because piping unwraps single-item collections. `Should-BeCollection` and `Should-BeEquivalent` ignore the order, and upper and lower case. Where these matter, use `Assert-MiraTestSequence` of the test helpers. Use `Should -Invoke` for mocks (Pester 6 removed `Assert-MockCalled`).
* Pester 6 rules that break v5 habits:
  * **Mocks no longer fall through.** A call to a mocked command that matches no `-ParameterFilter` fails. Every filtered mock therefore gets a default mock without filter next to it.
  * An empty or `$null` `-ForEach` throws unless `-AllowNullOrEmptyForEach` is set.
  * Only one `BeforeAll`, `BeforeEach`, `AfterAll` and `AfterEach` per block.
  * Mocks only apply in the runspace that defines them, which is why `Invoke-MiraWorker` is the mock boundary (§5.6). PoC 6 confirmed it for `ForEach-Object -Parallel` and `Start-ThreadJob`.
* **Never hand a script block to another runspace in a test**, for example `Start-ThreadJob -ScriptBlock { & $using:block }`. The block keeps the test's session state. In PoC 6, when it called a mocked command, the job never finished, `Stop-Job` blocked, and the pwsh process did not exit after the run. Mock `Invoke-MiraWorker` instead, or rebuild the code from its text as §5.6 does.
* **Do not use Pester's own parallel runner** (`Run.Parallel`, experimental in Pester 6.2.0). It runs every test file in a runspace of the same process, so `$env:MIRA_HOME` and other process-wide state leak between files: in PoC 6, of two files that set `MIRA_HOME` as this section asks, at least one failed in each of 20 parallel runs. It dropped no test file in those runs.
* **Guard against silently missing tests**, whatever the runner: the `UnitTest` and `IntegrationTest` tasks fail when the Pester result has a failed or not-run container (`FailedContainersCount`), or when the number of executed tests drops below the count recorded in `tests/expected-test-count.txt` (updated deliberately in the same PR that adds or removes tests). That file has one line per task: `<n> unit` first, then `<n> integration`.
* Private functions are tested with `InModuleScope Mira { ... }`.
* Network access is isolated at two mock boundaries: `Invoke-MiraWorker` (everything that runs in parallel: ICMP, SNMP) and `Get-MiraLocalNeighborRaw` (local ARP commands). Parsers are tested with fixtures, never with live calls. `Get-MiraLocalNeighborRaw` itself is tested live on its own platform only: it reads the local table and sends nothing.
* Module tests mock no external command except those two boundaries. A test may mock one of MIRA's own private functions only to test a different function, when the test cannot produce the real behaviour (for example a folder owned by another user) or needs to count calls, as with `Write-MiraLog` in the example below. The function under test is never mocked, and every mocked function has its own tests without that mock. Tests of `build/build.ps1` in `tests/Build` may also mock external tools that would use the network, install software or nest Pester: `Invoke-WebRequest`, `Install-PSResource`, `Invoke-ScriptAnalyzer`, `Invoke-Pester`, and `Import-Module` for Pester. Tests of the lab scripts in `tests/Lab` may also mock `sudo`, `ip`, the start of the snmpsim process and `Get-Process`, for example to test a process that ends while `Stop-MiraLab.ps1` looks for snmpsim.
* Fixtures in `tests/Fixtures/snmp/*.json` use the same varbind shape the worker returns, so fixtures and live data are interchangeable. `tests/Helpers/Export-MiraSnmpFixture.ps1` records those named `lab-<device>.json` from the `small` lab, and an integration test checks that they still match it. The others are written by hand, for the cases that the lab does not have, such as text that is not UTF-8. The exporter never changes them.
* Fixtures in `tests/Fixtures/arp/` hold the output of the three ARP commands in its real shape, columns the parsers do not read included (such as `ifIndex` and `PolicyStore` of `Get-NetNeighbor`), so a real capture can replace a fixture as it is. They use lab addresses and documentation MACs (RFC 7042), never captured real ones.
* For commands that do not exist on the test platform (`Get-NetNeighbor` on Linux, later `Get-ADComputer`), define an empty stub function in `BeforeAll` and mock it.
* Data-driven tests use `-ForEach`.
* Snapshot and report-model tests use golden files. The generated JSON is compared with the golden file as exact, case-sensitive text, because `Should-BeEquivalent` ignores the order and the output must be byte-identical for the same input (§5.4):
  * The input is fixed, with the scan id, the times and the module version, so nothing changes from run to run.
  * Both sides get LF line endings before the comparison, because `ConvertTo-Json` and a checkout can give CRLF on Windows.
  * Golden files are indented, so a pull request shows what changes. The report model is written on one line, so the test indents it first. A failing test shows the first line that differs.
  * Golden files are regenerated only by a deliberate helper, never automatically.
  * The whole HTML report has no golden file: it also holds styles, scripts and a library, so every small design change would fail the test.

```powershell
BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule                      # imports src/Mira/Mira.psd1 and sets $script:MiraModuleName
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Merge-MiraDevice' {
    It 'merges an ICMP-only partial and an ARP partial on the same IP' {
        InModuleScope Mira {
            $icmp = New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp'
            $arp = New-MiraDevice -Alias 'ip:198.18.10.5', 'mac:00a0c9123456' -Source 'Arp'

            $result = @(Merge-MiraDevice -Partial $icmp, $arp -LastSeen '2026-11-24T10:15:00Z')

            $result.Count | Should-Be 1
            $result[0].Id | Should-Be 'mac:00a0c9123456'
            Assert-MiraTestSequence -Actual $result[0].Sources -Expected @('Arp', 'Icmp')
        }
    }

    It 'does not merge two devices with different MACs that claim the same IP' {
        InModuleScope Mira {
            Mock Write-MiraLog
            $a = New-MiraDevice -Alias 'ip:198.18.10.5', 'mac:00a0c9000001' -Source 'Arp'
            $b = New-MiraDevice -Alias 'ip:198.18.10.5', 'mac:00a0c9000002' -Source 'Snmp'

            @(Merge-MiraDevice -Partial $a, $b -LastSeen '2026-11-24T10:15:00Z').Count | Should-Be 2
            Should -Invoke Write-MiraLog -ParameterFilter { $EventCode -eq 'IDENTITY_IP_CONFLICT' } -Times 1 -Exactly
        }
    }
}
```

### 7.4 Browser tests (Playwright, CI only)

* Written in Python with `pytest` and Playwright. Pinned with hashes in `lab/requirements.txt`; Chromium installed in CI with `.venv/bin/python -m playwright install --with-deps chromium`. `tests/Browser/conftest.py` defines a `--report-dir` option that points to the reports produced by the integration tests.
* Input: the report generated by the integration scan of the `small` lab, opened through `file://`. No server, no network.
* Checks:
  * no console errors and no CSP violations;
  * with every subnet collapsed, no endpoint of a subnet is rendered; after every subnet is opened through the subnet list, the number of rendered topology nodes and edges equals `expected.json`;
  * search for a known device name filters the table to that device;
  * the level and "changed only" filters work after the `small-v2` scan;
  * the malicious-name device is shown as literal text in the device table and in its node tooltip (after its subnet is opened, if it is an endpoint), and no script from it runs (a `window` flag set by the payload stays undefined);
  * the hierarchical layout is used for the `small` lab and the free layout for `small-nolldp`.
* A failing browser test fails the integration job. Screenshots of failures are uploaded as CI artifacts.

### 7.5 Coverage

* Target: **80 % line coverage** on core logic: the folders `Private/Scope`, `Private/Identity`, `Private/Diff`, `Private/Topology`, `Private/Snmp`, `Private/Arp` and `Providers` under `src/Mira`, with their subfolders. Worker script blocks live in `Private/Workers` (§3, §5.6), outside the target: they run in other runspaces, which the coverage tracer does not see, and unit tests mock `Invoke-MiraWorker` (PoC 6). Integration tests cover them.
* Pester 6 code coverage with the Profiler tracer (the v6 default) on the whole `src/Mira` (`CodeCoverage.Path`), in Cobertura format at `out/test-results/coverage.xml`, uploaded as a CI artifact. Coverage is only measured on the files that tests actually load, which is why unit tests import `src/Mira`. `UnitTest` sums the line hits of the files under the core folders from that report and fails below 80 %. A line counts as covered when any command on it ran, as in Cobertura. The whole-module figure is printed for information.
* While the core folders hold no script, the gate has nothing to check and passes. `UnitTest` fails when they hold scripts but the report has no lines for them: in PoC 6 an empty or wrong `CodeCoverage.Path` gave a coverage file with only a byte order mark and a passing Pester run. It also fails when the report is missing or unreadable, and deletes an old report before each run.

### 7.6 Security tests

* **Canary**: integration tests use a community and v3 passwords that start with `MIRA-CANARY-`. After a scan, every file under `MIRA_HOME`, the captured streams and the `$Error` list of the session are searched for `MIRA-CANARY`. Any hit fails the build. The unit tests of `Invoke-MiraWorker` search `$Error` the same way after workers that throw, catch or write an error that quotes a canary value.
* **False SNMPv3 answers** (§5.6): unit tests run the trust check offline, with an answer that fails for each of its conditions. Another unit test reads the source of the worker, so that no request can skip the check. In an integration test a fake agent gives false answers to the setup and to a walk: none may give data, and each must give its event code.
* **Injection**: the malicious-name device must appear in the report only in escaped form; the HTML must contain exactly the expected number of `</script>` tags; the CSV cell must start with `'=`.
* **Static checks**: `report.js` contains no `innerHTML`, `insertAdjacentHTML`, `eval(`, `new Function`; `src/` contains no `Write-Host`, no `Invoke-Expression`, converts `SecureString` to plain text only inside the SNMP worker (and later the N6 notification sender), and never reads `.Body` of a SharpSnmpLib exception, because it holds the whole response, including the v1/v2c community.
* **Scope**: contract tests assert providers never hand out-of-scope targets to `Invoke-MiraWorker` (mock it and assert the addresses in `-InputObject`), and never return a device for an address outside the scope. The suite mocks both boundaries of §7.3: a provider whose fixture has no fake transport for one must not use it.

---

## 8. Build, dependencies and CI/CD

### 8.1 `build/build.ps1`

Plain PowerShell (no InvokeBuild, native first). Tasks, run in the order given:

| Task | Does |
|---|---|
| `Bootstrap` | Installs pinned Pester and PSScriptAnalyzer with `Install-PSResource -Name <n> -Version '[<exact>]' -Repository PSGallery -TrustRepository -Scope CurrentUser` if missing |
| `Fetch` | Downloads SharpSnmpLib (NuGet flat container) and vis-network (npm tarball) into `.cache/`, verifies SHA-256 against `dependencies.psd1`, extracts the needed files and their license texts |
| `Build` | Creates `out/Mira/` (the version lives in the manifest and in the zip name, not in the folder): merges `Private`, `Providers`, `Storage`, `Public` into one `Mira.psm1` (starting with `Set-StrictMode -Version 3.0`, files sorted, each preceded by a comment with its source path, ending with `Initialize-MiraModule` from P1.3 on, see §8.2), copies manifest, formats, data, help, `lib/`, `Data/report/vendor/`, `LICENSE` and `THIRD-PARTY-NOTICES.md`; asserts `FunctionsToExport` equals the file names in `Public/`; before writing anything, checks that every fetched file matches its entry in the hash-checked package in `.cache/` and that the folders of the fetched files hold no file `dependencies.psd1` does not name |
| `Analyze` | `Invoke-ScriptAnalyzer -Recurse -Settings build/PSScriptAnalyzerSettings.psd1` on `src`, `build`, `lab`, `tests` and `poc` (skipped while the folder does not exist, so a later PoC is checked again); fails on Error or Warning. `PSAvoidUsingWriteHost` is excluded only for `build` and `lab` scripts; `poc` scripts get the rules of module and test code. Runs in two passes as a temporary workaround (see below) |
| `UnitTest` | Pester 6 on `tests/Unit`, `tests/Contract`, `tests/Build` and (from P4.1 on) `tests/Lab`, NUnit XML output in `out/test-results`, fails on a failed test, a failed container or fewer tests than its line in `tests/expected-test-count.txt` (§7.3). From P0.9 on also Cobertura line coverage of `src/Mira` in `out/test-results/coverage.xml`; fails below 80 % on the core folders and prints the whole-module figure (§7.5) |
| `IntegrationTest` | Pester on `tests/Integration` (expects a running lab, refuses to run if the lab manifest is missing), NUnit XML output in `out/test-results`, fails on a failed test, a failed container or fewer tests than its line in `tests/expected-test-count.txt` (§7.3). From P8.6 on also keeps the generated reports in `out/test-results/reports` for the browser tests |
| `Package` | `out/Mira-<version>.zip` containing the `Mira` folder, plus `SHA256SUMS.txt` |

`build/dependencies.psd1` (versions and hashes are filled in during P0.2 and then never changed without a PR):

```powershell
@{
    SharpSnmpLib = @{
        Package      = 'Lextm.SharpSnmpLib'
        Version      = '<exact latest stable, confirmed in P0.2>'
        Url          = 'https://api.nuget.org/v3-flatcontainer/lextm.sharpsnmplib/{0}/lextm.sharpsnmplib.{0}.nupkg'
        Sha256       = '<sha256 of the .nupkg>'
        Extract      = 'lib/net8.0/SharpSnmpLib.dll'     # confirm the target framework folder in P0.2
        LicenseFiles = @()                               # the nupkg carries only the license expression, see §2.2
        License      = 'MIT'
        TargetPath   = 'src/Mira/lib/SharpSnmpLib.dll'
    }
    VisNetwork   = @{
        Package      = 'vis-network'
        Version      = '<exact, confirmed in P0.2>'
        Url          = 'https://registry.npmjs.org/vis-network/-/vis-network-{0}.tgz'
        Sha256       = '<sha256 of the .tgz>'
        Extract      = 'package/standalone/umd/vis-network.min.js'
        LicenseFiles = @('package/LICENSE-MIT')
        License      = 'Apache-2.0 OR MIT (used under MIT)'
        TargetPath   = 'src/Mira/Data/report/vendor/vis-network.min.js'
    }
    DevModules   = @{
        Pester           = '<exact 6.x, at least 6.2.0>'
        PSScriptAnalyzer = '<exact>'
    }
}
```

`LicenseFiles` lists license entries in the archive. `Fetch` extracts each one next to `TargetPath` as `<Package>.<file name>` (for example `vis-network.LICENSE-MIT`). An empty list means the package has no license file.

`Fetch` and `Build` reject a dependency entry whose `Sha256` is not 64 hexadecimal characters, whose `Url` is not `https://` or does not end in a file name, whose `Package` has characters other than letters, digits, `.`, `_` and `-`, or whose `TargetPath` lies outside `src/<module>/`. Files in a pre-seeded `-CachePath` are hash-checked like downloads.

When filling in a hash for the first time, cross-check it with the publisher's own metadata (npm `dist.integrity`, NuGet catalog `packageHash`) and note both in the PR.

`build.ps1` parameters besides `-Task`:

| Parameter | Default | Use |
|---|---|---|
| `-DependencyFile` | `build/dependencies.psd1` | Another dependency file, for example one with a wrong hash in the `Fetch` tests |
| `-CachePath` | `.cache/` in the repository root | Another download cache, for example a pre-seeded one under `TestDrive:` |
| `-Offline` | off | `Fetch` uses only files already in the cache and fails when one is missing |

**Temporary Analyze workaround.** PSScriptAnalyzer 1.24.0 and 1.25.0 share command metadata between rules that run in parallel, which is not thread-safe. Analyze crashes or hangs at random (§12). Until a release contains PSScriptAnalyzer pull requests 2206 and 2304:

* `Analyze` runs in two passes: `PSUseCorrectCasing` alone first, then every other rule without it. Findings from both passes count.
* `Export-ModuleMember` does not appear in analyzed scripts, because it is the other crash path. A test in `tests/Build` guards this.

Once such a release exists, pin it in `dependencies.psd1` and, in the same PR, merge the two passes back into one (drop the separate `PSUseCorrectCasing` pass and its `ExcludeRules` entry), and remove the guard test, this paragraph and the §12 risk row.

`build/PSScriptAnalyzerSettings.psd1`. `IgnoreAssignmentOperatorInsideHashTable` lets `PSUseConsistentWhitespace` accept aligned `=` signs in multi-line hashtables, while it still checks operator spacing everywhere else. Aligning is allowed there, not required: `PSAlignAssignmentStatement` stays off. Aligned `=` signs outside hashtables (consecutive variable assignments) are still flagged:

```powershell
@{
    IncludeDefaultRules = $true
    Severity            = @('Error', 'Warning', 'Information')
    Rules               = @{
        PSPlaceOpenBrace           = @{ Enable = $true; OnSameLine = $true; NewLineAfter = $true; IgnoreOneLineBlock = $true }
        PSPlaceCloseBrace          = @{ Enable = $true; NewLineAfter = $false; IgnoreOneLineBlock = $true; NoEmptyLineBefore = $false }
        PSUseConsistentIndentation = @{ Enable = $true; Kind = 'space'; IndentationSize = 4; PipelineIndentation = 'IncreaseIndentationForFirstPipeline' }
        PSUseConsistentWhitespace  = @{ Enable = $true; CheckOpenBrace = $true; CheckOpenParen = $true; CheckOperator = $true; CheckSeparator = $true; CheckPipe = $true; CheckInnerBrace = $true; IgnoreAssignmentOperatorInsideHashTable = $true }
        PSUseCorrectCasing         = @{ Enable = $true }
        PSProvideCommentHelp       = @{ Enable = $true; ExportedOnly = $true; BlockComment = $true; Placement = 'begin' }
    }
}
```

### 8.2 Module manifest essentials

```powershell
@{
    RootModule           = 'Mira.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = '<generate once with New-Guid and never change>'
    Author               = '<NAAM>'
    Copyright            = '(c) <JAAR> <NAAM>. MIT License.'
    Description          = 'MIRA: network discovery, inventory, hierarchical topology and change reporting without a server.'
    PowerShellVersion    = '7.6'
    CompatiblePSEditions = @('Core')
    RequiredAssemblies   = @('lib/SharpSnmpLib.dll')
    FormatsToProcess     = @('Formats/Mira.format.ps1xml')
    FunctionsToExport    = @('Compare-MiraScan', 'Export-MiraReport', 'Get-MiraDevice', 'Get-MiraLog', 'Get-MiraScan', 'New-MiraSnmpCredential', 'Start-MiraScan')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            Tags         = @('network', 'inventory', 'discovery', 'snmp', 'lldp', 'topology', 'PSEdition_Core', 'Windows', 'Linux', 'MacOS')
            LicenseUri   = '<repo>/blob/main/LICENSE'
            ProjectUri   = '<repo>'
            ReleaseNotes = '<repo>/blob/main/CHANGELOG.md'
        }
    }
}
```

Exports are always explicit lists (no wildcards): faster module loading and a stable public surface. `RequiredAssemblies` is added in P0.2, once `Fetch` provides the DLL; before that, import would fail on the missing file.

Dev loader `src/Mira/Mira.psm1`:

```powershell
Set-StrictMode -Version 3.0

foreach ($folder in @('Private', 'Providers', 'Storage', 'Public')) {
    [string] $folderPath = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (Test-Path -LiteralPath $folderPath) {
        [System.IO.FileInfo[]] $files = Get-ChildItem -LiteralPath $folderPath -Filter '*.ps1' -File -Recurse | Sort-Object -Property FullName
        foreach ($file in $files) {
            . $file.FullName
        }
    }
}

Initialize-MiraModule
```

`Initialize-MiraModule` loads the event catalog, localized strings, vendor profiles and registers providers and storage. It does no network or disk writes. It grows with the tasks that bring what it loads: P1.3 creates it (event catalog and strings) and adds the call to the dev loader and to `Build`, P2.1 adds provider registration, P3.5 vendor profiles and P6.1 storage registration. Before P1.3 the loader and `Build` leave the call out.

### 8.3 CI (`.github/workflows/ci.yml`)

```yaml
name: ci
on:
  push:
    branches: [main]
  pull_request:
permissions:
  contents: read
jobs:
  unit:
    strategy:
      fail-fast: false
      matrix:
        os: [ubuntu-latest, windows-latest]
        # Also test on the minimum supported version (7.6) when the runner ships a newer pwsh, see note below.
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@<commit-sha>   # pin by full commit SHA, note the tag in a comment
      - name: Require PowerShell 7.6
        shell: pwsh
        run: if ($PSVersionTable.PSVersion -lt [version]'7.6') { throw "PowerShell 7.6 or later required, found $($PSVersionTable.PSVersion)" }
      - name: Build, analyze, unit and contract tests
        shell: pwsh
        run: ./build/build.ps1 -Task Bootstrap, Fetch, Build, Analyze, UnitTest
      - uses: actions/upload-artifact@<commit-sha>
        if: always()
        with:
          name: unit-results-${{ matrix.os }}
          path: out/test-results
  integration:
    needs: unit
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@<commit-sha>
      - uses: actions/setup-python@<commit-sha>
        with:
          python-version: '3.12'
      - name: Install the lab packages in .venv, where the lab scripts and tests look for them (§7.2)
        run: |
          python -m venv .venv
          .venv/bin/pip install --require-hashes -r lab/requirements.txt
      - name: Build module
        shell: pwsh
        run: ./build/build.ps1 -Task Bootstrap, Fetch, Build
      - name: Start lab
        shell: pwsh
        run: ./lab/Start-MiraLab.ps1 -Topology small
      - name: Integration tests
        shell: pwsh
        run: ./build/build.ps1 -Task IntegrationTest
      - name: Install headless browser
        run: .venv/bin/python -m playwright install --with-deps chromium
      - name: Browser tests of the generated report
        run: .venv/bin/python -m pytest tests/Browser --report-dir out/test-results/reports
      - name: Stop lab
        if: always()
        shell: pwsh
        run: ./lab/Stop-MiraLab.ps1
      - uses: actions/upload-artifact@<commit-sha>
        if: always()
        with:
          name: integration-results
          path: out/test-results
```

If the runner image does not yet ship PowerShell 7.6, add an install step (Microsoft package repository on Ubuntu, MSI on Windows) rather than lowering the requirement. If the runner ships a newer version, add one job that installs exactly 7.6 so the declared minimum (`PowerShellVersion = '7.6'`) is tested.

### 8.4 Release (`.github/workflows/release.yml`)

* Trigger: tag `v*.*.*`. Job permissions: `contents: write` only in this workflow.
* Steps: full build and unit tests, `Package`, `gh release create $TAG out/Mira-$VERSION.zip out/SHA256SUMS.txt --notes-file <extracted CHANGELOG section>`, with `GH_TOKEN: ${{ github.token }}` in the step environment.
* **Distribution is GitHub releases only.** Keep the module Gallery-ready (complete manifest, tags, license, project URI), but do not add a `Publish-PSResource` step.
* Versioning: SemVer. `0.x` during development, `1.0.0` when the MVP gate passes. `ModuleVersion` in the manifest and the tag must match (checked in the workflow).

---

## 9. Phases: MVP

Sizes: **S** up to half a day, **M** one to two days, **L** three to five days, for one developer writing everything by hand.

### Phase 0: Foundations and proofs of concept

Goal: repository, build and CI work end to end, and every provisional technology choice is confirmed or replaced by its named fallback. Each PoC produces `docs/poc/NN-<name>.md` with: goal, setup, measurements or observations, decision, fallback used (if any).

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P0.1 | Public GitHub repository; skeleton (§3), `.gitignore`, `LICENSE` (MIT), empty `CHANGELOG.md`, `README.md` stub, manifest with new GUID. Check the module name with `Find-PSResource -Name Mira -Repository PSGallery`: if it exists, the module name becomes **`PSMira`** (folder, manifest, `RootModule`); the project name, type names and cmdlet nouns (`Start-MiraScan`) stay unchanged | S | `Import-Module ./src/Mira` works on Windows and Linux without errors (no exports yet, no `RequiredAssemblies` yet) |
| P0.2 | `build.ps1` with `Bootstrap`, `Fetch`, `Build`, `Analyze` and a minimal `UnitTest` (NUnit XML, `FailedContainersCount` check, `tests/expected-test-count.txt`; no Cobertura or coverage gate yet); `dependencies.psd1` filled with exact versions and verified hashes; `THIRD-PARTY-NOTICES.md`; `RequiredAssemblies` added to the manifest | M | Clean clone → `build.ps1 -Task Bootstrap, Fetch, Build, Analyze, UnitTest` succeeds; a wrong hash makes `Fetch` fail with a clear message |
| P0.3 | CI workflow (§8.3, unit job only) with a placeholder test | S | Green on Windows and Linux |
| P0.4 | **PoC 1 SharpSnmpLib**: load via `RequiredAssemblies` on Windows and Linux; v2c walk; v3 authPriv walk against snmpsim; types usable inside `ForEach-Object -Parallel`; list which auth/priv algorithms the pinned version supports | M | Record written; fallback (Net-SNMP CLI) only if loading or v3 fails |
| P0.5 | **PoC 2 snmpsim lab**: dummy interface + blackhole route; hand-written `.snmprec` with LLDP data; several devices on separate IPs; one responder with multiple endpoints vs one process per device; v3 user on one device; delay variation | M | Record written; chosen launch mode documented |
| P0.6 | **PoC 3 ICMP sweep**: `Test-Connection`, `Ping.Send` in parallel, `Ping.SendPingAsync` in batches; /24 and /20 in the lab; throttle 16/32/64/128; note how .NET ping behaves on Linux without raw-socket privilege | S | Record with a timing table; default `Icmp.Method` and `ThrottleLimit` chosen from data |
| P0.7 | **PoC 4 report**: vis-network with 500 generated nodes, hierarchical layout, clustering, offline, under the strict CSP; compare with Cytoscape.js if problems | M | Record; library choice confirmed |
| P0.8 | **PoC 5 JSON scale**: write, read, schema-validate and diff snapshots of 1 000 and 5 000 devices | S | Record with times and file sizes; JSON confirmed or SQLite backend scheduled (it stays behind the storage contract) |
| P0.9 | **PoC 6 Pester 6**: coverage in CI on both OS with Cobertura output; mocks with parallel code (`ForEach-Object -Parallel`, `Start-ThreadJob`) and the `Invoke-MiraWorker` mock boundary; `Run.Parallel` reliability. Adds Cobertura output and the coverage gate (§7.5) to the `UnitTest` task | S | Record written; coverage file produced; `UnitTest` fails below the coverage target |

PoC 7 (`HttpListener` on localhost without admin rights) belongs to nice-to-have 5 and is done at the start of N5, not now.

**Phase gate**: CI green; all six PoC records exist; `dependencies.psd1` has real hashes; any fallback taken is reflected in this plan through a PR that also updates §2.2.

### Phase 1: Core infrastructure

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P1.1 | `Get-MiraDataRoot`, `MIRA_HOME` override, directory creation with mode 700 set at creation, check after create (§5.7) | S | Unit tests on both OS; Linux mode 700 asserted on every folder it creates; a relative `MIRA_HOME` fails with `CONFIG_INVALID`; a new folder that is not private fails with `STORAGE_FOLDER_UNSAFE`; an existing `MIRA_HOME` that is not private is warned about once |
| P1.2 | Configuration: `defaults.psd1`, `Get-MiraConfiguration` (deep merge), `Test-MiraConfiguration` | M | Invalid values produce errors naming the key path; unknown keys produce a warning |
| P1.3 | Event catalog, `en-US/Mira.Strings.psd1`, `New-MiraErrorRecord`; `Initialize-MiraModule` loading the catalog and strings, called from the dev loader and at the end of the `Build` output (§8.2); the inline P1.1 texts (`CONFIG_INVALID`, `STORAGE_FOLDER_UNSAFE`, `STORAGE_ROOT_EXPOSED`) move to `New-MiraErrorRecord` and the strings file | S | Test: every event code used in `src/` exists in both files; no user-facing text stays inline in `src/Mira/Private/Core`; the source and the built module both import and run `Initialize-MiraModule` |
| P1.4 | Logging: `Write-MiraLog`, queue, `Sync-MiraLog`, stream mirroring, redaction, retention; log files created with mode 600 (§5.7) | M | Concurrency test: 8 runspaces × 1 000 entries → 8 000 valid JSON lines, none interleaved; on Linux a new log file is created with mode 600 |
| P1.5 | `Write-MiraFileAtomic`, `Lock-MiraDataStore`, `Unlock-MiraDataStore`; temp file and `mira.lock` created with mode 600 (§5.7) | S | A second lock attempt fails with `SCAN_LOCKED`; a simulated failure between write and move leaves the old file intact and no temp file; on Linux the temp file and `mira.lock` are created with mode 600 |
| P1.6 | `Invoke-MiraWithRetry` with backoff and jitter | S | Tests with a mocked failing script block: number of attempts and growing delays |
| P1.7 | Factories `New-MiraDevice`, `New-MiraInterface`, `New-MiraLink`, `New-MiraScanContext`; `Mira.format.ps1xml` with table views | M | Every property present under strict mode; array properties stay arrays with one item or none (wrap computed values in `@()`, PoC 5); format views render without errors |
| P1.8 | Scope: `Resolve-MiraScope`, `Test-MiraTargetInScope`, CIDR validation | M | /32, /31, /30, /24, /16 handled; limit enforced; exclusions applied; invalid input message includes an example |
| P1.9 | `New-MiraSnmpCredential` (public) with format view hiding secrets | S | v3 passwords shorter than 8 characters rejected (USM minimum); MD5, DES and 3DES not accepted; help explains the SHA-1 limit with AES-192/256 and recommends SHA-256 or longer (§5.6) |

### Phase 2: ICMP and local ARP providers

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P2.1 | `Register-MiraProvider`, `Invoke-MiraWorker` (§5.6) and the provider contract suite; `Initialize-MiraModule` registers the providers (§8.2); the factory of `Mira.Target` (§5.6); `Sync-MiraLog` refuses a `Target` or `Provider` of a worker entry that is not text, as a MIRA bug, like `Assert-MiraLogArgument` does for arguments (§5.10) | M | Contract suite runs against a dummy provider; a worker entry with an exception as `Target` or `Provider` throws, and none of its text reaches the log or the streams; `Invoke-MiraWorker` gives the same results in parallel and sequential mode for a test worker, and calls an all-items test worker once with every item and the throttle limit, in both modes (§5.6) |
| P2.2 | ICMP provider with the methods from PoC 3, throttle, timeout, progress | M | Contract suite green with `Invoke-MiraWorker` mocked; integration check against the lab in P4 |
| P2.3 | Local ARP provider: Windows `Get-NetNeighbor` (exclude `Unreachable`, `Incomplete`, multicast, broadcast), Linux `ip -4 -j neigh show` (JSON output, exclude `FAILED`, `INCOMPLETE`), macOS `arp -an` (text parsing) | M | Parsers tested with fixtures from all three platforms; unsupported platform logs `ARP_UNSUPPORTED_PLATFORM` and continues |

### Phase 3: SNMP provider

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P3.1 | `SnmpWalk` worker (probe and walk modes, v2c and v3, retries, budget) returning plain varbinds | M | Smoke test against the PoC lab; unit tests mock `Invoke-MiraWorker` |
| P3.2 | Parsers: system group, `sysServices`, ifTable + ifXTable join on index (type and status values as in §5.3), ipAddrTable, ipForwarding, bridge base address, ENTITY-MIB chassis (class 3) model and serial | M | Fixture tests, including missing columns and odd encodings |
| P3.3 | LLDP parsers: local chassis and port table, remote table with index decoding (`timeMark.localPortNum.index`), capability BITS decoding | M | Fixture tests; BITS bit 0 is the most significant bit of the first octet |
| P3.4 | Router ARP parsers: `ipNetToPhysicalTable` with fallback to `ipNetToMediaTable`, index decoding to IP | S | Fixture tests; out-of-scope entries dropped and counted |
| P3.5 | Vendor profiles: schema (with the `oids` section, §5.6), loader, selection, the rest of `generic.json` (started in P3.2), `netsnmp.json`; `Initialize-MiraModule` loads the profiles (§8.2) | S | Adding a test profile file changes the model of a fixture device without code changes |
| P3.6 | SNMP provider orchestration: cheap probe, credential order, pass 1 and pass 2, throttles, data limits, per-device errors | M | Contract suite green; timeout (including wrong v2c community), unreachable address and v3 auth-failure paths (each `usmStats` reason, §5.6) covered; failures after the agent answered (`SNMP_AUTH_FAILED`, `SNMP_WALK_PARTIAL`, `SNMP_DEVICE_BUDGET_EXCEEDED`, `SNMP_DATA_LIMIT_EXCEEDED`, `SNMP_DECODE_ERROR`) are in the `Errors` of the device; a device over a data limit keeps the data already read (§5.6); a chassis id that §5.4 excludes gives no alias; pass 2 starts after pass 1 has finished on every device, and probes an address that two routers list, or one router with several MAC addresses, once (§5.6); a target that never answered (a probe timeout or an unreachable address) gives no SNMP device and is logged only (§5.6); a v3 device that answered the engine discovery but not the probe GET gives a device with `SNMP_TIMEOUT` in its `Errors`, because the discovery report is evidence of a host (§5.6); one warning when no address answered SNMP at all; SNMPv3 credentials are tried before SNMPv2c ones; a router on several addresses is read in full once (§5.6); an endless walk stops at the data limits and at the budget; the system group is read with the OIDs of `generic.json`, then the vendor profile is selected and logged as `VENDOR_PROFILE_SELECTED` (§5.6) |

### Phase 4: Lab generator and first integration test

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P4.1 | Topology JSON schema, `small.json`, `small-v2.json`, `small-nolldp.json`, `large.json`. Creates `tests/Lab` (§7.1), adds it to `UnitTest` and moves `tests/Build/LabRequirements.Tests.ps1` there | S | Schema-validated; `UnitTest` runs `tests/Lab` with the same test count |
| P4.2 | `New-MiraLabData.ps1`: `.snmprec`, `lab.manifest.json`, `expected.json` | L | Generated data loads in snmpsim; `expected.json` lists 55 devices for `small`; the §7.2 checks hold with this data: every device answers only the SNMP versions and the community it is meant to accept, and a bulk walk over the slow device's dropped record gets no answer while every other device keeps answering |
| P4.3 | `Start-MiraLab.ps1` and `Stop-MiraLab.ps1` (idempotent, refuse to run outside Linux or outside `198.18.0.0/15`) | M | Start, stop, start again works; a second start does not duplicate addresses |
| P4.4 | Integration job in CI; first test: the SNMP provider, with an SNMPv3 and an SNMPv2c credential, returns full data for every SNMP device in the lab except the deliberate failure cases, which carry exactly the expected event codes. Every device has the expected SNMP version, and no other device has an entry in `Errors` (§7.2). Second test: the SNMP provider run on only the slow device with a low `Snmp.DeviceTimeBudgetSeconds` ends with `SNMP_DEVICE_BUDGET_EXCEEDED` within the budget plus one request timeout (§7.2). The job also runs `tests/Integration/SnmpWalk.Tests.ps1`, which until now ran only by hand and builds its own network from the PoC devices: adapt its setup so that it works next to the running lab, and keep all its cases (§7.6) | S | Green in CI |
| P4.5 | `tests/Helpers/Export-MiraSnmpFixture.ps1` to record unit fixtures from the lab, named `lab-<device>.json`. The fixtures written by hand stay (§7.3). It refuses to write a fixture that contains `MIRA-CANARY`, because canary values never go into `tests/Fixtures/` | S | Fixtures recorded and identical in shape to worker output; a fixture with a canary value is refused |

### Phase 5: Identity and merge

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P5.1 | Alias normalization and exclusion list (§5.4) | S | Table-driven tests for every exclusion |
| P5.2 | `Merge-MiraDevice` (union-find, IP rule, precedence, primary id, deterministic output, `LastSeen` from `-LastSeen`) | L | Tests for: router on two IPs, host via ICMP + router ARP, IP conflict, VRRP gateway, chassis MAC equals base MAC; two devices with the chassis id `eth0` stay two and give one warning, one device with that id on two addresses becomes one, and a unique name still merges (§5.4); a router with one full result and one with only its identity keeps every detail; every merged device carries the `-LastSeen` it was given |
| P5.3 | Integration: merged result of the `small` lab equals `expected.json` identities | S | Green |

### Phase 6: Storage, history and diff

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P6.1 | Snapshot JSON schema v1 (no `anyOf` or `oneOf`, §5.7), `Register-MiraStorage`, storage contract suite; `Initialize-MiraModule` registers the storage backend (§8.2) | M | Contract suite defined; in a snapshot with one invalid value, every schema error points at that value |
| P6.2 | JSON backend: save (atomic, sorted), read (schema check, `-DateKind String`, type names restored; restoring them cost a quarter of a load in PoC 5, measure again), list (header, parameters and summary only, bad files skipped, §5.7), remove, retention | M | Contract suite green; corrupt file gives `SNAPSHOT_INVALID` with path; a snapshot read and saved again is byte-identical; `List` skips, and retention never removes, a file with a bad name (trailing newline, uppercase hex), a header `ScanId` that differs from its name, or a header field of the wrong type (`"StartedAt": {}`); `Remove` rejects an id that fails the §5.3 check; with two scopes scanned in turn, retention keeps the two latest scans of each |
| P6.3 | Migration registry and `ConvertTo-MiraSnapshotCurrent`, tested with a synthetic v0 fixture | S | v0 → v1 works; v99 fails with `SNAPSHOT_VERSION_UNSUPPORTED` |
| P6.4 | `Compare-MiraSnapshot` (§5.8) | L | Tests for: IP change with same MAC is Changed, reboot detected, ambiguous match logged, link changes |
| P6.5 | Public `Get-MiraScan`, `Get-MiraDevice`, `Compare-MiraScan` | M | Defaults use the latest scan and the previous one of the same scope (§5.8), also when scans of another scope lie in between and when the subnets come in another order; meaningful message when there is none (`DIFF_NO_REFERENCE`); two named scans of different scopes are compared with a `DIFF_SCOPE_MISMATCH` warning; a test checks that every public `-ScanId` parameter uses the §5.3 pattern and options, so later commands are covered too |
| P6.6 | Integration: scan `small`, restart lab with `small-v2`, scan again, diff equals the five expected changes that show without links. The move of `acc-1` follows in P7.3 | M | Green |

### Phase 7: Topology

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P7.1 | `New-MiraTopology`: LLDP links with the local port of the neighbor entry (§5.3), placeholders, deduplication, subnet nodes. Defines which devices link to a subnet node, also without LLDP data: ask the human first, because §5.5 does not say it for that case. `New-MiraLabData.ps1` then adds the subnet links to `expected.json` | M | Unit tests with fixture topologies, one of them without LLDP data |
| P7.2 | `Resolve-MiraTopologyLevel` (§5.5) including config override and flat fallback | M | Tests: three-tier, collapsed core (two-tier), two disconnected components, no LLDP at all, phone/AP neighbors as endpoints |
| P7.3 | Integration: levels in the `small` lab equal `expected.json`. The history test of P6.6 also shows the move of `acc-1` with its link changes | S | Green |

### Phase 8: Report and CSV

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P8.1 | `ConvertTo-MiraReportModel` with golden-file tests | M | Deterministic output; the errors of the model hold the device `Errors` and the warnings and errors of the scan log (§5.9) |
| P8.2 | `template.html`, `report.css`, `report.js`, `strings/en-US.json`: topology, search, filters, changes, errors, local time display, keyboard accessible controls; all UI text from the strings file | L | Opens offline; works with 500 nodes (PoC 4 scale): every subnet starts collapsed, the subnet list and a double-click open and close it, and the hierarchical layout runs without physics (§5.9) |
| P8.3 | `Export-MiraHtmlReport`: placeholder replacement, `EscapeHtml`, CSP with computed hashes | M | Injection tests (§7.6) green; static `report.js` checks green |
| P8.4 | `Export-MiraCsvReport` with `Protect-MiraCsvValue`, BOM, `-UseCulture` | S | Formula test green; opens correctly in Excel with semicolon delimiter (manual check, noted in PR) |
| P8.5 | Public `Export-MiraReport` with `-Open` (`Invoke-Item` on Windows, `xdg-open` on Linux, `open` on macOS, through `Start-Process`) | S | `-WhatIf` writes nothing |
| P8.6 | Browser tests (§7.4) in `tests/Browser` and the CI integration job. `IntegrationTest` keeps the generated reports for them in `out/test-results/reports` (§8.1). `New-MiraLabData.ps1` adds the numbers of rendered nodes and edges to `expected.json`, computed without MIRA code | M | All checks of §7.4 green in CI; screenshots uploaded on failure |

### Phase 9: Orchestration and user experience

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P9.1 | `Start-MiraScan` pipeline (§5.1), the step helper (progress Id 1, `STEP_STARTED`, `STEP_COMPLETED`), `-WhatIf` without traffic, try/finally, cancellation, summary object | L | Full `small` scan in the lab produces snapshot, report, CSV and log; the step helper, run with a mocked step, logs `STEP_STARTED` and `STEP_COMPLETED` with `durationMs` for a step that finishes, and `SCAN_FAILED` naming the step for one that throws, also when the log is written in `finally` while the pipeline stops. SNMPv2c runs only with its switch and a confirmation (§5.2): tests for a confirmed and a refused scan and for `-Confirm:$false`; a scan that cannot ask, and an SNMPv2c credential without the switch, give an error before anything is sent. A `scans/` or `logs/` that is a link or belongs to another user stops the scan with `STORAGE_FOLDER_UNSAFE` before anything is sent (§5.1), and the first write of the log refuses such a `logs/` too (§5.10): tests for both folders |
| P9.2 | Credential prompt behaviour (interactive vs non-interactive): asks for SNMPv3 by default (§5.2) | S | Tests with mocked `Read-Host` and a mocked interactivity check; no prompt for a community without the SNMPv2c switch |
| P9.3 | Progress per phase, verbose messages, remediation texts on every user-facing error | M | Manual review: every `SNMP_*`, `SCOPE_*`, `CONFIG_*`, `SNAPSHOT_*` message tells the user what to do; an empty or missing list for `-Subnet` or `-Exclude` gets a MIRA message with an example |
| P9.4 | `Get-MiraLog` | S | Filters on scan, level and code |
| P9.5 | `New-MiraLabData.ps1` writes the `large` snapshot (§7.2). Performance check: that snapshot through merge, diff, topology and report model; `small` live scan duration recorded | S | The `large` snapshot is valid against the snapshot schema. Numbers recorded in `docs/poc/05-json-scale.md` follow-up section; no gating |

### Phase 10: Documentation and MVP release

| ID | Task | Size | Acceptance criteria |
|---|---|---|---|
| P10.1 | `README.md`: what MIRA is, requirements, install (download the zip from the GitHub release, verify `SHA256SUMS.txt`, copy the module folder into a `$env:PSModulePath` folder; also works offline), quick start with one command, SNMPv3 example, where files go, troubleshooting, security notes | M | A person who has never seen MIRA can run a lab scan with only the README (MVP gate condition) |
| P10.2 | `about_Mira`, complete comment-based help, `docs/architecture.md`, `docs/configuration.md` (with disk use per scan for `Storage.SnapshotRetention`, from `docs/poc/05-json-scale.md`), `docs/extending.md` (with a worked example: adding a provider and a vendor profile), `docs/troubleshooting.md`. Remove `poc/`: each record in `docs/poc/` and each `CHANGELOG.md` line that names a PoC script folder links to the scripts at the last commit that has them. `Analyze` keeps `poc` as a target for later PoCs. The `tests/Build/Analyze.Tests.ps1` case for `poc` creates the folder in its test root, so it still proves that `poc` is analyzed, and a new case proves that a missing `poc` is skipped | M | `Get-Help <each public command> -Full` shows all sections and two or more examples; no `poc/` folder; every PoC record and changelog line links to its scripts at a fixed commit; both `Analyze` cases pass |
| P10.3 | Release workflow (§8.4), tag `v1.0.0` after the gate passes | S | Release with zip and checksums exists |

---

## 10. MVP gate

The MVP is done when **all** of the following hold:

* [ ] Integration test scans the `small` lab (55 devices, 5 subnets) and the result equals `expected.json` for devices, identities, links and levels.
* [ ] History test (`small` then `small-v2`) produces exactly the expected Added, Removed and Changed entries, including "new IP, same MAC" as Changed.
* [ ] HTML report opens offline, shows the hierarchical topology, search, filters and changes; for `small-nolldp` it falls back to the free layout.
* [ ] CSV export opens correctly in Excel with the Belgian delimiter.
* [ ] Injection and canary tests are green.
* [ ] Unit + contract tests green on Windows and Linux, integration and browser tests green on Linux, coverage at least 80 % on core logic.
* [ ] PSScriptAnalyzer clean.
* [ ] README walk-through done by someone other than the author (or, if unavailable, by the agent in a clean container following only the README), with findings fixed.
* [ ] `CHANGELOG.md` has a `1.0.0` section; `v1.0.0` release exists.

Only after every box is checked may work on §11 start.

---

## 11. Phases: nice-to-haves (in this order, each gated)

Each nice-to-have follows the same rules as the MVP: own branch, tests, help, changelog, and it must not reduce coverage on core logic. Each one is optional at runtime and must leave the MVP behaviour unchanged when not used.

### N1. Comparison with a reference source

* `Compare-MiraReference -Path inventory.csv [-ColumnMap @{ Name = 'Hostname'; IPAddress = 'IP'; MacAddress = 'MAC' }]` and later `Compare-MiraReference -ActiveDirectory [-SearchBase] [-Server]`.
* Matching order: MAC, then name (case-insensitive, domain suffix stripped), then IP.
* Output and report section: **found but not registered** and **registered but not found**.
* AD via `Get-ADComputer -Filter * -Properties OperatingSystem, LastLogonDate, DNSHostName, Enabled`. If the module is missing, fail with a message that explains how to install RSAT (`Add-WindowsCapability` on clients, `Install-WindowsFeature RSAT-AD-PowerShell` on servers). On Linux, the AD option is unavailable with a clear message.
* Tests: CSV fixtures with odd encodings and delimiters; AD through a stub `Get-ADComputer` function plus `Mock`.

### N2. Vendor and device type

* Ship a compressed snapshot of the IEEE OUI list (`Data/oui.csv.gz`) with its license statement in `THIRD-PARTY-NOTICES.md`; `Update-MiraVendorList` downloads the current list from IEEE, validates row count and format, and replaces the file atomically (`SupportsShouldProcess`). Failure keeps the old file.
* Lookup on the first 24 bits (also handle MA-M and MA-S ranges if the downloaded files are included). Locally administered MACs show `Private (randomized MAC)`.
* `Data/device-types.json`: ordered rules on vendor regex, `sysObjectID` prefix, `sysServices`, LLDP capabilities and, once N4 exists, open ports. First match wins. Unit-tested rule by rule.
* Report shows inline SVG icons per type (no external images, CSP stays strict).

### N3. Port map

* Walk `dot1dBasePortIfIndex` (BRIDGE-MIB) and `dot1qTpFdbPort` (Q-BRIDGE-MIB), falling back to `dot1dTpFdbPort`. Add these three OIDs to `generic.json` (§5.6).
* A port is an uplink when it has an LLDP neighbor or carries more MACs than `PortMap.UplinkMacThreshold` (default 5). Uplink entries are ignored.
* Endpoint links `Kind = 'Access'` replace the subnet-node attachment for endpoints with a known port. Levels: endpoint below its access switch.
* Tests: lab topology extended with FDB tables; unit tests for uplink detection.

### N4. Communication map

* **Open ports**: `TcpClient.ConnectAsync` with a timeout on `CommMap.Ports` (default: 22, 23, 80, 443, 445, 3389, 5985, 5986, 9100), parallel and throttled, scope-checked. Results stored per device and used by N2 type rules.
* **Active TCP connections** via PSRemoting on hosts that support it: WinRM (`Invoke-Command -ComputerName`, Kerberos in a domain) or SSH (`Invoke-Command -HostName`, key-based) chosen per host, after a pre-check (`Test-WSMan` or an SSH connectivity test). Windows: `Get-NetTCPConnection -State Established`; Linux: `ss -tnH state established` parsed.
* Peers outside scope are aggregated into one "external" node; they are never contacted.
* Opt-in only (`-IncludeCommunication` plus a remoting credential); never part of a default scan.
* Report: toggleable layer of `Kind = 'Flow'` edges, aggregated per host pair and port.

### N5. HTML launcher

* Start with **PoC 7**: `HttpListener` on `http://127.0.0.1:<port>/` and `http://localhost:<port>/` without admin rights on Windows, Linux and macOS. If Windows refuses without a URL ACL, the documented fallback is a form in the static report that builds the correct `Start-MiraScan` command for copy and paste.
* `Start-MiraUI`: picks a random free port, generates a 32-byte token with `RandomNumberGenerator`, opens the browser on `http://127.0.0.1:<port>/#<token>`. The page sends the token in an `X-Mira-Token` header on every API call; the server also checks the `Host` header (DNS rebinding protection) and rejects requests with a foreign `Origin`.
* Credentials are asked in the console when the launcher starts and **never** accepted over HTTP.
* API: `GET /api/scans`, `GET /api/scans/{id}`, `GET /api/diff?reference=&difference=`, `POST /api/scan` (subnets and options only), `GET /api/jobs/{id}`. One scan at a time, run with `Start-ThreadJob` so the listener stays responsive.
* Shuts down on Ctrl+C or after `Launcher.IdleMinutes` (default 30) without requests.
* Tests: request handler logic as pure functions (request in, response out) with unit tests for token, host and origin checks; one integration test starting the listener on Linux.

### N6. Scheduled scans, notifications and metrics

* `Register-MiraScheduledScan` (`SupportsShouldProcess`): Windows Task Scheduler (`Register-ScheduledTask` running `pwsh -NoProfile -NonInteractive -File`), Linux/macOS: writes a cron line or a systemd user timer after confirmation. A scheduled scan with SNMPv2c needs the switch of §5.2 together with `-Confirm:$false`.
* Credentials from SecretManagement + SecretStore. Document the trade-off: unattended runs need a vault configured without interactive password, protected by the user's file permissions.
* `Send-MiraNotification`: `Invoke-RestMethod` POST to a webhook stored as a secret, with payload adapters for Teams (verify the current Workflows webhook format at implementation time, older connector webhooks are being retired) and Slack. Sent only for new unknown devices, with a cap per run.
* `Export-MiraMetric`: Prometheus textfile (`.prom`) written atomically into the collector directory of `node_exporter` or `windows_exporter`. Metrics: `mira_devices_total{type}`, `mira_devices_added`, `mira_devices_removed`, `mira_devices_unreachable`, `mira_scan_duration_seconds`, `mira_scan_success`, `mira_last_scan_timestamp_seconds`, each with `# HELP` and `# TYPE`. CI validates the format with `promtool check metrics` (test-only binary, pinned and hash-checked).

### N7. Remote terminal

* `Enter-MiraSession -Device <name|ip|id>`: resolves the device from the latest snapshot only (no free-form host), then picks the transport: WinRM with `Enter-PSSession -ComputerName` when `Test-WSMan` succeeds, SSH otherwise (`Enter-PSSession -HostName` for PowerShell hosts, the native `ssh` client for network devices). MIRA itself sends no commands.
* Launcher button: the server starts the user's own terminal (Windows Terminal `wt.exe` if present, else a new `pwsh` window; `$TERMINAL` or `x-terminal-emulator` on Linux; `open -a Terminal` on macOS) with the session command. Arguments are built from validated inventory values only (strict hostname/IP validation) to prevent command injection.

---

## 12. Risks and fallbacks

| Risk | Signal | Fallback |
|---|---|---|
| SharpSnmpLib fails to load on a platform or v3 does not work | PoC 1: did not occur. SharpSnmpLib 12.5.8 loads on Windows and Linux and walks v2c and v3 (`docs/poc/01-sharpsnmplib.md`) | Net-SNMP CLI (`snmpbulkwalk -On -Ox`) inside the `SnmpWalk` worker, returning the same varbind shape |
| SharpSnmpLib extends AES-192/256 keys only the Reeder way, so SHA-1 with AES-192 or AES-256 fails against Blumenthal agents (§5.6) | `SNMP_AUTH_FAILED` with `usmStatsDecryptionErrors`, PoC 1 | The device uses SHA-256 or longer, or AES-128. Later: a SharpSnmpLib release with Blumenthal support |
| vis-network too slow or blocked by CSP | PoC 4: did not occur. vis-network 10.1.5 runs under the §5.9 policy in Firefox 161 and Chrome 161 and draws 600 visible nodes in under 3 ms per frame. The layout was the slow part: hierarchical physics took 10 s for 500 nodes, and a hierarchical layout of every node of a topology the size of the `large` lab (5 600 nodes) took 38 s. With physics off and endpoints collapsed per subnet (§5.9), the first draw takes 7 ms for 500 nodes and 1.5 s for 5 600. Still slow at that size: opening a subnet of 50 endpoints took 2.9 s, because vis-network lays out every node again for the added edges and again for the added nodes (`docs/poc/04-report.md`) | Cytoscape.js |
| JSON too slow or large at scale | PoC 5: did not occur. At 5 000 devices a snapshot is 16.3 MB and saves in 0.8 s. One load takes 4.2 s, 2.3 s of it Test-Json, and two loads plus the diff take 8.5 s (`docs/poc/05-json-scale.md`). Remaining signal: P9.5 with the `large` snapshot | SQLite backend behind the storage contract (dev dependency decision needs approval) |
| snmpsim cannot serve many devices from one process | PoC 2: did not occur. One process served 66 devices with 46 MB and started them in 10.6 s, against 2.6 GB and 21.3 s for one process per device. It answers one request at a time, so 25 parallel walks take 0.42 s instead of 0.21 s, and a delayed answer blocks every device in the process (`docs/poc/02-snmpsim-lab.md`). The lab uses two processes, to separate the SNMP versions (§7.2) | One process per SNMP device |
| PSScriptAnalyzer crashes or hangs at random: rules that run in parallel share command metadata, which is not thread-safe (seen in 1.24.0 and 1.25.0) | `Analyze` fails with `NullReferenceException` or hangs, P0.2 | Temporary workaround in §8.1 (two passes, no `Export-ModuleMember` in analyzed scripts) until a release contains PSScriptAnalyzer pull requests 2206 and 2304 |
| Devices that expose LLDP only through the newer LLDP-V2-MIB (IEEE 802.1AB-2009, `1.3.111.2.802.1.1.13`) instead of the classic LLDP-MIB (`1.0.8802.1.1.2`) | Real-world use after the MVP | Add the V2 tables through a vendor profile. Column numbers come from the profile, but the V2 remote table has a different index (it adds a destination MAC address index), so the index decoder needs a V2 variant |
| LLDP data too hard to generate correctly | P4.2 | Record real `.snmprec` from a single lldpd/net-snmp VM and parametrize it |
| ICMP on Linux CI needs privileges | Not seen in the dev container (PoC 3, `docs/poc/03-icmp-sweep.md`). Without `CAP_NET_RAW`, .NET starts the system `ping` once per ping, and `ping` sends through its file capability or an unprivileged ICMP socket (`net.ipv4.ping_group_range`). `PingAsync` swept a lab /20 in 1.5 s with fast-failing dead hosts and in 24 s with dead hosts timing out. The remaining signal is the Linux integration job (P4) | If `ping` cannot send on the runner: give it the capability or widen `net.ipv4.ping_group_range`, or run the integration tests with the needed capability, and document it |
| `HttpListener` needs admin on Windows | PoC 7 | Command builder form in the static report |
| Scope creep before the MVP gate | Any NTH work before §10 | Stop, finish MVP first |

---

## Appendix A: OID reference

| Name | OID | Used for |
|---|---|---|
| sysDescr | 1.3.6.1.2.1.1.1.0 | Description, model regex |
| sysObjectID | 1.3.6.1.2.1.1.2.0 | Vendor profile selection |
| sysUpTime | 1.3.6.1.2.1.1.3.0 | Uptime, reboot detection |
| sysContact | 1.3.6.1.2.1.1.4.0 | Contact |
| sysName | 1.3.6.1.2.1.1.5.0 | Name |
| sysLocation | 1.3.6.1.2.1.1.6.0 | Location |
| sysServices | 1.3.6.1.2.1.1.7.0 | Layer 2/3 capability |
| ifTable | 1.3.6.1.2.1.2.2.1 | `.2` descr, `.3` type, `.6` physAddress, `.7` admin, `.8` oper |
| ifXTable | 1.3.6.1.2.1.31.1.1.1 | `.1` name, `.15` highSpeed, `.18` alias |
| ipForwarding | 1.3.6.1.2.1.4.1.0 | Router detection (1 = forwarding) |
| ipAddrTable | 1.3.6.1.2.1.4.20.1 | `.1` address, `.2` ifIndex, `.3` netmask |
| ipNetToMediaTable | 1.3.6.1.2.1.4.22.1 | `.2` physAddress, `.3` netAddress, `.4` type (legacy ARP, index ifIndex.addr) |
| ipNetToPhysicalTable | 1.3.6.1.2.1.4.35.1 | `.4` physAddress, `.6` type, `.7` state (ARP, index ifIndex.type.len.addr) |
| dot1dBaseBridgeAddress | 1.3.6.1.2.1.17.1.1.0 | Base MAC (identity) |
| dot1dBasePortIfIndex | 1.3.6.1.2.1.17.1.4.1.2 | N3 port mapping |
| dot1dTpFdbPort | 1.3.6.1.2.1.17.4.3.1.2 | N3 MAC table (fallback) |
| dot1qTpFdbPort | 1.3.6.1.2.1.17.7.1.2.2.1.2 | N3 MAC table (VLAN-aware) |
| entPhysicalClass | 1.3.6.1.2.1.47.1.1.1.1.5 | Find chassis (value 3) |
| entPhysicalSerialNum | 1.3.6.1.2.1.47.1.1.1.1.11 | Serial number |
| entPhysicalModelName | 1.3.6.1.2.1.47.1.1.1.1.13 | Model |
| lldpLocChassisIdSubtype | 1.0.8802.1.1.2.1.3.1.0 | Identity |
| lldpLocChassisId | 1.0.8802.1.1.2.1.3.2.0 | Identity |
| lldpLocSysName | 1.0.8802.1.1.2.1.3.3.0 | Name fallback |
| lldpLocSysCapEnabled | 1.0.8802.1.1.2.1.3.6.0 | Capabilities of the device itself |
| lldpLocPortTable | 1.0.8802.1.1.2.1.3.7.1 | `.2` portIdSubtype, `.3` portId, `.4` portDesc (local port resolution) |
| lldpRemTable | 1.0.8802.1.1.2.1.4.1.1 | `.4` chassisIdSubtype, `.5` chassisId, `.6` portIdSubtype, `.7` portId, `.8` portDesc, `.9` sysName, `.12` sysCapEnabled |
| lldpRemManAddrTable | 1.0.8802.1.1.2.1.4.2 | Management address of neighbors (informational, never auto-scanned) |

LLDP capability bits (`LldpSystemCapabilitiesMap`): 0 other, 1 repeater, 2 bridge, 3 wlanAccessPoint, 4 router, 5 telephone, 6 docsisCableDevice, 7 stationOnly. Bit 0 is the most significant bit of the first octet. Verify all OIDs against the MIB files during P3 and keep those that MIRA reads in `Data/vendors/generic.json`, not in code. The N3 OIDs come with N3, and `lldpRemManAddrTable` stays out, because nothing reads it. The LLDP OIDs above are the classic LLDP-MIB, which most devices still offer; devices may also or only offer LLDP-V2-MIB (see §12).

## Appendix B: Event codes (initial catalog)

| Area | Codes |
|---|---|
| Scan | `SCAN_STARTED`, `SCAN_COMPLETED`, `SCAN_CANCELLED`, `SCAN_FAILED`, `SCAN_LOCKED`, `STEP_STARTED`, `STEP_COMPLETED` |
| Config | `CONFIG_INVALID`, `CONFIG_UNKNOWN_KEY` |
| Scope | `SCOPE_TOO_LARGE`, `SCOPE_EXCLUDED`, `TARGET_OUT_OF_SCOPE` (Information) |
| ICMP | `ICMP_STARTED`, `ICMP_COMPLETED`, `ICMP_ERROR` |
| ARP | `ARP_STARTED`, `ARP_COMPLETED`, `ARP_READ_FAILED`, `ARP_UNSUPPORTED_PLATFORM` |
| SNMP | `SNMP_STARTED` (Information), `SNMP_COMPLETED` (Information), `SNMP_NO_CREDENTIAL`, `SNMP_NO_PRIVACY` (Warning), `SNMP_V2C_IN_USE` (Information), `SNMP_TIMEOUT` (Debug, case `NoAnswer` at Warning), `SNMP_UNREACHABLE` (Debug), `SNMP_SAME_DEVICE` (Debug), `SNMP_AUTH_FAILED` (Warning), `SNMP_WALK_PARTIAL` (Warning), `SNMP_DEVICE_BUDGET_EXCEEDED` (Warning), `SNMP_DATA_LIMIT_EXCEEDED` (Warning), `SNMP_DECODE_ERROR` (Warning), `SNMP_LIBRARY_MISSING` |
| Vendor | `VENDOR_PROFILE_INVALID` (Warning), `VENDOR_PROFILE_SELECTED` (Debug) |
| Identity | `IDENTITY_MERGED`, `IDENTITY_IP_CONFLICT`, `IDENTITY_CHASSIS_CONFLICT` (Warning) |
| Topology | `LLDP_NEIGHBOR_UNRESOLVED`, `TOPOLOGY_LEVELS_ASSIGNED`, `TOPOLOGY_FLAT` |
| Storage | `SNAPSHOT_SAVED`, `SNAPSHOT_INVALID`, `SNAPSHOT_NOT_FOUND` (Error), `SNAPSHOT_VERSION_UNSUPPORTED`, `SNAPSHOT_MIGRATED`, `SNAPSHOT_PRUNED`, `STORAGE_ROOT_EXPOSED` (Warning), `STORAGE_FOLDER_UNSAFE` (Error) |
| Diff | `DIFF_NO_REFERENCE` (Warning in `Compare-MiraScan`, Information in `Start-MiraScan`), `DIFF_SCOPE_MISMATCH` (Warning), `DIFF_AMBIGUOUS_MATCH` |
| Report | `REPORT_WRITTEN`, `REPORT_TEMPLATE_MISSING`, `CSV_WRITTEN` |
| Logging | `LOG_WRITE_FAILED`, `LOG_PRUNE_FAILED` |

The table lists the planned codes. A task adds a code to both files when it first uses it, so the files hold only codes in use (§5.10). Every code in use has a level in `Data/events.psd1` and a message plus remediation in `en-US/Mira.Strings.psd1`, with optional `Cases` for its variants and the parts its messages are built from (§5.10), for example:

```powershell
SNMP_TIMEOUT = @{
    Message     = 'No SNMP response from {0} within {1} ms after {2} attempts.'
    Remediation = 'Check that SNMP is enabled on the device, that UDP port {3} is reachable from this machine, and that the credential matches. Run the scan with -Verbose for details.'
}
```
