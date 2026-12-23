function Invoke-MiraSnmpProbe {
    <#
    .SYNOPSIS
        Finds the addresses that answer SNMP, and the first credential that works on each.

    .DESCRIPTION
        Most addresses of a network run no SNMP, so each one gets a single cheap request per
        credential before MIRA walks it (plan section 5.6). The credentials are tried in the order of
        the user, one round per credential, and an address leaves the rounds when:
        * a credential works;
        * this machine cannot send to it (SNMP_UNREACHABLE): another credential changes nothing.

        Returns one object per address that answered, with Address, Credential (the one that works,
        or $null), Varbinds (of the probe that worked) and EventCodes (each once). An address that
        never answered is not returned: the worker has logged it, and it gives no device. EventCodes
        only holds the codes of attempts that the agent answered. A first credential that gets no
        answer says nothing about a device that a second one can read.

    .PARAMETER Address
        The addresses to probe. The caller has checked that they are in scope.

    .PARAMETER Context
        The Mira.ScanContext of the scan: its Config, Credentials and LogQueue are used.

    .EXAMPLE
        Invoke-MiraSnmpProbe -Address '198.18.1.11', '198.18.1.12' -Context $context

        Returns the ones that answered.

    .EXAMPLE
        $readable = @(Invoke-MiraSnmpProbe -Address $addresses -Context $context | Where-Object -FilterScript { $null -ne $_.Credential })

        Keeps the devices that MIRA can walk.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Address,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.ScanContext')]
        [pscustomobject] $Context
    )

    # The addresses that still need a credential, in the given order, each with the codes so far.
    [System.Collections.Specialized.OrderedDictionary] $pending = [ordered]@{}
    foreach ($item in $Address) {
        $pending[$item] = [System.Collections.Generic.List[string]]::new()
    }

    # The addresses that answered, but accepted no credential.
    [System.Collections.Specialized.OrderedDictionary] $refused = [ordered]@{}
    foreach ($credential in $Context.Credentials) {
        if ($pending.Count -eq 0) {
            break
        }
        [hashtable] $itemParameters = @{
            SnmpCredential = $credential
            Config         = $Context.Config
            LogQueue       = $Context.LogQueue
            Probe          = $true
        }
        [hashtable[]] $items = @(foreach ($item in $pending.Keys) { New-MiraSnmpWorkItem -Address $item @itemParameters })
        [hashtable] $workerParameters = @{
            Name          = 'SnmpWalk'
            InputObject   = $items
            ThrottleLimit = $Context.Config['Snmp']['ProbeThrottleLimit']
            Parallel      = [bool]$Context.Config['Parallel']
            Activity      = Get-MiraString -Key 'TEXT_PROGRESS_SNMP_PROBE'
        }
        Invoke-MiraWorker @workerParameters | ForEach-Object -Process {
            [pscustomobject] $result = $_
            [string] $resultAddress = $result.Address
            if (-not $pending.Contains($resultAddress)) {
                throw [System.Diagnostics.UnreachableException]::new("The worker 'SnmpWalk' returned a probe result for '$resultAddress', an address it was not given.")
            }
            [System.Collections.Generic.List[string]] $codes = $pending[$resultAddress]
            if ($result.Responded) {
                foreach ($code in $result.Errors) {
                    if (-not $codes.Contains($code)) { $codes.Add($code) }
                }
                $refused[$resultAddress] = $codes
            }
            if ($result.Responded -and @($result.Errors).Count -eq 0) {
                $pending.Remove($resultAddress)
                $refused.Remove($resultAddress)
                [pscustomobject]@{
                    Address    = $resultAddress
                    Credential = $credential
                    Varbinds   = [object[]]@($result.Varbinds)
                    EventCodes = $codes.ToArray()
                }
            } elseif ($result.Errors -ccontains 'SNMP_UNREACHABLE') {
                $pending.Remove($resultAddress)
            }
        }
    }

    foreach ($item in $refused.Keys) {
        [pscustomobject]@{
            Address    = $item
            Credential = $null
            Varbinds   = [object[]]@()
            EventCodes = $refused[$item].ToArray()
        }
    }
}
