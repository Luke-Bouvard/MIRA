# Parser tests of the router ARP tables (P3.4). No test uses the network (plan section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:scope = InModuleScope $MiraModuleName {
        Resolve-MiraScope -Subnet '198.18.10.0/24' -Exclude '198.18.10.66' -MaxAddressCount 65536
    }

    function Invoke-TestRouterArp {
        param([object[]] $Varbind, [object] $Scope = $script:scope)
        Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraRouterArp' -Varbind $Varbind -Parameter @{ Scope = $Scope }
    }

    function ConvertTo-TestNeighborLine {
        param([object[]] $Neighbor)
        , [string[]]@(foreach ($item in $Neighbor) { '{0}|{1}' -f $item.IpAddress, $item.MacAddress })
    }

    # The varbinds of one row of ipNetToPhysicalTable, or of ipNetToMediaTable with -Legacy.
    function Get-TestArpRow {
        param([string] $Index, [string] $Hex = '00005E005305', [string] $Type, [string] $State, [switch] $Legacy)
        [string] $entry = $Legacy ? '1.3.6.1.2.1.4.22.1' : '1.3.6.1.2.1.4.35.1'
        New-MiraTestVarbind -Oid "$entry.$($Legacy ? 2 : 4).$Index" -Hex $Hex
        if ($Type) {
            New-MiraTestVarbind -Oid "$entry.$($Legacy ? 4 : 6).$Index" -Type 'Integer32' -Text $Type
        }
        if ($State) {
            New-MiraTestVarbind -Oid "$entry.7.$Index" -Type 'Integer32' -Text $State
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraRouterArp with fixtures' {
    It 'reads the live IPv4 entries in scope from ipNetToPhysicalTable, sorted by address' {
        $result = Invoke-TestRouterArp -Varbind (Get-MiraTestSnmpFixture -Name 'router-arp')

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @(
            '198.18.10.1|00005e005301'
            '198.18.10.5|00005e005305'
            '198.18.10.20|00005e005320'
            '198.18.10.254|00005e00010a'
        )
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'counts the IPv4 entries outside the scope' {
        $result = Invoke-TestRouterArp -Varbind (Get-MiraTestSnmpFixture -Name 'router-arp')

        $result.OutOfScopeCount | Should-Be 2
    }

    It 'falls back to ipNetToMediaTable when ipNetToPhysicalTable has only IPv6 entries' {
        $result = Invoke-TestRouterArp -Varbind (Get-MiraTestSnmpFixture -Name 'router-arp-legacy')

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @(
            '198.18.10.5|00005e005305'
            '198.18.10.6|00005e005306'
        )
        $result.OutOfScopeCount | Should-Be 1
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'returns nothing for a device without ARP tables' {
        $result = Invoke-TestRouterArp -Varbind (Get-MiraTestSnmpFixture -Name 'switch')

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        $result.OutOfScopeCount | Should-Be 0
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }
}

Describe 'ConvertFrom-MiraRouterArp and the choice of table' {
    It 'falls back when the device sends only ipNetToMediaTable' {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index '1.198.18.10.5' -Legacy)

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @('198.18.10.5|00005e005305')
    }

    It 'does not fall back when the only IPv4 entry of ipNetToPhysicalTable is <Case>' -ForEach @(
        @{ Case = 'invalid'; Index = '1.1.4.198.18.10.9'; Type = '2' }
        @{ Case = 'outside the scope'; Index = '1.1.4.198.18.20.9'; Type = '3' }
    ) {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index $Index -Type $Type
            Get-TestArpRow -Index '1.198.18.10.5' -Legacy
        )

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
    }

    It 'falls back when no index of ipNetToPhysicalTable can be read, and still reports it' {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index '1.1.198.18.10.9'
            Get-TestArpRow -Index '1.198.18.10.5' -Legacy
        )

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.5')
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ipNetToPhysicalNetAddress')
    }
}

Describe 'ConvertFrom-MiraRouterArp and the index' {
    It 'skips a row of ipNetToPhysicalTable with the index "<Index>" and reports it' -ForEach @(
        @{ Index = '1' }
        @{ Index = '1.1' }
        @{ Index = '1..4.198.18.10.9' }
        @{ Index = '1.1.198.18.10.9' }
        @{ Index = '1.1.4.198.18.10' }
        @{ Index = '1.1.4.198.18.10.9.1' }
        @{ Index = '1.1.4.198.18.10.256' }
        @{ Index = '1.1.16.198.18.10.9' }
        @{ Index = '1.1.10.9' }
    ) {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index $Index
            Get-TestArpRow -Index '1.1.4.198.18.10.5'
        )

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.5')
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ipNetToPhysicalNetAddress')
        $result.DecodeErrors[0].Value | Should-Be $Index
        $result.OutOfScopeCount | Should-Be 0
    }

    It 'skips a row with the address type <Type> without an error' -ForEach @(
        @{ Type = 'IPv6'; Index = '1.2.16.32.1.13.184.0.0.0.0.0.0.0.0.0.0.0.10' }
        @{ Type = 'IPv4 with a zone'; Index = '1.3.8.198.18.10.9.0.0.0.1' }
        @{ Type = 'IPv6 with a zone'; Index = '1.4.20.254.128.0.0.0.0.0.0.0.0.0.0.0.0.0.10.0.0.0.1' }
    ) {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index $Index)

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        $result.OutOfScopeCount | Should-Be 0
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'takes ipNetToMediaNetAddress when the index of ipNetToMediaTable is not an address' {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index '7' -Legacy
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.22.1.3.7' -Type 'IPAddress' -Text '198.18.10.5'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @('198.18.10.5|00005e005305')
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'skips a row of ipNetToMediaTable with the index "<Index>" and no address, and reports it' -ForEach @(
        @{ Index = '7' }
        @{ Index = '198.18.10.9' }
        @{ Index = '1.198.18.10.256' }
        @{ Index = '1.1.198.18.10.9' }
    ) {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index $Index -Legacy
            Get-TestArpRow -Index '1.198.18.10.5' -Legacy
        )

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.5')
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ipNetToMediaNetAddress')
        $result.DecodeErrors[0].Value | Should-Be $Index
    }

    It 'reports a column without an index and does not fail' {
        $result = Invoke-TestRouterArp -Varbind (New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.35.1.4' -Hex '00005E005305')

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ipNetToPhysicalNetAddress')
    }
}

Describe 'ConvertFrom-MiraRouterArp and the state of an entry' {
    It 'drops an entry with type "<Type>" and state "<State>"' -ForEach @(
        @{ Type = '2'; State = '' }
        @{ Type = '3'; State = '5' }
        @{ Type = '3'; State = '7' }
    ) {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index '1.1.4.198.18.10.5' -Type $Type -State $State)

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'keeps an entry with type "<Type>" and state "<State>"' -ForEach @(
        @{ Type = ''; State = '' }
        @{ Type = '1'; State = '3' }
        @{ Type = '4'; State = '4' }
        @{ Type = '5'; State = '6' }
    ) {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index '1.1.4.198.18.10.5' -Type $Type -State $State)

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.5')
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'keeps an entry when <Column> has the value <Value> outside its list, and reports it' -ForEach @(
        @{ Column = 'ipNetToPhysicalType'; Value = '6'; Row = @{ Index = '1.1.4.198.18.10.5'; Type = '6' } }
        @{ Column = 'ipNetToPhysicalState'; Value = '8'; Row = @{ Index = '1.1.4.198.18.10.5'; State = '8' } }
        @{ Column = 'ipNetToMediaType'; Value = '5'; Row = @{ Index = '1.198.18.10.5'; Type = '5'; Legacy = $true } }
    ) {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow @Row)

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.5')
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @($Column)
        $result.DecodeErrors[0].Value | Should-Be $Value
    }
}

Describe 'ConvertFrom-MiraRouterArp and the MAC address' {
    It 'drops an entry with the address "<Hex>" without an error' -ForEach @(
        @{ Hex = '' }
        @{ Hex = '000000000000' }
        @{ Hex = 'FFFFFFFFFFFF' }
        @{ Hex = '01005E000005' }
    ) {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index '1.1.4.198.18.10.5' -Hex $Hex)

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'drops an entry of which the device sends no address' {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.35.1.6.1.1.4.198.18.10.5' -Type 'Integer32' -Text '3'

        $result = Invoke-TestRouterArp -Varbind $varbind

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
    }

    It 'keeps the host without a MAC address when the address is not one, and reports it' {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index '1.1.4.198.18.10.5' -Hex '00005E00530000A2')

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.5')
        $result.Neighbors[0].MacAddress | Should-BeNull
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ipNetToPhysicalPhysAddress')
        $result.DecodeErrors[0].Value | Should-Be '00005E00530000A2'
    }

    It 'keeps the host when the address is sent as another type, and reports it' {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.35.1.4.1.1.4.198.18.10.5' -Type 'Integer32' -Text '42'

        $result = Invoke-TestRouterArp -Varbind $varbind

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @('198.18.10.5|')
        Assert-MiraTestSequence -Actual @($result.DecodeErrors.Column) -Expected @('ipNetToPhysicalPhysAddress')
    }

    It 'gives an address with two MAC addresses twice, and an entry on two interfaces once' {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index '1.1.4.198.18.10.5' -Hex '00005E005307'
            Get-TestArpRow -Index '2.1.4.198.18.10.5' -Hex '00005E005306'
            Get-TestArpRow -Index '3.1.4.198.18.10.5' -Hex '00005E005306'
        )

        Assert-MiraTestSequence -Actual (ConvertTo-TestNeighborLine -Neighbor $result.Neighbors) -Expected @(
            '198.18.10.5|00005e005306'
            '198.18.10.5|00005e005307'
        )
    }
}

Describe 'ConvertFrom-MiraRouterArp and the scope' {
    It 'drops and counts <Address>' -ForEach @(
        @{ Address = '198.18.11.5' }
        @{ Address = '198.18.10.66' }
        @{ Address = '198.18.10.255' }
        @{ Address = '224.0.0.5' }
        @{ Address = '0.0.0.0' }
    ) {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index "1.1.4.$Address")

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        $result.OutOfScopeCount | Should-Be 1
    }

    It 'checks the address that comes from ipNetToMediaNetAddress' {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index '7' -Legacy
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.22.1.3.7' -Type 'IPAddress' -Text '198.18.20.9'
        )

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        $result.OutOfScopeCount | Should-Be 1
    }

    It 'returns the address it checked when the index and ipNetToMediaNetAddress differ' {
        $result = Invoke-TestRouterArp -Varbind @(
            Get-TestArpRow -Index '1.198.18.10.5' -Legacy
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.22.1.3.1.198.18.10.5' -Type 'IPAddress' -Text '198.18.20.9'
        )

        Assert-MiraTestSequence -Actual @($result.Neighbors.IpAddress) -Expected @('198.18.10.5')
        $result.OutOfScopeCount | Should-Be 0
    }

    It 'reports no decode error for the values of an entry outside the scope' {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index '1.1.4.198.18.20.9' -Hex '0102' -Type '9' -State '9')

        Assert-MiraTestSequence -Actual $result.DecodeErrors -Expected @()
    }

    It 'returns no address without a scope' {
        $result = Invoke-TestRouterArp -Varbind (Get-TestArpRow -Index '1.1.4.198.18.10.5') -Scope $null

        Assert-MiraTestSequence -Actual $result.Neighbors -Expected @()
        $result.OutOfScopeCount | Should-Be 1
    }
}

Describe 'Write-MiraSnmpOutOfScope' {
    It 'logs one entry with the router as target and the number of entries' {
        InModuleScope $MiraModuleName {
            Mock -CommandName Write-MiraLog

            Write-MiraSnmpOutOfScope -Address '198.18.10.1' -Count 12

            Should -Invoke -CommandName Write-MiraLog -Times 1 -Exactly
            Should -Invoke -CommandName Write-MiraLog -Times 1 -Exactly -ParameterFilter {
                $EventCode -eq 'TARGET_OUT_OF_SCOPE' -and $Target -eq '198.18.10.1' -and $Provider -eq 'Snmp' -and
                ($ArgumentList -join '|') -eq '198.18.10.1|12'
            }
        }
    }

    It 'shows the number with -Verbose and gives no warning' {
        InModuleScope $MiraModuleName {
            $output = @(Write-MiraSnmpOutOfScope -Address '198.18.10.1' -Count 12 -Verbose -WarningVariable 'warnings' 4>&1)

            @($warnings).Count | Should-Be 0
            "$output" | Should-MatchString '198\.18\.10\.1.*12'
        }
    }

    It 'logs nothing when every entry is in scope' {
        InModuleScope $MiraModuleName {
            Mock -CommandName Write-MiraLog

            Write-MiraSnmpOutOfScope -Address '198.18.10.1' -Count 0

            Should -Invoke -CommandName Write-MiraLog -Times 0 -Exactly
        }
    }
}
