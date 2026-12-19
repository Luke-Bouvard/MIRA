BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:defaultsPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Data/defaults.psd1"

    function Invoke-TestGetConfiguration {
        # Runs Get-MiraConfiguration in the module, with -ConfigPath when one is given.
        param([string] $ConfigPath)

        InModuleScope $MiraModuleName -Parameters @{ ConfigPath = $ConfigPath } {
            param($ConfigPath)
            if ($ConfigPath) {
                Get-MiraConfiguration -ConfigPath $ConfigPath
            } else {
                Get-MiraConfiguration
            }
        }
    }

    function Get-TestConfigurationError {
        # Runs Get-MiraConfiguration and returns the error record it throws, or $null.
        param([string] $ConfigPath)

        try {
            $null = Invoke-TestGetConfiguration -ConfigPath $ConfigPath
        } catch {
            return $_
        }
        $null
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraConfiguration' {
    BeforeEach {
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
    }

    It 'returns the shipped defaults when the data root has no mira.config.psd1' {
        $result = Invoke-TestGetConfiguration

        Should-HaveType -Actual $result -Expected ([hashtable])
        $result | Should-BeEquivalent (Import-PowerShellDataFile -LiteralPath $defaultsPath)
    }

    It 'creates nothing in the data root' {
        $null = Invoke-TestGetConfiguration

        Test-Path -LiteralPath $env:MIRA_HOME | Should-BeFalse
    }

    It 'merges mira.config.psd1 from the data root over the defaults' {
        $null = Initialize-MiraTestFolder -Path $env:MIRA_HOME -Mode '700'
        Set-Content -LiteralPath (Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.config.psd1') -Value "@{ Snmp = @{ TimeoutMs = 5000 }; Report = @{ Formats = @('Csv') } }"

        $result = Invoke-TestGetConfiguration

        $result['Snmp']['TimeoutMs'] | Should-Be 5000
        $result['Snmp']['Retries'] | Should-Be 2
        Should-BeCollection -Actual $result['Report']['Formats'] -Expected @('Csv')
        $result['Icmp']['Method'] | Should-Be 'PingAsync'
    }

    It 'reads -ConfigPath instead of the file in the data root' {
        $null = Initialize-MiraTestFolder -Path $env:MIRA_HOME -Mode '700'
        Set-Content -LiteralPath (Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.config.psd1') -Value '@{ Snmp = @{ TimeoutMs = 5000 } }'
        $configPath = Join-Path -Path $TestDrive -ChildPath 'explicit.psd1'
        Set-Content -LiteralPath $configPath -Value '@{ Snmp = @{ Retries = 0 } }'

        $result = Invoke-TestGetConfiguration -ConfigPath $configPath

        $result['Snmp']['Retries'] | Should-Be 0
        $result['Snmp']['TimeoutMs'] | Should-Be 2000
    }

    It 'resolves a relative -ConfigPath against the current location' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'relative'
        $null = New-Item -ItemType Directory -Path $folder
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'relative.psd1') -Value '@{ Parallel = $false }'

        Push-Location -LiteralPath $folder
        try {
            $result = Invoke-TestGetConfiguration -ConfigPath 'relative.psd1'
        } finally {
            Pop-Location
        }

        $result['Parallel'] | Should-BeFalse
    }

    It 'warns about an unknown key, names the file and leaves the key out' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'unknown-key.psd1'
        Set-Content -LiteralPath $configPath -Value '@{ Snmp = @{ Timeout = 5000 } }'

        $output = @(Invoke-TestGetConfiguration -ConfigPath $configPath 3>&1)
        $configWarnings = @($output | Where-Object -FilterScript { $_ -is [System.Management.Automation.WarningRecord] })
        $result = @($output | Where-Object -FilterScript { $_ -is [hashtable] })[0]

        @($configWarnings).Count | Should-Be 1
        "$($configWarnings[0])" | Should-BeLikeString "*'Snmp.Timeout' in '$configPath' is ignored. Check its spelling*"
        $result['Snmp'].ContainsKey('Timeout') | Should-BeFalse
        $result['Snmp']['TimeoutMs'] | Should-Be 2000
    }

    It 'fails with CONFIG_INVALID naming the file and every invalid key path' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'invalid.psd1'
        Set-Content -LiteralPath $configPath -Value "@{ Snmp = @{ TimeoutMs = 0; DeviceTimeBudgetSeconds = 0 }; Icmp = @{ Method = 'Fast' } }"

        $record = Get-TestConfigurationError -ConfigPath $configPath

        $record | Should-NotBeNull
        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.TargetObject | Should-Be $configPath
        $record.Exception.Message | Should-BeLikeString "*'$configPath'*"
        $record.Exception.Message | Should-BeLikeString '*Snmp.TimeoutMs must be between 100 and 60000, got 0*'
        $record.Exception.Message | Should-BeLikeString '*Snmp.DeviceTimeBudgetSeconds must be between 1 and 3600, got 0*'
        $record.Exception.Message | Should-BeLikeString "*Icmp.Method must be one of PingAsync, Ping, TestConnection, got 'Fast'*"
        $record.ErrorDetails.RecommendedAction | Should-Be 'Correct these settings, or remove them to use the defaults.'
    }

    It 'fails with CONFIG_INVALID when -ConfigPath does not exist' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'missing.psd1'

        $record = Get-TestConfigurationError -ConfigPath $configPath

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*'$configPath'*not found*"
    }

    It 'fails with CONFIG_INVALID when mira.config.psd1 in the data root is a folder' {
        $null = Initialize-MiraTestFolder -Path $env:MIRA_HOME -Mode '700'
        $folder = Initialize-MiraTestFolder -Path (Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.config.psd1') -Mode '700'

        $record = Get-TestConfigurationError

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*'$folder' is not a file*"
    }

    It 'fails with CONFIG_INVALID when -ConfigPath is a folder' {
        $record = Get-TestConfigurationError -ConfigPath $TestDrive

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString '*not found*'
    }

    It 'fails with CONFIG_INVALID and the line of the first syntax error' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'syntax.psd1'
        Set-Content -LiteralPath $configPath -Value "@{`n    Snmp = @{ TimeoutMs = 5000 `n"

        $record = Get-TestConfigurationError -ConfigPath $configPath

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*'$configPath' is not a valid PowerShell data file: syntax error MissingEndCurlyBrace at line 2, column *"
        $record.Exception.Message | Should-NotBeLikeString '*..*'
    }

    It 'does not quote the bad token of a syntax error' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'token.psd1'
        Set-Content -LiteralPath $configPath -Value "@{ Snmp = @{ TimeoutMs = 5000 'MIRA-CANARY-config' } }"

        $record = Get-TestConfigurationError -ConfigPath $configPath

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString '*syntax error UnexpectedToken at line 1, column 31*'
        $record.Exception.Message | Should-NotBeLikeString '*MIRA-CANARY*'
        ($record | Out-String) | Should-NotBeLikeString '*MIRA-CANARY*'
        "$($record.ErrorDetails.RecommendedAction) $($record.Exception.InnerException)" | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'keeps control characters from the file out of a syntax error' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'control.psd1'
        Set-Content -LiteralPath $configPath -Value "@{ Snmp = @{ TimeoutMs = 5000 'a`e[2Jb' } }"

        $record = Get-TestConfigurationError -ConfigPath $configPath

        $record.Exception.Message | Should-BeLikeString '*UnexpectedToken*'
        $record.Exception.Message | Should-NotMatchString '\p{C}'
    }

    It 'does not quote the file when it holds a variable' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'code-canary.psd1'
        Set-Content -LiteralPath $configPath -Value "@{ Snmp = @{ TimeoutMs = 5000 }; X = `$env:HOME + 'MIRA-CANARY-config' }"

        $record = Get-TestConfigurationError -ConfigPath $configPath

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-NotBeLikeString '*MIRA-CANARY*'
        ($record | Out-String) | Should-NotBeLikeString '*MIRA-CANARY*'
        "$($record.ErrorDetails.RecommendedAction) $($record.Exception.InnerException)" | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'fails with CONFIG_INVALID for a file that is not a hashtable' {
        $configPath = Join-Path -Path $TestDrive -ChildPath 'string.psd1'
        Set-Content -LiteralPath $configPath -Value "'just text'"

        $record = Get-TestConfigurationError -ConfigPath $configPath

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*'$configPath' is not a valid PowerShell data file*"
    }

    It 'runs no code from the file and fails with CONFIG_INVALID' {
        $marker = Join-Path -Path $TestDrive -ChildPath 'code-ran.txt'
        $configPath = Join-Path -Path $TestDrive -ChildPath 'code.psd1'
        Set-Content -LiteralPath $configPath -Value "@{ Snmp = @{ TimeoutMs = `$(Set-Content -LiteralPath '$marker' -Value 'x'; 5000) } }"

        $record = Get-TestConfigurationError -ConfigPath $configPath

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*'$configPath' is not a valid PowerShell data file*"
        Test-Path -LiteralPath $marker | Should-BeFalse
    }

    It 'returns nothing when MIRA_HOME <Cause>, also without a try around the call' -ForEach @(
        @{ Cause = 'is refused'; Setup = ''; ErrorId = 'CONFIG_INVALID*' }
        @{ Cause = 'is on a missing drive'; Setup = 'function script:Get-MiraDataRoot { "nodrive:/mira" }; '; ErrorId = 'DriveNotFound*' }
    ) {
        $env:MIRA_HOME = 'relative/mira'

        $result = Invoke-MiraInNewProcess -Command ($Setup + '$settings = Get-MiraConfiguration; "settings: $($null -ne $settings)"')

        $result.ErrorId | Should-BeLikeString $ErrorId
        $result.Output | Should-Be 'settings: False'
    }

    It 'returns a new hashtable on every call' {
        $first = Invoke-TestGetConfiguration
        $first['Snmp']['TimeoutMs'] = 1

        $second = Invoke-TestGetConfiguration

        $second['Snmp']['TimeoutMs'] | Should-Be 2000
    }
}

Describe 'Get-MiraConfiguration on Unix' -Skip:$IsWindows {
    BeforeEach {
        # A data root with a lower address limit, which the current user cannot open.
        $locked = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $env:MIRA_HOME = $locked
        $null = Initialize-MiraTestFolder -Path $locked -Mode '700'
        $configPath = Join-Path -Path $env:MIRA_HOME -ChildPath 'mira.config.psd1'
        Set-Content -LiteralPath $configPath -Value '@{ Scope = @{ MaxAddresses = 16 } }'
        [System.IO.File]::SetUnixFileMode($locked, [System.IO.UnixFileMode]::None)
    }

    AfterEach {
        [System.IO.File]::SetUnixFileMode($locked, [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
    }

    It 'fails with CONFIG_INVALID when the data root cannot be read' {
        $record = Get-TestConfigurationError

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*'$configPath' could not be read*denied*"
        Should-HaveType -Actual $record.Exception.InnerException -Expected ([System.UnauthorizedAccessException])
    }

    It 'fails with CONFIG_INVALID when the data root is a link to itself' {
        # Test-Path hides this error, as it hides other errors of the file system.
        $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'loop'
        $null = New-Item -ItemType SymbolicLink -Path $env:MIRA_HOME -Target $env:MIRA_HOME

        $record = Get-TestConfigurationError

        ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'CONFIG_INVALID'
        $record.Exception.Message | Should-BeLikeString "*could not be read*"
    }

    It 'returns nothing when the data root cannot be read, also without a try around the call' {
        $result = Invoke-MiraInNewProcess -Command '$settings = Get-MiraConfiguration; "settings: $($null -ne $settings)"'

        $result.ErrorId | Should-BeLikeString 'CONFIG_INVALID*'
        $result.Output | Should-Be 'settings: False'
    }
}
