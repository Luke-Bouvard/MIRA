# MIRA

**MIRA: Mapping, Inventory, Reporting & Analysis** is a PowerShell 7.6 module for network discovery, inventory, hierarchical topology and change reporting. It runs without a server and writes a self-contained offline HTML report and CSV files.

MIRA is in early development and cannot scan yet. The public commands so far are `New-MiraSnmpCredential`, which creates the SNMP credential for a later scan, and `Get-MiraScan`, `Get-MiraDevice` and `Compare-MiraScan`, which read stored scans.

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
 ├─ 8 Diff       compare with the previous completed scan of the same subnets and exclusions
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
| 1 | Core infrastructure: data folder, configuration, texts and errors, logging, locking, retries, scope, credentials | Done |
| 2 to 4 | ICMP and local ARP providers, SNMP provider, simulated lab and integration tests | Done |
| 5 | Identity and merge: the results of all providers for one device become one device | Done |
| 6 | Snapshots and diff: the scan history and what changed between two scans | Done |
| 7 to 8 | Topology, HTML and CSV report | Not started |
| 9 to 10 | `Start-MiraScan` and the other commands, documentation, first release | Not started |

The proofs of concept settled the main technical choices before any feature code. They confirmed SharpSnmpLib for SNMP, vis-network for the topology map, JSON files for storage at 5 000 devices, `PingAsync` for the ping sweep and Pester 6 for tests. Their records are in [docs/poc/](docs/poc/) and their scripts in [poc/](poc/). The scripts are reference material and are not part of the module.

## How the module works today

The core infrastructure, the providers for ICMP, local ARP and SNMP, the merge of their results, and the storage and comparison of scans exist so far. Most of it is private, for the commands that come later. `Get-MiraScan`, `Get-MiraDevice` and `Compare-MiraScan` read stored scans, but `Start-MiraScan`, which makes them, does not exist yet.

* **Loading.** [Mira.psm1](src/Mira/Mira.psm1) loads every script of the module, then `Initialize-MiraModule` loads the event catalog and the texts. `Build` merges everything into one file in `out/Mira`.
* **Messages and errors.** Every message belongs to an event code such as `CONFIG_INVALID`. [events.psd1](src/Mira/Data/events.psd1) sets the level of each code, and [Mira.Strings.psd1](src/Mira/en-US/Mira.Strings.psd1) its message and remediation. Every error MIRA raises is built from these, so the user sees what went wrong and what to do about it.
* **Data folder.** Scans, reports and logs will go to `$env:MIRA_HOME`, or else to `MIRA` under the user's local application data folder. On Linux and macOS, every folder MIRA creates is private to the user (mode 700). MIRA warns when an existing `MIRA_HOME` is open to other users.
* **Configuration.** [defaults.psd1](src/Mira/Data/defaults.psd1) holds the defaults. Settings in an optional `mira.config.psd1` are checked and merged over them key by key, so a file can change one value and keep the rest. MIRA reads the file as data and runs nothing in it. All invalid values are reported together in one error.
* **SNMP credentials.** [New-MiraSnmpCredential](src/Mira/Public/New-MiraSnmpCredential.ps1) creates a credential for SNMPv3 or SNMPv2c. It keeps the secrets as `SecureString` values and refuses weak protocols such as MD5 and DES. `Get-Help New-MiraSnmpCredential` explains which protocols to choose.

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
* Unit tests send no network traffic. `IntegrationTest` runs the module against a network simulated with snmpsim on the reserved range `198.18.0.0/15`, and also checks its number of tests. CI runs it on Ubuntu.

To start the simulated lab on Linux, with Python 3.12 and `sudo`, and run the integration tests in it:

```powershell
python3 -m venv .venv
.venv/bin/pip install --require-hashes -r lab/requirements.txt
./lab/Start-MiraLab.ps1 -Topology small      # ready after about 10 seconds
./build/build.ps1 -Task IntegrationTest
./lab/Stop-MiraLab.ps1
```

The lab exists only on this machine: a dummy interface `mira-lab0`, a route that blocks every other address in the lab range, and two snmpsim processes. `sudo` is used only for the interface and the route. The scripts cannot ask for a password: run `sudo -v` first when your `sudo` needs one.

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs `Bootstrap, Fetch, Build, Analyze, UnitTest` on Ubuntu and Windows for every pull request and every push to `main`.

### Repository layout

| Path | Contents |
|---|---|
| `src/Mira/` | The module: manifest, loader, `Data/` (defaults, event catalog), `en-US/` (texts), `Private/<area>/`, `Public/` (one file per command), `Providers/` (one file per provider) and `Storage/` (one file per storage backend) |
| `tests/` | `Unit/`, `Contract/`, `Build/` (build script and CI), `Lab/` (lab files and scripts), `Integration/`, and later `Browser/`. `Helpers/` holds the shared test setup |
| `build/` | Build script, pinned dependencies, analyzer settings |
| `lab/` | The simulated networks for the snmpsim lab in `topologies/`, their JSON schema in `schema/`, hashed Python requirements, and the scripts that generate the lab data and start and stop the lab |
| `poc/`, `docs/poc/` | Proof of concept scripts and their records |
| `docs/plan/` | The implementation plan |

### How work is organised

The plan breaks the work into tasks, and each task gets its own branch `task/<id>-<slug>` and its own pull request. A task starts with a failing Pester test, keeps every check green, and updates `PROGRESS.md`, `CHANGELOG.md` and the comment-based help in the same pull request. A human reviews and merges every pull request, and records each design decision with its date in the Decisions table of `PROGRESS.md`.

Most tasks are written by Claude Code under a harness of instructions, hooks, skills and review agents, inside a dev container with a firewall. [CLAUDE.md](CLAUDE.md) holds the rules it follows, and [docs/harness.md](docs/harness.md) explains the setup for the human.

## License

MIT. See [LICENSE](LICENSE). The licenses of the shipped components are in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
