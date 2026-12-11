# Shared helpers for PoC 3 (task P0.6). Dot-sourced by Invoke-IcmpSweepPoc.ps1 and Measure-IcmpSweep.ps1.

function ConvertTo-PocNumber {
    # IPv4 address to a number, so ranges can be counted and enumerated.
    [OutputType([long])]
    param([string] $Address)
    $parsed = [ipaddress]$Address
    # An IPv6 address would pass the range check on its first four bytes alone.
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { throw "Address $Address is not IPv4." }
    $bytes = $parsed.GetAddressBytes()
    ([long]$bytes[0] * 16777216) + ([long]$bytes[1] * 65536) + ([long]$bytes[2] * 256) + [long]$bytes[3]
}

function ConvertFrom-PocNumber {
    [OutputType([string])]
    param([long] $Number)
    '{0}.{1}.{2}.{3}' -f (($Number -shr 24) -band 255), (($Number -shr 16) -band 255), (($Number -shr 8) -band 255), ($Number -band 255)
}

function Get-PocLabRange {
    # Parses an IPv4 CIDR and refuses anything outside the lab range 198.18.0.0/15.
    param([string] $Cidr)
    if ($Cidr -notmatch '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$') { throw "Range $Cidr is not an IPv4 CIDR such as 198.18.40.0/24." }
    $prefixLength = [int]$Matches[2]
    if ($prefixLength -lt 15 -or $prefixLength -gt 30) { throw "Range $Cidr needs a prefix length from 15 to 30." }
    $size = [long][math]::Pow(2, 32 - $prefixLength)
    $network = ConvertTo-PocNumber -Address $Matches[1]
    if ($network % $size -ne 0) { throw "Range $Cidr does not start on a network boundary." }
    # 198.18.0.0/15 is 3323068416 to 3323199487.
    if ($network -lt 3323068416 -or ($network + $size - 1) -gt 3323199487) {
        throw "Range $Cidr is outside the lab range 198.18.0.0/15."
    }
    [pscustomobject]@{ Cidr = $Cidr; Network = $network; PrefixLength = $prefixLength; HostCount = $size - 2 }
}

function Get-PocLabAddress {
    # Refuses a single address outside the lab range 198.18.0.0/15 and returns it as a plain
    # dotted quad, so only digits and dots ever reach a command line.
    [OutputType([string])]
    param([string] $Address)
    $number = ConvertTo-PocNumber -Address $Address
    if ($number -lt 3323068416 -or $number -gt 3323199487) { throw "Address $Address is outside the lab range 198.18.0.0/15." }
    ConvertFrom-PocNumber -Number $number
}

function Get-PocHostAddress {
    # Every host address of a lab range, without the network and broadcast addresses (plan 5.12).
    [OutputType([string])]
    param([string] $Cidr)
    $range = Get-PocLabRange -Cidr $Cidr
    for ($index = 1; $index -le $range.HostCount; $index++) {
        ConvertFrom-PocNumber -Number ($range.Network + $index)
    }
}

function Get-PocAliveAddress {
    # The simulated alive hosts: host 1, then every AliveEvery-th host (1, 5, 9, ... for 4).
    [OutputType([string])]
    param([string] $Cidr, [int] $AliveEvery)
    $range = Get-PocLabRange -Cidr $Cidr
    for ($index = 1; $index -le $range.HostCount; $index += $AliveEvery) {
        ConvertFrom-PocNumber -Number ($range.Network + $index)
    }
}

function Get-PocMedian {
    [OutputType([double])]
    param([double[]] $Value)
    $sorted = @($Value | Sort-Object)
    $middle = [math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { $sorted[$middle] } else { ($sorted[$middle - 1] + $sorted[$middle]) / 2 }
}
