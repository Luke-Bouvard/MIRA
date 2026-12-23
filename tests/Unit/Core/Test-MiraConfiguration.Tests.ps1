BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:defaultsPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Data/defaults.psd1"

    function ConvertTo-TestConfiguration {
        # Builds a nested configuration hashtable that sets one value at a dotted key path.
        param([string] $Path, [AllowNull()] [object] $Value)

        $parts = $Path.Split('.')
        $root = @{}
        $current = $root
        for ($index = 0; $index -lt $parts.Count - 1; $index++) {
            $current[$parts[$index]] = @{}
            $current = $current[$parts[$index]]
        }
        $current[$parts[-1]] = $Value
        $root
    }

    function Invoke-TestConfiguration {
        # Runs Test-MiraConfiguration and returns its result, errors and warnings.
        param([hashtable] $Configuration, [string] $Source)

        $arguments = @{ Configuration = $Configuration }
        if ($Source) {
            $arguments['Source'] = $Source
        }
        $output = @(InModuleScope $MiraModuleName -Parameters $arguments {
                param($Configuration, $Source)
                $testArguments = @{ Configuration = $Configuration }
                if ($Source) {
                    $testArguments['Source'] = $Source
                }
                Test-MiraConfiguration @testArguments -ErrorAction SilentlyContinue -ErrorVariable configErrors -WarningVariable configWarnings -WarningAction SilentlyContinue
                [pscustomobject]@{ Errors = @($configErrors); Warnings = @($configWarnings) }
            })
        [pscustomobject]@{
            Result   = $output[0]
            Errors   = @($output[1].Errors)
            Warnings = @($output[1].Warnings)
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Test-MiraConfiguration' {
    It 'accepts the shipped defaults without errors or warnings' {
        $outcome = Invoke-TestConfiguration -Configuration (Import-PowerShellDataFile -LiteralPath $defaultsPath)

        $outcome.Result | Should-BeTrue
        $outcome.Errors.Count | Should-Be 0
        $outcome.Warnings.Count | Should-Be 0
    }

    It 'has a rule for every key in defaults.psd1 and no rule without a default' {
        $defaults = Import-PowerShellDataFile -LiteralPath $defaultsPath
        $defaultPaths = [System.Collections.Generic.List[string]]::new()
        foreach ($key in $defaults.Keys) {
            $defaultPaths.Add($key)
            if ($defaults[$key] -is [hashtable]) {
                foreach ($childKey in $defaults[$key].Keys) {
                    $defaultPaths.Add("$key.$childKey")
                }
            }
        }
        $rulePaths = @(InModuleScope $MiraModuleName { $script:MiraConfigurationRule.Keys })

        Assert-MiraTestSequence -Actual @($rulePaths | Sort-Object) -Expected @($defaultPaths | Sort-Object)
    }

    It 'accepts a partial configuration' {
        $outcome = Invoke-TestConfiguration -Configuration @{ Snmp = @{ TimeoutMs = 5000 } }

        $outcome.Result | Should-BeTrue
        $outcome.Errors.Count | Should-Be 0
    }

    It 'matches keys without regard to case' {
        $outcome = Invoke-TestConfiguration -Configuration @{ snmp = @{ timeoutms = 5000 } }

        $outcome.Result | Should-BeTrue
        $outcome.Warnings.Count | Should-Be 0
    }

    It 'reports the plan example for Snmp.TimeoutMs = 0 exactly' {
        $outcome = Invoke-TestConfiguration -Configuration @{ Snmp = @{ TimeoutMs = 0 } }

        $outcome.Result | Should-BeFalse
        $outcome.Errors.Count | Should-Be 1
        $outcome.Errors[0].Exception.Message | Should-Be 'Snmp.TimeoutMs must be between 100 and 60000, got 0'
        ($outcome.Errors[0].FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $outcome.Errors[0].TargetObject | Should-Be 'Snmp.TimeoutMs'
        "$($outcome.Errors[0])" | Should-Be 'Snmp.TimeoutMs must be between 100 and 60000, got 0. Correct the setting named in the message and run the command again.'
    }

    It 'accepts <Path> = <Value> at the edge of its range' -ForEach @(
        @{ Path = 'SchemaVersion'; Value = 1 }
        @{ Path = 'Scope.MaxAddresses'; Value = 1 }
        @{ Path = 'Scope.MaxAddresses'; Value = 16777216 }
        @{ Path = 'Icmp.TimeoutMs'; Value = 100 }
        @{ Path = 'Icmp.TimeoutMs'; Value = 60000 }
        @{ Path = 'Icmp.ThrottleLimit'; Value = 1 }
        @{ Path = 'Icmp.ThrottleLimit'; Value = 1024 }
        @{ Path = 'Snmp.Port'; Value = 1 }
        @{ Path = 'Snmp.Port'; Value = 65535 }
        @{ Path = 'Snmp.ProbeTimeoutMs'; Value = 100 }
        @{ Path = 'Snmp.ProbeTimeoutMs'; Value = 60000 }
        @{ Path = 'Snmp.ProbeThrottleLimit'; Value = 1 }
        @{ Path = 'Snmp.ProbeThrottleLimit'; Value = 256 }
        @{ Path = 'Snmp.TimeoutMs'; Value = 100 }
        @{ Path = 'Snmp.TimeoutMs'; Value = 60000 }
        @{ Path = 'Snmp.Retries'; Value = 0 }
        @{ Path = 'Snmp.Retries'; Value = 10 }
        @{ Path = 'Snmp.BackoffBaseMs'; Value = 0 }
        @{ Path = 'Snmp.BackoffBaseMs'; Value = 10000 }
        @{ Path = 'Snmp.MaxRepetitions'; Value = 1 }
        @{ Path = 'Snmp.MaxRepetitions'; Value = 100 }
        @{ Path = 'Snmp.ThrottleLimit'; Value = 1 }
        @{ Path = 'Snmp.ThrottleLimit'; Value = 256 }
        @{ Path = 'Snmp.DeviceTimeBudgetSeconds'; Value = 1 }
        @{ Path = 'Snmp.DeviceTimeBudgetSeconds'; Value = 3600 }
        @{ Path = 'Snmp.MaxVarbindsPerDevice'; Value = 1000 }
        @{ Path = 'Snmp.MaxVarbindsPerDevice'; Value = 10000000 }
        @{ Path = 'Snmp.DiscoveryPasses'; Value = 1 }
        @{ Path = 'Snmp.DiscoveryPasses'; Value = 5 }
        @{ Path = 'Storage.SnapshotRetention'; Value = 0 }
        @{ Path = 'Storage.SnapshotRetention'; Value = 100000 }
        @{ Path = 'Logging.RetentionDays'; Value = 1 }
        @{ Path = 'Logging.RetentionDays'; Value = 3650 }
    ) {
        $outcome = Invoke-TestConfiguration -Configuration (ConvertTo-TestConfiguration -Path $Path -Value $Value)

        $outcome.Errors.Count | Should-Be 0
        $outcome.Result | Should-BeTrue
    }

    It 'rejects <Path> = <Value> outside its range' -ForEach @(
        @{ Path = 'SchemaVersion'; Value = 2; Expected = 'SchemaVersion must be 1, got 2' }
        @{ Path = 'Scope.MaxAddresses'; Value = 0; Expected = 'Scope.MaxAddresses must be between 1 and 16777216, got 0' }
        @{ Path = 'Scope.MaxAddresses'; Value = 16777217; Expected = 'Scope.MaxAddresses must be between 1 and 16777216, got 16777217' }
        @{ Path = 'Icmp.TimeoutMs'; Value = 99; Expected = 'Icmp.TimeoutMs must be between 100 and 60000, got 99' }
        @{ Path = 'Icmp.TimeoutMs'; Value = 60001; Expected = 'Icmp.TimeoutMs must be between 100 and 60000, got 60001' }
        @{ Path = 'Icmp.ThrottleLimit'; Value = 0; Expected = 'Icmp.ThrottleLimit must be between 1 and 1024, got 0' }
        @{ Path = 'Icmp.ThrottleLimit'; Value = 1025; Expected = 'Icmp.ThrottleLimit must be between 1 and 1024, got 1025' }
        @{ Path = 'Snmp.Port'; Value = 0; Expected = 'Snmp.Port must be between 1 and 65535, got 0' }
        @{ Path = 'Snmp.Port'; Value = 65536; Expected = 'Snmp.Port must be between 1 and 65535, got 65536' }
        @{ Path = 'Snmp.ProbeTimeoutMs'; Value = 99; Expected = 'Snmp.ProbeTimeoutMs must be between 100 and 60000, got 99' }
        @{ Path = 'Snmp.ProbeTimeoutMs'; Value = 60001; Expected = 'Snmp.ProbeTimeoutMs must be between 100 and 60000, got 60001' }
        @{ Path = 'Snmp.ProbeThrottleLimit'; Value = 0; Expected = 'Snmp.ProbeThrottleLimit must be between 1 and 256, got 0' }
        @{ Path = 'Snmp.ProbeThrottleLimit'; Value = 257; Expected = 'Snmp.ProbeThrottleLimit must be between 1 and 256, got 257' }
        @{ Path = 'Snmp.TimeoutMs'; Value = 60001; Expected = 'Snmp.TimeoutMs must be between 100 and 60000, got 60001' }
        @{ Path = 'Snmp.Retries'; Value = -1; Expected = 'Snmp.Retries must be between 0 and 10, got -1' }
        @{ Path = 'Snmp.Retries'; Value = 11; Expected = 'Snmp.Retries must be between 0 and 10, got 11' }
        @{ Path = 'Snmp.BackoffBaseMs'; Value = -1; Expected = 'Snmp.BackoffBaseMs must be between 0 and 10000, got -1' }
        @{ Path = 'Snmp.BackoffBaseMs'; Value = 10001; Expected = 'Snmp.BackoffBaseMs must be between 0 and 10000, got 10001' }
        @{ Path = 'Snmp.MaxRepetitions'; Value = 0; Expected = 'Snmp.MaxRepetitions must be between 1 and 100, got 0' }
        @{ Path = 'Snmp.MaxRepetitions'; Value = 101; Expected = 'Snmp.MaxRepetitions must be between 1 and 100, got 101' }
        @{ Path = 'Snmp.ThrottleLimit'; Value = 0; Expected = 'Snmp.ThrottleLimit must be between 1 and 256, got 0' }
        @{ Path = 'Snmp.ThrottleLimit'; Value = 257; Expected = 'Snmp.ThrottleLimit must be between 1 and 256, got 257' }
        @{ Path = 'Snmp.DeviceTimeBudgetSeconds'; Value = 0; Expected = 'Snmp.DeviceTimeBudgetSeconds must be between 1 and 3600, got 0' }
        @{ Path = 'Snmp.DeviceTimeBudgetSeconds'; Value = 3601; Expected = 'Snmp.DeviceTimeBudgetSeconds must be between 1 and 3600, got 3601' }
        @{ Path = 'Snmp.MaxVarbindsPerDevice'; Value = 0; Expected = 'Snmp.MaxVarbindsPerDevice must be between 1000 and 10000000, got 0' }
        @{ Path = 'Snmp.MaxVarbindsPerDevice'; Value = 10000001; Expected = 'Snmp.MaxVarbindsPerDevice must be between 1000 and 10000000, got 10000001' }
        @{ Path = 'Snmp.DiscoveryPasses'; Value = 0; Expected = 'Snmp.DiscoveryPasses must be between 1 and 5, got 0' }
        @{ Path = 'Snmp.DiscoveryPasses'; Value = 6; Expected = 'Snmp.DiscoveryPasses must be between 1 and 5, got 6' }
        @{ Path = 'Storage.SnapshotRetention'; Value = -1; Expected = 'Storage.SnapshotRetention must be between 0 and 100000, got -1' }
        @{ Path = 'Storage.SnapshotRetention'; Value = 100001; Expected = 'Storage.SnapshotRetention must be between 0 and 100000, got 100001' }
        @{ Path = 'Logging.RetentionDays'; Value = 0; Expected = 'Logging.RetentionDays must be between 1 and 3650, got 0' }
        @{ Path = 'Logging.RetentionDays'; Value = 3651; Expected = 'Logging.RetentionDays must be between 1 and 3650, got 3651' }
    ) {
        $outcome = Invoke-TestConfiguration -Configuration (ConvertTo-TestConfiguration -Path $Path -Value $Value)

        $outcome.Result | Should-BeFalse
        $outcome.Errors.Count | Should-Be 1
        $outcome.Errors[0].Exception.Message | Should-Be $Expected
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'a whole number written as text'; Path = 'Snmp.TimeoutMs'; Value = '2000'; Expected = 'Snmp.TimeoutMs must be a whole number, got text (String)' }
        @{ Case = 'a number with a fraction'; Path = 'Snmp.TimeoutMs'; Value = 1.5; Expected = 'Snmp.TimeoutMs must be a whole number, got 1.5 (Double)' }
        @{ Case = 'a Boolean for a number'; Path = 'Snmp.Retries'; Value = $true; Expected = 'Snmp.Retries must be a whole number, got True (Boolean)' }
        @{ Case = 'an empty value for a number'; Path = 'Icmp.TimeoutMs'; Value = $null; Expected = 'Icmp.TimeoutMs must be a whole number, got $null' }
        @{ Case = 'text for a Boolean'; Path = 'Parallel'; Value = 'yes'; Expected = "Parallel must be `$true or `$false, got text (String)" }
        @{ Case = 'a number for a Boolean'; Path = 'Arp.Enabled'; Value = 1; Expected = "Arp.Enabled must be `$true or `$false, got 1 (Int32)" }
        @{ Case = 'an unknown ICMP method'; Path = 'Icmp.Method'; Value = 'Fast'; Expected = "Icmp.Method must be one of PingAsync, Ping, TestConnection, got 'Fast'" }
        @{ Case = 'a list for a single choice'; Path = 'Icmp.Method'; Value = @('Ping'); Expected = 'Icmp.Method must be one of PingAsync, Ping, TestConnection, got a list (Object[])' }
        @{ Case = 'an unknown storage backend'; Path = 'Storage.Backend'; Value = 'Sqlite'; Expected = "Storage.Backend must be one of Json, got 'Sqlite'" }
        @{ Case = 'an unknown log level'; Path = 'Logging.Level'; Value = 'Verbose'; Expected = "Logging.Level must be one of Debug, Information, Warning, Error, got 'Verbose'" }
        @{ Case = 'an unknown report format'; Path = 'Report.Formats'; Value = @('Html', 'Pdf'); Expected = "Report.Formats must only hold Html, Csv, got 'Pdf'" }
        @{ Case = 'an empty report format list'; Path = 'Report.Formats'; Value = @(); Expected = 'Report.Formats must hold at least one of Html, Csv' }
        @{ Case = 'a repeated report format'; Path = 'Report.Formats'; Value = @('Csv', 'csv'); Expected = "Report.Formats holds 'csv' more than once" }
        @{ Case = 'a number in the report formats'; Path = 'Report.Formats'; Value = @(1); Expected = 'Report.Formats must only hold Html, Csv, got 1 (Int32)' }
        @{ Case = 'an unknown diff property'; Path = 'Diff.Properties'; Value = @('Name', 'Uptime'); Expected = "Diff.Properties must only hold Name, Model, Description, SerialNumber, IpAddresses, MacAddresses, Interfaces, Level, Neighbors, SnmpReachable, got 'Uptime'" }
        @{ Case = 'an empty diff property list'; Path = 'Diff.Properties'; Value = @(); Expected = 'Diff.Properties must hold at least one of Name, Model, Description, SerialNumber, IpAddresses, MacAddresses, Interfaces, Level, Neighbors, SnmpReachable' }
        @{ Case = 'an empty core device name'; Path = 'Topology.CoreDevices'; Value = @('core1', ' '); Expected = "Topology.CoreDevices must only hold names, addresses or ids that are not empty, got ' '" }
        @{ Case = 'a number as core device'; Path = 'Topology.CoreDevices'; Value = @(5); Expected = 'Topology.CoreDevices must only hold names, addresses or ids that are not empty, got 5 (Int32)' }
        @{ Case = 'a value for a section'; Path = 'Snmp'; Value = 5; Expected = 'Snmp must be a section of settings, such as Snmp = @{ ... }, got 5 (Int32)' }
    ) {
        $outcome = Invoke-TestConfiguration -Configuration (ConvertTo-TestConfiguration -Path $Path -Value $Value)

        $outcome.Result | Should-BeFalse
        $outcome.Errors.Count | Should-Be 1
        $outcome.Errors[0].Exception.Message | Should-Be $Expected
        $outcome.Errors[0].TargetObject | Should-Be $Path
    }

    It 'accepts <Case>' -ForEach @(
        @{ Case = 'a whole number stored as Int64'; Path = 'Scope.MaxAddresses'; Value = [long]65536 }
        @{ Case = 'a single report format given without a list'; Path = 'Report.Formats'; Value = 'Csv' }
        @{ Case = 'report formats in another case'; Path = 'Report.Formats'; Value = @('html') }
        @{ Case = 'an empty core device list'; Path = 'Topology.CoreDevices'; Value = @() }
        @{ Case = 'a single core device given without a list'; Path = 'Topology.CoreDevices'; Value = 'core1' }
        @{ Case = 'Parallel turned off'; Path = 'Parallel'; Value = $false }
    ) {
        $outcome = Invoke-TestConfiguration -Configuration (ConvertTo-TestConfiguration -Path $Path -Value $Value)

        $outcome.Errors.Count | Should-Be 0
        $outcome.Result | Should-BeTrue
    }

    It 'reports every invalid key, not only the first' {
        $configuration = @{
            Icmp = @{ TimeoutMs = 0 }
            Snmp = @{ Retries = 99; Port = 'snmp' }
        }

        $outcome = Invoke-TestConfiguration -Configuration $configuration

        $outcome.Result | Should-BeFalse
        Assert-MiraTestSequence -Actual @($outcome.Errors.TargetObject | Sort-Object) -Expected @('Icmp.TimeoutMs', 'Snmp.Port', 'Snmp.Retries')
    }

    It 'warns about an unknown key with its full path and still returns true' {
        $outcome = Invoke-TestConfiguration -Configuration @{ Snmp = @{ Timeout = 5000 }; Colour = 'blue' }

        $outcome.Result | Should-BeTrue
        $outcome.Errors.Count | Should-Be 0
        $outcome.Warnings.Count | Should-Be 2
        $messages = @($outcome.Warnings.Message | Sort-Object)
        $messages[0] | Should-BeLikeString "*configuration key 'Colour'*is ignored*"
        $messages[1] | Should-BeLikeString "*configuration key 'Snmp.Timeout'*is ignored*"
    }

    It 'rejects a section where a value belongs' {
        $outcome = Invoke-TestConfiguration -Configuration @{ Snmp = @{ Port = @{ Udp = 161 } } }

        $outcome.Result | Should-BeFalse
        $outcome.Errors[0].Exception.Message | Should-Be 'Snmp.Port must be a whole number, got a section (Hashtable)'
    }

    It 'does not show text given for <Path> in the error' -ForEach @(
        @{ Path = 'Snmp'; AsScriptBlock = $false }
        @{ Path = 'Snmp.TimeoutMs'; AsScriptBlock = $false }
        @{ Path = 'Arp.Enabled'; AsScriptBlock = $false }
        @{ Path = 'Icmp.TimeoutMs'; AsScriptBlock = $true }
    ) {
        $value = if ($AsScriptBlock) { [scriptblock]::Create("'MIRA-CANARY-config'") } else { 'MIRA-CANARY-config' }
        $outcome = Invoke-TestConfiguration -Configuration (ConvertTo-TestConfiguration -Path $Path -Value $value)

        $outcome.Errors.Count | Should-Be 1
        $outcome.Errors[0].Exception.Message | Should-NotBeLikeString '*MIRA-CANARY*'
        ($outcome.Errors[0] | Out-String) | Should-NotBeLikeString '*MIRA-CANARY*'
        $outcome.Errors[0].ErrorDetails.RecommendedAction | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'names an unknown key without its value' {
        $outcome = Invoke-TestConfiguration -Configuration @{ Snmp = @{ Community = 'MIRA-CANARY-config' } }

        $outcome.Warnings.Count | Should-Be 1
        $outcome.Warnings[0].Message | Should-BeLikeString "*'Snmp.Community'*"
        $outcome.Warnings[0].Message | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'replaces control characters in a value it shows and cuts it to 40 characters' {
        $value = "Fast`e[2J`n" + ('x' * 60)

        $outcome = Invoke-TestConfiguration -Configuration @{ Icmp = @{ Method = $value } }

        $message = $outcome.Errors[0].Exception.Message
        $message.Contains("got 'Fast?[2J?xxxx") | Should-BeTrue
        $message | Should-BeLikeString "*x...'"
        $message | Should-NotMatchString '\p{C}'
        $message.Length | Should-BeLessThan 120
    }

    It 'replaces control characters in an unknown key' {
        $outcome = Invoke-TestConfiguration -Configuration @{ "Colour`e[2J" = 'blue' }

        $outcome.Warnings[0].Message.Contains("'Colour?[2J'") | Should-BeTrue
        $outcome.Warnings[0].Message | Should-NotMatchString '\p{C}'
    }

    It 'names the source file in warnings when given' {
        $source = Join-Path -Path $TestDrive -ChildPath 'mira.config.psd1'

        $outcome = Invoke-TestConfiguration -Configuration @{ Snmp = @{ Timeout = 1 } } -Source $source

        $outcome.Warnings[0].Message | Should-BeLikeString "*'Snmp.Timeout' in '$source'*"
    }

    It 'shows control and format characters in the source file name as text' {
        $source = Join-Path -Path $TestDrive -ChildPath "mira`e[2J$([char]0x202E).psd1"

        $outcome = Invoke-TestConfiguration -Configuration @{ Snmp = @{ Timeout = 1 } } -Source $source

        $outcome.Warnings[0].Message.Contains('mira\u001B[2J\u202E.psd1') | Should-BeTrue
        $outcome.Warnings[0].Message | Should-NotMatchString '[\p{Cc}\p{Cf}]'
    }

    It 'logs an unknown key to the scan log when one is open, with the file name shown as text' {
        $source = Join-Path -Path $TestDrive -ChildPath "logged`e[2J$([char]0x202E).psd1"
        $scanId = '20261221T101500Z-{0:x8}' -f (Get-Random)
        $logPath = Join-Path -Path $env:MIRA_HOME -ChildPath 'logs' -AdditionalChildPath '20261221', "$scanId.jsonl"

        InModuleScope $MiraModuleName -Parameters @{ ScanId = $scanId; Source = $source } {
            param($ScanId, $Source)
            $null = Open-MiraLog -ScanId $ScanId -Level 'Debug'
            try {
                $null = Test-MiraConfiguration -Configuration @{ Snmp = @{ Timeout = 1 } } -Source $Source -WarningAction SilentlyContinue
            } finally {
                Close-MiraLog
            }
        }

        $content = Get-Content -LiteralPath $logPath -Raw
        $entry = $content | ConvertFrom-Json
        $entry.event | Should-Be 'CONFIG_UNKNOWN_KEY'
        # The file holds the characters as JSON escapes, which ConvertFrom-Json turns back.
        $content | Should-MatchString '(?i)logged\\u001b\[2J\\u202e\.psd1'
        $content | Should-NotMatchString '[\p{Cc}\p{Cf}](?<!\n)'
    }
}
