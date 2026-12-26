# Unit tests of New-MiraSnmpWorkItem, the one place that builds the work items of the SnmpWalk worker
# (plan section 5.6). The worker itself runs only against the lab (tests/Integration).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:community = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-community'
    $script:itemKeys = @(
        'Address', 'BackoffBaseMs', 'ByteCount', 'Credential', 'DeviceTimeBudgetSeconds', 'ElapsedMs', 'LogQueue',
        'MaxBytesPerDevice', 'MaxRepetitions', 'MaxVarbindsPerDevice', 'Mode', 'Port', 'Retries', 'Root', 'TimeoutMs', 'VarbindCount'
    )

    # Returns a work item built with the default configuration, changed by the Snmp settings in
    # Snmp, and with the parameters in Parameter.
    function Get-TestWorkItem {
        param([hashtable] $Snmp = @{}, [hashtable] $Parameter = @{})
        [hashtable] $arguments = @{ Snmp = $Snmp; Parameter = $Parameter; Community = $community }
        InModuleScope $MiraModuleName -Parameters $arguments {
            param([hashtable] $Snmp, [hashtable] $Parameter, [securestring] $Community)
            $config = Get-MiraConfiguration
            foreach ($key in $Snmp.Keys) {
                $config['Snmp'][$key] = $Snmp[$key]
            }
            $credential = New-MiraSnmpCredential -Community $Community -Name 'Lab'
            $queue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
            [hashtable] $itemParameters = @{ Address = '198.18.1.11'; SnmpCredential = $credential; Config = $config; LogQueue = $queue }
            foreach ($key in $Parameter.Keys) {
                $itemParameters[$key] = $Parameter[$key]
            }
            [pscustomobject]@{
                Item       = New-MiraSnmpWorkItem @itemParameters
                Credential = $credential
                Queue      = $queue
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'New-MiraSnmpWorkItem' {
    Context 'Probe' {
        It 'builds a probe with the probe timeout, no retries and no walks' {
            $result = Get-TestWorkItem -Snmp @{ ProbeTimeoutMs = 700; TimeoutMs = 3000; Retries = 4 } -Parameter @{ Probe = $true }

            $result.Item | Should-HaveType ([hashtable])
            $result.Item.Mode | Should-Be 'Probe'
            $result.Item.TimeoutMs | Should-Be 700
            $result.Item.Retries | Should-Be 0
            Assert-MiraTestSequence -Actual @($result.Item.Root) -Expected @()
        }
    }

    Context 'Walk' {
        It 'builds a walk with the timeout, retries, backoff, bulk size and budget of the configuration' {
            [hashtable] $snmp = @{ ProbeTimeoutMs = 700; TimeoutMs = 3000; Retries = 4; BackoffBaseMs = 125; MaxRepetitions = 10; DeviceTimeBudgetSeconds = 30 }

            $result = Get-TestWorkItem -Snmp $snmp -Parameter @{ Root = @('1.3.6.1.2.1.1', '1.3.6.1.2.1.2.2.1') }

            $result.Item.Mode | Should-Be 'Walk'
            $result.Item.TimeoutMs | Should-Be 3000
            $result.Item.Retries | Should-Be 4
            $result.Item.BackoffBaseMs | Should-Be 125
            $result.Item.MaxRepetitions | Should-Be 10
            $result.Item.DeviceTimeBudgetSeconds | Should-Be 30
            Assert-MiraTestSequence -Actual @($result.Item.Root) -Expected @('1.3.6.1.2.1.1', '1.3.6.1.2.1.2.2.1')
        }

        It 'carries the data limits, and starts at zero for a device that was not walked yet' {
            $result = Get-TestWorkItem -Snmp @{ MaxVarbindsPerDevice = 5000 } -Parameter @{ Root = '1.3.6.1.2.1.1' }

            $result.Item.MaxVarbindsPerDevice | Should-Be 5000
            $result.Item.MaxBytesPerDevice | Should-Be 16777216
            $result.Item.ElapsedMs | Should-Be 0
            $result.Item.VarbindCount | Should-Be 0
            $result.Item.ByteCount | Should-Be 0
        }

        It 'carries what earlier walk items of the device used of its budget and its data limits' {
            $result = Get-TestWorkItem -Parameter @{ Root = '1.3.6.1.2.1.1'; ElapsedMs = 12345; VarbindCount = 678; ByteCount = 91011 }

            $result.Item.ElapsedMs | Should-Be 12345
            $result.Item.VarbindCount | Should-Be 678
            $result.Item.ByteCount | Should-Be 91011
        }

        It 'keeps the roots as an array of text when there is one root' {
            $result = Get-TestWorkItem -Parameter @{ Root = '1.3.6.1.2.1.1' }

            Should-HaveType -Actual $result.Item.Root -Expected ([string[]])
            @($result.Item.Root).Count | Should-Be 1
        }

        It 'refuses the root <Name>' -ForEach @(
            @{ Name = 'empty text'; Root = '' }
            @{ Name = 'with one arc'; Root = '1' }
            @{ Name = 'with a leading dot'; Root = '.1.3.6.1' }
            @{ Name = 'with a trailing dot'; Root = '1.3.6.1.' }
            @{ Name = 'with a trailing newline'; Root = "1.3.6.1`n" }
            @{ Name = 'with a letter'; Root = '1.3.6.x' }
        ) {
            { Get-TestWorkItem -Parameter @{ Root = $Root } } | Should-Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }
    }

    It 'carries the address, the port, the credential and the log queue with -<Mode>' -ForEach @(
        @{ Mode = 'Probe'; Parameter = @{ Probe = $true } }
        @{ Mode = 'Root'; Parameter = @{ Root = '1.3.6.1.2.1.1' } }
    ) {
        $result = Get-TestWorkItem -Snmp @{ Port = 1161 } -Parameter $Parameter

        $result.Item.Address | Should-Be '198.18.1.11'
        $result.Item.Port | Should-Be 1161
        [object]::ReferenceEquals($result.Item.Credential, $result.Credential) | Should-BeTrue
        [object]::ReferenceEquals($result.Item.LogQueue, $result.Queue) | Should-BeTrue
    }

    It 'has exactly the keys the worker reads with -<Mode>' -ForEach @(
        @{ Mode = 'Probe'; Parameter = @{ Probe = $true } }
        @{ Mode = 'Root'; Parameter = @{ Root = '1.3.6.1.2.1.1' } }
    ) {
        $result = Get-TestWorkItem -Parameter $Parameter

        Assert-MiraTestSequence -Actual @($result.Item.Keys | Sort-Object) -Expected $itemKeys
    }

    It 'needs either -Probe or -Root, not both' -ForEach @(
        @{ Parameter = @{} }
        @{ Parameter = @{ Probe = $true; Root = '1.3.6.1.2.1.1' } }
    ) {
        { Get-TestWorkItem -Parameter $Parameter } | Should-Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
    }

    It 'refuses -Probe:$false as a MIRA bug instead of building a walk without roots' {
        { Get-TestWorkItem -Parameter @{ Probe = $false } } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
    }

    It 'refuses the address <Address>' -ForEach @(
        @{ Address = '198.18.1' }
        @{ Address = '198.18.1.256' }
        @{ Address = '010.0.0.1' }
        @{ Address = "198.18.1.11`n" }
    ) {
        { Get-TestWorkItem -Parameter @{ Probe = $true; Address = $Address } } | Should-Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
    }

    It 'refuses a credential that New-MiraSnmpCredential did not make, without showing its values' {
        $plain = [pscustomobject]@{ Name = 'Lab'; Version = 'V2c'; Community = 'MIRA-CANARY-plain' }

        $thrown = { Get-TestWorkItem -Parameter @{ Probe = $true; SnmpCredential = $plain } } | Should-Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])

        $thrown.Exception.Message | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'refuses a configuration without an Snmp section' {
        { Get-TestWorkItem -Parameter @{ Probe = $true; Config = @{ Parallel = $true } } } | Should-Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
    }

    It 'logs nothing' {
        $result = Get-TestWorkItem -Parameter @{ Probe = $true }

        $result.Queue.Count | Should-Be 0
    }
}
