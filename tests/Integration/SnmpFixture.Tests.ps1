# Integration test of tests/Helpers/Export-MiraSnmpFixture.ps1 against the running lab (plan sections 7.2
# and 7.3): what it records now is what tests/Fixtures/snmp holds, so the fixtures have the shape and the
# values of live worker output. tests/Lab/Export-MiraSnmpFixture.Tests.ps1 tests what it refuses.
#
# Linux only. Needs a running lab: ./lab/Start-MiraLab.ps1 -Topology small. Sends SNMP only to that lab, and
# writes only under TestDrive.
#
# Run it with ./build/build.ps1 -Task IntegrationTest, or alone:
#   Invoke-Pester -Path ./tests/Integration/SnmpFixture.Tests.ps1 -Output Detailed

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:repositoryRoot = Get-MiraTestRepositoryRoot
    $script:exporter = Join-Path -Path $repositoryRoot -ChildPath 'tests/Helpers/Export-MiraSnmpFixture.ps1'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Export-MiraSnmpFixture.ps1 against the running lab' -Skip:(-not $IsLinux) {
    BeforeAll {
        [string] $manifestPath = "$repositoryRoot/lab/out/lab.manifest.json"
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            throw 'The lab was never started. Run: ./lab/Start-MiraLab.ps1 -Topology small'
        }
        $script:topology = ([System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json).topology
    }

    It 'records the default devices, with small exactly as the fixtures in the repository' {
        $files = @(& $exporter -OutputPath $TestDrive)

        Assert-MiraTestSequence -Actual @($files.Name | Sort-Object) -Expected @('lab-core-1.json', 'lab-prn-1.json', 'lab-rtr-1.json', 'lab-srv-1.json')
        foreach ($file in $files) {
            [string] $live = [System.IO.File]::ReadAllText($file.FullName)
            @($live | ConvertFrom-Json).Count | Should-BeGreaterThan 0
            # The fixtures come from small. The other topologies change some of these devices on purpose.
            if ($topology -ceq 'small') {
                [string] $committed = [System.IO.File]::ReadAllText("$repositoryRoot/tests/Fixtures/snmp/$($file.Name)")
                ($live -ceq $committed) | Should-BeTrue -Because "$($file.Name) must be recorded again with Export-MiraSnmpFixture.ps1 when the lab data changes"
            }
        }
    }

    It 'records a device that speaks only SNMPv3' {
        $file = & $exporter -Device 'dist-1' -OutputPath $TestDrive

        $name = [System.IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json | Where-Object -Property Oid -CEQ -Value '1.3.6.1.2.1.1.5.0'
        $name.Text | Should-Be 'dist-1'
    }

    It 'refuses the slow device, because one of its walks fails' {
        { & $exporter -Device 'acc-4' -OutputPath $TestDrive } | Should-Throw -ExceptionMessage '*acc-4*SNMP_WALK_PARTIAL*'
        Test-Path -LiteralPath "$TestDrive/lab-acc-4.json" | Should-BeFalse
    }
}
