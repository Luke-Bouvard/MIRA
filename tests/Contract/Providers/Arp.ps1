# Contract fixture of the local ARP provider (P2.3). Dummy.ps1 describes the fields.
#
# The provider contacts no address, so the fixture has no Worker: the fake transport is the Linux
# neighbor table that Get-MiraLocalNeighborRaw returns. It holds entries for the in-scope
# addresses, a failed entry, and usable entries outside the scope: the network and broadcast
# addresses of the subnet, a neighbor subnet and another network. 198.18.10.6 is the shared address of
# a VRRP group, so its MAC address may identify no device. The failing address has a link-layer address
# that is not a MAC, so it gives a device with ARP_READ_FAILED in its Errors.
@{
    Name           = 'Arp'
    Config         = @{ Arp = @{ Enabled = $true } }
    ThrottleLimit  = @()
    TimeoutMs      = @()
    LocalNeighbor  = {
        [string[]] $entries = @(
            '{"dst":"198.18.10.0","dev":"eth0","lladdr":"00:00:5e:00:53:10","state":["STALE"]}'
            '{"dst":"198.18.10.1","dev":"eth0","lladdr":"00:00:5e:00:53:11","router":null,"state":["REACHABLE"]}'
            '{"dst":"198.18.10.2","dev":"eth0","lladdr":"00:00:5e:00:53:12","state":["STALE"]}'
            '{"dst":"198.18.10.3","dev":"gre1","lladdr":"198.51.100.1","state":["PERMANENT"]}'
            '{"dst":"198.18.10.4","dev":"eth0","state":["FAILED"]}'
            '{"dst":"198.18.10.6","dev":"eth0","lladdr":"00:00:5e:00:01:0a","state":["REACHABLE"]}'
            '{"dst":"198.18.10.7","dev":"eth0","lladdr":"00:00:5e:00:53:17","state":["STALE"]}'
            '{"dst":"198.18.20.5","dev":"eth1","lladdr":"00:00:5e:00:53:25","state":["REACHABLE"]}'
            '{"dst":"10.0.0.1","dev":"eth2","lladdr":"00:00:5e:00:53:30","state":["REACHABLE"]}'
        )
        [pscustomobject]@{ Platform = 'Linux'; Command = '/usr/sbin/ip'; ExitCode = 0; Output = '[' + ($entries -join ',') + ']' }
    }
    FailingAddress = '198.18.10.3'
    FailingDevice  = $true
}
