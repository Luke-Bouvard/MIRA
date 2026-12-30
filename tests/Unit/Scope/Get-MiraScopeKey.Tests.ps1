BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Get-TestScopeKey {
        param([string[]] $Subnet, [string[]] $Exclude = @())
        InModuleScope $MiraModuleName -Parameters @{ Subnet = $Subnet; Exclude = $Exclude } {
            param($Subnet, $Exclude)
            Get-MiraScopeKey -Subnet $Subnet -Exclude $Exclude
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraScopeKey' {
    It 'ignores the order and repeats of the subnets and of the exclusions' {
        $key = Get-TestScopeKey -Subnet '198.18.1.0/24', '198.18.2.0/24' -Exclude '198.18.1.1', '198.18.1.2'
        $other = Get-TestScopeKey -Subnet '198.18.2.0/24', '198.18.1.0/24', '198.18.2.0/24' -Exclude '198.18.1.2', '198.18.1.1', '198.18.1.1'

        $key | Should-HaveType -Expected ([string])
        $other | Should-Be $key
    }

    It 'gives another key for <Reason>' -ForEach @(
        @{ Reason = 'another subnet'; Subnet = @('198.18.2.0/24'); Exclude = @('198.18.1.1') }
        @{ Reason = 'one subnet more'; Subnet = @('198.18.1.0/24', '198.18.2.0/24'); Exclude = @('198.18.1.1') }
        @{ Reason = 'no exclusion'; Subnet = @('198.18.1.0/24'); Exclude = @() }
        @{ Reason = 'an exclusion that is a subnet instead'; Subnet = @('198.18.1.0/24', '198.18.1.1'); Exclude = @() }
    ) {
        $key = Get-TestScopeKey -Subnet '198.18.1.0/24' -Exclude '198.18.1.1'

        (Get-TestScopeKey -Subnet $Subnet -Exclude $Exclude) | Should-NotBe $key
    }

    It 'gives the same key for a scan summary and for the Parameters of its snapshot' {
        $snapshot = New-MiraTestSnapshot
        $keys = InModuleScope $MiraModuleName -Parameters @{ Snapshot = $snapshot } {
            param($Snapshot)
            $scan = @{
                ScanId             = $Snapshot.ScanId
                StartedAt          = $Snapshot.StartedAt
                FinishedAt         = $Snapshot.FinishedAt
                Subnet             = $Snapshot.Parameters.Subnets
                Exclude            = $Snapshot.Parameters.Exclude
                AddressesInScope   = 1
                DevicesFound       = 0
                UnmanagedNeighbors = 0
                SnmpDevices        = 0
                WarningCount       = 0
                ErrorCount         = 0
                TopologyMode       = 'Free'
            }
            $summary = New-MiraScanSummary @scan
            Get-MiraScopeKey -Subnet $summary.Subnets -Exclude $summary.Exclude
            Get-MiraScopeKey -Subnet $Snapshot.Parameters.Subnets -Exclude $Snapshot.Parameters.Exclude
        }

        $keys[0] | Should-Be $keys[1]
    }

    It 'refuses a scope without subnets' {
        { Get-TestScopeKey -Subnet @() } | Should-Throw
    }
}
