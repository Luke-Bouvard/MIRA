# MIRA

**MIRA: Mapping, Inventory, Reporting & Analysis** is a PowerShell 7.6 module for network discovery, inventory, hierarchical topology and change reporting. It runs without a server and writes a self-contained offline HTML report and CSV files.

MIRA is in early development. Nothing is usable yet.

## Requirements

* PowerShell 7.6 or later on Windows, Linux or macOS.

## Development

The implementation plan lives in [docs/plan/MIRA_implementation_plan.md](docs/plan/MIRA_implementation_plan.md). Progress is tracked in [PROGRESS.md](PROGRESS.md).

Run the build from the repository root. `Bootstrap` and `Fetch` are needed once per machine: they install the pinned Pester and PSScriptAnalyzer, and download SharpSnmpLib and vis-network, checked against the hashes in [build/dependencies.psd1](build/dependencies.psd1). Those downloads are the only network use of the build.

```powershell
./build/build.ps1 -Task Bootstrap, Fetch
./build/build.ps1 -Task Build, Analyze, UnitTest
Import-Module ./src/Mira      # needs Fetch first: the manifest loads lib/SharpSnmpLib.dll
```

`Build` writes the module to `out/Mira`. When you call the script with `pwsh -File`, a task list like `-Task A, B` reaches the script as one string, so use `pwsh -Command` to pass several tasks.

## License

MIT. See [LICENSE](LICENSE). The licenses of the shipped components are in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
