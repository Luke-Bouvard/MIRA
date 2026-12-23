# SNMP fixtures

Each file is a list of varbinds in the shape that the `SnmpWalk` worker returns (plan §5.6): `Oid`, `Type`, `Text` and `Hex`. For an `OctetString`, `Text` is the UTF-8 text of the bytes in `Hex`. A test checks that.

The files are written by hand, not captured. They use lab addresses (`198.18.0.0/15`), documentation MAC addresses (RFC 7042) and the example enterprise number 32473 (RFC 5612). The exporter of P4.5 can add recordings from the lab.

| File | Device |
|---|---|
| `switch.json` | A stack of two switches with every table: system group, ifTable, ifXTable, ipAddrTable, bridge address and ENTITY-MIB. It also holds columns that MIRA does not read. |
| `legacy.json` | An old print server with few objects: no ifXTable, no ENTITY-MIB, no bridge address, and missing columns in ifTable and ipAddrTable. |
| `odd-values.json` | A device with values that are hard to read: text that is not UTF-8 or is cut off inside a character, NUL bytes at the end, a MAC address sent as text, an 8-byte link-layer address, statuses and types outside their lists, a blank serial number of `FF` bytes and a model of only spaces. |
| `lldp.json` | The LLDP data of a core switch: its chassis, four local ports and four neighbors, two of them on one port. The neighbors use a MAC address, an IPv4 address and a local name as chassis id. It also holds columns that MIRA does not read. |
| `lldp-odd-values.json` | LLDP data that is hard to read: a binary chassis id, a MAC address sent as text, an 8-byte MAC address, subtypes outside their lists, a port id of `FF` bytes, the local port number 0, an index with a part missing, capabilities sent as a number, and one neighbor with two time marks. |
| `router-arp.json` | A router with `ipNetToPhysicalTable`: its own address, live hosts, a VRRP gateway, an IPv6 neighbor, incomplete and invalid entries, and entries outside `198.18.10.0/24`, one of them multicast. Its `ipNetToMediaTable` has another host, which MIRA must not read. |
| `router-arp-legacy.json` | A router that lists only an IPv6 neighbor in `ipNetToPhysicalTable` and its IPv4 hosts in `ipNetToMediaTable`: one with its MAC address as text, one invalid and one outside `198.18.10.0/24`. |
