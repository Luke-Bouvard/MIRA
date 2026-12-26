# Parser tests of the LLDP neighbors joined with the local port table (P3.3). No test uses the network
# (plan section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # One neighbor as a line of text, so a whole table compares in one assertion.
    function ConvertTo-TestNeighborLine {
        param([object[]] $Neighbor)
        , [string[]]@(foreach ($item in $Neighbor) {
                @(
                    $item.LocalPortNum, $item.LocalPortIdSubtype, $item.LocalPortId, $item.LocalPortDescription, $item.ChassisIdSubtype, $item.ChassisId
                    $item.PortIdSubtype, $item.PortId, $item.PortDescription, $item.SysName, ($item.SysCapEnabled -join '+')
                ) -join '|'
            })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraLldpRemoteTable with fixtures' {
    It 'reads the neighbors in the order of port and index, each with its local port' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind (Get-MiraTestSnmpFixture -Name 'lldp')

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @(
            '1|5|Gi1/0/1|GigabitEthernet1/0/1|4|00005e005310|5|Gi0/24|to core1|access1|Bridge'
            '3|3|00005e005303|Port 3|5|198.18.10.20|3|00005e005330|SW PORT|phone1|Telephone'
            '3|3|00005e005303|Port 3|7|server-0042|7|eth0||server1|StationOnly'
            '10101|5|Te1/1/1|Uplink|4|00005e005320|5|Te1/1/2|TenGigabitEthernet1/1/2|dist1|Bridge+Router'
        )
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'gives every neighbor the same properties, with $null for empty text and a list of capabilities' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind (Get-MiraTestSnmpFixture -Name 'lldp')

        foreach ($neighbor in $result.Neighbors) {
            Assert-MiraTestSequence -Actual @($neighbor.PSObject.Properties.Name) -Expected @(
                'LocalPortNum', 'LocalPortIdSubtype', 'LocalPortId', 'LocalPortDescription', 'ChassisIdSubtype', 'ChassisId'
                'PortIdSubtype', 'PortId', 'PortDescription', 'SysName', 'SysCapEnabled'
            )
            Should-HaveType -Actual $neighbor.SysCapEnabled -Expected ([string[]])
        }
        $result.Neighbors[2].PortDescription | Should-BeNull
    }

    It 'reads odd values, and keeps a neighbor of which only some values can be read' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind (Get-MiraTestSnmpFixture -Name 'lldp-odd-values')

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @(
            '||||4|00005e0053a3|||||'
            '1||port 1||4|00005e0053a1|7|0001|||'
            '1||port 1|||blade 2|7|ffff|||Other+Repeater+Bridge+WlanAccessPoint+Router+Telephone+DocsisCableDevice+StationOnly'
            "2||||4|||||Z$([char]0xFFFD)rich|"
            '5||||4|00005e0053a5||||new name|'
        )
        $result.Neighbors[0].LocalPortNum | Should-BeNull
    }

    It 'gives one decode error per column, and counts a local port with two neighbors once' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind (Get-MiraTestSnmpFixture -Name 'lldp-odd-values')

        [string[]] $actual = @(foreach ($item in $result.DecodeErrors) { '{0}|{1}|{2}' -f $item.Column, $item.Value, $item.Count })
        Assert-MiraTestSequence -Actual @($actual | Sort-Object) -Expected @(
            'lldpLocPortIdSubtype|9|1'
            'lldpRemChassisId|00005E00530000A2|1'
            'lldpRemChassisIdSubtype|0|1'
            'lldpRemIndex|0.2|1'
            'lldpRemLocalPortNum|0|1'
            'lldpRemSysCapEnabled|40|1'
        )
    }

    It 'returns no neighbors for a device without LLDP' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind (Get-MiraTestSnmpFixture -Name 'legacy')

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }
}

Describe 'ConvertFrom-MiraLldpRemoteTable' {
    It 'skips a row with the index "<Index>" and reports lldpRemIndex' -ForEach @(
        @{ Index = '1' }
        @{ Index = '0.1' }
        @{ Index = '0.1.1.1' }
        @{ Index = '4294967296.1.1' }
        @{ Index = '0.2147483648.1' }
        @{ Index = '0.1.2147483648' }
        @{ Index = '0..1' }
    ) {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind @(
            New-MiraTestVarbind -Oid "1.0.8802.1.1.2.1.4.1.1.9.$Index" -Text 'bad'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.9.0.2.1' -Text 'good'
        )

        Assert-MiraTestSequence -Actual @($result.Neighbors.SysName) -Expected @('good')
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('lldpRemIndex')
        $result.DecodeErrors[0].Value | Should-Be $Index
    }

    It 'reports a column without an index and does not fail' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind (New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.9' -Text 'x')

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('lldpRemIndex')
    }

    It 'reads the highest time mark, port number and index' {
        $varbind = New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.9.4294967295.2147483647.2147483647' -Text 'high'

        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind $varbind

        $result.Neighbors[0].LocalPortNum | Should-Be 2147483647
        $result.Neighbors[0].SysName | Should-Be 'high'
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'joins rows that differ only in the time mark, and takes each value from the newest row that has it' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind @(
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.9.100.1.1' -Text 'new'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.9.20.1.1' -Text 'old'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.8.20.1.1' -Text 'port'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @('1||||||||port|new|')
    }

    It 'never reads an id with the subtype of an older row' {
        # The neighbor changes while the walk is between the columns: 737769746368 is the text switch.
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind @(
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.4.100.1.1' -Type 'Integer32' -Text '4'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.5.200.1.1' -Text 'switch'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.6.100.1.1' -Type 'Integer32' -Text '3'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.7.200.1.1' -Text 'port-1'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @('1|||||switch||port-1|||')
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'keeps an id with its own subtype when a newer row has only a subtype' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind @(
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.4.100.1.1' -Type 'Integer32' -Text '4'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.5.100.1.1' -Hex '00005E0053A5'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.4.200.1.1' -Type 'Integer32' -Text '7'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @('1||||4|00005e0053a5|||||')
    }

    It 'takes the id and the subtype of the newest of two complete rows' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind @(
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.4.100.1.1' -Type 'Integer32' -Text '4'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.5.100.1.1' -Hex '00005E0053A5'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.4.200.1.1' -Type 'Integer32' -Text '7'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.5.200.1.1' -Text 'switch'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @('1||||7|switch|||||')
    }

    It 'keeps neighbors with the same index on two ports apart' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpRemoteTable' -Varbind @(
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.9.0.10.1' -Text 'ten'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.4.1.1.9.0.9.1' -Text 'nine'
        )

        Assert-MiraTestSequence -Actual @($result.Neighbors.SysName) -Expected @('nine', 'ten')
    }
}
