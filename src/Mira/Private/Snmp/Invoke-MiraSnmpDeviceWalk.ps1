function Invoke-MiraSnmpDeviceWalk {
    <#
    .SYNOPSIS
        Reads the devices that answered the probe, and returns each as a partial device.

    .DESCRIPTION
        Walks every device in the steps of Get-MiraSnmpWalkRoot (plan section 5.6): the system group
        with the OIDs of generic.json, then what its vendor profile names, then the old ARP table of
        a router whose new one is empty. The devices take each step together, up to
        Snmp.ThrottleLimit at once, and a device is returned as soon as it has no step left.

        After the first step the function selects the vendor profile by sysObjectID and logs it
        (VENDOR_PROFILE_SELECTED). When the walk of the system group failed, the sysObjectID of the
        probe counts.

        The time budget and the data limits are for the whole device, so each step gets what the
        earlier ones used. SNMP_WALK_PARTIAL means that one table failed, and the next step still
        runs. After any other code no further step runs, and the device keeps what it has.

        A device that accepted no credential is not walked. It is returned with its address and its
        event codes, because its answer shows that there is a host.

        Returns what ConvertTo-MiraSnmpDevice returns: Device and Neighbors.

    .PARAMETER Responder
        The objects of Invoke-MiraSnmpProbe.

    .PARAMETER Context
        The Mira.ScanContext of the scan: its Config, Scope and LogQueue are used.

    .EXAMPLE
        Invoke-MiraSnmpDeviceWalk -Responder @(Invoke-MiraSnmpProbe -Address $addresses -Context $context) -Context $context

        Reads every device that answered.

    .EXAMPLE
        (Invoke-MiraSnmpDeviceWalk -Responder $responders -Context $context).Neighbors.IpAddress

        Returns the addresses in scope that the routers among them know.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Responder,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.ScanContext')]
        [pscustomobject] $Context
    )

    # What is known of each device that is being walked, by address.
    [System.Collections.Specialized.OrderedDictionary] $states = [ordered]@{}
    foreach ($item in $Responder) {
        if ($null -eq $item.Credential) {
            [hashtable] $refusedParameters = @{
                Address       = $item.Address
                SnmpVersion   = ''
                Varbind       = @()
                VendorProfile = $null
                Scope         = $Context.Scope
            }
            ConvertTo-MiraSnmpDevice @refusedParameters -EventCode $item.EventCodes
            continue
        }
        [pscustomobject] $generic = Select-MiraVendorProfile -SysObjectId $null
        $states[$item.Address] = [pscustomobject]@{
            Address       = $item.Address
            Credential    = $item.Credential
            ProbeVarbinds = $item.Varbinds
            Varbinds      = [System.Collections.Generic.List[object]]::new()
            EventCodes    = [System.Collections.Generic.List[string]]::new([string[]]$item.EventCodes)
            VendorProfile = $null
            ElapsedMs     = [long]0
            ByteCount     = [long]0
            Walked        = [System.Collections.Generic.List[string]]::new()
            Roots         = [string[]]@(Get-MiraSnmpWalkRoot -Oid $generic.Oids -ExtraWalk @() -Varbind @() -Walked @())
        }
    }

    while ($states.Count -gt 0) {
        [hashtable[]] $items = @(
            foreach ($state in $states.Values) {
                [hashtable] $itemParameters = @{
                    Address        = $state.Address
                    SnmpCredential = $state.Credential
                    Config         = $Context.Config
                    LogQueue       = $Context.LogQueue
                    Root           = $state.Roots
                    ElapsedMs      = $state.ElapsedMs
                    VarbindCount   = $state.Varbinds.Count
                    ByteCount      = $state.ByteCount
                }
                New-MiraSnmpWorkItem @itemParameters
            }
        )
        [hashtable] $workerParameters = @{
            Name          = 'SnmpWalk'
            InputObject   = $items
            ThrottleLimit = $Context.Config['Snmp']['ThrottleLimit']
            Parallel      = [bool]$Context.Config['Parallel']
            Activity      = Get-MiraString -Key 'TEXT_PROGRESS_SNMP_WALK'
        }
        # A pipeline, not foreach: a finished device leaves the memory while the others still run.
        Invoke-MiraWorker @workerParameters | ForEach-Object -Process {
            [pscustomobject] $result = $_
            [string] $address = $result.Address
            if (-not $states.Contains($address)) {
                throw [System.Diagnostics.UnreachableException]::new("The worker 'SnmpWalk' returned a walk result for '$address', an address it was not given.")
            }
            [pscustomobject] $state = $states[$address]
            $state.Varbinds.AddRange([object[]]@($result.Varbinds))
            $state.ElapsedMs += $result.ElapsedMs
            $state.ByteCount += $result.ByteCount
            $state.Walked.AddRange([string[]]$state.Roots)
            foreach ($code in $result.Errors) {
                if (-not $state.EventCodes.Contains($code)) { $state.EventCodes.Add($code) }
            }

            if ($null -eq $state.VendorProfile) {
                [pscustomobject] $generic = Select-MiraVendorProfile -SysObjectId $null
                # Untyped: $null means that the device gave no sysObjectID.
                $sysObjectId = (ConvertFrom-MiraSnmpSystem -Varbind $state.Varbinds -Oid $generic.Oids).SysObjectId
                if ($null -eq $sysObjectId) {
                    $sysObjectId = (ConvertFrom-MiraSnmpSystem -Varbind $state.ProbeVarbinds -Oid $generic.Oids).SysObjectId
                    if ($null -ne $sysObjectId) {
                        $state.Varbinds.AddRange([object[]]$state.ProbeVarbinds)
                    }
                }
                $state.VendorProfile = Select-MiraVendorProfile -SysObjectId $sysObjectId
                [object[]] $profileArguments = @($address, $state.VendorProfile.Name, $sysObjectId)
                Write-MiraLog -EventCode 'VENDOR_PROFILE_SELECTED' -ArgumentList $profileArguments -Target $address -Provider 'Snmp'
            }

            [bool] $canContinue = @($result.Errors | Where-Object -FilterScript { $_ -cne 'SNMP_WALK_PARTIAL' }).Count -eq 0
            [hashtable] $rootParameters = @{
                Oid       = $state.VendorProfile.Oids
                ExtraWalk = $state.VendorProfile.ExtraWalks
                Varbind   = $state.Varbinds
                Walked    = $state.Walked
            }
            $state.Roots = [string[]]@(if ($canContinue) { Get-MiraSnmpWalkRoot @rootParameters })
            if ($state.Roots.Count -eq 0) {
                $states.Remove($address)
                [hashtable] $deviceParameters = @{
                    Address       = $address
                    SnmpVersion   = $state.Credential.Version
                    Varbind       = $state.Varbinds
                    VendorProfile = $state.VendorProfile
                    Scope         = $Context.Scope
                }
                ConvertTo-MiraSnmpDevice @deviceParameters -EventCode $state.EventCodes
            }
        }
    }
}
