#Requires -Version 7.6
<#
.SYNOPSIS
    Records devices of the running lab as fixtures for the unit tests.
.DESCRIPTION
    Reads each device with the SnmpWalk worker of MIRA, and writes what the worker returned to
    lab-<device>.json in tests/Fixtures/snmp (plan section 7.3). A recording holds everything that the
    device gives below 1.3.6.1.2.1 and in the LLDP-MIB, also columns that MIRA does not read. The lab data
    is fixed, so a second recording of the same lab gives the same files.

    The fixtures without lab- in their name are written by hand and are never changed.

    The script writes nothing at all when one of the devices:
    * gave a value with MIRA-CANARY in it, because the lab secrets never go into tests/Fixtures;
    * gave no data, or only a part of it, such as the slow device of the lab.

    It contacts only addresses in 198.18.0.0/15 that are on mira-lab0, so nothing leaves this machine. It
    uses the default settings of MIRA, not those of the user, and only credentials that are canary values.

    With -WhatIf it still reads the devices and makes every check, and only writes no file.

    Run it in a new process, so that it uses the module as it is in src/. The lab must run:
    ./lab/Start-MiraLab.ps1 -Topology small
.PARAMETER Device
    The names of the devices in the lab topology. The default is one device of each kind in the small
    topology: the router, the core switch, a Linux server and a printer.
.PARAMETER OutputPath
    The folder for the files. It must exist. The default is tests/Fixtures/snmp.
.PARAMETER LabPath
    The folder of the lab, with credentials.psd1 and out/lab.manifest.json. The default is lab/.
.OUTPUTS
    The files that were written.
.EXAMPLE
    pwsh -NoProfile -File ./tests/Helpers/Export-MiraSnmpFixture.ps1

    Records the default devices again. git diff then shows what changed.
.EXAMPLE
    pwsh -NoProfile -File ./tests/Helpers/Export-MiraSnmpFixture.ps1 -Device dist-1 -OutputPath /tmp

    Records an SNMPv3 device to a file outside the repository.
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([System.IO.FileInfo])]
param(
    [ValidatePattern('\A[A-Za-z0-9-]+\z', ErrorMessage = '{0} is not the name of a lab device, such as core-1.')]
    [string[]] $Device = @('rtr-1', 'core-1', 'srv-1', 'prn-1'),

    [ValidateNotNullOrEmpty()]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../Fixtures/snmp'),

    [ValidateNotNullOrEmpty()]
    [string] $LabPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../lab')
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

if (-not $IsLinux) {
    throw 'The exporter runs only on Linux, because the lab does.'
}

Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.psm1')
# Not imported again when it is there: that would remove the mocks of the tests.
if (-not (Get-Module -Name (Get-MiraTestModuleName))) { Import-MiraTestModule }

# mib-2 and the LLDP-MIB: all that the lab devices have.
[string[]] $script:Root = @('1.3.6.1.2.1', '1.0.8802.1.1.2.1')

function Get-MiraFixtureEndpoint {
    # The first endpoint of the device, after the check that its address is one of this machine's lab.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [pscustomobject] $Manifest,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $PresentAddress
    )
    [object[]] $endpoints = @($Manifest.endpoints | Where-Object -Property device -CEQ -Value $Name)
    if ($endpoints.Count -eq 0) {
        throw "The lab topology $($Manifest.topology) has no SNMP device $Name."
    }
    [string] $address = $endpoints[0].address
    if ($address -cnotmatch '\A198\.1[89]\.[0-9]{1,3}\.[0-9]{1,3}\z') {
        throw "The address $address of $Name is outside the lab range 198.18.0.0/15."
    }
    if ($address -cnotin $PresentAddress) {
        throw "The lab does not run: $address of $Name is not on mira-lab0. Run: ./lab/Start-MiraLab.ps1 -Topology $($Manifest.topology)"
    }
    $endpoints[0]
}

function Get-MiraFixtureCredential {
    # The Mira.SnmpCredential for a credential name of the manifest. No message holds a secret.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [hashtable] $Account
    )
    [hashtable[]] $found = @(foreach ($set in $Account.Values) { $set.Values | Where-Object -FilterScript { $_['Name'] -ceq $Name } })
    if ($found.Count -ne 1) {
        throw "lab/credentials.psd1 must have the credential $Name once."
    }
    [hashtable] $parameters = @{}
    foreach ($key in $found[0].Keys) {
        if ($key -in 'Name', 'UserName', 'AuthProtocol', 'PrivacyProtocol') {
            $parameters[$key] = $found[0][$key]
            continue
        }
        # Every other key counts as a secret, however it is written: PowerShell ignores the case of a
        # parameter name and accepts a part of it. With a secret that is no canary value, the check of the
        # fixtures would find nothing.
        if (-not "$($found[0][$key])".StartsWith('MIRA-CANARY-', [System.StringComparison]::Ordinal)) {
            throw "$key of $Name in lab/credentials.psd1 does not start with MIRA-CANARY-."
        }
        $parameters[$key] = ConvertTo-MiraTestSecureString -Text $found[0][$key]
    }
    New-MiraSnmpCredential @parameters
}

function Read-MiraFixtureVarbind {
    # Everything that the device gives below the roots, as the worker returns it.
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Address,
        [Parameter(Mandatory)] [int] $Port,
        [Parameter(Mandatory)] [pscustomobject] $SnmpCredential
    )
    [pscustomobject] $result = & (Get-Module -Name (Get-MiraTestModuleName)) {
        param([string] $Address, [int] $Port, [pscustomobject] $SnmpCredential, [string[]] $Root)
        # Not Get-MiraConfiguration: the settings of the user must not change a fixture.
        [hashtable] $config = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $ExecutionContext.SessionState.Module.ModuleBase -ChildPath 'Data/defaults.psd1')
        $config['Snmp']['Port'] = $Port
        [hashtable] $itemParameters = @{
            Address        = $Address
            SnmpCredential = $SnmpCredential
            Config         = $config
            LogQueue       = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
            Root           = $Root
        }
        Invoke-MiraWorker -Name 'SnmpWalk' -InputObject (New-MiraSnmpWorkItem @itemParameters) -ThrottleLimit 1
    } -Address $Address -Port $Port -SnmpCredential $SnmpCredential -Root $script:Root

    if (@($result.Errors).Count -gt 0) {
        throw "$Name did not give all its data ($($result.Errors -join ', ')), so it cannot be a fixture."
    }
    if (@($result.Varbinds).Count -eq 0) {
        throw "$Name gave no data, so it cannot be a fixture."
    }
    $result.Varbinds
}

function ConvertTo-MiraFixtureJson {
    # The text of a fixture file: one varbind per line, so that a diff shows which value changed.
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [object[]] $Varbind
    )
    [string[]] $lines = @(
        foreach ($item in $Varbind) {
            [string[]] $values = @(
                foreach ($value in @($item.Oid, $item.Type, $item.Text, $item.Hex)) {
                    ConvertTo-Json -InputObject $value -EscapeHandling EscapeNonAscii
                }
            )
            [string] $line = '  {{ "Oid": {0}, "Type": {1}, "Text": {2}, "Hex": {3} }}' -f $values
            if ($line.Contains('MIRA-CANARY', [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "$Name gave a canary value in $($item.Oid). Lab secrets never go into a fixture (plan section 7.6)."
            }
            $line
        }
    )
    "[`n$($lines -join ",`n")`n]`n"
}

[string] $manifestPath = Join-Path -Path $LabPath -ChildPath 'out/lab.manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw 'The lab was never started. Run: ./lab/Start-MiraLab.ps1 -Topology small'
}
[string] $folder = (Resolve-Path -LiteralPath $OutputPath).ProviderPath
[pscustomobject] $manifest = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
[hashtable] $account = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $LabPath -ChildPath 'credentials.psd1')
[string[]] $showAddress = @('-j', 'addr', 'show')
[string[]] $present = @(& ip @showAddress | ConvertFrom-Json | Where-Object -Property ifname -CEQ -Value 'mira-lab0' | ForEach-Object -Process { $_.addr_info } | ForEach-Object -Process { $_.local })

# Every check runs before the first request, and every device is read before the first file is written.
[object[]] $plans = @(
    foreach ($name in $Device) {
        [pscustomobject] $endpoint = Get-MiraFixtureEndpoint -Name $name -Manifest $manifest -PresentAddress $present
        [pscustomobject]@{
            Name       = $name
            Address    = $endpoint.address
            Credential = Get-MiraFixtureCredential -Name $endpoint.credentials[0] -Account $account
        }
    }
)
[System.Collections.Specialized.OrderedDictionary] $files = [ordered]@{}
foreach ($plan in $plans) {
    [object[]] $varbinds = @(Read-MiraFixtureVarbind -Name $plan.Name -Address $plan.Address -Port $manifest.port -SnmpCredential $plan.Credential)
    $files[(Join-Path -Path $folder -ChildPath "lab-$($plan.Name).json")] = ConvertTo-MiraFixtureJson -Name $plan.Name -Varbind $varbinds
}
foreach ($path in $files.Keys) {
    if ($PSCmdlet.ShouldProcess($path, 'Write SNMP fixture')) {
        [System.IO.File]::WriteAllText($path, $files[$path])
        Get-Item -LiteralPath $path
    }
}
