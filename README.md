# MIRA

**MIRA: Mapping, Inventory, Reporting & Analysis** is a PowerShell 7.6 module for network discovery, inventory, hierarchical topology and change reporting. It runs without a server and writes a self-contained offline HTML report and CSV files.

MIRA is in early development. Nothing is usable yet: the module imports, but it exports no commands.

## What MIRA will do

You give MIRA one or more subnets. It finds the devices in them, asks each device what it is over SNMP, and merges everything it learns into one record per device. It draws the topology from LLDP, stores each scan as a JSON snapshot and shows what changed since the previous scan. It needs no server, database, agent or installer: PowerShell 7.6 and one module folder.

A scan will run these steps, in order:

```text
Start-MiraScan -Subnet 10.0.0.0/24
 ├─ 0 Prepare    read the configuration, lock the data folder, start the scan log
 ├─ 1 Scope      turn subnets into target addresses, apply exclusions and the size limit
 ├─ 2 ICMP       parallel, throttled ping sweep
 ├─ 3 Local ARP  read the neighbor table of the machine running MIRA
 ├─ 4 SNMP       query live devices, then new in-scope addresses found in router ARP tables
 ├─ 5 Merge      one identity per device: LLDP chassis id, else MAC, else IP
 ├─ 6 Topology   links from LLDP, levels from the core devices outward
 ├─ 7 Persist    save the JSON snapshot with an atomic write
 ├─ 8 Diff       compare with the previous completed scan
 ├─ 9 Report     offline HTML report with an interactive map, and CSV files
 └─ 10 Finish    flush the log, release the lock, return a summary
```

MIRA only reads from devices. It sends no SNMP SET and no commands. SNMP v2c and v3 are supported.

The planned public commands are `Start-MiraScan`, `New-MiraSnmpCredential`, `Get-MiraScan`, `Get-MiraDevice`, `Compare-MiraScan`, `Export-MiraReport` and `Get-MiraLog`. The full design is in [the implementation plan](docs/plan/MIRA_implementation_plan.md), section 5.

## Status

Work runs in phases, and each phase ends with a gate. [PROGRESS.md](PROGRESS.md) shows the state of every task.

| Phase | What it builds | State |
|---|---|---|
| 0 | Repository, build script, CI and six proofs of concept | Done |
| 1 | Core infrastructure: data folder, configuration, texts and errors, logging, locking, retries, scope, credentials | In progress |
| 2 to 4 | ICMP and local ARP providers, SNMP provider, simulated lab and integration tests | Not started |
| 5 to 8 | Identity and merge, snapshots and diff, topology, HTML and CSV report | Not started |
| 9 to 10 | `Start-MiraScan` and the other commands, documentation, first release | Not started |

The proofs of concept settled the main technical choices before any feature code. They confirmed SharpSnmpLib for SNMP, vis-network for the topology map, JSON files for storage at 5 000 devices, `PingAsync` for the ping sweep and Pester 6 for tests. Their records are in [docs/poc/](docs/poc/) and their scripts in [poc/](poc/). The scripts are reference material and are not part of the module.

## How the module works today

Everything below is private to the module. No public command uses it yet.

**Loading.** In development, [src/Mira/Mira.psm1](src/Mira/Mira.psm1) loads every script under `Private/`, `Providers/`, `Storage/` and `Public/`, then calls `Initialize-MiraModule`. The `Build` task replaces that loader with one merged `Mira.psm1` in `out/Mira`. The manifest loads `lib/SharpSnmpLib.dll`, which `Fetch` puts in place.

**Events, texts and errors.** Every message MIRA shows belongs to an event code such as `CONFIG_INVALID`.

* [Data/events.psd1](src/Mira/Data/events.psd1) gives each code its level: Debug, Information, Warning or Error.
* [en-US/Mira.Strings.psd1](src/Mira/en-US/Mira.Strings.psd1) holds the message and the remediation for each code. A code with several causes has named cases, each with its own text.
* `Initialize-MiraModule` loads both files when the module is imported. It takes the strings for the current UI culture, and the English ones when that culture has none.
* `Get-MiraString` returns a text with its arguments filled in. `New-MiraErrorRecord` builds every error: the error id is the event code, and the user sees the message followed by the remediation.
* A unit test checks that the code, the catalog and the strings file use the same codes, and that no user-facing text is written inline in the code.

**Data folder.** Scans, reports, logs and the optional `mira.config.psd1` will live in one data folder:

* `$env:MIRA_HOME` when it is set. It must be a full path.
* Otherwise `MIRA` under the local application data folder: `~/.local/share/MIRA` on Linux, `~/Library/Application Support/MIRA` on macOS, `%LOCALAPPDATA%\MIRA` on Windows.

On Linux and macOS every folder MIRA creates gets mode 700 at creation, parent folders included. MIRA checks each new folder right after creating it. It fails with `STORAGE_FOLDER_UNSAFE` if another user or a symbolic link got there first. MIRA never changes a folder that already exists. It warns once with `STORAGE_ROOT_EXPOSED` when an existing `MIRA_HOME` is open to other users. On Windows the folders inherit the per-user permissions of their parent.

**Configuration.** The defaults are in [Data/defaults.psd1](src/Mira/Data/defaults.psd1): timeouts, retries, throttle limits, the scope size limit, retention and report formats. The user's settings come from `mira.config.psd1` in the data folder, or from a file given by path. MIRA reads both as PowerShell data files, so nothing in them runs. It checks the type and range of every user setting. All invalid values are reported together in one `CONFIG_INVALID` error, each named by its key path. An unknown key gives a warning and is ignored. The user's settings are then merged over the defaults key by key, so a file can set only `Snmp.TimeoutMs` and keep everything else.

## Requirements

* PowerShell 7.6 or later on Windows, Linux or macOS.

## Development

The implementation plan in [docs/plan/MIRA_implementation_plan.md](docs/plan/MIRA_implementation_plan.md) is the single source of truth for scope, design and quality targets. [CHANGELOG.md](CHANGELOG.md) lists what each merged task added.

### Build and test

Run the build from the repository root. `Bootstrap` and `Fetch` are needed once per machine: they install the pinned Pester and PSScriptAnalyzer, and download SharpSnmpLib and vis-network, checked against the hashes in [build/dependencies.psd1](build/dependencies.psd1). Those downloads are the only network use of the build.

```powershell
./build/build.ps1 -Task Bootstrap, Fetch
./build/build.ps1 -Task Build, Analyze, UnitTest
Import-Module ./src/Mira      # needs Fetch first: the manifest loads lib/SharpSnmpLib.dll
```

`Build` writes the module to `out/Mira`. When you call the script with `pwsh -File`, a task list like `-Task A, B` reaches the script as one string, so use `pwsh -Command` to pass several tasks.

* `Analyze` runs PSScriptAnalyzer with [build/PSScriptAnalyzerSettings.psd1](build/PSScriptAnalyzerSettings.psd1) over `src/`, `tests/`, `build/`, `lab/` and `poc/`.
* `UnitTest` runs Pester 6 and writes results and Cobertura coverage to `out/test-results`. It fails when line coverage of the core folders drops below 80 %, or when fewer tests run than [tests/expected-test-count.txt](tests/expected-test-count.txt) says.
* Unit tests send no network traffic. Integration tests will run against an SNMP lab simulated with snmpsim on the reserved range `198.18.0.0/15`, from Phase 4 on.

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs `Bootstrap, Fetch, Build, Analyze, UnitTest` on Ubuntu and Windows for every pull request and every push to `main`.

### Repository layout

| Path | Contents |
|---|---|
| `src/Mira/` | The module: manifest, loader, `Data/` (defaults, event catalog), `en-US/` (texts), `Private/<area>/`, and later `Providers/`, `Storage/` and `Public/` |
| `tests/` | `Unit/`, `Build/` (build script and CI), and later `Contract/`, `Integration/` and `Browser/`. `Helpers/` holds the shared test setup |
| `build/` | Build script, pinned dependencies, analyzer settings |
| `lab/` | Hashed Python requirements for the snmpsim lab, and later its topologies and scripts |
| `poc/`, `docs/poc/` | Proof of concept scripts and their records |
| `docs/plan/` | The implementation plan |

### How work is organised

The plan breaks the work into tasks, and each task gets its own branch `task/<id>-<slug>` and its own pull request. A task starts with a failing Pester test, keeps every check green, and updates `PROGRESS.md`, `CHANGELOG.md` and the comment-based help in the same pull request. A human reviews and merges every pull request, and records each design decision with its date in the Decisions table of `PROGRESS.md`.

Most tasks are written by Claude Code under a harness of instructions, hooks, skills and review agents, inside a dev container with a firewall. [CLAUDE.md](CLAUDE.md) holds the rules it follows, and [docs/harness.md](docs/harness.md) explains the setup for the human.

## License

MIT. See [LICENSE](LICENSE). The licenses of the shipped components are in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
