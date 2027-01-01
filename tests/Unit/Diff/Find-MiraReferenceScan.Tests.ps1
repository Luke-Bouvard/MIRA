BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Three scans of two scopes: the newest has another subnet.
    foreach ($scan in @(@{ Day = 28; Subnet = '198.18.1.0/24' }, @{ Day = 29; Subnet = '198.18.1.0/24' }, @{ Day = 30; Subnet = '198.18.2.0/24' })) {
        $snapshot = New-MiraTestSnapshot -ScanId "202612$($scan.Day)T101500Z-1a2b3c4d"
        $snapshot.Parameters.Subnets = [string[]]@($scan.Subnet)
        $snapshot.Parameters.Exclude = [string[]]@()
        $null = Save-MiraTestSnapshot -Snapshot $snapshot
    }

    function Find-TestReference {
        param([Parameter(Mandatory)] [hashtable] $Parameters)
        InModuleScope $MiraModuleName -Parameters @{ Parameters = $Parameters } {
            param($Parameters)
            Find-MiraReferenceScan -Backend 'Json' @Parameters
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Find-MiraReferenceScan' {
    It 'returns the id of the latest scan of the scope before the given scan' {
        Find-TestReference -Parameters @{ Subnet = '198.18.1.0/24'; Before = '20261229T101500Z-1a2b3c4d' } | Should-Be '20261228T101500Z-1a2b3c4d'
    }

    It 'works for a scan that is not stored yet, as at the start of a scan' {
        Find-TestReference -Parameters @{ Subnet = '198.18.1.0/24'; Before = '20261231T101500Z-1a2b3c4d' } | Should-Be '20261229T101500Z-1a2b3c4d'
    }

    It 'returns nothing when <Reason>' -ForEach @(
        @{ Reason = 'the scope has no earlier scan'; Parameters = @{ Subnet = '198.18.1.0/24'; Before = '20261228T101500Z-1a2b3c4d' } }
        @{ Reason = 'the exclusions differ'; Parameters = @{ Subnet = '198.18.1.0/24'; Exclude = '198.18.1.7'; Before = '20261231T101500Z-1a2b3c4d' } }
    ) {
        @(Find-TestReference -Parameters $Parameters).Count | Should-Be 0
    }
}
