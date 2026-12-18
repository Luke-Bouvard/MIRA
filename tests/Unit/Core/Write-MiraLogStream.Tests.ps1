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

Describe 'Write-MiraLogStream' {
    It 'sends a <Level> entry to the <Stream> stream only' -ForEach @(
        @{ Level = 'Debug'; Stream = 'debug'; Type = [System.Management.Automation.DebugRecord] }
        @{ Level = 'Information'; Stream = 'verbose'; Type = [System.Management.Automation.VerboseRecord] }
        @{ Level = 'Warning'; Stream = 'warning'; Type = [System.Management.Automation.WarningRecord] }
    ) {
        $output = InModuleScope $MiraModuleName -Parameters @{ Level = $Level } {
            param($Level)
            $DebugPreference = 'Continue'
            $VerbosePreference = 'Continue'
            Write-MiraLogStream -Level $Level -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList @('Snmp.Typo') *>&1
        }

        @($output).Count | Should-Be 1
        Should-HaveType -Actual $output -Expected $Type
        $output.Message | Should-BeLikeString 'Unknown configuration key Snmp.Typo is ignored.*'
    }

    It 'adds the remediation to warnings only' {
        $output = InModuleScope $MiraModuleName {
            $VerbosePreference = 'Continue'
            Write-MiraLogStream -Level 'Information' -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList @('Snmp.Typo') 4>&1
            Write-MiraLogStream -Level 'Warning' -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList @('Snmp.Typo') 3>&1
        }

        $output[0].Message | Should-Be 'Unknown configuration key Snmp.Typo is ignored.'
        $output[1].Message | Should-Be 'Unknown configuration key Snmp.Typo is ignored. Check its spelling and the section it is in.'
    }

    It 'writes an Error entry as the error record of its event code, with the case and the target' {
        $record = InModuleScope $MiraModuleName {
            $errors = $null
            Write-MiraLogStream -Level 'Error' -EventCode 'STORAGE_FOLDER_UNSAFE' -Case 'OpenMode' -ArgumentList @('755') -Target '198.18.1.1' -ErrorAction SilentlyContinue -ErrorVariable errors
            $errors
        }

        $record.FullyQualifiedErrorId.Split(',')[0] | Should-Be 'STORAGE_FOLDER_UNSAFE'
        $record.Exception.Message | Should-Be 'it has mode 755 instead of 700'
        $record.TargetObject | Should-Be '198.18.1.1'
        $record.ErrorDetails.RecommendedAction | Should-BeLikeString 'Another user may have created it first.*'
    }

    It 'shows control characters of text arguments as \uXXXX' {
        $output = InModuleScope $MiraModuleName {
            $name = "evil$([char]0x1b)]52;c;eA==$([char]7)$([char]0x1b)[2J"
            Write-MiraLogStream -Level 'Warning' -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList @($name) 3>&1
        }

        $output.Message.Contains([string][char]0x1b) | Should-BeFalse
        $output.Message.Contains([string][char]7) | Should-BeFalse
        $output.Message | Should-BeLikeString 'Unknown configuration key evil\u001B]52;c;eA==\u0007\u001B?2J is ignored.*'
    }

    It 'shows format characters and C1 controls of arguments and the target as \uXXXX' {
        $record = InModuleScope $MiraModuleName {
            $name = "a$([char]0x202E)b$([char]0x9B)c"
            $errors = $null
            Write-MiraLogStream -Level 'Error' -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' -ArgumentList @($name) -Target "t$([char]0x1b)[2J" -ErrorAction SilentlyContinue -ErrorVariable errors
            $errors
        }

        $record.Exception.Message | Should-Be "Configuration file 'a\u202Eb\u009Bc' was not found."
        $record.TargetObject | Should-Be 't\u001B[2J'
    }

    It 'shows nothing in the verbose and debug streams by default' {
        $output = InModuleScope $MiraModuleName {
            $DebugPreference = 'SilentlyContinue'
            $VerbosePreference = 'SilentlyContinue'
            Write-MiraLogStream -Level 'Debug' -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList @('a') *>&1
            Write-MiraLogStream -Level 'Information' -EventCode 'CONFIG_UNKNOWN_KEY' -ArgumentList @('b') *>&1
        }

        @($output).Count | Should-Be 0
    }
}
