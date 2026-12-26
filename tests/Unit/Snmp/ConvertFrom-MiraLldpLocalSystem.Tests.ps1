# Parser tests of the LLDP data that a device has about itself (P3.3). No test uses the network (plan
# section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraLldpLocalSystem' {
    It 'reads the chassis id, the name and the enabled capabilities of the switch' {
        $local = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpLocalSystem' -Varbind (Get-MiraTestSnmpFixture -Name 'lldp')

        Assert-MiraTestSequence -Actual @($local.PSObject.Properties.Name) -Expected @('ChassisIdSubtype', 'ChassisId', 'Name', 'Capabilities', 'DecodeErrors')
        $local.ChassisIdSubtype | Should-Be 4
        $local.ChassisId | Should-Be '00005e005300'
        $local.Name | Should-Be 'core1'
        Assert-MiraTestSequence -Actual $local.Capabilities -Expected @('Bridge', 'Router')
        Assert-MiraTestSequence -Actual $local.DecodeErrors -Expected @()
    }

    It 'keeps a binary chassis id as hex, and reads no capabilities from an empty value' {
        $local = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpLocalSystem' -Varbind (Get-MiraTestSnmpFixture -Name 'lldp-odd-values')

        $local.ChassisIdSubtype | Should-Be 7
        $local.ChassisId | Should-Be 'ff0a1b2c'
        [string]::Equals($local.Name, 'odd1', [System.StringComparison]::Ordinal) | Should-BeTrue
        Assert-MiraTestSequence -Actual $local.Capabilities -Expected @()
        Assert-MiraTestSequence -Actual $local.DecodeErrors -Expected @()
    }

    It 'gives $null and an empty list for a device without LLDP' {
        $local = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpLocalSystem' -Varbind (Get-MiraTestSnmpFixture -Name 'legacy')

        $local.ChassisIdSubtype | Should-BeNull
        $local.ChassisId | Should-BeNull
        $local.Name | Should-BeNull
        Assert-MiraTestSequence -Actual $local.Capabilities -Expected @()
        Assert-MiraTestSequence -Actual $local.DecodeErrors -Expected @()
    }

    It 'reports the values that cannot be read by the names of their objects' {
        $local = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraLldpLocalSystem' -Varbind @(
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.1.0' -Type 'Integer32' -Text '9'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.2.0' -Type 'Integer32' -Text '5'
            New-MiraTestVarbind -Oid '1.0.8802.1.1.2.1.3.6.0' -Type 'Integer32' -Text '40'
        )

        $local.ChassisId | Should-BeNull
        Assert-MiraTestSequence -Actual @($local.DecodeErrors.Column | Sort-Object) -Expected @('lldpLocChassisId', 'lldpLocChassisIdSubtype', 'lldpLocSysCapEnabled')
    }
}
