function Invoke-MiraArpProvider {
    <#
    .SYNOPSIS
        Reads the local ARP table and returns a partial device for every target in scope that has
        an entry.

    .DESCRIPTION
        The local ARP provider, the second discovery step of a scan (plan sections 5.1 and 5.6).
        Initialize-MiraModule registers it with the name Arp.

        The function reads the IPv4 neighbor table of this machine once, with
        Get-MiraLocalNeighborRaw: Get-NetNeighbor on Windows, ip -4 -j neigh show on Linux and
        arp -an on macOS. It contacts no address. ConvertFrom-MiraLocalNeighbor keeps the usable
        entries: failed, incomplete and unreachable entries, broadcast and multicast are dropped.
        Of those, the function keeps the entries of the targets that Test-MiraTargetInScope allows.
        Without a scope in the context nothing is in scope, and when no target is in scope the
        table is not read. With Arp.Enabled $false in the configuration the function reads nothing,
        returns nothing and logs nothing.

        An entry gives a Mira.Device with the aliases mac:<mac> and ip:<address>, the source Arp,
        and the address as PrimaryIp and in IpAddresses. An address with two MAC addresses gives two
        devices, and the merge step decides (plan section 5.4). A MAC address that redundant routers
        share (VRRP, HSRP, GLBP) is left out of the device, so it has only the ip: alias
        (Test-MiraIdentityMacAddress). An entry whose link-layer address is not a 48-bit MAC still
        shows a host, so it gives a device with only the ip: alias and ARP_READ_FAILED in its Errors,
        logged at Debug with the case Entry and the address as target (decision 2026-12-21).

        When the table cannot be read, the function warns and returns no device, so the scan goes
        on: ARP_UNSUPPORTED_PLATFORM on a platform other than Windows, Linux and macOS, and
        ARP_READ_FAILED when the command is missing, fails, ends with another exit code than 0
        (case ExitCode) or prints text the parser cannot read.

        The function logs ARP_STARTED with the number of targets in scope and ARP_COMPLETED with the
        number of those addresses that have an entry, and the duration. It writes no file and
        returns nothing but Mira.Device objects.

    .PARAMETER Target
        The Mira.Target objects to look for, usually every address of the scope. May be empty.

    .PARAMETER Context
        The Mira.ScanContext of the scan: its Config and Scope are used.

    .EXAMPLE
        $targets = @(New-MiraTarget -Address @(Get-MiraScopeAddress -Scope $context.Scope) -Source 'Scope')
        $devices = @(Invoke-MiraArpProvider -Target $targets -Context $context)

        Returns a device for every address of the scope that is in the local ARP table.

    .EXAMPLE
        $context.Config['Arp']['Enabled'] = $false
        Invoke-MiraArpProvider -Target $targets -Context $context

        Returns nothing and reads nothing.

    .OUTPUTS
        Mira.Device
    #>
    [CmdletBinding()]
    [OutputType('Mira.Device')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [PSTypeName('Mira.Target')]
        [pscustomobject[]] $Target,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.ScanContext')]
        [pscustomobject] $Context
    )

    if (-not $Context.Config['Arp']['Enabled']) {
        return
    }

    # The single scope check (plan section 5.12).
    $requested = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($entry in $Target) {
        # [object]: an address that is not text must reach Test-MiraTargetInScope as it is, which
        # gives $false for it, instead of being turned into text here.
        [object] $address = $entry.Address
        if (Test-MiraTargetInScope -Address $address -Scope $Context.Scope) {
            $null = $requested.Add($address)
        }
    }

    [System.Diagnostics.Stopwatch] $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Write-MiraLog -EventCode 'ARP_STARTED' -ArgumentList $requested.Count -Provider 'Arp'

    [object[]] $neighbors = @()
    if ($requested.Count -gt 0) {
        # A table that cannot be read is a warning: the other steps of the scan still find hosts.
        # Only reading and parsing are guarded, and a MIRA bug still ends the step.
        # [object]: the result of Get-MiraLocalNeighborRaw, $null until it returned.
        [object] $raw = $null
        [bool] $readFailed = $false
        [string] $readError = ''
        try {
            $raw = Get-MiraLocalNeighborRaw
            if ($raw.Platform -cne 'Unsupported' -and $raw.ExitCode -eq 0) {
                $neighbors = @(ConvertFrom-MiraLocalNeighbor -Platform $raw.Platform -InputObject $raw.Output)
            }
        } catch [System.Diagnostics.UnreachableException] {
            throw
        } catch {
            # A flag, not the message: an exception may have an empty message.
            $readFailed = $true
            $readError = $_.Exception.Message
        }

        if ($readFailed) {
            Write-MiraLog -EventCode 'ARP_READ_FAILED' -ArgumentList $readError -Provider 'Arp'
        } elseif ($raw.Platform -ceq 'Unsupported') {
            [string] $system = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription
            Write-MiraLog -EventCode 'ARP_UNSUPPORTED_PLATFORM' -ArgumentList $system -Provider 'Arp'
        } elseif ($raw.ExitCode -ne 0) {
            [object[]] $exitArguments = @([string]$raw.Command, [int]$raw.ExitCode)
            Write-MiraLog -EventCode 'ARP_READ_FAILED' -Case 'ExitCode' -ArgumentList $exitArguments -Provider 'Arp'
        }
    }

    # One device per address and MAC address; the addresses that have an entry.
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($neighbor in $neighbors) {
        [string] $address = $neighbor.IpAddress
        if (-not $requested.Contains($address) -or -not $seen.Add("$address|$($neighbor.MacAddress)")) {
            continue
        }
        $null = $found.Add($address)
        # The routers of a VRRP, HSRP or GLBP group share a MAC address, so it identifies no device.
        [string[]] $macs = @(if (Test-MiraIdentityMacAddress -Value $neighbor.MacAddress) { $neighbor.MacAddress })
        [hashtable] $deviceParameters = @{
            Alias      = ConvertTo-MiraIdentityAlias -Address $address -MacAddress $macs
            Source     = 'Arp'
            PrimaryIp  = $address
            IpAddress  = $address
            MacAddress = $macs
        }
        if (-not $neighbor.MacAddress) {
            # The entry shows a host, but its link-layer address is not a MAC (decision 2026-12-21).
            [hashtable] $entryLogParameters = @{
                Level        = 'Debug'
                ArgumentList = @($address, [string]$neighbor.LinkLayerAddress)
                Target       = $address
                Provider     = 'Arp'
            }
            Write-MiraLog -EventCode 'ARP_READ_FAILED' -Case 'Entry' @entryLogParameters
            $deviceParameters['EventCode'] = @('ARP_READ_FAILED')
        }
        New-MiraDevice @deviceParameters
    }

    [hashtable] $completedLogParameters = @{
        ArgumentList = @($found.Count, $requested.Count)
        Provider     = 'Arp'
        DurationMs   = $watch.ElapsedMilliseconds
    }
    Write-MiraLog -EventCode 'ARP_COMPLETED' @completedLogParameters
}
