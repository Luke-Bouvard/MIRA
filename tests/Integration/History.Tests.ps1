# Integration test of the scan history against the generated lab (plan sections 5.7, 5.8, 7.2 and 7.6). It
# scans the topology small, changes the lab into small-v2, scans again, and compares the two stored scans
# with Compare-MiraScan. The result must hold exactly the changes that the description of
# lab/topologies/small-v2.json names, except the move of acc-1: that shows only in links, which
# New-MiraTopology (P7.1) builds. P7.3 adds them here (decision 2026-12-30).
#
# Linux only. Needs snmpsim from lab/requirements.txt in .venv and the limited sudo for mira-lab0.
# Sends ping and SNMP only to the subnets of the lab, on mira-lab0. It uses the lab in lab/out. Afterwards
# it starts the topology that ran before, or stops the lab when none did.
#
# Run it with ./build/build.ps1 -Task IntegrationTest, or alone:
#   Invoke-Pester -Path ./tests/Integration/History.Tests.ps1 -Output Detailed

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:labFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab'

    $script:earlierTopology = $null
    # The files in lab/out stay after Stop-MiraLab.ps1, so only the snmpsim processes show that the lab runs.
    if ($IsLinux -and @(Get-Process | Where-Object -FilterScript { "$($_.CommandLine)".Contains("--cache-dir=$labFolder/out/cache-") }).Count -gt 0) {
        $script:earlierTopology = ([System.IO.File]::ReadAllText("$labFolder/out/lab.manifest.json") | ConvertFrom-Json).topology
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
    if ($earlierTopology) {
        $null = & "$labFolder/Start-MiraLab.ps1" -Topology $earlierTopology
    } elseif ($IsLinux) {
        & "$labFolder/Stop-MiraLab.ps1"
    }
}

Describe 'Compare-MiraScan after the small lab became small-v2' -Skip:(-not $IsLinux) {
    BeforeAll {
        # Checked before the first scan: with another secret, the canary search below would find nothing.
        $scanSet = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $labFolder -ChildPath 'credentials.psd1'))['scan']
        $v3 = $scanSet['v3']
        $v2c = $scanSet['v2c']
        foreach ($secret in @($v3['AuthPassword'], $v3['PrivacyPassword'], $v2c['Community'])) {
            if (-not "$secret".StartsWith('MIRA-CANARY-', [System.StringComparison]::Ordinal)) {
                throw 'A credential in lab/credentials.psd1 does not start with MIRA-CANARY-.'
            }
        }
        [hashtable] $v3Parameters = @{
            Name            = $v3['Name']
            UserName        = $v3['UserName']
            AuthProtocol    = $v3['AuthProtocol']
            AuthPassword    = ConvertTo-MiraTestSecureString -Text $v3['AuthPassword']
            PrivacyProtocol = $v3['PrivacyProtocol']
            PrivacyPassword = ConvertTo-MiraTestSecureString -Text $v3['PrivacyPassword']
        }
        [pscustomobject[]] $script:credentials = @(
            New-MiraSnmpCredential @v3Parameters
            New-MiraSnmpCredential -Name $v2c['Name'] -Community (ConvertTo-MiraTestSecureString -Text $v2c['Community'])
        )

        # Everything that the scans and the comparison write, for the canary search.
        $script:streams = [System.Collections.Generic.List[object]]::new()

        function Invoke-TestLabScan {
            # Starts the lab with a topology, scans it and stores the scan. Start-MiraLab.ps1 has checked that
            # no packet can leave this machine: the blackhole route is there, and no other route covers a part
            # of the range. Returns the scan id and the number of devices that the scan must find.
            param([string] $Topology)
            $lab = & "$labFolder/Start-MiraLab.ps1" -Topology $Topology
            $manifest = [System.IO.File]::ReadAllText($lab.ManifestPath) | ConvertFrom-Json
            $expected = [System.IO.File]::ReadAllText($lab.ExpectedPath) | ConvertFrom-Json
            [string[]] $subnets = @($expected.subnets.cidr)
            foreach ($subnet in $subnets) {
                if ($subnet -cnotmatch '\A198\.1[89]\.') { throw "$subnet is outside the lab range 198.18.0.0/15." }
            }
            $run = @{}
            [hashtable] $scanParameters = @{
                Subnet         = $subnets
                SnmpCredential = $credentials
                Port           = [int]$manifest.port
                Run            = $run
            }
            # Steps 0 to 5 and step 7 of the scan pipeline (plan section 5.1), without the lock of the data
            # store, until Start-MiraScan runs them.
            [object[]] $output = @(InModuleScope $MiraModuleName -Parameters $scanParameters {
                    param([string[]] $Subnet, [pscustomobject[]] $SnmpCredential, [int] $Port, [hashtable] $Run)
                    # Without these the canary search would not see what -Verbose and -Debug show.
                    $VerbosePreference = 'Continue'
                    $DebugPreference = 'Continue'
                    [hashtable] $config = Get-MiraConfiguration
                    $config['Snmp']['Port'] = $Port
                    [datetimeoffset] $started = [datetimeoffset]::UtcNow
                    [string] $startedAt = $started.UtcDateTime.ToString('o')
                    [string] $scanId = New-MiraScanId -StartedAt $started
                    [hashtable] $contextParameters = @{
                        ScanId         = $scanId
                        Config         = $config
                        LogQueue       = Open-MiraLog -ScanId $scanId -Level 'Debug'
                        SnmpCredential = $SnmpCredential
                        Scope          = Resolve-MiraScope -Subnet $Subnet -MaxAddressCount 65536
                    }
                    try {
                        [pscustomobject] $context = New-MiraScanContext @contextParameters
                        [object[]] $inScope = @(New-MiraTarget -Address @(Get-MiraScopeAddress -Scope $context.Scope) -Source 'Scope')
                        [object[]] $alive = @(Invoke-MiraIcmpProvider -Target $inScope -Context $context)
                        [object[]] $local = @(Invoke-MiraArpProvider -Target $inScope -Context $context)
                        # The first SNMP pass gets the addresses that answered ping or have a local ARP entry.
                        [string[]] $aliveAddresses = @($alive.PrimaryIp)
                        [string[]] $localAddresses = @($local | ForEach-Object -Process { $_.PrimaryIp } | Where-Object -FilterScript { $_ -cnotin $aliveAddresses } | Sort-Object -Unique)
                        [object[]] $known = @(
                            New-MiraTarget -Address $aliveAddresses -Source 'Icmp'
                            if ($localAddresses.Count -gt 0) { New-MiraTarget -Address $localAddresses -Source 'Arp' }
                        )
                        [object[]] $answers = @(Invoke-MiraSnmpProvider -Target $known -Context $context)
                        [hashtable] $snapshotParameters = @{
                            ScanId         = $scanId
                            StartedAt      = $startedAt
                            FinishedAt     = [datetime]::UtcNow.ToString('o')
                            Scope          = $context.Scope
                            SnmpEnabled    = $true
                            SnmpCredential = $SnmpCredential
                            # Start-MiraScan counts these in the log. The comparison does not read them.
                            WarningCount   = 0
                            ErrorCount     = 0
                            # No levels and no links yet.
                            TopologyMode   = 'Free'
                            Device         = @(Merge-MiraDevice -Partial @($alive + $local + $answers) -LastSeen $startedAt)
                        }
                        $null = & (Get-MiraStorage -Name $config.Storage.Backend).Save -Snapshot (New-MiraSnapshot @snapshotParameters)
                    } finally {
                        Close-MiraLog
                    }
                    $Run['ScanId'] = $scanId
                } *>&1)
            $streams.AddRange($output)
            [pscustomobject]@{ ScanId = $run['ScanId']; DeviceCount = $expected.counts.devices }
        }

        $script:first = Invoke-TestLabScan -Topology 'small'
        $script:second = Invoke-TestLabScan -Topology 'small-v2'

        # As a user runs it: without ids, so it must find both scans itself.
        [object[]] $script:comparison = @(Compare-MiraScan -Verbose -Debug *>&1)
        $streams.AddRange($comparison)
        $script:diff = $comparison | Where-Object -FilterScript { $_.PSTypeNames -ccontains 'Mira.ScanDiff' }
    }

    It 'compares the latest scan with the one before, without a warning' {
        @($diff).Count | Should-Be 1
        $diff.ReferenceScanId | Should-BeString $first.ScanId -CaseSensitive
        $diff.DifferenceScanId | Should-BeString $second.ScanId -CaseSensitive
        @($comparison | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] -or $_ -is [System.Management.Automation.ErrorRecord] }).Count | Should-Be 0
    }

    It 'reads two scans that found every device of their topology' {
        # Without this, a device that both scans missed would not show.
        [object[]] $scans = @(Get-MiraScan)

        Assert-MiraTestSequence -Actual @($scans.ScanId) -Expected @($second.ScanId, $first.ScanId)
        Assert-MiraTestSequence -Actual @($scans.DevicesFound) -Expected @($second.DeviceCount, $first.DeviceCount)
    }

    It 'gives exactly the expected added, removed and changed devices, with a new IP address on the same MAC address as changed' {
        [string[]] $found = @(foreach ($change in @($diff.Added) + @($diff.Removed) + @($diff.Changed)) {
                "$($change.ChangeType) $($change.DeviceId) $($change.DisplayName)"
                foreach ($property in $change.Properties) { "  $($property.Name): $($property.Old) -> $($property.New)" }
            })

        # Written by hand from the topologies. A host has no name, so MIRA shows its address.
        Assert-MiraTestSequence -Actual $found -Expected @(
            # host-41 and host-20
            'Added mac:00a0c9014100 198.18.12.141'
            'Removed mac:00a0c9012000 198.18.12.120'
            'Changed mac:00a0c9001100 srv-1'
            '  Rebooted: 8640000 -> 3600'
            'Changed mac:00a0c9001400 prn-1'
            '  Description: Lab Printer LP-30, Firmware 2.1.0 -> Lab Printer LP-30, Firmware 2.2.0'
            # host-10
            'Changed mac:00a0c9011000 198.18.11.210'
            '  IpAddresses: 198.18.11.110 -> 198.18.11.210'
        )
    }

    It 'leaves no secret in the result, the data root, the streams or $Error' {
        # Not empty, so that the search does not pass on nothing.
        foreach ($type in @([System.Management.Automation.VerboseRecord], [System.Management.Automation.DebugRecord], [System.Management.Automation.WarningRecord])) {
            @($streams | Where-Object -FilterScript { $_ -is $type }).Count | Should-BeGreaterThan 0
        }
        [System.IO.FileInfo[]] $files = @(Get-ChildItem -LiteralPath $env:MIRA_HOME -File -Recurse -Force)
        foreach ($extension in @('.json', '.jsonl')) {
            @($files | Where-Object -FilterScript { $_.Extension -ceq $extension -and $_.Length -gt 0 }).Count | Should-Be 2
        }
        [string[]] $texts = @(
            ConvertTo-Json -InputObject $diff -Depth 6
            foreach ($file in $files) { [System.IO.File]::ReadAllText($file.FullName) }
            # The width keeps Out-String from splitting a long value over two lines.
            $streams | Format-List -Property * -Force | Out-String -Width 100000
            foreach ($record in $global:Error.ToArray()) {
                $record | Format-List -Property * -Force | Out-String -Width 100000
                if ($record -is [System.Management.Automation.ErrorRecord]) {
                    $record.Exception | Format-List -Property * -Force | Out-String -Width 100000
                }
            }
        )

        foreach ($text in $texts) {
            $text.Contains('MIRA-CANARY', [System.StringComparison]::Ordinal) | Should-BeFalse
        }
    }
}
