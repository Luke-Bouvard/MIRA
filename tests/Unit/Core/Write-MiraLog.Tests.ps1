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

Describe 'Write-MiraLog with an open log' {
    BeforeEach {
        $script:scanId = '20261218T101500Z-{0:x8}' -f (Get-Random)
        $script:queue = InModuleScope $MiraModuleName -Parameters @{ ScanId = $scanId } { param($ScanId) Open-MiraLog -ScanId $ScanId -Level 'Debug' }
    }

    AfterEach {
        InModuleScope $MiraModuleName { Close-MiraLog -WarningAction SilentlyContinue -ErrorAction SilentlyContinue }
    }

    It 'puts one entry with the code, case, arguments and the level of the catalog in the queue' {
        InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -Case 'InFile' -ArgumentList 'Snmp.Typo', '/data/mira.config.psd1' -WarningAction SilentlyContinue }

        $queue.Count | Should-Be 1
        $entry = $null
        $null = $queue.TryDequeue([ref]$entry)
        $entry['EventCode'] | Should-Be 'CONFIG_UNKNOWN_KEY'
        $entry['Case'] | Should-Be 'InFile'
        Assert-MiraTestSequence -Actual @($entry['Arguments']) -Expected @('Snmp.Typo', '/data/mira.config.psd1')
        $entry['Level'] | Should-Be 'Warning'
        $entry['Mirrored'] | Should-BeTrue
    }

    It 'stamps the entry with the current time in UTC' {
        $before = [datetime]::UtcNow

        InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -WarningAction SilentlyContinue }

        $entry = $null
        $null = $queue.TryDequeue([ref]$entry)
        $entry['Timestamp'].Kind | Should-Be ([System.DateTimeKind]::Utc)
        $entry['Timestamp'] -ge $before | Should-BeTrue
        $entry['Timestamp'] -le [datetime]::UtcNow | Should-BeTrue
    }

    It 'keeps the level given with -Level instead of the level of the catalog' {
        InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Debug' }

        $entry = $null
        $null = $queue.TryDequeue([ref]$entry)
        $entry['Level'] | Should-Be 'Debug'
    }

    It 'keeps target, provider, duration and data' {
        InModuleScope $MiraModuleName {
            Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Debug' -Target '198.18.1.1' -Provider 'Snmp' -DurationMs 42 -Data @{ Walk = 'system' }
        }

        $entry = $null
        $null = $queue.TryDequeue([ref]$entry)
        $entry['Target'] | Should-Be '198.18.1.1'
        $entry['Provider'] | Should-Be 'Snmp'
        $entry['DurationMs'] | Should-Be 42
        $entry['Data']['Walk'] | Should-Be 'system'
    }
}

Describe 'Write-MiraLog mirrors to the streams' {
    It 'writes an Information entry to the verbose stream' {
        $output = InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Information' -Verbose 4>&1 }

        @($output).Count | Should-Be 1
        Should-HaveType -Actual $output -Expected ([System.Management.Automation.VerboseRecord])
        $output.Message | Should-Be 'Unknown configuration key Snmp.Typo is ignored.'
    }

    It 'writes a Debug entry to the debug stream' {
        $output = InModuleScope $MiraModuleName {
            $DebugPreference = 'Continue'
            Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Level 'Debug' 5>&1
        }

        Should-HaveType -Actual $output -Expected ([System.Management.Automation.DebugRecord])
        $output.Message | Should-Be 'Unknown configuration key Snmp.Typo is ignored.'
    }

    It 'writes a Warning entry with its remediation to the warning stream' {
        $output = InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' 3>&1 }

        Should-HaveType -Actual $output -Expected ([System.Management.Automation.WarningRecord])
        $output.Message | Should-Be 'Unknown configuration key Snmp.Typo is ignored. Check its spelling and the section it is in.'
    }

    It 'writes an Error entry as a non-terminating error record and goes on' {
        $errors = $null
        $after = InModuleScope $MiraModuleName {
            Write-MiraLog -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' -ArgumentList '/data/missing.psd1' -Target '/data/missing.psd1' -ErrorAction SilentlyContinue -ErrorVariable errors
            'after'
            $errors
        }

        $after[0] | Should-Be 'after'
        $record = $after[1]
        Should-HaveType -Actual $record -Expected ([System.Management.Automation.ErrorRecord])
        $record.FullyQualifiedErrorId.Split(',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-Be "Configuration file '/data/missing.psd1' was not found."
        $record.TargetObject | Should-Be '/data/missing.psd1'
    }

    It 'only mirrors when no log is open, and fails nowhere' {
        $output = InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList 'Snmp.Typo' -Verbose -Level 'Information' 4>&1 }

        @($output).Count | Should-Be 1
    }
}

Describe 'Write-MiraLog rejects what only a MIRA bug can pass' {
    It 'fails on an event code that is not in the catalog' {
        { InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'NOT_A_CODE' } } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
    }

    It 'fails on a case the strings file does not have, and puts nothing in the queue' {
        $scanId = '20261218T101500Z-{0:x8}' -f (Get-Random)
        $count = InModuleScope $MiraModuleName -Parameters @{ ScanId = $scanId } {
            param($ScanId)
            $queue = Open-MiraLog -ScanId $ScanId -Level 'Debug'
            try {
                try {
                    Write-MiraLog -EventCode 'CONFIG_INVALID' -Case 'NoSuchCase'
                } catch [System.Diagnostics.UnreachableException] {
                    Write-Verbose -Message 'expected failure'
                }
                $queue.Count
            } finally {
                Close-MiraLog
            }
        }

        $count | Should-Be 0
    }

    It 'refuses an exception as an argument, and puts nothing in the queue' {
        $scanId = '20261218T101500Z-{0:x8}' -f (Get-Random)
        $count = InModuleScope $MiraModuleName -Parameters @{ ScanId = $scanId } {
            param($ScanId)
            $queue = Open-MiraLog -ScanId $ScanId -Level 'Debug'
            try {
                try {
                    Write-MiraLog -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList ([System.InvalidOperationException]::new('MIRA-CANARY-exception'))
                } catch [System.Diagnostics.UnreachableException] {
                    Write-Verbose -Message 'expected failure'
                }
                $queue.Count
            } finally {
                Close-MiraLog
            }
        }

        $count | Should-Be 0
    }

    It 'rejects an event code that is not in upper snake case' {
        { InModuleScope $MiraModuleName { Write-MiraLog -EventCode 'config_invalid' } } | Should-Throw -ExceptionMessage '*upper_snake_case*'
    }
}
