# SNMP fixtures

Each file is a list of varbinds in the shape that the `SnmpWalk` worker returns (plan §5.6): `Oid`, `Type`, `Text` and `Hex`. For an `OctetString`, `Text` is the UTF-8 text of the bytes in `Hex`. A test checks that.

There are two kinds of files. None holds data of a real device, and the addresses of the devices are lab addresses (`198.18.0.0/15`).

## Recorded from the lab

`tests/Helpers/Export-MiraSnmpFixture.ps1` writes the files named `lab-<device>.json`. Never edit them by hand. They hold everything that the simulated device gives, with the made-up MAC addresses of the lab (`00a0c9...`). When the lab data changes, record them again and check the diff:

```bash
pwsh -NoProfile -File ./lab/Start-MiraLab.ps1 -Topology small
pwsh -NoProfile -File ./tests/Helpers/Export-MiraSnmpFixture.ps1
pwsh -NoProfile -File ./lab/Stop-MiraLab.ps1
```

`tests/Integration/SnmpFixture.Tests.ps1` fails when a recording differs from what the lab gives. The exporter refuses a value with `MIRA-CANARY` in it, and a device that does not give all its data.

| File | Device |
|---|---|
| `lab-rtr-1.json` | The router: five subnets, one LLDP neighbor, and an ARP table with every other device of the lab and a VRRP gateway. |
| `lab-core-1.json` | The core switch, with six LLDP neighbors. |
| `lab-srv-1.json` | A Linux server with LLDP, and no ENTITY-MIB. |
| `lab-prn-1.json` | A printer without LLDP. |

## Written by hand

These hold the cases that the lab does not have. They use documentation MAC addresses (RFC 7042) and the example enterprise number 32473 (RFC 5612). The exporter never changes them.

| File | Device |
|---|---|
| `switch.json` | A stack of two switches with every table: system group, ifTable, ifXTable, ipAddrTable, bridge address and ENTITY-MIB. It also holds columns that MIRA does not read. |
| `legacy.json` | An old print server with few objects: no ifXTable, no ENTITY-MIB, no bridge address, and missing columns in ifTable and ipAddrTable. |
| `odd-values.json` | A device with values that are hard to read: text that is not UTF-8 or is cut off inside a character, NUL bytes at the end, a MAC address sent as text, an 8-byte link-layer address, statuses and types outside their lists, a blank serial number of `FF` bytes and a model of only spaces. |
| `lldp.json` | The LLDP data of a core switch: its chassis, four local ports and four neighbors, two of them on one port. The neighbors use a MAC address, an IPv4 address and a local name as chassis id. It also holds columns that MIRA does not read. |
| `lldp-odd-values.json` | LLDP data that is hard to read: a binary chassis id, a MAC address sent as text, an 8-byte MAC address, subtypes outside their lists, a port id of `FF` bytes, the local port number 0, an index with a part missing, capabilities sent as a number, and one neighbor with two time marks. |
| `router-arp.json` | A router with `ipNetToPhysicalTable`: its own address, live hosts, a VRRP gateway, an IPv6 neighbor, incomplete and invalid entries, and entries outside `198.18.10.0/24`, one of them multicast. Its `ipNetToMediaTable` has another host, which MIRA must not read. |
| `router-arp-legacy.json` | A router that lists only an IPv6 neighbor in `ipNetToPhysicalTable` and its IPv4 hosts in `ipNetToMediaTable`: one with its MAC address as text, one invalid and one outside `198.18.10.0/24`. |
