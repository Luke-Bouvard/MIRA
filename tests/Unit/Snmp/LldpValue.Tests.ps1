# Tests of the helpers that the LLDP parsers share (P3.3): chassis and port ids, and the capabilities.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Reads one id. Without Subtype or Hex the device did not send that object.
    function Read-TestLldpId {
        param([string] $Kind, [string] $Subtype, [string] $Hex, [string] $Type = 'OctetString')
        $subtypeVarbind = if ($Subtype) { New-MiraTestVarbind -Type 'Integer32' -Text $Subtype } else { $null }
        $idVarbind = if ($PSBoundParameters.ContainsKey('Hex')) { New-MiraTestVarbind -Type $Type -Hex $Hex } else { $null }
        InModuleScope $MiraModuleName -Parameters @{ Kind = $Kind; SubtypeVarbind = $subtypeVarbind; IdVarbind = $idVarbind } {
            param($Kind, $SubtypeVarbind, $IdVarbind)
            $decodeErrors = [ordered]@{}
            $parameters = @{
                Kind           = $Kind
                IdVarbind      = $IdVarbind
                IdColumn       = 'id'
                SubtypeVarbind = $SubtypeVarbind
                SubtypeColumn  = 'subtype'
                DecodeError    = $decodeErrors
            }
            $result = ConvertFrom-MiraLldpId @parameters
            [pscustomobject]@{ Id = $result.Id; Subtype = $result.Subtype; Errors = @($decodeErrors.Values) }
        }
    }

    function Read-TestCapability {
        param([object] $Varbind)
        InModuleScope $MiraModuleName -Parameters @{ Varbind = $Varbind } {
            param($Varbind)
            $decodeErrors = [ordered]@{}
            $names = @(ConvertFrom-MiraLldpCapability -Varbind $Varbind -Column 'test' -DecodeError $decodeErrors)
            [pscustomobject]@{ Names = $names; Errors = @($decodeErrors.Values) }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraLldpId' {
    It 'reads <Case> of a <Kind> id with subtype <Subtype> as <Expected>' -ForEach @(
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'six bytes'; Hex = '00005E0053A5'; Expected = '00005e0053a5' }
        @{ Kind = 'Port'; Subtype = 3; Case = 'six bytes'; Hex = '00005E0053A5'; Expected = '00005e0053a5' }
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'the text of a MAC address'; Hex = '30302D30302D35452D30302D35332D4135'; Expected = '00005e0053a5' }
        @{ Kind = 'Chassis'; Subtype = 5; Case = 'an IPv4 address'; Hex = '01C612010B'; Expected = '198.18.1.11' }
        @{ Kind = 'Port'; Subtype = 4; Case = 'an IPv4 address'; Hex = '01C612010B'; Expected = '198.18.1.11' }
        @{ Kind = 'Chassis'; Subtype = 5; Case = 'an IPv6 address'; Hex = '0220010DB8000000000000000000000001'; Expected = '2001:db8::1' }
        @{ Kind = 'Chassis'; Subtype = 5; Case = 'an address of another family'; Hex = '0600005E0053A5'; Expected = '0600005e0053a5' }
        @{ Kind = 'Chassis'; Subtype = 5; Case = 'an IPv4 family with too few bytes'; Hex = '01C61201'; Expected = '01c61201' }
        @{ Kind = 'Port'; Subtype = 5; Case = 'an interface name'; Hex = '4769302F31'; Expected = 'Gi0/1' }
        @{ Kind = 'Port'; Subtype = 5; Case = 'text of six characters'; Hex = '4769302F3234'; Expected = 'Gi0/24' }
        @{ Kind = 'Chassis'; Subtype = 7; Case = 'UTF-8 text'; Hex = '5AC3BC72696368'; Expected = "Z$([char]0xFC)rich" }
        @{ Kind = 'Chassis'; Subtype = 7; Case = 'text with NUL bytes at the end'; Hex = '7377310000'; Expected = 'sw1' }
        @{ Kind = 'Chassis'; Subtype = 7; Case = 'bytes that are not UTF-8'; Hex = '5AFC72696368'; Expected = '5afc72696368' }
        @{ Kind = 'Chassis'; Subtype = 7; Case = 'text with a control character'; Hex = '611B62'; Expected = '611b62' }
        @{ Kind = 'Chassis'; Subtype = 7; Case = 'text with a NUL byte inside'; Hex = '610062'; Expected = '610062' }
        @{ Kind = 'Port'; Subtype = 7; Case = 'only a tab'; Hex = '09'; Expected = '09' }
        @{ Kind = 'Port'; Subtype = 7; Case = 'a line feed and a NUL byte'; Hex = '0A00'; Expected = '0a00' }
        @{ Kind = 'Port'; Subtype = 7; Case = 'the control character U+0085'; Hex = 'C285'; Expected = 'c285' }
        @{ Kind = 'Port'; Subtype = 7; Case = 'only FF bytes'; Hex = 'FF'; Expected = 'ff' }
    ) {
        $result = Read-TestLldpId -Kind $Kind -Subtype $Subtype -Hex $Hex

        [string]::Equals($result.Id, $Expected, [System.StringComparison]::Ordinal) | Should-BeTrue -Because "it gave '$($result.Id)'"
        $result.Subtype | Should-Be $Subtype
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'keeps two binary ids apart that show the same text' {
        $first = Read-TestLldpId -Kind 'Chassis' -Subtype 7 -Hex 'FE01'
        $second = Read-TestLldpId -Kind 'Chassis' -Subtype 7 -Hex 'FD01'

        $first.Id | Should-Be 'fe01'
        $second.Id | Should-Be 'fd01'
    }

    It 'treats <Case> as a missing chassis id, without a decode error' -ForEach @(
        @{ Case = 'no bytes'; Hex = '' }
        @{ Case = 'only NUL bytes'; Hex = '0000' }
        @{ Case = 'only spaces'; Hex = '202020' }
        @{ Case = 'only FF bytes'; Hex = 'FFFFFFFF' }
    ) {
        $result = Read-TestLldpId -Kind 'Chassis' -Subtype 7 -Hex $Hex

        $result.Id | Should-BeNull
        $result.Subtype | Should-Be 7
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'treats <Case> in a <Kind> id with the MAC subtype as a missing id, without a decode error' -ForEach @(
        # Six spaces would otherwise be a normal MAC address, which identifies a device.
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'six spaces'; Hex = '202020202020' }
        @{ Kind = 'Port'; Subtype = 3; Case = 'six spaces'; Hex = '202020202020' }
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'four spaces'; Hex = '20202020' }
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'five spaces and a NUL byte'; Hex = '202020202000' }
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'six FF bytes'; Hex = 'FFFFFFFFFFFF' }
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'four FF bytes'; Hex = 'FFFFFFFF' }
    ) {
        $result = Read-TestLldpId -Kind $Kind -Subtype $Subtype -Hex $Hex

        $result.Id | Should-BeNull
        $result.Subtype | Should-Be $Subtype
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'keeps <Case> with the MAC subtype, because it can be a real value' -ForEach @(
        @{ Kind = 'Port'; Subtype = 3; Case = 'a port id of six FF bytes'; Hex = 'FFFFFFFFFFFF'; Expected = 'ffffffffffff' }
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'a chassis id of zeros'; Hex = '000000000000'; Expected = '000000000000' }
        @{ Kind = 'Chassis'; Subtype = 4; Case = 'a chassis id with one other byte than spaces'; Hex = '202020202021'; Expected = '202020202021' }
    ) {
        $result = Read-TestLldpId -Kind $Kind -Subtype $Subtype -Hex $Hex

        $result.Id | Should-Be $Expected
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'gives $null for objects that the device did not send, without a decode error' {
        $result = Read-TestLldpId -Kind 'Chassis'

        $result.Id | Should-BeNull
        $result.Subtype | Should-BeNull
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'gives $null and a decode error for a MAC address of 8 bytes' {
        $result = Read-TestLldpId -Kind 'Chassis' -Subtype 4 -Hex '00005E00530000A2'

        $result.Id | Should-BeNull
        $result.Subtype | Should-Be 4
        $result.Errors[0].Column | Should-Be 'id'
        $result.Errors[0].Value | Should-Be '00005E00530000A2'
    }

    It 'gives $null and a decode error for the subtype <_>, and still reads the id' -ForEach @('0', '8', '-1') {
        $result = Read-TestLldpId -Kind 'Port' -Subtype $_ -Hex '65746830'

        $result.Id | Should-Be 'eth0'
        $result.Subtype | Should-BeNull
        Assert-MiraTestSequence -Actual @($result.Errors.Column) -Expected @('subtype')
        $result.Errors[0].Value | Should-Be $_
    }

    It 'reads an id without a subtype as text, or as hex when it is binary' {
        (Read-TestLldpId -Kind 'Port' -Hex '65746830').Id | Should-Be 'eth0'
        (Read-TestLldpId -Kind 'Port' -Hex '00005E0053A5').Id | Should-Be '00005e0053a5'
    }

    It 'gives $null and a decode error for an id that is not an OctetString' {
        $result = Read-TestLldpId -Kind 'Port' -Subtype 5 -Type 'Integer32' -Hex '37'

        $result.Id | Should-BeNull
        Assert-MiraTestSequence -Actual @($result.Errors.Column) -Expected @('id')
    }

    It 'reads an id of 255 bytes, and refuses a longer one with a decode error' {
        $longest = Read-TestLldpId -Kind 'Port' -Subtype 7 -Hex ('61' * 255)
        $tooLong = Read-TestLldpId -Kind 'Port' -Subtype 7 -Hex ('61' * 256)

        $longest.Id.Length | Should-Be 255
        Assert-MiraTestSequence -Actual $longest.Errors -Expected @()
        $tooLong.Id | Should-BeNull
        Assert-MiraTestSequence -Actual @($tooLong.Errors.Column) -Expected @('id')
        $tooLong.Errors[0].Value | Should-Be "$('a' * 64)..."
    }
}

Describe 'ConvertFrom-MiraLldpCapability' {
    It 'reads bit <Bit>, counted from the highest bit of the first byte, as <Expected>' -ForEach @(
        @{ Bit = 0; Hex = '80'; Expected = 'Other' }
        @{ Bit = 1; Hex = '40'; Expected = 'Repeater' }
        @{ Bit = 2; Hex = '20'; Expected = 'Bridge' }
        @{ Bit = 3; Hex = '10'; Expected = 'WlanAccessPoint' }
        @{ Bit = 4; Hex = '08'; Expected = 'Router' }
        @{ Bit = 5; Hex = '04'; Expected = 'Telephone' }
        @{ Bit = 6; Hex = '02'; Expected = 'DocsisCableDevice' }
        @{ Bit = 7; Hex = '01'; Expected = 'StationOnly' }
    ) {
        $result = Read-TestCapability -Varbind (New-MiraTestVarbind -Hex $Hex)

        Assert-MiraTestSequence -Actual $result.Names -Expected @($Expected)
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'gives <Expected> for the bytes "<Hex>"' -ForEach @(
        @{ Hex = '2800'; Expected = @('Bridge', 'Router') }
        @{ Hex = '0000'; Expected = @() }
        @{ Hex = ''; Expected = @() }
        @{ Hex = '00FF'; Expected = @() }
    ) {
        $result = Read-TestCapability -Varbind (New-MiraTestVarbind -Hex $Hex)

        Assert-MiraTestSequence -Actual $result.Names -Expected $Expected
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'gives nothing for a missing value, without a decode error' {
        $result = Read-TestCapability -Varbind $null

        Assert-MiraTestSequence -Actual $result.Names -Expected @()
        Assert-MiraTestSequence -Actual $result.Errors -Expected @()
    }

    It 'gives nothing and a decode error for a number' {
        $result = Read-TestCapability -Varbind (New-MiraTestVarbind -Type 'Integer32' -Text '40')

        Assert-MiraTestSequence -Actual $result.Names -Expected @()
        $result.Errors[0].Column | Should-Be 'test'
        $result.Errors[0].Value | Should-Be '40'
    }
}
