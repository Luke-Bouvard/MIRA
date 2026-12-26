function New-MiraSnmpWorkItem {
    <#
    .SYNOPSIS
        Builds one work item for the SnmpWalk worker: one address, one credential, probe or walks.

    .DESCRIPTION
        The SnmpWalk worker (Private/Workers/SnmpWalk.ps1) runs in other runspaces, so it reads
        everything from its work item (plan section 5.6). This function is the one place that
        builds such an item, so the keys the worker reads are fixed here and checked by unit tests.

        Every item has the same keys: Mode, Address, Port, Credential, TimeoutMs, Retries,
        BackoffBaseMs, MaxRepetitions, DeviceTimeBudgetSeconds, MaxVarbindsPerDevice,
        MaxBytesPerDevice, ElapsedMs, VarbindCount, ByteCount, Root and LogQueue.

        * With -Probe the worker sends one GET for sysObjectID.0 with Snmp.ProbeTimeoutMs and no
          retries. For SNMPv3 an engine discovery comes first.
        * With -Root the worker walks each root, with Snmp.TimeoutMs per request, Snmp.Retries per
          walk with a backoff from Snmp.BackoffBaseMs, and Snmp.MaxRepetitions per bulk request.
          Snmp.DeviceTimeBudgetSeconds, Snmp.MaxVarbindsPerDevice and the limit of 16 MB are for the
          whole device. The provider walks a device with several items, so -ElapsedMs, -VarbindCount
          and -ByteCount tell what the earlier items used.

        The limit of 16 MB is fixed (decision 2026-12-23). 100 000 values of an ARP table take about
        3 MB, so only a faulty or hostile device reaches it with the default settings.

        The item carries the credential as it is: the worker converts its secrets to plain text
        right before it builds the SharpSnmpLib objects. The scope check is the caller's job: this
        function contacts nothing.

    .PARAMETER Address
        The IPv4 address of the device.

    .PARAMETER SnmpCredential
        The one credential to use, made by New-MiraSnmpCredential. The provider tries several
        credentials in order by building one item per credential.

    .PARAMETER Config
        The effective configuration (Get-MiraConfiguration). Only its Snmp section is read.

    .PARAMETER LogQueue
        The log queue of the scan, where the worker queues its entries.

    .PARAMETER Probe
        Builds a probe item.

    .PARAMETER Root
        Builds a walk item for these subtrees, as numeric OIDs such as 1.3.6.1.2.1.1.

    .PARAMETER ElapsedMs
        The time that earlier walk items of this device took, in milliseconds. The default is 0.

    .PARAMETER VarbindCount
        The number of varbinds that earlier walk items of this device returned. The default is 0.

    .PARAMETER ByteCount
        The size of those varbinds in bytes, as the worker counts it. The default is 0.

    .EXAMPLE
        New-MiraSnmpWorkItem -Address $target.Address -SnmpCredential $credential -Config $Context.Config -LogQueue $Context.LogQueue -Probe

        Builds the item that probes one address with one credential.

    .EXAMPLE
        New-MiraSnmpWorkItem -Address '198.18.1.11' -SnmpCredential $credential -Config $config -LogQueue $queue -Root '1.3.6.1.2.1.1', '1.3.6.1.2.1.31.1.1.1'

        Builds the item that walks the system group and ifXTable of one device.

    .OUTPUTS
        System.Collections.Hashtable
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object in memory and changes no state.')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3}\z', Options = 'None', ErrorMessage = 'Address "{0}" is not an IPv4 address such as 198.18.1.11.')]
        [string] $Address,

        [Parameter(Mandatory)]
        [PSTypeName('Mira.SnmpCredential')]
        [pscustomobject] $SnmpCredential,

        [Parameter(Mandatory)]
        [ValidateScript({ $_['Snmp'] -is [hashtable] }, ErrorMessage = 'The configuration has no Snmp section. Pass the result of Get-MiraConfiguration.')]
        [hashtable] $Config,

        # A new queue is empty, and a mandatory parameter refuses an empty collection without this.
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Concurrent.ConcurrentQueue[hashtable]] $LogQueue,

        [Parameter(Mandatory, ParameterSetName = 'Probe')]
        [switch] $Probe,

        [Parameter(Mandatory, ParameterSetName = 'Walk')]
        [ValidatePattern('\A[0-9]+(?:\.[0-9]+)+\z', Options = 'None', ErrorMessage = 'Root "{0}" is not a numeric OID such as 1.3.6.1.2.1.1.')]
        [string[]] $Root,

        [Parameter(ParameterSetName = 'Walk')]
        [ValidateRange(0, [long]::MaxValue)]
        [long] $ElapsedMs = 0,

        [Parameter(ParameterSetName = 'Walk')]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $VarbindCount = 0,

        [Parameter(ParameterSetName = 'Walk')]
        [ValidateRange(0, [long]::MaxValue)]
        [long] $ByteCount = 0
    )

    [hashtable] $snmp = $Config['Snmp']
    [bool] $isProbe = $PSCmdlet.ParameterSetName -eq 'Probe'
    if ($isProbe -and -not $Probe) {
        throw [System.Diagnostics.UnreachableException]::new('New-MiraSnmpWorkItem got -Probe:$false. Pass -Probe for a probe or -Root for walks.')
    }
    @{
        Mode                    = $isProbe ? 'Probe' : 'Walk'
        Address                 = $Address
        Port                    = [int]$snmp['Port']
        Credential              = $SnmpCredential
        TimeoutMs               = $isProbe ? [int]$snmp['ProbeTimeoutMs'] : [int]$snmp['TimeoutMs']
        Retries                 = $isProbe ? 0 : [int]$snmp['Retries']
        BackoffBaseMs           = [int]$snmp['BackoffBaseMs']
        MaxRepetitions          = [int]$snmp['MaxRepetitions']
        DeviceTimeBudgetSeconds = [int]$snmp['DeviceTimeBudgetSeconds']
        MaxVarbindsPerDevice    = [int]$snmp['MaxVarbindsPerDevice']
        MaxBytesPerDevice       = [long]16MB
        ElapsedMs               = $ElapsedMs
        VarbindCount            = $VarbindCount
        ByteCount               = $ByteCount
        Root                    = [string[]]@(if (-not $isProbe) { $Root })
        LogQueue                = $LogQueue
    }
}
