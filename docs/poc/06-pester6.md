# PoC 6: Pester 6 coverage, mocks with parallel code and Run.Parallel

Task: P0.9. Date: 2026-12-12.

## Question

Does Pester 6 do what §7.3 and §7.5 expect of it? Four parts:

* Code coverage of the source module in Cobertura format on Linux and Windows, and how the 80 % gate of §7.5 fits into `UnitTest`.
* Which Pester mocks reach code that runs in `ForEach-Object -Parallel` and `Start-ThreadJob`, and whether `Invoke-MiraWorker` works as the mock boundary (§5.6).
* Whether Pester's experimental `Run.Parallel` is reliable. §7.3 forbids it because it "can drop test files from the results".
* What coverage costs on the repository's own test suite.

Pester has no fallback in §2.2. The PoC confirms it, or reports what MIRA must work around.

## Setup

* Linux: Ubuntu 24.04.3 LTS in the dev container on WSL2, 32 logical CPUs. PowerShell 7.6.10 on .NET 10.0.15. Pester 6.2.0 and PSScriptAnalyzer 1.25.0 as pinned in `build/dependencies.psd1`. `Start-ThreadJob` from the in-box Microsoft.PowerShell.ThreadJob 2.2.0.
* Windows: the CI unit job of this PR on `windows-latest` ("Windows" below).
* Scripts in `poc/06-pester6/`:

  | File | Role |
  |---|---|
  | `PocModule/` | A module shaped like Mira. The dev loader dot-sources `Private`, `Providers` and `Public`. A parser `ConvertFrom-PocVarbind` in `Private/Snmp`, a provider `Invoke-PocProvider` in `Providers`, `Invoke-PocWorker` shaped like `Invoke-MiraWorker`, and the worker `PocWalk` in `Private/Workers`. The worker sends no traffic: it builds varbinds from its item. It also calls a module function and `Get-Date`, to show which mocks reach it |
  | `Invoke-PocWorker` modes | `Parallel`: `ForEach-Object -Parallel` with the worker rebuilt from its text, as §5.6 does. `ThreadJob`: one `Start-ThreadJob` per item, rebuilt from text the same way. `Loop`: the stored script block in the caller's runspace |
  | `tests/Mocks.Tests.ps1` | Ten observations about mocks, each written as a test |
  | `tests/Coverage.Tests.ps1` | Tests that drive the module, tagged `Mocked` (boundary mocked), `Loop`, `Parallel` and `ThreadJob` |
  | `tests/ThreadJobHang.Tests.ps1` | The thread job that hangs. Only `Invoke-Pester6Poc.ps1` runs it, alone in a child process |
  | `Measure-PesterRun.ps1` | One Pester run in a fresh process. Writes the counts, the duration and the Cobertura line counts per file as JSON |
  | `Invoke-Pester6Poc.ps1` | Steps `Coverage`, `Hang`, `Parallel` and `Suite`, each run in fresh processes. Results in `out/poc06/results.json` |

  ```bash
  pwsh -NoProfile -Command './build/build.ps1 -Task Bootstrap, Fetch, Build'
  pwsh -NoProfile -File ./poc/06-pester6/Invoke-Pester6Poc.ps1
  ```

* Coverage runs use `CodeCoverage.Path` = `PocModule`, Cobertura output and `ReportRoot` = the repository root. The Profiler tracer is Pester 6's default (`UseBreakpoints = $false`).
* `Parallel` step: a generated suite of 45 files. 40 files pass, with five tests each and short random pauses. One file has a failing top-level `BeforeAll` (three tests), one has a failing test, and one throws during discovery. Two files set `$env:MIRA_HOME` to their own `TestDrive:` folder, as §7.3 asks, and check it five times with 100 ms pauses. Three sequential runs give the baseline. Then 10 runs with `Run.Parallel` and `ParallelThrottleLimit` 0 (one file per processor, so 32 here) and 10 with 4, the processor count of a GitHub runner. Each parallel run is compared with the baseline, file by file.
* `Suite` step: the repository's `tests/Unit`, `tests/Contract` and `tests/Build` (91 tests), without coverage, with the tracer and with breakpoints on `src/Mira`. Five runs per mode, interleaved, then five runs with `Run.Parallel`. Medians are reported.

## Results

### Mocks and parallel code

| Observation | Result |
|---|---|
| Mocks of a module function and of `Get-Date` (`-ModuleName`) reach the worker in `Loop` mode | Yes, for 4 of 4 items. `Should -Invoke` counts 4 calls |
| The same mocks reach the worker in `ForEach-Object -Parallel` | No. The module function does not exist there (`CommandNotFoundException`), `Get-Date` is the real one, and `Should -Invoke` counts 0 calls |
| The same mocks reach the worker in `Start-ThreadJob`, rebuilt from text | No, as with `-Parallel` |
| A mock in the test script's own scope reaches `ForEach-Object -Parallel` in the test | No |
| `ForEach-Object -Parallel` with a script block in a `$using:` variable | Refused: "A ForEach-Object -Parallel using variable cannot be a script block" |
| `Start-ThreadJob` with a script block in a `$using:` variable | Accepted without a warning. The block runs on the job's thread and runspace, but with the caller's session state |
| That thread job, when the block calls a mocked command | **Hangs for good.** `Wait-Job -Timeout 5` returns with the job still `Running`, and `Stop-Job` blocks. Run alone in a child process, the Pester run ends (1 test passed), but the job stays `Running` and the pwsh process does not exit: it was killed after 30 s |
| The same thread job without a mock | Finishes at once |
| `Invoke-PocWorker` mocked | The provider runs on fixture data without runspaces. `Should -Invoke` with `-ParameterFilter` on the addresses in `$InputObject` works |
| Only a filtered mock, and a call that matches no filter | Fails: "No mock for command 'Invoke-PocWorker' matched the call: none of the parameter filters matched, and there is no default mock to fall back to." A default mock next to it fixes that (§7.3) |

The hang probably comes from the mock: the job's thread waits for the test runspace, and the test runspace waits for the job. No PowerShell or Pester documentation was checked for it, only the behaviour.

PSScriptAnalyzer 1.25.0 flags `param()` variables in a `Start-ThreadJob` script block with `PSUseUsingScopeModifierInNewRunspaces`. `$using:` passes the same values without a finding, as §5.6 already does for `-Parallel`.

### Coverage

Lines covered of lines counted, per file. "Mocked" runs the parser and provider tests with `Invoke-PocWorker` mocked. The next three run the provider for real in each mode. "All" runs every test of both test files, each of which imports the module again with `-Force`.

| File | Mocked | Loop | Parallel | ThreadJob | All |
|---|---|---|---|---|---|
| `PocModule.psm1` (loader) | 8 / 8 | 8 / 8 | 8 / 8 | 8 / 8 | 8 / 8 |
| `Private/Core/Get-PocMarker.ps1` | 0 / 1 | 1 / 1 | 0 / 1 | 0 / 1 | 1 / 1 |
| `Private/Core/Invoke-PocWorker.ps1` | 0 / 14 | 6 / 14 | 5 / 14 | 7 / 14 | 10 / 14 |
| `Private/Snmp/ConvertFrom-PocVarbind.ps1` | 15 / 15 | 13 / 15 | 13 / 15 | 13 / 15 | 15 / 15 |
| `Private/Workers/PocWalk.ps1` | 2 / 13 | 12 / 13 | 2 / 13 | 2 / 13 | 12 / 13 |
| `Providers/Poc.ps1` | 5 / 5 | 4 / 5 | 4 / 5 | 4 / 5 | 5 / 5 |
| `Public/Invoke-PocScan.ps1` | 1 / 1 | 1 / 1 | 1 / 1 | 1 / 1 | 1 / 1 |
| **Total** | **31 / 57** | **45 / 57** | **33 / 57** | **35 / 57** | **52 / 57** |

* The Profiler tracer maps hits to the dot-sourced files of a module imported through its manifest. It keeps mapping when two test files import the module again with `-Force`.
* Code that runs in `ForEach-Object -Parallel` or `Start-ThreadJob` runspaces is never counted. The worker gets 2 of 13 lines in both modes: the two lines that store it at import. In `Loop` mode it gets 12. The lines inside the `-Parallel` and `Start-ThreadJob` blocks of `Invoke-PocWorker` are missed as well.
* With the boundary mocked, as unit tests do, the worker file adds 11 missed lines. Next to the 15 lines of the parser, a worker in the same folder would pull that folder from 100 % to 60.7 % (17 of 28 lines).
* "All" gives 52 of 57 lines with the tracer, with breakpoints and with `Run.Parallel` (which switches to breakpoints and merges the results of its runspaces). The covered lines are the same in all three.
* A coverage path with no script gives a `coverage.xml` of 3 bytes, only a UTF-8 byte order mark, and the run passes. A path that does not exist gives the same file, a non-terminating "Could not resolve coverage path" error, and the run passes too. Pester's own `CoveragePercentTarget` only sets the colour of its summary line. It never fails a run.
* Cobertura file names are relative to `ReportRoot`, with forward slashes. Each folder is its own package, without its subfolders. The report names a local DTD file (`coverage-loose.dtd`), so a reader must not resolve it.

### Coverage cost on the repository suite

91 tests, median of five runs each, coverage of `src/Mira` (7 lines, all in `Mira.psm1`).

| Mode | Median |
|---|---|
| No coverage | 8.0 s |
| Profiler tracer | 8.7 s |
| Breakpoints | 8.4 s |

With the tracer, 6 of the 7 lines are covered: `tests/Unit/Mira.Tests.ps1` imports the source module. The cost grows with the code the tests run, not with the size of `src/Mira`, so it will grow with the module. Breakpoints cost about the same here, because `src/Mira` holds so few commands.

### Run.Parallel

| | Throttle 0 (32 files at once) | Throttle 4 |
|---|---|---|
| Runs | 10 | 10 |
| Runs with a file missing from the results | 0 | 0 |
| Runs with any other difference outside the two `MIRA_HOME` files | 0 | 0 |
| Runs where a `MIRA_HOME` file failed | 10 | 10 (both files in 2) |
| Median duration (sequential: 6.9 s) | 2.7 s | 3.4 s |

Every parallel run reported the failed setup, the failed test and the file that fails discovery exactly as the sequential runs did (2 failed containers, 4 failed tests). The failing `MIRA_HOME` checks saw the other file's folder.

The repository suite passed all five `Run.Parallel` runs with 91 tests, in a median of 4.3 s against 8.0 s sequential. Its files do not depend on `MIRA_HOME` yet.

### Windows (CI)

From the unit job of CI run 48980460463 (this PR), image `windows-2025-vs2026`, PowerShell 7.6.10, next to the Ubuntu job (image `ubuntu-26.04`, PowerShell 7.6.10):

| Check | Ubuntu (CI) | Windows (CI) |
|---|---|---|
| `UnitTest` with coverage | 92 tests passed | 92 tests passed |
| Line coverage of `src/Mira` | 6 of 7 lines (85.7 %) | 6 of 7 lines (85.7 %) |
| Core folders | No script yet, the gate passes | No script yet, the gate passes |
| `coverage.xml` in the uploaded artifact | Yes (`unit-results-ubuntu-latest`, 2 files) | Yes (`unit-results-windows-latest`, 2 files) |

The tracer maps hits to the source files on Windows as on Linux: the same 6 lines of the dev loader count as covered. The log does not show the `filename` attributes in the Windows report, and the harness does not allow downloading the artifact. The human opened `unit-results-windows-latest` of run 48980649282 (the next CI run of this PR) on 2026-12-12: the report names the package `src/Mira` and the file `src/Mira/Mira.psm1`, with forward slashes, as on Linux. Pester 6.2.0 builds these names with `Substring(ReportRoot.Length).Replace('\', '/')`. So the gate matches the core folders the same way on Windows.

## Decision

Confirmed: **Pester 6.2.0 with Profiler tracer coverage in Cobertura format.** Coverage maps to the source files on Linux and Windows, and `UnitTest` now gates it as §7.5 asks.

`Invoke-MiraWorker` stays the mock boundary. No Pester mock reaches code in `ForEach-Object -Parallel` or `Start-ThreadJob` runspaces, and the tracer does not count that code either. A mock on the boundary works with parameter filters. The one way a mock did reach another thread, a script block handed to `Start-ThreadJob`, hung the process.

`Run.Parallel` stays forbidden, for another reason than §7.3 gave. It dropped no test file in 25 runs. But it runs every file in a runspace of the same process, so files share `$env:MIRA_HOME`: a file that sets it as §7.3 asks failed in 20 of 20 parallel runs.

## Consequences

The human decided the open points on 2026-12-12 (`PROGRESS.md`, Decisions):

* `UnitTest` measures line coverage of the whole `src/Mira` with the tracer and writes `out/test-results/coverage.xml`, which CI already uploads. It sums the line hits of the files under `Private/Scope`, `Private/Identity`, `Private/Diff`, `Private/Topology`, `Private/Snmp` and `Providers` from that file and fails below 80 %. It prints the whole-module figure for information. While those folders hold no script, the gate passes and says so. It fails when they hold scripts but the report has no lines for them, which is what an empty or wrong coverage path looks like. It deletes an old report before each run, and fails when the report is missing or unreadable.
* Worker script blocks live in `Private/Workers/<Name>.ps1`, one file each, outside the gate (P2.1, P2.2, P3.1). Integration tests cover them.
* `tests/Unit/Mira.Tests.ps1` is the first test that imports `src/Mira`, so the coverage file holds real hits on both operating systems.
* Plan updated in this PR: §3 (`Private/Workers`), §5.6 (worker files, tracer, `Start-ThreadJob`), §7.3 (no script blocks handed to other runspaces in tests, the measured reason against `Run.Parallel`), §7.5 (coverage path, gate, empty folders) and §8.1 (`UnitTest`).
* For P2.1: in `Parallel = $false` mode `Invoke-MiraWorker` runs workers in the caller's runspace, where mocks and the tracer reach them. That helps debugging, but unit tests still mock the boundary, so they send no traffic.
