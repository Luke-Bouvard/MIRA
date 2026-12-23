# Parser tests of the ENTITY-MIB chassis (P3.2). No test uses the network (plan section 7.3).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # The varbinds of one ENTITY-MIB row.
    function Get-TestEntity {
        param([string] $Index, [string] $Class, [string] $Model, [string] $Serial)
        New-MiraTestVarbind -Oid "1.3.6.1.2.1.47.1.1.1.1.5.$Index" -Type 'Integer32' -Text $Class
        New-MiraTestVarbind -Oid "1.3.6.1.2.1.47.1.1.1.1.11.$Index" -Text $Serial
        New-MiraTestVarbind -Oid "1.3.6.1.2.1.47.1.1.1.1.13.$Index" -Text $Model
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraSnmpChassis' {
    It 'takes the first chassis of the stack, not the stack or a power supply' {
        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind (Get-MiraTestSnmpFixture -Name 'switch')

        Assert-MiraTestSequence -Actual @($chassis.PSObject.Properties.Name) -Expected @('Model', 'SerialNumber', 'DecodeErrors')
        $chassis.Model | Should-Be 'EX-48P'
        $chassis.SerialNumber | Should-Be 'EXAMPLE0001'
        Assert-MiraTestSequence -Actual $chassis.DecodeErrors -Expected @()
    }

    It 'gives $null for a device without ENTITY-MIB' {
        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind (Get-MiraTestSnmpFixture -Name 'legacy')

        $chassis.Model | Should-BeNull
        $chassis.SerialNumber | Should-BeNull
        Assert-MiraTestSequence -Actual $chassis.DecodeErrors -Expected @()
    }

    It 'skips a chassis whose model is only spaces and whose serial is only FF bytes, and never mixes two chassis' {
        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind (Get-MiraTestSnmpFixture -Name 'odd-values')

        $chassis.SerialNumber | Should-Be 'EXAMPLE0003'
        $chassis.Model | Should-BeNull
    }

    It 'removes spaces and NUL bytes at the end of the model and serial number, and keeps spaces inside' {
        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind @(
            Get-TestEntity -Index '1' -Class '3' -Model 'EX 48P   ' -Serial "S1 `0 `0"
        )

        [string]::Equals($chassis.Model, 'EX 48P', [System.StringComparison]::Ordinal) | Should-BeTrue
        [string]::Equals($chassis.SerialNumber, 'S1', [System.StringComparison]::Ordinal) | Should-BeTrue
    }

    It 'orders the index by number, not by text' {
        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind @(
            Get-TestEntity -Index '10' -Class '3' -Model 'Ten' -Serial 'S10'
            Get-TestEntity -Index '9' -Class '3' -Model 'Nine' -Serial 'S9'
        )

        $chassis.Model | Should-Be 'Nine'
        $chassis.SerialNumber | Should-Be 'S9'
    }

    It 'gives $null when no entity is a chassis' {
        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind @(Get-TestEntity -Index '1' -Class '9' -Model 'Module' -Serial 'S1')

        $chassis.Model | Should-BeNull
        $chassis.SerialNumber | Should-BeNull
    }

    It 'reports a column without an index and does not fail' {
        $varbind = New-MiraTestVarbind -Oid '1.3.6.1.2.1.47.1.1.1.1.5' -Type 'Integer32' -Text '3'

        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind $varbind

        $chassis.Model | Should-BeNull
        Assert-MiraTestSequence -Actual @($chassis.DecodeErrors.Column) -Expected @('entPhysicalIndex')
    }

    It 'reports a class that is not a number and an index that is not one, and goes on' {
        $chassis = Invoke-MiraTestSnmpParser -Name 'ConvertFrom-MiraSnmpChassis' -Varbind @(
            New-MiraTestVarbind -Oid '1.3.6.1.2.1.47.1.1.1.1.5.1' -Text 'chassis'
            Get-TestEntity -Index '1.5' -Class '3' -Model 'Bad' -Serial 'S0'
            Get-TestEntity -Index '2' -Class '3' -Model 'Good' -Serial 'S2'
        )

        $chassis.Model | Should-Be 'Good'
        Assert-MiraTestSequence -Actual @($chassis.DecodeErrors.Column | Sort-Object) -Expected @('entPhysicalClass', 'entPhysicalIndex')
    }
}
