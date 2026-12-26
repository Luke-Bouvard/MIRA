# Tests of the check whether two addresses belong to one device (plan section 5.6), before MIRA reads
# the device in full: Get-MiraSnmpIdentity and Find-MiraSnmpKnownDevice.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # The identity varbinds of a device: its own addresses, the MAC addresses of its interfaces, its
    # bridge address and its LLDP chassis id.
    function Get-TestIdentityVarbind {
        param([string[]] $Own = @(), [string[]] $Mac = @(), [string] $BaseMac, [string] $ChassisHex, [int] $ChassisSubtype = 4)
        foreach ($entry in $Own) { New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.20.1.1.$entry" -Type 'IPAddress' -Text $entry }
        [int] $ifIndex = 0
        foreach ($entry in $Mac) {
            $ifIndex++
            New-MiraTestVarbind -Oid "1.3.6.1.2.1.2.2.1.6.$ifIndex" -Hex $entry
        }
        if ($BaseMac) { New-MiraTestVarbind -Oid '1.3.6.1.2.1.17.1.1.0' -Hex $BaseMac }
        if ($ChassisHex) {
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.1.0' -Type 'Integer32' -Text $ChassisSubtype
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.2.0' -Hex $ChassisHex
        }
    }

    function Get-TestIdentity {
        param([object[]] $Varbind)
        InModuleScope $MiraModuleName -Parameters @{ Varbind = $Varbind } {
            param([object[]] $Varbind)
            Get-MiraSnmpIdentity -Varbind $Varbind -Oid (Select-MiraVendorProfile -SysObjectId $null).Oids
        }
    }

    # Looks for the device at 198.18.10.2 when only the one at 198.18.10.1 is known. Returns the
    # address of the known device, or an empty text.
    function Get-TestMatch {
        param([object[]] $First, [object[]] $Second, [switch] $OtherCredential)
        $community = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-community'
        [hashtable] $arguments = @{ First = $First; Second = $Second; Community = $community; OtherCredential = [bool]$OtherCredential }
        InModuleScope $MiraModuleName -Parameters $arguments {
            param([object[]] $First, [object[]] $Second, [securestring] $Community, [bool] $OtherCredential)
            [hashtable] $source = @{ Oid = (Select-MiraVendorProfile -SysObjectId $null).Oids }
            # The same name twice: the name does not make two credentials one.
            $credential = New-MiraSnmpCredential -Name 'Lab' -Community $Community
            $other = New-MiraSnmpCredential -Name 'Lab' -Community $Community
            $known = [System.Collections.Generic.Dictionary[string, pscustomobject]]::new()
            $known['198.18.10.1'] = [pscustomobject]@{ Address = '198.18.10.1'; Credential = $credential; Identity = Get-MiraSnmpIdentity @source -Varbind $First }
            [hashtable] $findParameters = @{
                Address        = '198.18.10.2'
                SnmpCredential = $OtherCredential ? $other : $credential
                Identity       = Get-MiraSnmpIdentity @source -Varbind $Second
                KnownDevice    = $known
            }
            $found = Find-MiraSnmpKnownDevice @findParameters
            ($null -eq $found) ? '' : $found.Address
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraSnmpIdentity' {
    It 'collects the addresses and every MAC address of the device, each once' {
        $identity = Get-TestIdentity -Varbind @(Get-TestIdentityVarbind -Own '198.18.10.1', '10.0.0.1' -Mac '00005E005301', '00005E005302', '00005E005301' -BaseMac '00005E005303' -ChassisHex '00005E005304')

        Assert-MiraTestSequence -Actual @($identity.IpAddresses | Sort-Object) -Expected @('10.0.0.1', '198.18.10.1')
        Assert-MiraTestSequence -Actual @($identity.MacAddresses | Sort-Object) -Expected @('00005e005301', '00005e005302', '00005e005303', '00005e005304')
    }

    It 'leaves out what is not a MAC address: an interface without one, 20 bytes and a chassis id of subtype 6' {
        $identity = Get-TestIdentity -Varbind @(Get-TestIdentityVarbind -Mac '', ('AB' * 20) -ChassisHex '657468303031' -ChassisSubtype 6)

        $identity.MacAddresses.Count | Should-Be 0
    }

    It 'leaves out MAC addresses that several devices can share, so a hostile device cannot make the comparison slow' {
        [string[]] $multicast = @(foreach ($number in 1..5000) { '01005E{0:X6}' -f $number })

        (Get-TestIdentity -Varbind @(Get-TestIdentityVarbind -Mac $multicast)).MacAddresses.Count | Should-Be 0
    }

    It 'keeps the same 256 MAC addresses of a device with more, whatever the order' {
        [string[]] $macs = @(foreach ($number in 1..300) { '00005E53{0:X4}' -f $number })

        $first = Get-TestIdentity -Varbind @(Get-TestIdentityVarbind -Mac $macs)
        $second = Get-TestIdentity -Varbind @(Get-TestIdentityVarbind -Mac $macs[299..0])

        $first.MacAddresses.Count | Should-Be 256
        $first.MacAddresses.SetEquals($second.MacAddresses) | Should-BeTrue
    }

    It 'does not compare a device that lists more than 4096 addresses' {
        [string[]] $addresses = @(foreach ($number in 0..4096) { "10.0.$([math]::Floor($number / 256)).$($number % 256)" })

        $identity = Get-TestIdentity -Varbind @(Get-TestIdentityVarbind -Own $addresses -Mac '00005E005301')

        $identity.IpAddresses.Count | Should-Be 0
        $identity.MacAddresses.Count | Should-Be 0
    }

    It 'gives empty sets for a device that sent nothing' {
        $identity = Get-TestIdentity -Varbind @()

        $identity.IpAddresses.Count | Should-Be 0
        $identity.MacAddresses.Count | Should-Be 0
    }
}

Describe 'Find-MiraSnmpKnownDevice' {
    BeforeAll {
        $script:both = @('198.18.10.1', '198.18.10.2')
    }

    It 'finds the device when both list both addresses and share <Name>' -ForEach @(
        @{ Name = 'the MAC address of an interface'; Parameter = @{ Mac = @('00005E005301') } }
        @{ Name = 'the bridge address'; Parameter = @{ BaseMac = '00005E005301' } }
        @{ Name = 'an LLDP chassis id that is a MAC address'; Parameter = @{ ChassisHex = '00005E005301' } }
    ) {
        $varbinds = @(Get-TestIdentityVarbind -Own $both @Parameter)

        Get-TestMatch -First $varbinds -Second $varbinds | Should-Be '198.18.10.1'
    }

    It 'finds nothing when another credential worked, because a hostile device can answer any SNMPv2c community' {
        $varbinds = @(Get-TestIdentityVarbind -Own $both -Mac '00005E005301')

        Get-TestMatch -First $varbinds -Second $varbinds -OtherCredential | Should-Be ''
    }

    It 'finds nothing when <Name>' -ForEach @(
        @{
            Name   = 'the MAC addresses differ, as with two firewalls that share addresses'
            First  = @{ Own = '198.18.10.1', '198.18.10.2'; Mac = '00005E005301' }
            Second = @{ Own = '198.18.10.1', '198.18.10.2'; Mac = '00005E005302' }
        }
        @{
            Name   = 'they share only the MAC address of a VRRP group'
            First  = @{ Own = '198.18.10.1', '198.18.10.2'; Mac = '00005E000101' }
            Second = @{ Own = '198.18.10.1', '198.18.10.2'; Mac = '00005E000101' }
        }
        @{
            Name   = 'they share only an LLDP chassis id that is a name'
            First  = @{ Own = '198.18.10.1', '198.18.10.2'; ChassisHex = '65746830'; ChassisSubtype = 6 }
            Second = @{ Own = '198.18.10.1', '198.18.10.2'; ChassisHex = '65746830'; ChassisSubtype = 6 }
        }
        @{
            Name   = 'only the known device lists both addresses, as a hostile one with an address of its own does'
            First  = @{ Own = '198.18.10.1', '198.18.10.2'; Mac = '00005E005301' }
            Second = @{ Own = @('198.18.10.2'); Mac = '00005E005301' }
        }
        @{
            Name   = 'only the new device lists both addresses, as a hostile one with an address of its own does'
            First  = @{ Own = @('198.18.10.1'); Mac = '00005E005301' }
            Second = @{ Own = '198.18.10.1', '198.18.10.2'; Mac = '00005E005301' }
        }
        @{ Name = 'neither sent anything'; First = @{}; Second = @{} }
    ) {
        Get-TestMatch -First @(Get-TestIdentityVarbind @First) -Second @(Get-TestIdentityVarbind @Second) | Should-Be ''
    }
}
