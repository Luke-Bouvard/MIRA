BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Invoke-TestMerge {
        # Runs Merge-MiraConfiguration in the module and returns the merged hashtable.
        param([hashtable] $Default, [hashtable] $Override)

        InModuleScope $MiraModuleName -Parameters @{ Default = $Default; Override = $Override } {
            param($Default, $Override)
            Merge-MiraConfiguration -Default $Default -Override $Override
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Merge-MiraConfiguration' {
    BeforeEach {
        $script:default = @{
            Parallel = $true
            Snmp     = @{ TimeoutMs = 2000; Retries = 2 }
            Report   = @{ Formats = @('Html', 'Csv') }
            Topology = @{ CoreDevices = @() }
        }
    }

    It 'returns a copy of the defaults for an empty override' {
        $result = Invoke-TestMerge -Default $default -Override @{}

        $result | Should-BeEquivalent $default
        [object]::ReferenceEquals($result, $default) | Should-BeFalse
        [object]::ReferenceEquals($result['Snmp'], $default['Snmp']) | Should-BeFalse
    }

    It 'replaces a nested value and keeps its siblings' {
        $result = Invoke-TestMerge -Default $default -Override @{ Snmp = @{ TimeoutMs = 5000 } }

        $result['Snmp']['TimeoutMs'] | Should-Be 5000
        $result['Snmp']['Retries'] | Should-Be 2
        $result['Parallel'] | Should-BeTrue
    }

    It 'replaces a top-level value' {
        $result = Invoke-TestMerge -Default $default -Override @{ Parallel = $false }

        $result['Parallel'] | Should-BeFalse
    }

    It 'replaces a list instead of appending to it' {
        $result = Invoke-TestMerge -Default $default -Override @{ Report = @{ Formats = @('Csv') } }

        Should-HaveType -Actual $result['Report']['Formats'] -Expected ([object[]])
        Assert-MiraTestSequence -Actual $result['Report']['Formats'] -Expected @('Csv')
    }

    It 'turns a single value for a list into a list with one item' {
        $result = Invoke-TestMerge -Default $default -Override @{ Topology = @{ CoreDevices = 'core1' } }

        Should-HaveType -Actual $result['Topology']['CoreDevices'] -Expected ([object[]])
        Assert-MiraTestSequence -Actual $result['Topology']['CoreDevices'] -Expected @('core1')
    }

    It 'keeps an empty list as an empty list' {
        $result = Invoke-TestMerge -Default $default -Override @{ Topology = @{ CoreDevices = @() } }

        Should-HaveType -Actual $result['Topology']['CoreDevices'] -Expected ([object[]])
        @($result['Topology']['CoreDevices']).Count | Should-Be 0
    }

    It 'leaves out keys that are not in the defaults, at any level' {
        $result = Invoke-TestMerge -Default $default -Override @{ Colour = 'blue'; Snmp = @{ Timeout = 1 } }

        $result.ContainsKey('Colour') | Should-BeFalse
        $result['Snmp'].ContainsKey('Timeout') | Should-BeFalse
    }

    It 'keeps the key names of the defaults when the override uses another case' {
        $result = Invoke-TestMerge -Default $default -Override @{ snmp = @{ timeoutms = 5000 } }

        Assert-MiraTestSequence -Actual @($result.Keys | Sort-Object) -Expected @('Parallel', 'Report', 'Snmp', 'Topology')
        Assert-MiraTestSequence -Actual @($result['Snmp'].Keys | Sort-Object) -Expected @('Retries', 'TimeoutMs')
        $result['Snmp']['TimeoutMs'] | Should-Be 5000
    }

    It 'changes neither the defaults nor the override' {
        $override = @{ Snmp = @{ TimeoutMs = 5000 }; Report = @{ Formats = 'Csv' } }

        $null = Invoke-TestMerge -Default $default -Override $override

        $default['Snmp']['TimeoutMs'] | Should-Be 2000
        Assert-MiraTestSequence -Actual $default['Report']['Formats'] -Expected @('Html', 'Csv')
        $override['Report']['Formats'] | Should-Be 'Csv'
    }

    It 'returns a list in the result that is not the list of the defaults' {
        $result = Invoke-TestMerge -Default $default -Override @{}

        [object]::ReferenceEquals($result['Report']['Formats'], $default['Report']['Formats']) | Should-BeFalse
    }
}
