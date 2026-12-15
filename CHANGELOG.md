# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

* Repository skeleton, module manifest and development loader for the `Mira` module. The module imports without exports.
* `build/build.ps1` with the tasks `Bootstrap`, `Fetch`, `Build`, `Analyze` and `UnitTest`. `Fetch` fails with a message naming both hashes when a download does not match `build/dependencies.psd1`. `Analyze` runs `PSUseCorrectCasing` in its own pass before the other rules, to avoid a race in PSScriptAnalyzer that fails Analyze at random.
* Pinned dependencies: SharpSnmpLib 12.5.8 and vis-network 10.1.5 with verified SHA-256 hashes, and the development modules Pester 6.2.0 and PSScriptAnalyzer 1.25.0 at exact versions.
* `Build` fails when a fetched file no longer matches the hash-checked package in `.cache/`, or when its folder holds a file that `build/dependencies.psd1` does not name. `Fetch` and `Build` reject a `TargetPath` outside `src/Mira/`, a package name with path characters and a URL without a file name.
* `THIRD-PARTY-NOTICES.md` with the license texts of SharpSnmpLib and vis-network. The built module carries it and `LICENSE`.
* The manifest loads `lib/SharpSnmpLib.dll` through `RequiredAssemblies`. Run `Fetch` before importing the module from `src/`.
* CI workflow `.github/workflows/ci.yml`: on pushes to `main` and on pull requests, the unit job runs `Bootstrap`, `Fetch`, `Build`, `Analyze` and `UnitTest` on Ubuntu and Windows, and uploads `out/test-results`. It has read-only repository access, and its actions are pinned by commit SHA.
* `lab/requirements.txt` pins the SNMP lab simulator snmpsim 1.3.0 and every package it needs, including the undeclared `cryptography`, with SHA-256 hashes of their wheels. No sdist is hashed, so pip never builds from source with unchecked build requirements. Install it with `.venv/bin/pip install --require-hashes -r lab/requirements.txt`.
* PoC 2 record `docs/poc/02-snmpsim-lab.md` and its scripts in `poc/02-snmpsim-lab/`: the lab runs one snmpsim process with one endpoint per device.
* PoC 1 record `docs/poc/01-sharpsnmplib.md` and its scripts in `poc/01-sharpsnmplib/`: SharpSnmpLib 12.5.8 stays the SNMP library. SNMPv2c and SNMPv3 walks work, and its types work inside `ForEach-Object -Parallel`. A build test checks the parallel use on Windows and Linux.
* PoC 3 record `docs/poc/03-icmp-sweep.md` and its scripts in `poc/03-icmp-sweep/`: the ICMP sweep (P2.2) will default to `PingAsync` as a sliding window with up to 128 pings in flight. On Linux without `CAP_NET_RAW`, .NET starts the system `ping` for every ping, and that is fast enough.
* PoC 4 record `docs/poc/04-report.md` and its scripts in `poc/04-report/`: vis-network 10.1.5 stays the topology library. It runs under the report's strict Content Security Policy in Firefox and Chrome. The report (P8.2) will draw the hierarchical layout without physics and start with every subnet collapsed. A subnet list or a double-click on a subnet opens and closes it. Report scripts are converted to LF before they are hashed, because browsers hash them with LF.
* PoC 5 record `docs/poc/05-json-scale.md` and its scripts in `poc/05-json-scale/`: snapshots stay JSON files. At 5 000 devices a snapshot is 16.3 MB and saves in 0.8 s, and comparing two scans takes 8.5 s. The snapshot schema (P6.1) will use no `anyOf` or `oneOf`, so an invalid file reports one schema error that points at the bad value. The JSON backend (P6.2) will keep timestamps as strings on read. It will list scans from each file's header and summary only, and skip files that do not parse or whose header scan id does not match a valid file name. On Linux and macOS every file MIRA creates will start with mode 600 and every folder with 700, including logs and the lock file (P1.1, P1.4, P1.5).
* `UnitTest` writes the line coverage of `src/Mira` to `out/test-results/coverage.xml` (Cobertura), which CI uploads with the test results on Ubuntu and Windows. It fails when line coverage of the core folders (`Private/Scope`, `Private/Identity`, `Private/Diff`, `Private/Topology`, `Private/Snmp` and `Providers`) is below 80 %, when those folders hold scripts but the report has no lines for them, or when the report is missing or unreadable. It prints the figures for the core folders and for the whole module.
* PoC 6 record `docs/poc/06-pester6.md` and its scripts in `poc/06-pester6/`: Pester 6.2.0 stays the test framework, with coverage from its Profiler tracer. The tracer does not count code that runs in `ForEach-Object -Parallel` or `Start-ThreadJob` runspaces, so worker script blocks will live in `Private/Workers`, outside the coverage gate (P2.1). Tests never hand a script block to another runspace: a thread job that called a mocked command that way never finished, and the pwsh process did not exit. Pester's experimental `Run.Parallel` stays unused, because test files running in parallel overwrite each other's `$env:MIRA_HOME`.
* The data root: `$env:MIRA_HOME` when set and not empty, otherwise `MIRA` under the local application data folder (`~/.local/share/MIRA` on Linux, `~/Library/Application Support/MIRA` on macOS, `%LOCALAPPDATA%\MIRA` on Windows). `MIRA_HOME` must be a full path: a relative path fails with `CONFIG_INVALID`, because the data root would move with the current folder.
* On Linux and macOS every folder MIRA creates gets mode 700 when it is created, missing parent folders included. Right after creating a folder MIRA checks that it is a real folder of the current user with no access for others, and fails with `STORAGE_FOLDER_UNSAFE` if another user or a symbolic link got there first. MIRA never changes a folder that already exists. It warns once when an existing `MIRA_HOME` folder is not private: other users can read or write it, another user owns it, or a symbolic link on the way to it belongs to another user. Messages name the owner with the user id, so an owner without a user name still shows.
* Configuration, read inside the module for now: no public command uses it until `Start-MiraScan` and its `-ConfigPath` arrive. The defaults live in `Data/defaults.psd1`. Settings in `mira.config.psd1` in the data root, or in another file given by path, are merged over them key by key, so a file can set only `Snmp.TimeoutMs` and keep every other default. A list replaces the default list. The file may hold only constant values: MIRA reads it as a PowerShell data file and runs nothing in it. Types and ranges are checked, and every invalid value is named by its key path in one `CONFIG_INVALID` error, for example `Snmp.TimeoutMs must be between 100 and 60000, got 0`. An unknown key gives a warning with its key path and is ignored.

### Changed

* `Analyze` accepts aligned `=` signs in multi-line hashtables (`IgnoreAssignmentOperatorInsideHashTable` in `PSUseConsistentWhitespace`). Operator spacing is still checked everywhere else.
* `Analyze` also checks the proof of concept scripts in `poc/`, with the same rules as module and test code.

### Fixed

* The PoC 2 record counted 50 varbinds for the core1 walk. It is 40: the other 10 Net-SNMP output lines are end-of-MIB markers.
