# Parser tests of the system group, ipForwarding and the bridge address (P3.2), with the fixtures of
# tests/Fixtures/snmp and single varbinds. No test uses the network (plan section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:properties = @(
        'Description', 'SysObjectId', 'UptimeSeconds', 'Contact', 'Name', 'Location', 'Capabilities', 'HasServices', 'IpForwarding', 'BaseMacAddress', 'DecodeErrors'
    )
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraSnmpSystem with fixtures' {
    It 'reads every value of the switch' {
        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind (Get-MiraTestSnmpFixture -Name 'switch')

        Assert-MiraTestSequence -Actual @($system.PSObject.Properties.Name) -Expected $script:properties
        $system.Description | Should-Be 'Example Switch Software, Version 1.0'
        $system.SysObjectId | Should-Be '1.3.6.1.4.1.32473.1.1'
        $system.UptimeSeconds | Should-Be 1234
        $system.Contact | Should-Be 'lab@example.invalid'
        $system.Name | Should-Be 'core1'
        $system.Location | Should-Be "Z$([char]0xFC)rich, rack 1"
        Assert-MiraTestSequence -Actual $system.Capabilities -Expected @('Bridge', 'Router')
        $system.IpForwarding | Should-BeTrue
        $system.BaseMacAddress | Should-Be '00005e005300'
        Assert-MiraTestSequence -Actual $system.DecodeErrors -Expected @()
    }

    It 'gives $null for every object that the old device does not have, without a decode error' {
        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind (Get-MiraTestSnmpFixture -Name 'legacy')

        foreach ($name in @('Contact', 'Name', 'Location', 'BaseMacAddress')) {
            $system.$name | Should-BeNull
        }
        Assert-MiraTestSequence -Actual $system.Capabilities -Expected @()
        $system.UptimeSeconds | Should-Be 0
        $system.IpForwarding | Should-BeFalse
        Assert-MiraTestSequence -Actual $system.DecodeErrors -Expected @()
    }

    It 'removes NUL bytes at the end, keeps line breaks, and keeps bytes that are not UTF-8 as the replacement character' {
        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind (Get-MiraTestSnmpFixture -Name 'odd-values')

        $system.Name | Should-Be 'printer1'
        $system.Name.Length | Should-Be 8
        $system.Description | Should-Be "Example printer`r`nFirmware 2"
        $system.Location | Should-Be "Z$([char]0xFFFD)rich"
        $system.UptimeSeconds | Should-Be 42949672
        $system.IpForwarding | Should-BeNull
    }

    It 'reports a sysServices outside 0 to 127 and gives no capabilities' {
        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind (Get-MiraTestSnmpFixture -Name 'odd-values')

        Assert-MiraTestSequence -Actual $system.Capabilities -Expected @()
        @($system.DecodeErrors).Count | Should-Be 1
        $system.DecodeErrors[0].Column | Should-Be 'sysServices'
        $system.DecodeErrors[0].Value | Should-Be '200'
        $system.DecodeErrors[0].Count | Should-Be 1
    }
}

Describe 'ConvertFrom-MiraSnmpSystem' {
    It 'returns every property for a device without any varbind' {
        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind @()

        Assert-MiraTestSequence -Actual @($system.PSObject.Properties.Name) -Expected $script:properties
        $system.IpForwarding | Should-BeNull
        $system.HasServices | Should-BeFalse
        Assert-MiraTestSequence -Actual $system.DecodeErrors -Expected @()
    }

    It 'says that the device sent sysServices, also when the value names no layer' {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.7.0' -Type 'Integer32' -Text '72'

        (Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind $varbind).HasServices | Should-BeTrue
    }

    It 'turns sysServices <Value> into <Expected>' -ForEach @(
        @{ Value = 0; Expected = @() }
        @{ Value = 1; Expected = @('Repeater') }
        @{ Value = 2; Expected = @('Bridge') }
        @{ Value = 4; Expected = @('Router') }
        @{ Value = 7; Expected = @('Repeater', 'Bridge', 'Router') }
        @{ Value = 72; Expected = @() }
        @{ Value = 78; Expected = @('Bridge', 'Router') }
        @{ Value = 127; Expected = @('Repeater', 'Bridge', 'Router') }
    ) {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.7.0' -Type 'Integer32' -Text $Value

        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind $varbind

        Assert-MiraTestSequence -Actual $system.Capabilities -Expected $Expected
    }

    It 'gives $null and one decode error for <Column> = <Text> (<Type>)' -ForEach @(
        @{ Column = 'ipForwarding'; Property = 'IpForwarding'; Oid = '1.3.6.1.2.1.4.1.0'; Type = 'Integer32'; Text = '3' }
        @{ Column = 'sysObjectID'; Property = 'SysObjectId'; Oid = '1.3.6.1.2.1.1.2.0'; Type = 'OctetString'; Text = 'switch' }
        @{ Column = 'sysUpTime'; Property = 'UptimeSeconds'; Oid = '1.3.6.1.2.1.1.3.0'; Type = 'OctetString'; Text = '12 days' }
        @{ Column = 'dot1dBaseBridgeAddress'; Property = 'BaseMacAddress'; Oid = '1.3.6.1.2.1.17.1.1.0'; Type = 'Integer32'; Text = '5' }
    ) {
        $varbind = New-MiraTestVarbind -Oid $Oid -Type $Type -Text $Text

        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind $varbind

        $system.$Property | Should-BeNull
        Assert-MiraTestSequence -Actual @($system.DecodeErrors.Column) -Expected @($Column)
        $system.DecodeErrors[0].Value | Should-Be $Text
    }

    It 'reports a bridge address that is not a MAC address, because it identifies the device' {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.17.1.1.0' -Hex '00005E00530000A2'

        $system = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpSystem' -Varbind $varbind

        $system.BaseMacAddress | Should-BeNull
        Assert-MiraTestSequence -Actual @($system.DecodeErrors.Column) -Expected @('dot1dBaseBridgeAddress')
    }
}

Describe 'The SNMP fixtures and OIDs' {
    It 'has the shape of the worker output in <_>.json' -ForEach @(
        'switch', 'legacy', 'odd-values', 'lldp', 'lldp-odd-values', 'router-arp', 'router-arp-legacy', 'lab-rtr-1', 'lab-core-1', 'lab-srv-1', 'lab-prn-1'
    ) {
        $varbinds = Get-MiraTestSnmpFixture -Name $_

        $varbinds.Count | Should-BeGreaterThan 0
        (ConvertTo-Json -InputObject $varbinds).Contains('MIRA-CANARY', [System.StringComparison]::OrdinalIgnoreCase) | Should-BeFalse
        foreach ($varbind in $varbinds) {
            Assert-MiraTestSequence -Actual @($varbind.PSObject.Properties.Name) -Expected @('Oid', 'Type', 'Text', 'Hex')
            $varbind.Oid | Should-MatchString '\A1(?:\.[0-9]+)+\z'
            $varbind.Text | Should-HaveType ([string])
            # Only an OctetString has its bytes, also when it is empty.
            ($null -ne $varbind.Hex) | Should-Be ($varbind.Type -ceq 'OctetString') -Because $varbind.Oid
        }
    }

    It 'holds the UTF-8 text of the hex bytes in every OctetString of <_>.json' -ForEach @(
        'switch', 'legacy', 'odd-values', 'lldp', 'lldp-odd-values', 'router-arp', 'router-arp-legacy', 'lab-rtr-1', 'lab-core-1', 'lab-srv-1', 'lab-prn-1'
    ) {
        $strings = @(Get-MiraTestSnmpFixture -Name $_ | ForEach-Object { $_ } | Where-Object -Property Type -EQ -Value 'OctetString')

        $strings.Count | Should-BeGreaterThan 0
        foreach ($varbind in $strings) {
            $expected = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromHexString($varbind.Hex))
            [string]::Equals($varbind.Text, $expected, [System.StringComparison]::Ordinal) | Should-BeTrue -Because $varbind.Oid
        }
    }

    It 'names each numeric OID of generic.json once' {
        $oids = Get-MiraTestSnmpOid

        foreach ($name in $oids.Keys) {
            $oids[$name] | Should-MatchString '\A1(?:\.[0-9]+)+\z'
        }
        @($oids.Values | Sort-Object -Unique).Count | Should-Be $oids.Count
    }
}
