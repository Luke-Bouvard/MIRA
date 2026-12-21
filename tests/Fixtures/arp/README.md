# Local ARP fixtures

Inputs for the parser tests of the local ARP provider (P2.3), one per platform, in the form that `Get-MiraLocalNeighborRaw` returns as `Output`:

| File | Platform | Command |
|---|---|---|
| `linux-ip-neigh.json` | Linux | `ip -4 -j neigh show` |
| `windows-get-netneighbor.json` | Windows | `Get-NetNeighbor -AddressFamily IPv4`, with the columns of its table: `ifIndex`, `IPAddress`, `LinkLayerAddress`, `State` (as its name) and `PolicyStore` |
| `macos-arp-an.txt` | macOS | `arp -an` |

The files are written by hand from the documented output formats, not captured on a machine. The Linux form matches a capture of iproute2 6.1 in the development container. The human checked the Windows columns against the table of `Get-NetNeighbor` (2026-12-21). Replace a file with a real capture when one is available, with the addresses changed as below.

Each file holds the same hosts, so the tests expect the same entries from every platform:

* `198.18.10.1` to `198.18.10.4` and `198.18.10.7`: usable entries in every state the platform keeps.
* `198.18.10.5` and `198.18.10.6`: failed and incomplete entries, dropped. macOS shows both as `(incomplete)`.
* `198.18.10.8` and `198.18.12.1`: no link-layer address, or all zeros, dropped. macOS shows an entry without an address as `(incomplete)`.
* `198.18.10.255`, `224.0.0.0/4` and `255.255.255.255`: broadcast and multicast, dropped. Windows and macOS list two multicast entries, Linux one.
* `198.18.11.9`: a link-layer address that is not a 48-bit MAC (a tunnel neighbor, or five groups on macOS), kept without a MAC.
* `198.18.20.5`: a usable entry outside the scope of the provider tests.

Addresses come from the lab range `198.18.0.0/15` (plan section 7.2) and `198.51.100.0/24` (RFC 5737). MAC addresses come from the documentation range `00-00-5E-00-53-xx` (RFC 7042).
