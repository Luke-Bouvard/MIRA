# Parser tests of ifTable joined with ifXTable (P3.2). No test uses the network (plan section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # One interface as a line of text, so a whole table compares in one assertion.
    function ConvertTo-TestInterfaceLine {
        param([object[]] $Interface)
        , [string[]]@(foreach ($item in $Interface) {
                @($item.IfIndex, $item.Name, $item.Description, $item.Alias, $item.Type, $item.MacAddress, $item.SpeedMbps, $item.AdminStatus, $item.OperStatus) -join '|'
            })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraSnmpInterface with fixtures' {
    It 'joins ifTable and ifXTable of the switch on the index' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind (Get-MiraTestSnmpFixture -Name 'switch')

        Assert-MiraTestSequence -Actual (ConvertTo-TestInterfaceLine -Interface $result.Interfaces) -Expected @(
            '1|Vl1|Vlan1||53|00005e005301|1000|Up|Up'
            '2|Nu0|Null0||1||0|Up|Unknown'
            '10101|Gi1/0/1|GigabitEthernet1/0/1|Uplink to dist1|6|00005e005302|1000|Down|LowerLayerDown'
        )
        $result.Interfaces[0].PSObject.TypeNames[0] | Should-Be 'Mira.Interface'
        $result.Interfaces[1].MacAddress | Should-BeNull
        $result.Interfaces[1].Alias | Should-BeNull
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'gives $null for the columns that the old device does not have, without a decode error' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind (Get-MiraTestSnmpFixture -Name 'legacy')

        Assert-MiraTestSequence -Actual (ConvertTo-TestInterfaceLine -Interface $result.Interfaces) -Expected @('1||eth0||6||||Up')
        foreach ($name in @('Name', 'Alias', 'MacAddress', 'SpeedMbps', 'AdminStatus')) {
            $result.Interfaces[0].$name | Should-BeNull
        }
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'reads odd values, keeps an unfamiliar type, and leaves out what is not valid' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind (Get-MiraTestSnmpFixture -Name 'odd-values')

        Assert-MiraTestSequence -Actual (ConvertTo-TestInterfaceLine -Interface $result.Interfaces) -Expected @(
            "1||Port $([char]0xFFFD)|||00005e0053a1|||"
            '2||net2|||||Up|'
            '3||net3||99999|3a3a3a3a3a3a|||Dormant'
        )
    }

    It 'gives one decode error per column with the first bad value and the number of bad values' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind (Get-MiraTestSnmpFixture -Name 'odd-values')

        [string[]] $actual = @(foreach ($item in $result.DecodeErrors) { '{0}|{1}|{2}' -f $item.Column, $item.Value, $item.Count })
        Assert-MiraTestSequence -Actual @($actual | Sort-Object) -Expected @('ifAdminStatus|9|1', 'ifOperStatus|0|2', 'ifType|0|2')
    }
}

Describe 'ConvertFrom-MiraSnmpInterface' {
    It 'returns no interfaces for a device without ifTable and ifXTable' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind @()

        Assert-MiraTestSequence -Actual $result.Interfaces -Expected @()
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'keeps an interface that only one of the two tables lists, and sorts by number' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.2.10' -Text 'eth10'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.31.1.1.1.1.9' -Text 'Eth9'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestInterfaceLine -Interface $result.Interfaces) -Expected @('9|Eth9|||||||', '10||eth10||||||')
    }

    It 'skips a row whose index is <Index> and reports ifIndex' -ForEach @(
        @{ Index = '0' }
        @{ Index = '2147483648' }
        @{ Index = '1.2' }
    ) {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind @(
            New-MiraTestVarbind -Oid "1.3.6.1.2.1.2.2.1.2.$Index" -Text 'bad'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.2.3' -Text 'good'
        )

        Assert-MiraTestSequence -Actual @($result.Interfaces.Description) -Expected @('good')
        $result.DecodeErrors[0].Column | Should-Be 'ifIndex'
        $result.DecodeErrors[0].Value | Should-Be $Index
    }

    It 'reads the highest ifHighSpeed, and reports one that cannot be used' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.31.1.1.1.15.1' -Type 'Gauge32' -Text '4294967295'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.31.1.1.1.15.2' -Type 'Integer32' -Text '-1'
        )

        $result.Interfaces[0].SpeedMbps | Should-Be 4294967295
        $result.Interfaces[1].SpeedMbps | Should-BeNull
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ifHighSpeed')
    }

    It 'with an 8-byte address on an interface of type <Type> gives <Count> decode errors' -ForEach @(
        @{ Type = '6'; Count = 1 }
        @{ Type = '131'; Count = 0 }
        @{ Type = '199'; Count = 0 }
        @{ Type = $null; Count = 0 }
    ) {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.6.1' -Hex '00005E00530000A2'
            if ($Type) { New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.3.1' -Type 'Integer32' -Text $Type }
        )

        $result.Interfaces[0].MacAddress | Should-BeNull
        Assert-MiraTestSequence -Actual @($result.DecodeErrors | ForEach-Object { $_.Column }) -Expected @(if ($Count) { 'ifPhysAddress' })
    }

    It 'reports a column without an index and does not fail' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind (New-MiraTestVarbind -Oid '1.3.6.1.2.1.2.2.1.2' -Text 'eth0')

        Assert-MiraTestSequence -Actual $result.Interfaces -Expected @()
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ifIndex')
    }

    It 'names the status <Value> of <Column> <Expected>' -ForEach @(
        @{ Column = 'AdminStatus'; Arc = 7; Value = 1; Expected = 'Up' }
        @{ Column = 'AdminStatus'; Arc = 7; Value = 2; Expected = 'Down' }
        @{ Column = 'AdminStatus'; Arc = 7; Value = 3; Expected = 'Testing' }
        @{ Column = 'OperStatus'; Arc = 8; Value = 1; Expected = 'Up' }
        @{ Column = 'OperStatus'; Arc = 8; Value = 2; Expected = 'Down' }
        @{ Column = 'OperStatus'; Arc = 8; Value = 3; Expected = 'Testing' }
        @{ Column = 'OperStatus'; Arc = 8; Value = 4; Expected = 'Unknown' }
        @{ Column = 'OperStatus'; Arc = 8; Value = 5; Expected = 'Dormant' }
        @{ Column = 'OperStatus'; Arc = 8; Value = 6; Expected = 'NotPresent' }
        @{ Column = 'OperStatus'; Arc = 8; Value = 7; Expected = 'LowerLayerDown' }
    ) {
        $varbind = New-MiraTestVarbind -Oid "1.3.6.1.2.1.2.2.1.$Arc.1" -Type 'Integer32' -Text $Value

        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpInterface' -Varbind $varbind

        $result.Interfaces[0].$Column | Should-Be $Expected
    }
}
