# PoC 5: JSON snapshots at scale

Task: P0.8. Date: 2026-12-12.

## Question

Is the JSON snapshot storage of §5.7 fast and small enough to write, read, schema-validate and diff snapshots of 1 000 and 5 000 devices? If not, §12 names a SQLite backend behind the storage contract as the fallback, which needs a dependency approval.

## Setup

* Ubuntu 24.04.3 LTS in the dev container on WSL2 (kernel 6.6.87.2), AMD Ryzen 9 9950X3D, 32 logical CPUs, 30 GB RAM. PowerShell 7.6.10 on .NET 10.0.15. Test-Json uses JsonSchema.Net 7.0.0, which ships with PowerShell.
* Snapshots and processes on overlayfs: the snapshots in a temporary folder, the processes started in the home folder. That is the file system of the default data root `~/.local/share/MIRA` (§5.7). The 9p mount of the workspace was not used.
* Scripts in `poc/05-json-scale/`:

  | File | Role |
  |---|---|
  | `JsonScalePoc.Common.ps1` | Network model, snapshot builder, the second scan with known changes, atomic write, type names, diff |
  | `snapshot.poc.schema.json` | Draft 2020-12 schema in the shape of §5.3 and §5.7. Strict: `additionalProperties: false`, every property required, patterns for ids, MACs, IPv4 addresses, OIDs and timestamps, `uniqueItems` on the sets, enums for roles, levels and status values. No `anyOf` or `oneOf`: nullable values are type arrays (`"type": ["string", "null"]`, plus `pattern` where needed), nullable enums list `null` |
  | `snapshot.poc.anyof.schema.json` | The same schema with `anyOf: [pattern, null]` for those values (see "Test-Json and anyOf") |
  | `Measure-JsonScale.ps1` | One step in one process: `Write` (two snapshots) or `Read` (read, validate and compare them) |
  | `Invoke-JsonScalePoc.ps1` | Runs every step in a fresh `pwsh` process, three times per size, and writes the medians to `results.json` |
  | `Measure-SchemaErrorRecord.ps1` | Counts the Test-Json error records for one invalid value per case, with both schemas. Times nothing |

  ```bash
  pwsh -NoProfile -File ./poc/05-json-scale/Invoke-JsonScalePoc.ps1    # results in out/poc05/results.json
  pwsh -NoProfile -File ./poc/05-json-scale/Measure-SchemaErrorRecord.ps1
  pwsh -NoProfile -Command './poc/05-json-scale/Measure-SchemaErrorRecord.ps1 -DeviceCount 5000'
  ```

* Snapshots. One device in ten is a switch, close to the `large` lab (§7.2: 500 switches and 5 000 hosts, one in eleven). So 5 000 devices hold the 500 switches of `large`. Switches have 52 ports with a MAC each (55 aliases), LLDP neighbors on both ends of each link, a 221-character `sysDescr`, and the core has a VLAN interface per subnet. Every 20th endpoint is an SNMP host (servers with three interfaces, printers with one). One in 20 of those carries `SNMP_TIMEOUT` and counts under "Other hosts" in the table. The other endpoints are hosts from ICMP or the router ARP table, a tenth of them ICMP only (no MAC, `ip:` id). Endpoints fill /24 subnets with 200 hosts each. Links: one LLDP link per switch pair and one subnet link per endpoint and per router subnet (§5.5).

  | | 1 000 devices | 5 000 devices |
  |---|---|---|
  | Switches (one core, one distribution switch per 25, access) | 100 | 500 |
  | SNMP hosts that answer | 42 | 213 |
  | Other hosts | 858 | 4 287 |
  | Interfaces | 5 310 | 26 548 |
  | Links | 1 004 | 5 022 |

* The second scan is the next day: every uptime one day higher, new round-trip times and interface status (noise the diff must ignore), and known changes. 1 % of the hosts are removed, 1 % added, and 1 % change IP but keep their MAC. 5 % of the SNMP hosts get new firmware (`Description`), and 5 % of the SNMP hosts and 2 % of the switches reboot. 1 % of the access switches move to another distribution switch. The generator counts the changes a correct diff must find.
* Step `Write` (one process): build both scans and sort devices and links by `Id` with `Sort-Object`. Serialize with `ConvertTo-Json -Depth 12` and write atomically as §5.7 says: temp file in the same folder, then `File.Move` with overwrite ("Temp file mode" covers the mode). The first snapshot pays JIT compilation, as a scan does. Also measured: the size without indentation, the gzip size (`GZipStream`, for information), and the lowest `-Depth` without a truncation warning.
* Step `Read` (a new process, as `Compare-MiraScan` in a new session): per file `File.ReadAllText`, `Test-Json -Json -SchemaFile`, `ConvertFrom-Json -DateKind String` and type names inserted on every device, interface and link. Then the diff, which follows §5.8: match by `Id`, else by most shared strong aliases, else by IP between devices without strong aliases. It compares the §5.8 keys, adds `Rebooted` for a lower uptime and compares links by key. The step also checks that `ConvertTo-Json` gives the file back byte for byte. It times Test-Json on a copy with an invalid `Role` in the last device and `ConvertFrom-Json` without `-DateKind`. It reads only the header and `Summary` of each file through `System.Text.Json.JsonDocument`, as `List` could.
* Each step ran three times per size. The repeats form the outer loop. The tables show the median of each value on its own, so a total is not always the sum of its parts. Memory is the process working set peak (`PeakWorkingSet64`, which counts garbage not yet collected), and the live managed heap after a full collection. Memory is in MiB (2^20 bytes), file sizes in MB (10^6 bytes).

## Results

### Write

| | 1 000 devices | 5 000 devices |
|---|---|---|
| Sort devices and links | 22 ms | 57 ms |
| `ConvertTo-Json -Depth 12` | 185 ms | 739 ms |
| Atomic write | 12 ms | 26 ms |
| **Save total** | **218 ms** | **821 ms** |
| Second snapshot, same process: serialize, write | 188 ms, 2 ms | 826 ms, 15 ms |
| **File size** | **3.3 MB** (3 263 253 bytes) | **16.3 MB** (16 319 585 bytes) |
| Without indentation (`-Compress`) | 2.1 MB, 135 ms | 10.3 MB, 251 ms |
| Gzip of the indented file | 0.12 MB, 14 ms | 0.58 MB, 43 ms |
| Depth warnings at `-Depth 12` | 0 | 0 |
| Peak working set (both scans built and written) | 287 MiB | 775 MiB |

* One device serialized alone: a switch 24.6 KB, an SNMP host 1.9 KB, any other host 0.8 KB. The 500 switches make up three quarters of the 5 000-device file.
* The deepest value sits five levels below the root (`Devices`, device, `LldpNeighbors`, entry, `SysCapEnabled`). `-Depth 5` is the lowest value without a warning, so 12 leaves room.
* Files are mode 600 after the move.

### Temp file mode

The table was measured with the steps §5.7 named before this PR: `File.WriteAllText` to the temp file, then `File.SetUnixFileMode` to 600, then the move. The security review found that `File.WriteAllText` creates the file with 0666 minus the umask. With the container's umask 0022 the temp file is 0644 while all 16 MB are written. In a folder that others can enter (a custom `MIRA_HOME`, §5.7), another user can open it in that window and keep reading through the handle after the chmod.

The script now creates the temp file through `FileStreamOptions` with `UnixCreateMode` set to 600 and `FileMode.CreateNew`, and deletes it when the write or the move fails. A one-off check script, not kept, showed that the file is 600 while still open and that a move onto a folder leaves no temp file. After the change, `Measure-JsonScale.ps1 -Step Write` ran three more times per size on its own, in fresh processes. The atomic write took 17 ms at 1 000 and 38 ms at 5 000 devices (median), against 12 and 26 ms in the table. Encoding the text to bytes first probably costs that difference. The save total was 203 ms against 202 to 234 ms in the three table runs, and 832 ms against 787 to 824 ms.

### Read and diff

`snapshot.poc.schema.json`, median of three runs. "First" is the first file in a fresh process, "second" the next file in the same process.

| | 1 000, first | 1 000, second | 5 000, first | 5 000, second |
|---|---|---|---|---|
| `File.ReadAllText` | 5 ms | 4 ms | 19 ms | 7 ms |
| `Test-Json -SchemaFile` | 494 ms | 593 ms | 2 347 ms | 2 040 ms |
| `ConvertFrom-Json -DateKind String` | 117 ms | 105 ms | 838 ms | 597 ms |
| Type names on devices, interfaces, links | 190 ms | 177 ms | 997 ms | 975 ms |
| **Load total** | **803 ms** | **868 ms** | **4 169 ms** | **3 608 ms** |

| | 1 000 devices | 5 000 devices |
|---|---|---|
| Diff (§5.8) | 313 ms | 739 ms |
| **Two loads plus diff (the `Compare-MiraScan` path)** | **1 983 ms** | **8 517 ms** |
| Found: added, removed, changed | 9, 9, 18 | 45, 45, 84 |
| Found: links added, removed | 10, 10 | 50, 50 |
| Matches the generator's counts | every run | every run |
| Header and `Summary` only (`JsonDocument`): first, second file | 26 ms, 13 ms | 35 ms, 18 ms |
| Test-Json on a file with one invalid device | 470 ms, fails | 2 380 ms, fails |
| Live heap: both snapshots and the diff loaded | 128 MiB | 598 MiB |
| Peak working set after the first load, second load, diff | 359, 436, 447 MiB | 1 155, 1 494, 1 494 MiB |

* All twelve read runs (both schemas) found exactly the expected changes, with no ambiguous match. The host that changed IP but kept its MAC came out as Changed, not as Removed plus Added. No uptime increase showed up as a change.
* Test-Json is the largest part of a load: 56 % at 5 000 devices. Type names come next, at 24 %. They are about 36 600 `PSObject.TypeNames.Insert` calls at 27 µs each.
* A loaded 5 000-device snapshot takes about 300 MiB of managed heap, about 19 times its file size. The PowerShell objects cost the memory, not the JSON text. The peak working set of the whole step (2 049 MiB at 5 000) also includes the PoC's own round-trip and invalid-file checks. So `Compare-MiraScan` would peak near the 1 494 MiB after the diff.
* `JsonDocument` parses the whole file but builds no PowerShell objects, so reading the header costs 1 % of a load. `Utf8JsonReader`, which could stop after `Summary`, is a ref struct and cannot be used from PowerShell.

### Round trip and dates

* `ConvertFrom-Json` turns ISO 8601 strings into `DateTime` by default. `ConvertTo-Json` then writes `2026-12-01T02:00:00Z` where the file held `2026-12-01T02:00:00.0000000Z`, so a snapshot that is read and saved again changes. With `-DateKind String` the timestamps stay strings, and `ConvertTo-Json` of the loaded snapshot gives the file back byte for byte, in every run at both sizes.
* No consistent cost either way. Over the four read configurations (two schemas, two sizes), parsing the second file took 192 to 586 ms without `-DateKind` and 105 to 845 ms with `-DateKind String`, and the order flips between them. The parse without it runs later in the process, with a fuller heap.
* `ConvertTo-Json` does not write the `PSTypeName`. The reader has to restore it.

### Test-Json and anyOf

The first schema draft wrote nullable values with a pattern (`PrimaryIp`, `SysObjectId`, `Interfaces[].MacAddress`) as `anyOf: [{ pattern }, { "type": "null" }]`. For a valid file Test-Json writes no error record. For a file with one bad value it writes a record for the real error, plus one for every `anyOf` branch that failed, even where the other branch passed:

| | Type arrays, 1 000 | `anyOf`, 1 000 | Type arrays, 5 000 | `anyOf`, 5 000 |
|---|---|---|---|---|
| Error records for one invalid `Role` | 1 | 7 311 | 1 | 36 549 |
| Test-Json on the invalid file | 470 ms | 619 ms | 2 380 ms | 3 039 ms |
| Test-Json on a valid file: first, second | 494, 593 ms | 487, 633 ms | 2 347, 2 040 ms | 2 519, 2 394 ms |

On a valid file, type arrays validate 7 % and 15 % faster at 5 000 devices and about as fast at 1 000. On the invalid file they are 22 % faster at 5 000 devices and 24 % at 1 000.

For an invalid `Role` the real error came first with both schemas. A bad pattern is different. `Measure-SchemaErrorRecord.ps1` makes one value invalid at a time:

| Invalid value | Type arrays: records, first record | `anyOf`: records, first record |
|---|---|---|
| `Role` of the last device | 1, `/Devices/199/Role` | 1 463, `/Devices/199/Role` |
| `PrimaryIp` of the last device | 1, `/Devices/199/PrimaryIp` | 1 463, `/Devices/0/PrimaryIp` |
| `MacAddress` of an interface of the last switch | 1, `/Devices/37/Interfaces/51/MacAddress` | 1 463, `/Devices/0/PrimaryIp` |

That is 200 devices. At 5 000 devices the counts are 1 and 36 549 for all three cases. With `anyOf` the first record for a bad pattern is `Value is "string" but should be "null" at '/Devices/0/PrimaryIp'`, a branch of a valid value on another device. With type arrays the only record is the real error, with a JSON pointer to the value, for example `The JSON is not valid with the schema: Value should match one of the values specified by the enum at '/Devices/4999/Role'`. That is what `SNAPSHOT_INVALID` needs (§5.7: the file path and the first schema error). The same holds for any `anyOf` or `oneOf` in the schema, because Test-Json reports every failed branch.

### One-item arrays

The first generator run wrote `"Sources": "Icmp"` instead of `["Icmp"]`. An `if` statement whose branch returns `@('Icmp')` hands a single string to the assignment. The strict schema rejected the file at once (`Value is "string" but should be "array" at '/Devices/0/Sources'`). The factories (P1.7) have to wrap computed array properties in `@()`. The schema check on read catches the mistake if they don't.

### Disk use over time

`Storage.SnapshotRetention` defaults to 0, keep all (§5.11). One scan a day for a year:

| Devices | Indented, as §5.7 writes it | Without indentation | Gzip |
|---|---|---|---|
| 1 000 | 1.2 GB | 0.75 GB | 0.04 GB |
| 5 000 | 6.0 GB | 3.7 GB | 0.21 GB |

## Decision

**JSON is confirmed, with no fallback.** The human decided (PROGRESS.md Decisions, 2026-12-12).

Saving a 5 000-device snapshot takes 0.8 s, a small part of a scan that size: the ICMP sweep of a /20 alone takes 24 s with timing-out dead hosts (PoC 3). Comparing two scans of 5 000 devices takes 8.5 s in a fresh session, 2.0 s at 1 000. The diff itself takes 0.7 s. The rest is Test-Json and building PowerShell objects. `List` does not need full loads: the header and summary of a 5 000-device file read in 35 ms. A file of 16.3 MB is not too large on its own. Disk use over many scans depends on retention.

A SQLite backend would skip Test-Json, about half of a load. Its rows would still have to become `Mira.Device` objects, which costs parse and type names, 1.8 s per 5 000-device snapshot here, plus the SQL reads. It would also add a native dependency per platform. The numbers do not justify that trade.

## Consequences

* Plan changes applied in this PR, as the human decided (PROGRESS.md Decisions, 2026-12-12):
  * §5.7 and P6.1: the snapshot schema uses no `anyOf` or `oneOf`. Nullable values are type arrays, nullable enums list `null`. Test-Json then writes one error record for one bad value, the real error with its JSON pointer, which `SNAPSHOT_INVALID` quotes.
  * §5.7 and P6.2: `Read` parses with `ConvertFrom-Json -DateKind String`, so timestamps stay strings and the round trip is lossless.
  * §5.7 and P6.2: `List` reads only the header and `Summary` of each file, without the schema check and without building device objects. The scan id comes from file names that pass an exact, case-sensitive check (§5.3: `\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\z`). A file that does not parse, lacks a header field, has one of the wrong type, or whose header `ScanId` differs from its name is skipped with a `SNAPSHOT_INVALID` warning. `Remove` checks the id and keeps the path under `scans/`, so retention never deletes outside it. The security review found that a header-only `List` without these checks would let a planted file steer `Remove`.
  * §5.7 and P1.5: the atomic write creates the temp file with mode 600 (`UnixCreateMode`) and deletes it when the write or move fails.
  * §5.7, §6, P1.1, P1.4 and P1.5: on Unix every folder MIRA creates gets mode 700 and every file 600, set at creation and never changed afterwards. That covers logs and `mira.lock` as well, which do not go through the atomic write.
  * P1.7: array properties stay arrays with one item or none.
  * P6.2: measure the type-name restore again with the real reader. Restoring them only on devices and links is an option if interfaces need no format view.
  * P10.2: `docs/configuration.md` states the disk use per scan, so users can choose `Storage.SnapshotRetention`: about 25 KB per switch, under 2 KB per host, 3.3 KB per device with one switch in ten. The default stays 0.
  * §12: the JSON row records the PoC 5 result.
* P9.5 adds its numbers for the `large` snapshot as a follow-up section to this record.
* Not measured: Windows and macOS, a network share as `MIRA_HOME`, module import time. The scripts need PowerShell 7.6 (`ConvertFrom-Json -DateKind` came in 7.5, §2.1 sets 7.6) and run on any OS. `Invoke-JsonScalePoc.ps1` measures Windows the same way.

## Follow-up: the real backend (P6.2, 2026-12-30)

The P6.2 row asks to measure the restore of the type names again. A one-off script, not kept, saved the first PoC snapshot of each size with `Save-MiraJsonSnapshot`, after adding what schema v1 has and the PoC snapshot lacks. It then listed and read it in a fresh process, three times per size. The table shows the median. Other work ran on the machine at the same time.

| | 1 000 devices | 5 000 devices |
|---|---|---|
| Save, first in the process (one run) | 260 ms | 1 182 ms |
| List, first in the process | 110 ms | 189 ms |
| Read: first, second time | 688, 759 ms | 4 041, 3 181 ms |
| Type names through `PSObject.TypeNames`, as in the PoC | 141 ms | 649 ms |
| Type names through `PSTypeNames`, as in `ConvertFrom-MiraSnapshot` | 4 ms | 11 ms |

`$object.PSTypeNames` is the same list as `$object.PSObject.TypeNames`, without building a `PSObject` member set for each object. So restoring the type names no longer costs a quarter of a load, and interfaces keep theirs. Test-Json is now most of a load.
