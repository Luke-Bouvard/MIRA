# PoC 2: snmpsim lab

Task: P0.5. Date: 2026-12-06.

## Question

Can one `snmpsim-command-responder` serve all lab devices, each on its own IP address, with one `--agent-udpv4-endpoint` per device and data selected by transport? Or does the lab need the fallback from §2.2 and §7.2: one responder process per SNMP device? The PoC also checks the lab network (dummy interface, blackhole route), hand-written `.snmprec` data with LLDP, an SNMPv3 authPriv device and delay variation.

## Setup

* Ubuntu 24.04.3 LTS (glibc 2.39) in the dev container, 32 CPUs, 30 GB RAM. PowerShell 7.6.10, Python 3.12.3, Net-SNMP 5.9.4.pre2 as `snmpget --version` reports it (Ubuntu package 5.9.4+dfsg-1.1ubuntu3.3), used through `snmpget` and `snmpbulkwalk`.
* `lab/requirements.txt`: snmpsim 1.3.0, pysnmp 7.1.35, pyasn1 0.6.5, cryptography 50.0.2, cffi 2.1.1, pycparser 3.12, all with SHA-256 hashes from pypi.org. `pip install --require-hashes` verified them.
* Network: `mira-lab0` dummy interface, `blackhole 198.18.0.0/15`, one `/32` per device. Port 1161.
* Devices in `poc/02-snmpsim-lab/devices/`, written by hand:

  | Device | Address | Content |
  |---|---|---|
  | core1 | 198.18.1.11 | System group, ifTable, ifXTable, ipAddrTable, bridge address, LLDP local data and two LLDP neighbors (dist1, dist2) with management addresses |
  | dist1, dist2 | 198.18.1.12, .13 | The same tables, one LLDP neighbor (core1) |
  | printer1 | 198.18.1.14 | Three records delayed by 500 ms, one record whose answer is dropped |
  | server1 | 198.18.1.15 | SNMPv3 only: user with SHA authentication and AES privacy |
  | printer2 | 198.18.1.16 | Accepts only the community `private` |

  The scale runs add 20 or 60 copies of dist1 on `198.18.2.0/24`.
* `poc/02-snmpsim-lab/Invoke-SnmpsimPoc.ps1` sets up the network, writes the data layout for each mode, starts the responders, measures, stops them and removes the network (`Remove-SnmpsimPocNetwork.ps1`, also usable after an aborted run). Startup times, walks, the GET on core1, the parallel walks and the stall test are medians of three runs. The delayed GET is the median of five. Memory and every other check are single runs. Results go to `out/poc02/results.json`.

  ```bash
  .venv/bin/pip install --require-hashes -r lab/requirements.txt
  pwsh -NoProfile -File ./poc/02-snmpsim-lab/Invoke-SnmpsimPoc.ps1
  ```

* The v3 keys are random for each run and stay in memory. On every exit path the script checks that no output file contains them, `results.json` included, and deletes any file that does (result: no file).

## Results

### Launch modes

Single: one process with three engines. The `public` engine has one endpoint per v2c device. The v3 device and printer2 each run as an extra engine with their own data folder. PerDevice: one process per device.

| Measurement | Single | PerDevice |
|---|---|---|
| Startup until every device answers, 6 devices | 7.9 s | 2.9 s |
| Startup, 26 devices | 8.5 s | 9.2 s |
| Startup, 66 devices | 10.6 s | 21.3 s |
| Resident memory, 6 / 26 / 66 devices | 43 / 44 / 46 MB | 248 / 1 048 / 2 629 MB |
| GET sysName on core1 | 6.0 ms | 6.7 ms |
| Bulk walk of core1 `1.3.6.1.2.1` (40 varbinds, 50 output lines: see PoC 1) | 29.6 ms | 30.4 ms |
| 4 devices walked at the same time | 83 ms | 55 ms |
| 25 devices walked at the same time | 424 ms | 206 ms |
| 65 devices walked at the same time | 4 685 ms | 603 ms |
| Walk of core1 while printer1 (delayed) is walked | **1 407 ms** | 32 ms |
| GET on core1 while a printer1 answer is dropped | 6.8 ms | 8.0 ms |

Observations:

* **Data selection by transport works.** Each endpoint gets a transport ID `1.3.6.1.6.1.1.<n>`, numbered in command line order and counted on across engines. snmpsim looks for `<context>/<transport ID>` where the context of a v2c request is the md5 hex of the community. The layout is `data/public.snmprec` (registers the community) plus `data/<md5("public")>/1.3.6.1.6.1.1.<n>.snmprec` per device. A plain `data/public/<transport ID>.snmprec` only answers the community string `public/1.3.6.1.6.1.1.<n>`.
* An endpoint without its own file falls back to `public.snmprec`. The PoC puts a single `sysName = unmapped-endpoint` record there, so a mapping error shows up instead of passing silently.
* **One process serializes all devices.** All requests run on one asyncio event loop in one Python thread. Parallel walks therefore scale with the number of devices (65 devices: 4.7 s against 0.6 s).
* **An answer that is delayed blocks every device in the process.** The delay variation calls `time.sleep` inside the event loop: a core1 walk takes 1.4 s instead of 30 ms while printer1 is walked. A dropped answer (`wait` above 99999 ms) does not sleep and blocks nothing.
* The first request after the ports are bound can take more than 1 s. The startup times include it, because the script polls every device until it answers.

### SNMP behaviour

| Request | Result in both modes |
|---|---|
| LLDP walk of core1 `lldpRemSysName` | `dist1`, `dist2` |
| printer1 GET of one delayed record | 507 ms (500 ms wait) |
| printer1 GET of two delayed records (by hand) | 1 006 ms: waits add up within one request |
| printer1 GET of the dropped record | No answer, client timeout after 2.0 s |
| server1 v3 authPriv (SHA, AES) | `server1` |
| server1 v3, wrong authentication key | `Authentication failure (incorrect password, community or key)` |
| server1 v3, wrong privacy key | `Decryption error` |
| server1 with v2c `public` | No answer, timeout |
| printer2 with community `private` | `printer2` |
| printer2 with community `public` | No answer, timeout |

### Network

| Check | Result |
|---|---|
| ping to an assigned address | Answer in about 4 ms |
| ping to an unassigned lab address | Fails at once: `connect: Invalid argument`, exit code 2, 3 ms |
| SNMP GET to an unassigned lab address | Fails at once: `Failure in sendto (Invalid argument)`, 5 ms |

The blackhole route makes unassigned addresses fail locally and at once. They do not time out.

### Problems found

These were seen by hand, outside the script: in the pip install output, in the snmpsim source and in snmpsim logs at log level info and debug, from runs with only the publicly known default keys.

* **snmpsim 1.2.2 does not start.** `snmpsim/utils.py` imports `pysmi` to print its version in a banner, but the package declares pysmi only in its `dev` extra. `pip check` does not notice. snmpsim 1.3.0 starts.
* **snmpsim needs `cryptography`, which neither snmpsim nor pysnmp declares.** Without `--v3-user`, snmpsim configures a default user `simulator` with DES privacy, and it exits before binding any port when `cryptography` is missing. The v3 device needs it as well.
* **snmpsim logs SNMPv3 keys in clear text** at log level info (`SNMPv3 USM authentication key: ...`). With `--log-level=error` nothing about users is logged.
* **The `deviation` setting of the delay variation fails on Python 3.12.** The module calls `random.randrange` with float arguments, which Python 3.12 rejects (`'float' object cannot be interpreted as an integer`). The record then returns `No Such Instance`. A fixed `wait` works.
* snmpsim supports these v3 protocols: authentication MD5, SHA, SHA224, SHA256, SHA384, SHA512; privacy DES, 3DES, AES (AES128), AES192, AES256 and the Blumenthal variants AES192BLMT and AES256BLMT.

## Decision

Confirmed: **one responder process** for the lab, with one endpoint per device and data selected by transport. The fallback (one process per device) is not taken. The single process covers every feature the lab needs: devices on separate addresses, LLDP data, a v3 authPriv device, a device with another community, and a timeout path. It uses 46 MB for 66 devices instead of 2.6 GB, and it starts 66 devices in 10.6 s instead of 21.3 s. Its cost is throughput: it answers one request at a time, so 25 parallel walks take 0.42 s instead of 0.21 s. For the `small` topology (about 20 SNMP endpoints) that is still far below MIRA's timeouts. The one real limit is answers that are delayed but still come: in a shared process they block every other device. The lab avoids them. The slow device uses a dropped answer for the timeout path, which blocks nothing.

## Consequences

Plan §7.2 (2026-12-12) replaces two of these points: the lab community is the §7.6 canary community instead of `public`, and the slow device drops the answer to one record inside a walk instead of every answer, so it ends as `SNMP_WALK_PARTIAL` instead of `SNMP_TIMEOUT`.

* `lab/Start-MiraLab.ps1` (P4.3) starts one `snmpsim-command-responder`:
  * one engine with the `public` layout above and one `--agent-udpv4-endpoint` per v2c device, in a fixed order that the generator also uses for the file names;
  * one extra engine (`--v3-engine-id=auto --data-dir=... --agent-udpv4-endpoint=...`) per device with its own credentials: each v3 device, and the device that accepts only another community;
  * `--log-level=error`, so that v3 keys never reach a log;
  * readiness: poll every endpoint until it answers, with a timeout. Binding the ports is not enough.
* `lab/New-MiraLabData.ps1` (P4.2) writes `public.snmprec` with the `unmapped-endpoint` record and one file per endpoint under `<md5("public")>/`. A router that answers on two addresses gets two endpoints with the same data. The PoC did not test this, but each endpoint is just another file.
* The slow device of §7.2 uses records with `wait` above 99999 ms (dropped answer, `SNMP_TIMEOUT`). Records that answer late must not be used in the shared process, and `deviation` must not be used at all on Python 3.12. If a test later needs a device that answers slowly but does answer, it needs its own process. Taking that step needs the human's approval.
* v3 keys and communities reach snmpsim and the Net-SNMP tools as command line arguments, so other local users can see them in the process list. That is acceptable for the lab and its canary values (§7.6), never for real credentials.
* SNMPv3 errors as Net-SNMP sees them: a wrong authentication key gives an authentication failure report, a wrong privacy key a decryption error. PoC 1 (P0.4) checks how SharpSnmpLib reports both, for `SNMP_AUTH_FAILED`.
* An unassigned lab address fails at once with `Invalid argument` instead of timing out. PoC 3 (P0.6) checks how .NET `Ping` reports this.
* pysnmp needs Python 3.11.5 or later, and the hash scope makes the limit stricter. `lab/requirements.txt` hashes wheels only: cffi for CPython 3.12 and cryptography for `manylinux_2_34`, both on x86_64 and aarch64. No sdist is hashed, because a source build would install its build requirements without a hash check. On any other platform pip stops with a hash error instead of building from source. The Linux CI integration job therefore needs Python 3.12 on glibc 2.34 or later. ubuntu-24.04 meets both.
* Plan changes requested in the PR: §7.2 (launch mode decided, layout, dropped answers for the slow device), §2.2 (snmpsim needs the undeclared `cryptography`, pinned in `lab/requirements.txt`) and §8.1 (`Analyze` also checks `poc/`, with the rules for module and test code).
