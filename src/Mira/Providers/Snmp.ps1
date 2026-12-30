function Invoke-MiraSnmpProvider {
    <#
    .SYNOPSIS
        Reads the devices of a scan over SNMP, and the hosts that their routers know.

    .DESCRIPTION
        The SNMP provider, the third discovery step of a scan (plan sections 5.1 and 5.6).
        Initialize-MiraModule registers it with the name Snmp. It only reads: MIRA sends no SET.

        Without a credential in the context the function does nothing and logs nothing: the scan
        reports that it runs without SNMP.

        The function keeps the targets that Test-MiraTargetInScope allows and drops the others
        without contacting them. One pass then has two steps:
        1. Invoke-MiraSnmpProbe sends one cheap request per credential, at Snmp.ProbeThrottleLimit,
           and finds the first credential that works on each address;
        2. Invoke-MiraSnmpDeviceWalk reads the devices that answered, at Snmp.ThrottleLimit. A device
           that answers on several addresses, in any pass, is read in full on one of them.

        The next pass starts when the pass has finished on every device. It takes the addresses in
        the ARP tables of all routers that are in scope and were not probed before, each once.
        Snmp.DiscoveryPasses is the highest number of passes.

        The function returns:
        * one device with the source Snmp per address that answered. A device that refused every
          credential has only its address and the reason in Errors. A further address of a device that
          was read in full has the system group and the identity, by which Merge-MiraDevice joins it;
        * one device with the source RouterArp per host and MAC address in the ARP tables. Its
          alias mac: is left out for an address that several routers share. A link-layer address
          that is not a MAC address gives SNMP_DECODE_ERROR in Errors.
        An address that never answered gives no device and is only logged.

        The function logs SNMP_STARTED for each pass, SNMP_V2C_IN_USE once when a credential uses
        SNMPv2c, and SNMP_COMPLETED with the number of addresses that answered. When no address
        answered at all it warns once with SNMP_TIMEOUT (case NoAnswer), because a wrong community
        looks the same as a network without SNMP (decision 2026-12-23).

        A worker result for an address that the function did not hand to the worker is a MIRA bug,
        and ends in an UnreachableException.

    .PARAMETER Target
        The Mira.Target objects to read, usually the addresses that ICMP and ARP found. May be empty.

    .PARAMETER Context
        The Mira.ScanContext of the scan: its Config, Credentials, Scope and LogQueue are used.

    .EXAMPLE
        $devices = @(Invoke-MiraSnmpProvider -Target $targets -Context $context)

        Reads every target that answers SNMP.

    .EXAMPLE
        $context.Config['Snmp']['DiscoveryPasses'] = 1
        Invoke-MiraSnmpProvider -Target (New-MiraTarget -Address '198.18.1.11' -Source 'Icmp') -Context $context

        Reads one lab device and lists the hosts it knows, without contacting those.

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

    if (@($Context.Credentials).Count -eq 0) {
        return
    }

    # Every address that was handed to a probe in any pass, so none is probed twice.
    $probed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    # The single scope check (plan section 5.12), and each address once.
    $next = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $Target) {
        # [object]: an address that is not text must reach Test-MiraTargetInScope as it is.
        [object] $candidate = $entry.Address
        if ((Test-MiraTargetInScope -Address $candidate -Scope $Context.Scope) -and $probed.Add($candidate)) {
            $next.Add($candidate)
        }
    }

    [System.Diagnostics.Stopwatch] $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Write-MiraLog -EventCode 'SNMP_STARTED' -ArgumentList $next.Count, @($Context.Credentials).Count -Provider 'Snmp'
    if ($next.Count -gt 0 -and @($Context.Credentials | Where-Object -Property Version -CEQ -Value 'V2c').Count -gt 0) {
        Write-MiraLog -EventCode 'SNMP_V2C_IN_USE' -Provider 'Snmp'
    }

    [int] $answeredCount = 0
    # The hosts of the ARP tables that were already returned, as address and MAC address.
    $returnedHosts = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    # The devices that were read in full, so a next pass recognizes their other addresses.
    $knownDevices = [System.Collections.Generic.Dictionary[string, pscustomobject]]::new([System.StringComparer]::Ordinal)
    [int] $passLimit = $Context.Config['Snmp']['DiscoveryPasses']
    for ([int] $pass = 1; $pass -le $passLimit -and $next.Count -gt 0; $pass++) {
        if ($pass -gt 1) {
            Write-MiraLog -EventCode 'SNMP_STARTED' -Case 'NextPass' -ArgumentList $next.Count, $pass -Provider 'Snmp'
        }
        [object[]] $responders = @(Invoke-MiraSnmpProbe -Address $next.ToArray() -Context $Context)
        $answeredCount += $responders.Count
        $next.Clear()

        # The addresses for the next pass are only collected here: it starts after this pipeline.
        Invoke-MiraSnmpDeviceWalk -Responder $responders -Context $Context -KnownDevice $knownDevices | ForEach-Object -Process {
            $_.Device
            foreach ($neighbor in $_.Neighbors) {
                [string] $address = $neighbor.IpAddress
                # Checked again, because this address comes from the network.
                if (-not (Test-MiraTargetInScope -Address $address -Scope $Context.Scope)) {
                    continue
                }
                if ($probed.Add($address)) {
                    $next.Add($address)
                }
                if (-not $returnedHosts.Add("$address|$($neighbor.MacAddress)")) {
                    continue
                }
                [string[]] $macs = @(if (Test-MiraIdentityMacAddress -Value $neighbor.MacAddress) { $neighbor.MacAddress })
                [hashtable] $deviceParameters = @{
                    Alias      = ConvertTo-MiraIdentityAlias -Address $address -MacAddress $macs
                    Source     = 'RouterArp'
                    PrimaryIp  = $address
                    IpAddress  = $address
                    MacAddress = $macs
                }
                if ($null -eq $neighbor.MacAddress) {
                    # The entry shows a host, but its link-layer address is not a MAC address.
                    $deviceParameters['EventCode'] = @('SNMP_DECODE_ERROR')
                }
                New-MiraDevice @deviceParameters
            }
        }
    }

    # Addresses of a last pass that did not run were not probed, so they do not count.
    [int] $probedCount = $probed.Count - $next.Count
    if ($answeredCount -eq 0 -and $probedCount -gt 0) {
        Write-MiraLog -EventCode 'SNMP_TIMEOUT' -Case 'NoAnswer' -Level 'Warning' -ArgumentList $probedCount -Provider 'Snmp'
    }
    [long] $durationMs = $watch.ElapsedMilliseconds
    Write-MiraLog -EventCode 'SNMP_COMPLETED' -ArgumentList $answeredCount, $probedCount -Provider 'Snmp' -DurationMs $durationMs
}
