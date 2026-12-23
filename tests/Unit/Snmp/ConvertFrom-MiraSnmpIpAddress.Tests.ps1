# Parser tests of ipAddrTable (P3.2). No test uses the network (plan section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function ConvertTo-TestAddressLine {
        param([object[]] $Address)
        , [string[]]@(foreach ($item in $Address) { '{0}|{1}|{2}' -f $item.IpAddress, $item.IfIndex, $item.Netmask })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraSnmpIpAddress' {
    It 'reads the addresses of the switch with interface and netmask' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpIpAddress' -Varbind (Get-MiraTestSnmpFixture -Name 'switch')

        Assert-MiraTestSequence -Actual (ConvertTo-TestAddressLine -Address $result.Addresses) -Expected @(
            '198.18.1.11|1|255.255.255.0'
            '198.18.10.1|10101|255.255.255.128'
        )
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'takes the address from the index when the address and netmask columns are missing' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpIpAddress' -Varbind (Get-MiraTestSnmpFixture -Name 'legacy')

        Assert-MiraTestSequence -Actual (ConvertTo-TestAddressLine -Address $result.Addresses) -Expected @('198.18.12.7|1|')
        $result.Addresses[0].Netmask | Should-BeNull
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'returns no addresses for a device without the table' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpIpAddress' -Varbind @()

        Assert-MiraTestSequence -Actual $result.Addresses -Expected @()
    }

    It 'takes the address column when the index is not an address' {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.20.1.1.198.18.1.11.1' -Type 'IPAddress' -Text '198.18.1.11'

        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpIpAddress' -Varbind $varbind

        Assert-MiraTestSequence -Actual (ConvertTo-TestAddressLine -Address $result.Addresses) -Expected @('198.18.1.11||')
    }

    It 'skips a row without a valid address and reports ipAdEntAddr' {
        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpIpAddress' -Varbind @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.20.1.2.300.18.1.11' -Type 'Integer32' -Text '1'
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.20.1.2.198.18.1.12' -Type 'Integer32' -Text '2'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestAddressLine -Address $result.Addresses) -Expected @('198.18.1.12|2|')
        $result.DecodeErrors[0].Column | Should-Be 'ipAdEntAddr'
        $result.DecodeErrors[0].Value | Should-Be '300.18.1.11'
    }

    It 'reports a row without an index and with an empty address, and does not fail' {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.20.1.1' -Type 'IPAddress' -Text ''

        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpIpAddress' -Varbind $varbind

        Assert-MiraTestSequence -Actual $result.Addresses -Expected @()
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ipAdEntAddr')
        $result.DecodeErrors[0].Value | Should-Be ''
    }

    It 'keeps the address when <Column> cannot be read' -ForEach @(
        @{ Column = 'ipAdEntIfIndex'; Arc = 2; Type = 'Integer32'; Text = '0' }
        @{ Column = 'ipAdEntNetMask'; Arc = 3; Type = 'IPAddress'; Text = 'none' }
    ) {
        $varbind = New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.20.1.$Arc.198.18.1.11" -Type $Type -Text $Text

        $result = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpIpAddress' -Varbind $varbind

        Assert-MiraTestSequence -Actual (ConvertTo-TestAddressLine -Address $result.Addresses) -Expected @('198.18.1.11||')
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @($Column)
    }
}
