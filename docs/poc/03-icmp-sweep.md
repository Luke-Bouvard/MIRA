# PoC 3: ICMP sweep

Task: P0.6. Date: 2026-12-08.

## Question

Which ICMP method and throttle limit does MIRA use by default (`Icmp.Method` in §5.6, `Icmp.ThrottleLimit` in §5.11)? The PoC compares `Test-Connection` and `Ping.Send` in parallel runspaces with `Ping.SendPingAsync` in batches. It sweeps a /24 and a /20 in the lab at throttle limits 16, 32, 64 and 128. It also checks how .NET ping behaves on Linux without raw-socket privilege, the risk in §12.

## Setup

* Ubuntu 24.04.3 LTS in the dev container on WSL2 (kernel 6.6.87.2), AMD Ryzen 9 9950X3D, 32 logical CPUs. PowerShell 7.6.10 on .NET 10.0.15. iputils-ping 3:20240117-1ubuntu0.1.
* The container user `vscode` has no capabilities (`CapEff` 0), so no `CAP_NET_RAW`. `net.ipv4.ping_group_range` is `0 2147483647`: every group may open unprivileged ICMP datagram sockets. `/usr/bin/ping` has `cap_net_raw=ep`.
* Network: `mira-lab0` dummy interface, `blackhole 198.18.0.0/15`, one `/32` per alive host. Alive hosts are host 1 and then every fourth host of each range: 64 of 254 in a /24, 1 024 of 4 094 in a /20.
* Two kinds of dead host:

  | Mode | Ranges | Dead host |
  |---|---|---|
  | Fast fail | `198.18.40.0/24`, `198.18.48.0/20` | The blackhole route rejects the packet at once, as in the integration lab (§7.2) |
  | Timeout | `198.18.65.0/24`, `198.18.80.0/20` | The route `198.18.64.0/18 dev mira-lab0` sends the packet into the dummy interface, which drops it. No answer comes, as for a dead host in a real network |

  The limited sudo allows only `/32` addresses and the blackhole route, so the human added the timeout route as root (Decisions table, 2026-12-08).
* Methods, as `Measure-IcmpSweep.ps1` runs them:

  | Method | How |
  |---|---|
  | `TestConnection` | `Test-Connection -Count 1 -TimeoutSeconds 1` per address in `ForEach-Object -Parallel` |
  | `Ping` | `Ping.Send(address, 1000)` per address in `ForEach-Object -Parallel` |
  | `PingAsync` | `Ping.SendPingAsync` for a batch of throttle-limit addresses in one runspace, then wait for the whole batch |
  | `PingAsyncWindow` | `Ping.SendPingAsync` in one runspace with at most throttle-limit pings in flight. Added after the first results, see "Sliding window" |

  The parallel methods run their worker as §5.6 describes: the worker text goes into each runspace with `$using:` and is rebuilt there with `[scriptblock]::Create()`, once per item.
* Scripts in `poc/03-icmp-sweep/`. `Invoke-IcmpSweepPoc.ps1` sets up the network, records the platform, traces seven pings with strace (`out/poc03/probe/`), and starts `Measure-IcmpSweep.ps1` in a fresh `pwsh` process for every run. The processes start in the home folder (`-WorkingDirectory`, see "ForEach-Object -Parallel and the working directory"). A fresh process means each run pays runspace creation and JIT compilation, as a scan does. Each run reports the elapsed time of the sweep alone, the CPU time of `pwsh` and of the ping processes it waited for (from `/proc/self/stat`), peak memory (`VmHWM`) and the alive hosts found against the expected ones. Every combination ran three times. The tables show the median, except peak memory, which is the highest of the three runs. Results go to `<OutputPath>/results.json`. `Measure-ParallelDispatch.ps1` measures `ForEach-Object -Parallel` alone, without any traffic.

  ```bash
  pwsh -NoProfile -File ./poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -DeadHost FastFail -KeepNetwork -OutputPath ./out/poc03/fastfail
  # Timeout mode first needs, as root in the container: ip route add 198.18.64.0/18 dev mira-lab0
  pwsh -NoProfile -File ./poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -DeadHost Timeout -KeepNetwork -OutputPath ./out/poc03/timeout
  pwsh -NoProfile -Command './poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -Method PingAsyncWindow -DeadHost FastFail, Timeout -KeepNetwork -OutputPath ./out/poc03/window'
  # The first fast-fail run, from the 9p mount:
  pwsh -NoProfile -File ./poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -DeadHost FastFail -KeepNetwork -WorkingDirectory /workspaces/MIRA -OutputPath ./out/poc03/fastfail-workspace
  # Timeout below one second, on the timeout /24:
  pwsh -NoProfile -Command './poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -Method TestConnection, Ping, PingAsync, PingAsyncWindow -DeadHost Timeout -PrefixLength 24 -ThrottleLimit 128 -TimeoutMs 300 -KeepNetwork -OutputPath ./out/poc03/timeout-300ms'
  # The strace probe alone, with one short run:
  pwsh -NoProfile -File ./poc/03-icmp-sweep/Invoke-IcmpSweepPoc.ps1 -Method PingAsyncWindow -DeadHost FastFail -PrefixLength 24 -ThrottleLimit 128 -Repeat 1 -KeepNetwork -OutputPath ./out/poc03/probe
  # Dispatch alone: started in the home folder, then started in /workspaces/MIRA with three locations
  (cd ~ && pwsh -NoProfile -Command '/workspaces/MIRA/poc/03-icmp-sweep/Measure-ParallelDispatch.ps1 | ConvertTo-Json | Set-Content -LiteralPath /workspaces/MIRA/out/poc03/dispatch-from-home.json')
  pwsh -NoProfile -Command './poc/03-icmp-sweep/Measure-ParallelDispatch.ps1 -Location $HOME, /tmp, /workspaces/MIRA | ConvertTo-Json | Set-Content -LiteralPath ./out/poc03/dispatch-from-workspace-pushlocation.json'
  ```

  Without `-KeepNetwork` the script removes `mira-lab0` with `poc/02-snmpsim-lab/Remove-SnmpsimPocNetwork.ps1`, but only if the run created it. The timeout route goes with the interface.

## Results

### .NET ping on Linux without raw-socket privilege

From the probe in `Invoke-IcmpSweepPoc.ps1` (`out/poc03/probe/results.json` and `ping-path.strace.txt`). It traces `socket`, `execve` and `connect`:

| Check | Result |
|---|---|
| Raw ICMP socket | `socket(AF_INET, SOCK_RAW, IPPROTO_ICMP)` fails with `EPERM`. .NET tries it once per process |
| Unprivileged ICMP datagram socket | Not tried by .NET, although `ping_group_range` allows it |
| What .NET does instead | Starts `/bin/ping4 -c 1 -W <seconds> -s 32 <address>`: **one process per ping**, for `Ping.Send`, `SendPingAsync` and `Test-Connection` alike. `Test-Connection` adds `-t 128 -M dont` and sends 16 bytes instead of 32 |
| Timeout | `ping` gets `-W` in whole seconds, rounded up: 300, 1 000, 1 500 and 2 500 ms become 1, 1, 2 and 3 s. .NET still applies the timeout itself (see "Timeout below one second") |
| Alive lab address | `Success` |
| Address that hits the blackhole route | `ping4` fails at `connect` with `EINVAL` and exits at once. Without strace, `Ping.Send` reports `TimedOut` in 5 ms on the first call and 1 ms after that, without an exception. The sweeps show `TimedOut` for these addresses with every method |

Every one of the 277 runs in `out/poc03/` found exactly the expected alive hosts: no false negative, no false positive and no exception.

### Fast fail, started in the home folder

Median of three runs, in milliseconds. CPU is the CPU time of `pwsh` plus the ping processes for the /20. Peak memory is that of `pwsh`, the highest of the three runs.

| Method | Throttle | /24 ms | /20 ms | /20 CPU s | /20 peak MB |
|---|---|---|---|---|---|
| TestConnection | 16 | 280 | 3 343 | 9.6 | 197 |
| TestConnection | 32 | 289 | 3 316 | 9.6 | 198 |
| TestConnection | 64 | 288 | 3 310 | 9.6 | 198 |
| TestConnection | 128 | 278 | 3 346 | 9.7 | 197 |
| Ping | 16 | 261 | 3 273 | 8.0 | 193 |
| Ping | 32 | 259 | 3 290 | 7.9 | 196 |
| Ping | 64 | 256 | 3 253 | 8.0 | 195 |
| Ping | 128 | 268 | 3 297 | 8.0 | 196 |
| PingAsync | 16 | 163 | 1 588 | 3.8 | 168 |
| PingAsync | 32 | 155 | 1 517 | 3.7 | 168 |
| PingAsync | 64 | 132 | 1 492 | 3.7 | 168 |
| PingAsync | 128 | 149 | 1 471 | 3.7 | 165 |

* The throttle limit makes no difference for the two parallel methods. They sweep the /20 at about 1 250 addresses per second, whatever the limit.
* PingAsync is about twice as fast and uses less than half the CPU and 30 MB less memory. It does not start runspaces.

### ForEach-Object -Parallel and the working directory

The first fast-fail run started in `/workspaces/MIRA`, the 9p mount of the Windows folder. There the parallel methods took 16.6 s for the /20 (TestConnection 16 574 to 16 705 ms, Ping 16 426 to 16 712 ms over the four limits), five times as long as from the home folder. PingAsync was unaffected (1 473 to 1 669 ms). `out/poc03/fastfail-workspace/` holds that run.

The cause is in PowerShell, not in ping. `ForEach-Object -Parallel` sets every task's location to the caller's location (`PSTaskBase.Start` in PowerShell's `PSTask.cs`), once per piped item, also when it reuses a runspace. `Measure-ParallelDispatch.ps1` measures the dispatch alone: 4 094 items with a body that sends nothing, median of three runs at each limit (16 to 128 gave the same result within 10 %).

| Process started in | PowerShell location | ms per item | 4 094 items |
|---|---|---|---|
| `/home/vscode` (overlayfs) | the same | 0.66 | 2.7 s |
| `/workspaces/MIRA` (9p) | `Push-Location` to `/home/vscode` or `/tmp` | 2.3 | 9.1 to 9.7 s |
| `/workspaces/MIRA` (9p) | the same | 3.9 | 15.8 s |
| any | plain loop, worker rebuilt per item, no runspaces | 0.01 | 52 to 60 ms |

* The dispatch costs the same with an empty body as with the §5.6 worker that is rebuilt from its text per item. Rebuilding the worker costs nothing that matters.
* `Push-Location` to a local folder removes only part of the cost. The process working directory counts as well, and `Push-Location` does not change it.
* On Windows the same would hit a user who starts a scan from a network share or a slow drive. That was not measured.

### Timeout, started in the home folder

Dead hosts get no answer and the ping waits its full timeout (1 s), as in a real network. 190 of the 254 /24 hosts and 3 070 of the 4 094 /20 hosts are dead. Median of three runs.

| Method | Throttle | /24 ms | /20 ms | /20 CPU s | /20 peak MB |
|---|---|---|---|---|---|
| TestConnection | 16 | 12 183 | 192 580 | 10.7 | 227 |
| TestConnection | 32 | 6 243 | 96 447 | 11.1 | 244 |
| TestConnection | 64 | 3 505 | 48 602 | 12.3 | 287 |
| TestConnection | 128 | 2 500 | 25 078 | 14.5 | 375 |
| Ping | 16 | 12 133 | 192 527 | 8.8 | 221 |
| Ping | 32 | 6 230 | 96 380 | 9.0 | 242 |
| Ping | 64 | 3 512 | 48 596 | 9.7 | 276 |
| Ping | 128 | 2 492 | 25 043 | 11.2 | 368 |
| PingAsync | 16 | 16 144 | 257 345 | 5.4 | 172 |
| PingAsync | 32 | 8 138 | 129 337 | 5.2 | 172 |
| PingAsync | 64 | 4 140 | 65 318 | 5.1 | 178 |
| PingAsync | 128 | 2 146 | 33 335 | 4.9 | 174 |

* Now the throttle limit decides everything. For the /20 the time halves with each doubling up to 128. The /24 gains less from 64 to 128 (3.5 to 2.5 s), because its 190 dead hosts fill only two rounds of 128.
* The parallel methods take dead hosts ÷ throttle × timeout: 3 070 ÷ 16 × 1 s = 192 s.
* PingAsync in batches takes all addresses ÷ throttle × timeout: 4 094 ÷ 16 × 1 s = 256 s. Almost every batch holds a dead host and waits its full second, so the alive hosts save nothing. With a quarter of the hosts alive, batches take a third longer than the parallel methods.
* Memory of the parallel methods grows with the throttle limit (one runspace each): 221 MB at 16, 368 MB at 128. PingAsync stays at about 175 MB and uses 44 % to 61 % of the CPU of `Ping`.

### Sliding window

After these results the PoC measured a fourth variant that the plan does not name: `PingAsyncWindow`, `SendPingAsync` with at most throttle-limit pings in flight in one runspace, where a new ping starts as soon as one ends (`out/poc03/window/`). Median of three runs:

| Throttle | Fast fail /24 ms | Fast fail /20 ms | Fast fail /20 CPU s | Timeout /24 ms | Timeout /20 ms | Timeout /20 CPU s | Timeout /20 peak MB |
|---|---|---|---|---|---|---|---|
| 16 | 132 | 1 466 | 3.8 | 12 062 | 192 209 | 5.4 | 168 |
| 32 | 143 | 1 463 | 3.8 | 6 066 | 96 191 | 5.1 | 170 |
| 64 | 140 | 1 481 | 3.8 | 3 100 | 48 164 | 4.9 | 171 |
| 128 | 139 | 1 460 | 3.8 | 2 115 | 24 198 | 4.7 | 168 |

The window is as fast as batches when dead hosts fail fast and as fast as the parallel methods when they time out. It uses the same CPU as batches, 39 % to 67 % less than the runspace methods, and its memory stays flat. Up to throttle-limit pings run at the same time, without a runspace for each.

### Timeout below one second

The timeout /24 at throttle 128 with `-TimeoutMs 300` instead of 1000, median of three runs (`out/poc03/timeout-300ms/`):

| Method | 300 ms timeout | 1 000 ms timeout (table above) |
|---|---|---|
| TestConnection | 2 516 ms | 2 500 ms |
| Ping | 1 182 ms | 2 492 ms |
| PingAsync (batches) | 768 ms | 2 146 ms |
| PingAsyncWindow | 698 ms | 2 115 ms |

The 190 dead hosts fill two rounds of 128. `Ping`, batches and the window save 0.65 to 0.71 s per round, close to the 700 ms between the two timeouts: .NET applies `TimeoutMs` itself, although it gives `ping` a whole second. Only `Test-Connection` saves nothing, because `-TimeoutSeconds` rounds 300 ms up to one second.

## Decision

Chosen from the data, with no fallback: the default **`Icmp.Method` is `PingAsync`, run as a sliding window**, and the default **`Icmp.ThrottleLimit` is 128**. The human decided both (PROGRESS.md Decisions, 2026-12-08). No fallback from §2.2 applies to PoC 3, because `Ping`, `Test-Connection` and `SendPingAsync` are all part of .NET and PowerShell.

The window is the fastest or equal fastest variant in every case measured. For the /20 it takes 1.5 s when dead hosts fail fast, less than half the time of the runspace methods. When they time out it takes 24 s, where batches take 33 s. It uses as little CPU as batches, and its memory does not grow with the throttle limit, because it starts no runspaces. That also frees it from the per-item cost of `ForEach-Object -Parallel`, which depends on the folder a scan starts from. Batches, the variant the plan named, take a third longer exactly where real sweeps spend their time: waiting on dead hosts.

The throttle limit is the main lever where hosts time out. For the /20, every doubling up to 128 halved the sweep time. None of the 277 runs missed a host or reported a false one. 128 is the highest limit measured.

Without `CAP_NET_RAW`, .NET on Linux needs no privilege of its own: it starts the system `ping` for every ping. That is the path §12 expected, and it is fast enough. With the window, a ping costs about 1 ms of CPU, half in the `ping` process and half in `pwsh` to start it.

## Consequences

* §5.11 defaults: `Icmp = @{ Method = 'PingAsync'; TimeoutMs = 1000; ThrottleLimit = 128 }`.
* §5.6 and P2.1: workers are registered as per-item or all-items (decided by the human after the plan review). `Invoke-MiraWorker` calls an all-items worker once, in the caller's runspace, with every item and the throttle limit, and streams its results through the same progress tracking. `Parallel = $false` changes nothing for it. P2.1 builds and tests the mode. `Invoke-MiraWorker` stays the single mock boundary.
* §5.6 and P2.2: the `PingAsync` worker is an all-items worker. It keeps up to `Icmp.ThrottleLimit` `SendPingAsync` calls in flight and starts the next as soon as one ends. `TestConnection` and `Ping` keep the per-item worker.
* §5.6 timeouts: on Linux without `CAP_NET_RAW`, .NET passes the timeout to `ping` in whole seconds, rounded up, but applies `Icmp.TimeoutMs` itself. `Ping` and `PingAsync` honour 300 ms. Only `TestConnection` rounds up to whole seconds, as §5.6 already said.
* §5.6 parallel execution model: `ForEach-Object -Parallel` costs 0.7 to 3.9 ms per item, depending on the working directory. That is fine for the SNMP probe and walks (hundreds of devices) but not for tens of thousands of ICMP targets. `Push-Location` to a local folder removes only part of the cost.
* §12: the ICMP risk was not seen in the dev container. The row records the ping-process path and the measured times, and names the Linux integration job (P4) as the remaining signal.
* On Linux without `CAP_NET_RAW` there is one short `ping` process per ping in flight, so throttle 128 means up to 128 of them. They cost little: at throttle 128 the window used 3.8 s (fast fail) and 4.7 s (timeout) of CPU for the 4 094 pings of a /20, `pwsh` included.
* Not measured: Windows, where .NET sends ICMP through the system API without a process per ping, and the GitHub Actions Linux runner. The Linux integration job (P4) shows whether `ping` works there without extra rights. Neither changes the comparison between batches and window, which comes from the scheduling and not from the ping path.
* P2.2 implements the three methods with these defaults and checks them against the lab in P4. The integration lab keeps the blackhole route (§7.2): its dead hosts fail fast, so integration tests do not wait on timeouts.
* Plan changes applied in this PR, as the human decided: §5.6 (dispatch cost, worker modes, the `PingAsync` worker, timeout rounding, defaults), §5.11 (`Icmp` defaults), §12 (ICMP risk row) and the P2.1 criterion.
