# Tests of the lab data generator (plan section 7.2). They read the files it writes and start nothing:
# tests/Integration/LabData.Tests.ps1 loads the data in snmpsim.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:labFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab'
    $script:generator = Join-Path -Path $labFolder -ChildPath 'New-MiraLabData.ps1'
    $script:credentials = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $labFolder -ChildPath 'credentials.psd1')
    $script:community = $credentials['scan']['v2c']['Community']
    $script:otherCommunity = $credentials['other']['v2c']['Community']

    function Get-TestTopologyPath {
        param([string] $Name)
        Join-Path -Path $labFolder -ChildPath "topologies/$Name.json"
    }

    function Get-TestJson {
        param([string] $Path)
        [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
    }

    function Get-TestRelativeFile {
        # Every file of a folder, with / as separator, in a fixed order.
        param([string] $Path)
        [string[]] $files = @(Get-ChildItem -LiteralPath $Path -File -Recurse | ForEach-Object -Process {
                [System.IO.Path]::GetRelativePath($Path, $_.FullName).Replace('\', '/')
            })
        [array]::Sort($files, [System.StringComparer]::Ordinal)
        $files
    }

    function Get-TestRecord {
        # The records of a .snmprec file by OID, in the order of the file.
        param([string] $Path)
        $records = [ordered]@{}
        foreach ($line in ([System.IO.File]::ReadAllText($Path).TrimEnd("`n") -split "`n")) {
            $oid, $tag, $value = $line -split '\|', 3
            $records.Add($oid, [pscustomobject]@{ Tag = $tag; Value = $value })
        }
        $records
    }

    function Get-TestEndpointPath {
        # The data file that snmpsim reads for an endpoint, by the layout of plan section 7.2.
        param([System.Collections.IDictionary] $Endpoint, [string] $Folder, [string] $Community)
        $path = Join-Path -Path $Folder -ChildPath $Endpoint['dataPath']
        if ($Endpoint['process'] -ceq 'v2c') { $path = Join-Path -Path $path -ChildPath $Community }
        Join-Path -Path $path -ChildPath "$($Endpoint['transportId']).snmprec"
    }

    function Get-TestDeviceRecord {
        # The records of the first endpoint of a device.
        param([string] $Folder, [string] $Name)
        $manifest = Get-TestJson -Path (Join-Path -Path $Folder -ChildPath 'lab.manifest.json')
        $endpoint = @($manifest['endpoints'] | Where-Object -FilterScript { $_['device'] -ceq $Name })[0]
        $used = ($Name -ceq 'prn-2') ? $otherCommunity : $community
        Get-TestRecord -Path (Get-TestEndpointPath -Endpoint $endpoint -Folder $Folder -Community $used)
    }

    function Get-TestExpectedDevice {
        param([System.Collections.IDictionary] $Expected, [string] $Name)
        $Expected['devices'] | Where-Object -FilterScript { $_['name'] -ceq $Name }
    }

    function ConvertTo-TestSortKey {
        param([string] $Oid)
        @($Oid -split '\.' | ForEach-Object -Process { $_.PadLeft(10, '0') }) -join '.'
    }

    $script:output = @{}
    foreach ($name in @('small', 'small-v2', 'small-nolldp')) {
        $output[$name] = Join-Path -Path $TestDrive -ChildPath "out-$name"
        $null = & $generator -Topology (Get-TestTopologyPath -Name $name) -OutputPath $output[$name]
    }
    $script:manifest = Get-TestJson -Path (Join-Path -Path $output['small'] -ChildPath 'lab.manifest.json')
    $script:expected = Get-TestJson -Path (Join-Path -Path $output['small'] -ChildPath 'expected.json')
    $script:topology = Get-TestJson -Path (Get-TestTopologyPath -Name 'small')
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'lab/credentials.psd1' {
    It 'holds only canary values, and a different name for each credential' {
        $all = @(foreach ($set in @('scan', 'other')) { foreach ($version in @('v3', 'v2c')) { $credentials[$set][$version] } })
        $secrets = @(foreach ($credential in $all) { $credential['AuthPassword'], $credential['PrivacyPassword'], $credential['Community'] | Where-Object -FilterScript { $_ } })

        $secrets.Count | Should-Be 6
        @($secrets | Where-Object -FilterScript { -not $_.StartsWith('MIRA-CANARY-', [System.StringComparison]::Ordinal) }).Count | Should-Be 0
        Assert-MiraTestSequence -Actual @($all | ForEach-Object -Process { $_['Name'] }) -Expected @('lab-v3', 'lab-v2c', 'lab-v3-other', 'lab-v2c-other')
    }

    It 'differs between scan and other only in the password or community' {
        $credentials['other']['v3']['UserName'] | Should-BeString $credentials['scan']['v3']['UserName'] -CaseSensitive
        $credentials['other']['v3']['AuthPassword'] -ceq $credentials['scan']['v3']['AuthPassword'] | Should-BeFalse
        $otherCommunity -ceq $community | Should-BeFalse
    }
}

Describe 'lab.manifest.json' {
    It 'assigns every address that answers ping, and none that only the router knows' {
        $alive = @($topology['devices'] | Where-Object -FilterScript { $_['ping'] } | ForEach-Object -Process { $_['addresses'] })

        $manifest['addresses'].Count | Should-Be 39
        Assert-MiraTestSequence -Actual @($manifest['addresses'] | Sort-Object) -Expected @($alive | Sort-Object)
        Assert-MiraTestSequence -Actual $manifest['addresses'][0..2] -Expected @('198.18.1.1', '198.18.1.2', '198.18.1.11')
    }

    It 'lists the endpoints of both processes, numbered from 0 in each' {
        $actual = @($manifest['endpoints'] | ForEach-Object -Process {
                "$($_['process']) $($_['transportId'] -creplace '\A1\.3\.6\.1\.6\.1\.1\.') $($_['device']) $($_['address']) $($_['credentials'] -join '+')"
            })

        Assert-MiraTestSequence -Actual $actual -Expected @(
            'v2c 0 rtr-1 198.18.1.1 lab-v2c'
            'v2c 1 rtr-1 198.18.10.1 lab-v2c'
            'v2c 2 core-1 198.18.1.2 lab-v2c'
            'v2c 3 dist-2 198.18.1.12 lab-v2c'
            'v2c 4 acc-1 198.18.1.21 lab-v2c'
            'v2c 5 acc-3 198.18.1.23 lab-v2c'
            'v2c 6 acc-4 198.18.1.24 lab-v2c'
            'v2c 7 srv-1 198.18.20.11 lab-v2c'
            'v2c 8 srv-2 198.18.20.12 lab-v2c'
            'v2c 9 prn-1 198.18.11.50 lab-v2c'
            'v2c 10 prn-2 198.18.12.50 lab-v2c-other'
            'v3 0 dist-1 198.18.1.11 lab-v3'
            'v3 1 acc-2 198.18.1.22 lab-v3'
            'v3 2 acc-5 198.18.1.25 lab-v3-other+lab-v2c'
            'v3 3 acc-6 198.18.1.26 lab-v3+lab-v2c'
            'v3 4 srv-3 198.18.20.13 lab-v3-other'
        )
    }

    It 'names the topology, the port and the credentials of a scan' {
        $manifest['topology'] | Should-Be 'small'
        $manifest['port'] | Should-Be 1161
        Assert-MiraTestSequence -Actual $manifest['scanCredentials'] -Expected @('lab-v3', 'lab-v2c')
    }
}

Describe 'The files of snmpsim' {
    It 'have the layout of plan section 7.2, without a file that belongs to no endpoint' {
        $hash = [System.Convert]::ToHexStringLower([System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::ASCII.GetBytes($community)))
        $id = '1.3.6.1.6.1.1'
        [string[]] $wanted = @(
            foreach ($number in 0..9) { "v2c/$community/$id.$number.snmprec" }
            "v2c/$otherCommunity/$id.10.snmprec"
            "v3/dist-1/$id.0.snmprec"
            "v3/acc-2/$id.1.snmprec"
            "v3/acc-5/$id.2.snmprec"
            "v3/acc-5/$community.snmprec"
            "v3/acc-5/$hash/$id.2.snmprec"
            "v3/acc-6/$id.3.snmprec"
            "v3/acc-6/$community.snmprec"
            "v3/acc-6/$hash/$id.3.snmprec"
            "v3/srv-3/$id.4.snmprec"
        )
        [array]::Sort($wanted, [System.StringComparer]::Ordinal)

        Assert-MiraTestSequence -Actual @(Get-TestRelativeFile -Path (Join-Path -Path $output['small'] -ChildPath 'snmpsim')) -Expected $wanted
        foreach ($name in @('acc-5', 'acc-6')) {
            $path = Join-Path -Path $output['small'] -ChildPath "snmpsim/v3/$name/$community.snmprec"
            [System.IO.File]::ReadAllText($path) | Should-BeString "1.3.6.1.2.1.1.5.0|4|unmapped-endpoint`n" -CaseSensitive
        }
    }

    It 'list each OID once, in the order that snmpsim needs, with known types and only ASCII (<Name>)' -ForEach @(
        @{ Name = 'small' }
        @{ Name = 'small-v2' }
        @{ Name = 'small-nolldp' }
    ) {
        $folder = Join-Path -Path $output[$Name] -ChildPath 'snmpsim'
        foreach ($file in @(Get-TestRelativeFile -Path $folder)) {
            $text = [System.IO.File]::ReadAllText((Join-Path -Path $folder -ChildPath $file))
            $text | Should-MatchString '\A([0-9]+(\.[0-9]+)+\|(2|4|4x|4:delay|6|64|66|67)\|[\x20-\x7e]*\n)+\z' -CaseSensitive
            [string[]] $keys = @($text.TrimEnd("`n") -split "`n" | ForEach-Object -Process { ConvertTo-TestSortKey -Oid ($_ -split '\|')[0] })
            [string[]] $sorted = [System.Collections.Generic.SortedSet[string]]::new($keys, [System.StringComparer]::Ordinal)
            $keys -join ' ' | Should-BeString ($sorted -join ' ') -CaseSensitive
        }
    }

    It 'give a device with two addresses or two versions the same data everywhere' {
        $folder = Join-Path -Path $output['small'] -ChildPath 'snmpsim'
        foreach ($pattern in @("v2c/$community/1.3.6.1.6.1.1.[01].snmprec", 'v3/acc-5/*1.3.6.1.6.1.1.2.snmprec', 'v3/acc-6/*1.3.6.1.6.1.1.3.snmprec')) {
            $files = @(Get-TestRelativeFile -Path $folder | Where-Object -FilterScript { $_ -clike $pattern })
            $files.Count | Should-Be 2
            @($files | ForEach-Object -Process { (Get-FileHash -LiteralPath (Join-Path -Path $folder -ChildPath $_)).Hash } | Select-Object -Unique).Count | Should-Be 1
        }
    }
}

Describe 'The data of a device' {
    It 'shows the same MAC address in the router ARP table, the LLDP chassis id, the bridge address and one interface' {
        # Otherwise MIRA would find two devices (plan section 5.4).
        $router = Get-TestDeviceRecord -Folder $output['small'] -Name 'rtr-1'
        foreach ($device in @($topology['devices'] | Where-Object -FilterScript { $_['snmp'] })) {
            $records = Get-TestDeviceRecord -Folder $output['small'] -Name $device['name']
            $mac = $device['mac']
            @($records.Keys | Where-Object -FilterScript { $_.StartsWith('1.3.6.1.2.1.2.2.1.6.') -and $records[$_].Value -ceq $mac }).Count | Should-Be 1
            if ($device['kind'] -cne 'Printer') { $records['1.0.8802.1.1.2.1.3.2.0'].Value | Should-Be $mac }
            if ($device['kind'] -clike '*Switch') { $records['1.3.6.1.2.1.17.1.1.0'].Value | Should-Be $mac }
            if ($device['kind'] -cne 'Router') {
                @($router.Keys | Where-Object -FilterScript { $_ -cmatch "\A1\.3\.6\.1\.2\.1\.4\.35\.1\.4\.[0-9]+\.1\.4\.$([regex]::Escape($device['addresses'][0]))\z" -and $router[$_].Value -ceq $mac }).Count | Should-Be 1
            }
        }
    }

    It 'gives the router an ARP entry for every other device, and the virtual MAC address of the gateway' {
        $records = Get-TestDeviceRecord -Folder $output['small'] -Name 'rtr-1'
        $entries = @($records.Keys | Where-Object -FilterScript { $_.StartsWith('1.3.6.1.2.1.4.35.1.4.') })
        $found = @($entries | ForEach-Object -Process { ($_ -split '\.', 14)[13] })
        $others = @($topology['devices'] | Where-Object -FilterScript { $_['name'] -cne 'rtr-1' } | ForEach-Object -Process { $_['addresses'] })

        $entries.Count | Should-Be 55
        Assert-MiraTestSequence -Actual @($found | Sort-Object) -Expected @($others + '198.18.10.1' | Sort-Object)
        @($entries | Where-Object -FilterScript { $records[$_].Value -ceq '00005e00010a' }).Count | Should-Be 1
        $records['1.3.6.1.2.1.4.1.0'].Value | Should-Be '1'
        # No other device forwards or has such a table.
        foreach ($name in @('core-1', 'srv-1', 'prn-1')) {
            $other = Get-TestDeviceRecord -Folder $output['small'] -Name $name
            $other['1.3.6.1.2.1.4.1.0'].Value | Should-Be '2'
            @($other.Keys | Where-Object -FilterScript { $_.StartsWith('1.3.6.1.2.1.4.35.') }).Count | Should-Be 0
        }
    }

    It 'lists the addresses of the router with the interface and netmask of each' {
        $records = Get-TestDeviceRecord -Folder $output['small'] -Name 'rtr-1'

        foreach ($pair in @(@('198.18.1.1', '2'), @('198.18.10.1', '102'), @('198.18.11.1', '103'), @('198.18.12.1', '104'), @('198.18.20.1', '105'))) {
            $records["1.3.6.1.2.1.4.20.1.1.$($pair[0])"].Value | Should-Be $pair[0]
            $records["1.3.6.1.2.1.4.20.1.2.$($pair[0])"].Value | Should-Be $pair[1]
            $records["1.3.6.1.2.1.4.20.1.3.$($pair[0])"].Value | Should-Be '255.255.255.0'
        }
    }

    It 'numbers LLDP ports in another way than interfaces, as real devices do' {
        # MIRA must not take lldpRemLocalPortNum for an ifIndex (plan section 5.5).
        $records = Get-TestDeviceRecord -Folder $output['small'] -Name 'core-1'

        $records['1.0.8802.1.1.2.1.3.7.1.3.1'].Value | Should-Be 'Gi0/1'
        $records['1.3.6.1.2.1.31.1.1.1.1.101'].Value | Should-Be 'Gi0/1'
        $records.Contains('1.3.6.1.2.1.2.2.1.2.1') | Should-BeFalse
    }

    It 'shows each end of a link the other end' {
        $core = Get-TestDeviceRecord -Folder $output['small'] -Name 'core-1'
        $core['1.0.8802.1.1.2.1.4.1.1.5.0.1.1'].Value | Should-Be '00a0c9000300'
        $core['1.0.8802.1.1.2.1.4.1.1.7.0.1.1'].Value | Should-Be 'Gi0/1'
        $core['1.0.8802.1.1.2.1.4.1.1.9.0.1.1'].Value | Should-Be 'dist-1'
        $core['1.0.8802.1.1.2.1.4.1.1.7.0.4.1'].Value | Should-Be 'eth1'

        $distribution = Get-TestDeviceRecord -Folder $output['small'] -Name 'dist-1'
        $distribution['1.0.8802.1.1.2.1.4.1.1.5.0.1.1'].Value | Should-Be '00a0c9000200'
        $distribution['1.0.8802.1.1.2.1.4.1.1.9.0.1.1'].Value | Should-Be 'core-1'

        # The access point that no scan reaches.
        $access = Get-TestDeviceRecord -Folder $output['small'] -Name 'acc-2'
        $access['1.0.8802.1.1.2.1.4.1.1.5.0.2.1'].Value | Should-Be '00a0c9001600'
        $access['1.0.8802.1.1.2.1.4.1.1.12.0.2.1'].Value | Should-Be '1000'
    }

    It 'sends the malicious name as it is, also to the LLDP neighbor' {
        $name = '=HYPERLINK("http://x","y")</script><img src=x onerror=alert(1)>'
        $own = Get-TestDeviceRecord -Folder $output['small'] -Name 'acc-3'
        $neighbor = Get-TestDeviceRecord -Folder $output['small'] -Name 'dist-1'

        $own['1.3.6.1.2.1.1.5.0'].Value | Should-BeString $name -CaseSensitive
        $neighbor['1.0.8802.1.1.2.1.4.1.1.9.0.4.1'].Value | Should-BeString $name -CaseSensitive
    }

    It 'has no LLDP data without links' {
        foreach ($name in @('core-1', 'srv-1', 'rtr-1')) {
            $records = Get-TestDeviceRecord -Folder $output['small-nolldp'] -Name $name
            @($records.Keys | Where-Object -FilterScript { $_.StartsWith('1.0.8802.') }).Count | Should-Be 0
        }
        # A printer has none in any topology.
        $printer = Get-TestDeviceRecord -Folder $output['small'] -Name 'prn-1'
        @($printer.Keys | Where-Object -FilterScript { $_.StartsWith('1.0.8802.') }).Count | Should-Be 0
    }

    It 'writes a text that is not plain ASCII as bytes' {
        $changed = Get-TestJson -Path (Get-TestTopologyPath -Name 'small')
        $changed['devices'][1]['snmp']['sysDescr'] = "Schalter f$([char]0xFC)r B$([char]0xFC)ro"
        $changed['devices'][1]['snmp']['model'] = 'LS-900 '
        $path = Join-Path -Path $TestDrive -ChildPath 'umlaut.json'
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $changed -Depth 10))
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-umlaut'

        $null = & $generator -Topology $path -OutputPath $folder

        $records = Get-TestDeviceRecord -Folder $folder -Name 'core-1'
        $records['1.3.6.1.2.1.1.1.0'].Tag | Should-Be '4x'
        $records['1.3.6.1.2.1.1.1.0'].Value | Should-Be '536368616c7465722066c3bc722042c3bc726f'
        # snmpsim removes a space at the end of plain text.
        $records['1.3.6.1.2.1.47.1.1.1.1.13.1'].Value | Should-Be '4c532d39303020'
    }
}

Describe 'The slow device' {
    It 'is the only one that drops an answer, and only for its model' {
        $folder = Join-Path -Path $output['small'] -ChildPath 'snmpsim'
        $dropped = @(foreach ($file in @(Get-TestRelativeFile -Path $folder)) {
                $records = Get-TestRecord -Path (Join-Path -Path $folder -ChildPath $file)
                foreach ($oid in $records.Keys) { if ($records[$oid].Tag -cmatch ':') { "$file $oid $($records[$oid].Tag) $($records[$oid].Value)" } }
            })

        $dropped.Count | Should-Be 1
        $dropped[0] | Should-BeString "v2c/$community/1.3.6.1.6.1.1.6.snmprec 1.3.6.1.2.1.47.1.1.1.1.13.1 4:delay hexvalue=4c532d323030,wait=100000" -CaseSensitive
    }

    It 'keeps that record out of reach of every other walk' {
        # A bulk request reads past the end of its subtree, up to 100 records with the highest
        # Snmp.MaxRepetitions, and snmpsim drops the whole answer that would hold the record.
        [string[]] $oids = @((Get-TestDeviceRecord -Folder $output['small'] -Name 'acc-4').Keys)
        $record = [array]::IndexOf($oids, '1.3.6.1.2.1.47.1.1.1.1.13.1')
        $serial = [array]::IndexOf($oids, '1.3.6.1.2.1.47.1.1.1.1.11.1')

        $serial | Should-BeGreaterThan 0
        $record - $serial | Should-BeGreaterThan 100
        $record | Should-Be ($oids.Count - 1)
    }
}

Describe 'expected.json' {
    It 'lists the 55 devices of <Name>, and its counts' -ForEach @(
        @{ Name = 'small'; Links = 13; Unmanaged = 1; Mode = 'Hierarchical' }
        @{ Name = 'small-v2'; Links = 13; Unmanaged = 1; Mode = 'Hierarchical' }
        @{ Name = 'small-nolldp'; Links = 0; Unmanaged = 0; Mode = 'Free' }
    ) {
        $data = Get-TestJson -Path (Join-Path -Path $output[$Name] -ChildPath 'expected.json')

        $data['topology'] | Should-Be $Name
        $data['topologyMode'] | Should-Be $Mode
        $data['devices'].Count | Should-Be 55
        $data['links'].Count | Should-Be $Links
        $data['unmanagedNeighbors'].Count | Should-Be $Unmanaged
        $data['counts']['devices'] | Should-Be 55
        $data['counts']['snmpDevicesRead'] | Should-Be 13
        $data['counts']['unmanagedNeighbors'] | Should-Be $Unmanaged
        $data['counts']['links'] | Should-Be $Links
        $data['counts']['subnets'] | Should-Be 5
    }

    It 'gives each device its identity and level' {
        foreach ($device in $topology['devices']) {
            $found = Get-TestExpectedDevice -Expected $expected -Name $device['name']
            $found['mac'] | Should-Be $device['mac']
            $found['level'] | Should-Be $device['level']
            $found['ping'] | Should-Be $device['ping']
            Assert-MiraTestSequence -Actual $found['ipAddresses'] -Expected $device['addresses']
            # A device that gives no data shows only the address that the router knows.
            $count = $found['snmp']?['data'] ? $device['snmp']['ports'] + 1 : 1
            $found['macAddresses'].Count | Should-Be $count
            $found['macAddresses'][0] | Should-Be $device['mac']
        }
        # The virtual MAC address of the gateway identifies nothing.
        (Get-TestExpectedDevice -Expected $expected -Name 'rtr-1')['macAddresses'] -ccontains '00005e00010a' | Should-BeFalse
    }

    It 'expects version <Version>, errors "<Errors>" and codes "<Codes>" for <Name>' -ForEach @(
        @{ Name = 'rtr-1'; Version = 'V2c'; Errors = ''; Codes = '' }
        @{ Name = 'dist-1'; Version = 'V3'; Errors = ''; Codes = '' }
        @{ Name = 'acc-4'; Version = 'V2c'; Errors = 'SNMP_WALK_PARTIAL'; Codes = 'SNMP_WALK_PARTIAL' }
        @{ Name = 'acc-5'; Version = 'V2c'; Errors = 'SNMP_AUTH_FAILED'; Codes = 'SNMP_AUTH_FAILED' }
        @{ Name = 'acc-6'; Version = 'V3'; Errors = ''; Codes = '' }
        @{ Name = 'srv-3'; Version = $null; Errors = 'SNMP_AUTH_FAILED'; Codes = 'SNMP_AUTH_FAILED' }
        @{ Name = 'prn-2'; Version = $null; Errors = ''; Codes = 'SNMP_TIMEOUT' }
    ) {
        $snmp = (Get-TestExpectedDevice -Expected $expected -Name $Name)['snmp']

        $snmp['version'] | Should-Be $Version
        $snmp['errors'] -join ' ' | Should-Be $Errors
        $snmp['eventCodes'] -join ' ' | Should-Be $Codes
        ($null -eq $snmp['data']) | Should-Be ($null -eq $Version)
    }

    It 'describes what MIRA must read from a device' {
        $core = (Get-TestExpectedDevice -Expected $expected -Name 'core-1')['snmp']['data']
        $core['sysName'] | Should-Be 'core-1'
        $core['model'] | Should-Be 'LS-900'
        $core['serialNumber'] | Should-Be 'LAB000002'
        $core['role'] | Should-Be 'Switch'
        $core['chassisId'] | Should-Be '00a0c9000200'
        $core['interfaces'].Count | Should-Be 9
        $core['interfaces'][1]['alias'] | Should-Be 'to dist-1'
        # Port 8 has no cable. The device sends an empty alias, which counts as no value.
        $core['interfaces'][8]['alias'] | Should-BeNull
        $core['interfaces'][8]['operStatus'] | Should-Be 'Down'
        $core['neighbors'].Count | Should-Be 6

        $router = (Get-TestExpectedDevice -Expected $expected -Name 'rtr-1')['snmp']['data']
        $router['role'] | Should-Be 'Router'
        Assert-MiraTestSequence -Actual $router['subnets'] -Expected @('198.18.1.0/24', '198.18.10.0/24', '198.18.11.0/24', '198.18.12.0/24', '198.18.20.0/24')

        $server = (Get-TestExpectedDevice -Expected $expected -Name 'srv-1')['snmp']['data']
        $server['role'] | Should-Be 'Host'
        $server['model'] | Should-BeNull
        # With the loopback interface.
        $server['interfaces'].Count | Should-Be 3

        # The model is behind the dropped record, and the serial number is not.
        $slow = (Get-TestExpectedDevice -Expected $expected -Name 'acc-4')['snmp']['data']
        $slow['model'] | Should-BeNull
        $slow['serialNumber'] | Should-Be 'LAB000008'
    }

    It 'expects role <Role>, capabilities "<Capabilities>" and <Neighbors> neighbors for <Name> in <Lab>' -ForEach @(
        @{ Lab = 'small'; Name = 'acc-2'; Role = 'Switch'; Capabilities = 'Bridge'; Neighbors = 2; HasChassis = $true }
        @{ Lab = 'small'; Name = 'rtr-1'; Role = 'Router'; Capabilities = 'Router'; Neighbors = 1; HasChassis = $true }
        @{ Lab = 'small'; Name = 'srv-1'; Role = 'Host'; Capabilities = 'StationOnly'; Neighbors = 1; HasChassis = $true }
        @{ Lab = 'small'; Name = 'prn-1'; Role = 'Host'; Capabilities = ''; Neighbors = 0; HasChassis = $false }
        @{ Lab = 'small-nolldp'; Name = 'acc-2'; Role = 'Switch'; Capabilities = 'Bridge'; Neighbors = 0; HasChassis = $false }
        @{ Lab = 'small-nolldp'; Name = 'rtr-1'; Role = 'Router'; Capabilities = 'Router'; Neighbors = 0; HasChassis = $false }
        # Only LLDP tells the capabilities of a server.
        @{ Lab = 'small-nolldp'; Name = 'srv-1'; Role = 'Host'; Capabilities = ''; Neighbors = 0; HasChassis = $false }
    ) {
        $data = Get-TestJson -Path (Join-Path -Path $output[$Lab] -ChildPath 'expected.json')
        $device = Get-TestExpectedDevice -Expected $data -Name $Name
        $snmp = $device['snmp']['data']

        $snmp['role'] | Should-Be $Role
        $snmp['capabilities'] -join ' ' | Should-Be $Capabilities
        $snmp['neighbors'].Count | Should-Be $Neighbors
        $snmp['chassisId'] | Should-Be ($HasChassis ? $device['mac'] : $null)
        ($null -eq $device['level']) | Should-Be ($Lab -ceq 'small-nolldp')
    }

    It 'describes each LLDP neighbor of a device' {
        $neighbors = (Get-TestExpectedDevice -Expected $expected -Name 'acc-2')['snmp']['data']['neighbors']
        $texts = @($neighbors | ForEach-Object -Process { "$($_['localPort']) $($_['chassisId']) $($_['port']) $($_['sysName']) $($_['capabilities'] -join '+')" })

        Assert-MiraTestSequence -Actual $texts -Expected @(
            'Gi0/1 00a0c9000300 Gi0/3 dist-1 Bridge'
            'Gi0/2 00a0c9001600 eth1 ap-1 WlanAccessPoint'
        )
    }

    It 'names the ports of each link and the neighbor that no scan reaches' {
        $links = @($expected['links'] | ForEach-Object -Process { "$($_['from']) $($_['fromPort']) - $($_['to']) $($_['toPort'])" })

        $links -ccontains 'core-1 Gi0/1 - dist-1 Gi0/1' | Should-BeTrue
        $links -ccontains 'core-1 Gi0/6 - srv-3 eth1' | Should-BeTrue
        $links -ccontains 'acc-2 Gi0/2 - ap-1 eth1' | Should-BeTrue
        $expected['unmanagedNeighbors'][0]['name'] | Should-Be 'ap-1'
        $expected['unmanagedNeighbors'][0]['mac'] | Should-Be '00a0c9001600'
        $expected['unmanagedNeighbors'][0]['level'] | Should-Be 'Endpoint'
    }

    It 'gives each subnet its router and its number of devices' {
        $subnets = @($expected['subnets'] | ForEach-Object -Process { "$($_['cidr']) $($_['routers'] -join '+') $($_['devices'])" })

        Assert-MiraTestSequence -Actual $subnets -Expected @(
            '198.18.1.0/24 rtr-1 10', '198.18.10.0/24 rtr-1 15', '198.18.11.0/24 rtr-1 16', '198.18.12.0/24 rtr-1 14', '198.18.20.0/24 rtr-1 4'
        )
    }

    It 'leaves out a link that no readable device reports' {
        # core-1 without a usable credential: srv-3 gives no data either, so nothing shows their link.
        $changed = Get-TestJson -Path (Get-TestTopologyPath -Name 'small')
        $changed['devices'][1]['snmp']['accepts'] = @{ v2c = 'other' }
        $changed['devices'][5]['snmp']['accepts'] = @{ v2c = 'other' }
        $path = Join-Path -Path $TestDrive -ChildPath 'unread.json'
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $changed -Depth 10))
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-unread'

        $null = & $generator -Topology $path -OutputPath $folder

        $data = Get-TestJson -Path (Join-Path -Path $folder -ChildPath 'expected.json')
        @($data['links'] | Where-Object -FilterScript { $_['to'] -cin @('srv-3', 'ap-1') }).Count | Should-Be 0
        $data['links'].Count | Should-Be 11
        # acc-2, the only device that sees the access point, is not read.
        $data['unmanagedNeighbors'].Count | Should-Be 0
    }
}

Describe 'New-MiraLabData.ps1' {
    It 'writes no secret into a file: only names of files and folders hold the community' {
        foreach ($name in $output.Keys) {
            foreach ($file in @(Get-ChildItem -LiteralPath $output[$name] -File -Recurse)) {
                [System.IO.File]::ReadAllText($file.FullName) | Should-NotMatchString 'MIRA-CANARY'
            }
        }
    }

    It 'writes the same bytes each time, and leaves nothing of another topology' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-again'
        $changed = Get-TestJson -Path (Get-TestTopologyPath -Name 'small')
        # One device that speaks another version moves every later file.
        $changed['devices'][1]['snmp']['accepts'] = @{ v3 = 'scan' }
        $path = Join-Path -Path $TestDrive -ChildPath 'moved.json'
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $changed -Depth 10))
        $null = & $generator -Topology $path -OutputPath $folder
        # Not a file of the generator.
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'keep.txt') -Value 'keep'

        $null = & $generator -Topology (Get-TestTopologyPath -Name 'small') -OutputPath $folder

        $files = @(Get-TestRelativeFile -Path $folder | Where-Object -FilterScript { $_ -cne 'keep.txt' })
        Assert-MiraTestSequence -Actual $files -Expected @(Get-TestRelativeFile -Path $output['small'])
        foreach ($file in $files) {
            $again = (Get-FileHash -LiteralPath (Join-Path -Path $folder -ChildPath $file)).Hash
            $again | Should-Be (Get-FileHash -LiteralPath (Join-Path -Path $output['small'] -ChildPath $file)).Hash
        }
        Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath 'keep.txt') | Should-BeTrue
    }

    It 'returns the paths of what it wrote' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-return'

        $result = & $generator -Topology (Get-TestTopologyPath -Name 'small') -OutputPath $folder

        $result.Topology | Should-Be 'small'
        $result.ManifestPath | Should-Be (Join-Path -Path $folder -ChildPath 'lab.manifest.json')
        $result.ExpectedPath | Should-Be (Join-Path -Path $folder -ChildPath 'expected.json')
    }

    It 'refuses <Case> and keeps the old data' -ForEach @(
        @{ Case = 'a file that the schema refuses'; Message = '*does not match lab/schema/topology.v1.schema.json*'; Change = { param($t) $t['devices'][1]['addresses'] = @('10.0.0.1') } }
        @{ Case = 'a subnet that is no network address'; Message = '*198.18.1.5/24 is not a network address*'; Change = { param($t) $t['subnets'][0]['cidr'] = '198.18.1.5/24' } }
        @{ Case = 'subnets that overlap'; Message = '*198.18.1.0/25 overlaps 198.18.1.0/24*'; Change = { param($t) $t['subnets'] += @{ cidr = '198.18.1.0/25'; use = 'Users' } } }
        @{ Case = 'an address outside the subnets'; Message = '*core-1: 198.19.0.1 is not a host address of a listed subnet*'; Change = { param($t) $t['devices'][1]['addresses'] = @('198.19.0.1'); $t['devices'][1]['snmp']['addresses'] = @('198.19.0.1') } }
        @{ Case = 'a broadcast address'; Message = '*core-1: 198.18.1.255 is not a host address of a listed subnet*'; Change = { param($t) $t['devices'][1]['addresses'] = @('198.18.1.255'); $t['devices'][1]['snmp']['addresses'] = @('198.18.1.255') } }
        @{ Case = 'an address of two devices'; Message = '*198.18.1.1 is used more than once*'; Change = { param($t) $t['devices'][1]['addresses'] = @('198.18.1.1'); $t['devices'][1]['snmp']['addresses'] = @('198.18.1.1') } }
        @{ Case = 'a MAC address of two devices'; Message = '*00a0c9000100 is used more than once*'; Change = { param($t) $t['devices'][1]['mac'] = '00a0c9000100' } }
        @{ Case = 'a name of two devices'; Message = '*rtr-1 is used more than once*'; Change = { param($t) $t['devices'][2]['name'] = 'rtr-1' } }
        @{ Case = 'an SNMP address that the device does not have'; Message = '*core-1: 198.18.1.99 is not one of its addresses*'; Change = { param($t) $t['devices'][1]['snmp']['addresses'] = @('198.18.1.99') } }
        @{ Case = 'a virtual gateway on a foreign address'; Message = '*rtr-1: 198.18.10.9 is not one of its addresses*'; Change = { param($t) $t['devices'][0]['virtualGateways'][0]['address'] = '198.18.10.9' } }
        @{ Case = 'more addresses than ports'; Message = '*rtr-1: 5 addresses need at least 5 ports*'; Change = { param($t) $t['devices'][0]['snmp']['ports'] = 4 } }
        @{ Case = 'an SNMP device that does not answer ping'; Message = '*core-1: a device with SNMP must answer ping*'; Change = { param($t) $t['devices'][1]['ping'] = $false } }
        @{ Case = 'a slow device without a model'; Message = '*acc-4: a slow device needs a model*'; Change = { param($t) $t['devices'][7]['snmp']['model'] = $null } }
        @{ Case = 'a hidden host that no router knows'; Message = '*host-40: no router that the scan can read has an address in the subnet of 198.18.13.1*'; Change = { param($t) $t['subnets'] += @{ cidr = '198.18.13.0/24'; use = 'Users' }; $t['devices'][54]['addresses'] = @('198.18.13.1') } }
        @{ Case = 'a host that answers ping, but whose MAC address no router knows'; Message = '*host-01: no router that the scan can read*'; Change = { param($t) $t['subnets'] += @{ cidr = '198.18.13.0/24'; use = 'Users' }; $t['devices'][15]['addresses'] = @('198.18.13.1') } }
        @{ Case = 'a router that the scan cannot read'; Message = '*srv-3: no router that the scan can read*'; Change = { param($t) $t['devices'][0]['snmp']['accepts'] = @{ v2c = 'other' } } }
        @{ Case = 'a link to an unknown device'; Message = '*core-1:1-nobody:1: nobody cannot have a link*'; Change = { param($t) $t['links'][0]['to'] = 'nobody' } }
        @{ Case = 'a link to a printer'; Message = '*core-1:1-prn-1:1: prn-1 cannot have a link*'; Change = { param($t) $t['links'][0]['to'] = 'prn-1' } }
        @{ Case = 'a link to a port that the device does not have'; Message = '*core-1 has no port 9*'; Change = { param($t) $t['links'][0]['fromPort'] = 9 } }
        @{ Case = 'two links on one port'; Message = '*port 1 of core-1 has more than one link*'; Change = { param($t) $t['links'][1]['fromPort'] = 1 } }
    ) {
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-refused'
        $null = [System.IO.Directory]::CreateDirectory($folder)
        [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath 'expected.json'), 'old')
        $changed = Get-TestJson -Path (Get-TestTopologyPath -Name 'small')
        & $Change $changed
        $path = Join-Path -Path $TestDrive -ChildPath 'refused.json'
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $changed -Depth 10))

        { & $generator -Topology $path -OutputPath $folder } | Should-Throw -ExceptionMessage $Message

        [System.IO.File]::ReadAllText((Join-Path -Path $folder -ChildPath 'expected.json')) | Should-Be 'old'
    }

    It 'refuses the large topology, which is written as a snapshot from P9.5 on' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-large'

        { & $generator -Topology (Get-TestTopologyPath -Name 'large') -OutputPath $folder } | Should-Throw -ExceptionMessage '*large*only counts*P9.5*'

        Test-Path -LiteralPath $folder | Should-BeFalse
    }

    It 'refuses to delete a folder snmpsim that it did not write' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-foreign'
        $foreign = Join-Path -Path $folder -ChildPath 'snmpsim/setup.py'
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($foreign))
        [System.IO.File]::WriteAllText($foreign, 'foreign')

        { & $generator -Topology (Get-TestTopologyPath -Name 'small') -OutputPath $folder } | Should-Throw -ExceptionMessage '*snmpsim*setup.py*not written by this script*'

        Assert-MiraTestSequence -Actual @(Get-TestRelativeFile -Path $folder) -Expected @('snmpsim/setup.py')
    }

    It 'refuses <Case> in the credentials, without showing it' -ForEach @(
        @{ Case = 'a user name that adds an option to snmpsim'; Message = '*scan.v3.UserName*letters, digits and hyphens*'; Old = 'mira-lab'; New = 'x --plain-secret=1' }
        @{ Case = 'a real community'; Message = '*scan.v2c.Community*MIRA-CANARY-*'; Old = 'MIRA-CANARY-lab-community'; New = 'plain-secret' }
        @{ Case = 'a real password'; Message = '*other.v3.AuthPassword*MIRA-CANARY-*'; Old = 'MIRA-CANARY-lab-v3-other-auth'; New = 'plain-secret' }
        @{ Case = 'a community that is no file name'; Message = '*scan.v2c.Community*MIRA-CANARY-*'; Old = 'MIRA-CANARY-lab-community'; New = 'MIRA-CANARY-plain-secret/../x' }
        @{ Case = 'the same community twice'; Message = '*v2c*scan*other*same*'; Old = 'MIRA-CANARY-lab-other-community'; New = 'MIRA-CANARY-lab-community' }
        @{ Case = 'the same password twice'; Message = '*v3*scan*other*same*'; Old = 'MIRA-CANARY-lab-v3-other-auth'; New = 'MIRA-CANARY-lab-v3-auth' }
    ) {
        $text = [System.IO.File]::ReadAllText((Join-Path -Path $labFolder -ChildPath 'credentials.psd1'))
        $path = Join-Path -Path $TestDrive -ChildPath 'credentials.psd1'
        [System.IO.File]::WriteAllText($path, $text.Replace("'$Old'", "'$New'"))
        $folder = Join-Path -Path $TestDrive -ChildPath 'out-credentials'

        $thrown = { & $generator -Topology (Get-TestTopologyPath -Name 'small') -OutputPath $folder -AccountPath $path } | Should-Throw -ExceptionMessage $Message

        "$thrown" | Should-NotMatchString 'secret|lab-community|v3-auth'
        Test-Path -LiteralPath $folder | Should-BeFalse
    }
}
