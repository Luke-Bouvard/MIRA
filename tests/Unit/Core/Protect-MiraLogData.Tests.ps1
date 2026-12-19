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

Describe 'Protect-MiraLogData' {
    It 'redacts the value of a key named <Key>' -ForEach @(
        @{ Key = 'Password' }
        @{ Key = 'authPass' }
        @{ Key = 'SECRET' }
        @{ Key = 'Community' }
        @{ Key = 'apiToken' }
        @{ Key = 'PrivacyKey' }
        @{ Key = 'credential' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Key = $Key } {
            param($Key)
            Protect-MiraLogData -Data @{ $Key = 'MIRA-CANARY-redact'; Address = '198.18.1.1' }
        }

        $result[$Key] | Should-Be '[redacted]'
        $result['Address'] | Should-Be '198.18.1.1'
    }

    It 'redacts keys in nested sections and in sections inside lists' {
        $result = InModuleScope $MiraModuleName {
            Protect-MiraLogData -Data @{
                Device = @{ Name = 'core-1'; Snmp = @{ Community = 'MIRA-CANARY-nested'; Port = 161 } }
                Tries  = @(@{ UserName = 'lab'; AuthPassword = 'MIRA-CANARY-list' }, 'plain')
            }
        }

        $result['Device']['Name'] | Should-Be 'core-1'
        $result['Device']['Snmp']['Community'] | Should-Be '[redacted]'
        $result['Device']['Snmp']['Port'] | Should-Be 161
        $result['Tries'][0]['UserName'] | Should-Be 'lab'
        $result['Tries'][0]['AuthPassword'] | Should-Be '[redacted]'
        $result['Tries'][1] | Should-Be 'plain'
    }

    It 'redacts the properties of objects' {
        $result = InModuleScope $MiraModuleName {
            Protect-MiraLogData -Data @{ Item = [pscustomobject]@{ Name = 'v3'; PrivacyPassword = 'MIRA-CANARY-object' } }
        }

        $result['Item']['Name'] | Should-Be 'v3'
        $result['Item']['PrivacyPassword'] | Should-Be '[redacted]'
    }

    It 'writes the type name of a reference, not what it points to' {
        $result = InModuleScope $MiraModuleName {
            $text = 'MIRA-CANARY-reference'
            Protect-MiraLogData -Data @{ Plain = [ref]$text; List = @(1, [ref]$text); Item = [pscustomobject]@{ Inner = [ref]$text } }
        }

        $result['Plain'] | Should-BeLikeString 'System.Management.Automation.PSReference*'
        ConvertTo-Json -InputObject $result -Depth 5 | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'redacts a whole section under a matching key' {
        $result = InModuleScope $MiraModuleName {
            Protect-MiraLogData -Data @{ Credential = @{ Name = 'lab-v2c'; Community = 'MIRA-CANARY-section' } }
        }

        $result['Credential'] | Should-Be '[redacted]'
    }

    It 'leaves the data it was given unchanged' {
        $data = @{ Password = 'MIRA-CANARY-original'; Inner = @{ Token = 'MIRA-CANARY-inner' } }

        $null = InModuleScope $MiraModuleName -Parameters @{ Data = $data } { param($Data) Protect-MiraLogData -Data $Data }

        $data['Password'] | Should-Be 'MIRA-CANARY-original'
        $data['Inner']['Token'] | Should-Be 'MIRA-CANARY-inner'
    }

    It 'keeps lists as lists, also with one item' {
        $result = InModuleScope $MiraModuleName { Protect-MiraLogData -Data @{ Walks = @('system'); Empty = @() } }

        Should-HaveType -Actual $result['Walks'] -Expected ([object[]])
        @($result['Walks']).Count | Should-Be 1
        Should-HaveType -Actual $result['Empty'] -Expected ([object[]])
        @($result['Empty']).Count | Should-Be 0
    }

    It 'replaces values nested deeper than 8 levels, so their text cannot leak' {
        $deep = [pscustomobject]@{ Password = 'MIRA-CANARY-deep' }
        for ($level = 0; $level -lt 9; $level++) {
            $deep = @{ Next = $deep }
        }

        $result = InModuleScope $MiraModuleName -Parameters @{ Data = $deep } { param($Data) Protect-MiraLogData -Data $Data }

        $json = $result | ConvertTo-Json -Depth 20 -Compress
        $json.Contains('"[truncated]"') | Should-BeTrue
        $json | Should-NotBeLikeString '*MIRA-CANARY*'
    }

    It 'treats dictionary pairs as sections and redacts their value by key' {
        $pairs = @(@{ Community = 'MIRA-CANARY-entry' }.GetEnumerator())
        $kvp = [System.Collections.Generic.KeyValuePair[string, string]]::new('AuthPassword', 'MIRA-CANARY-kvp')

        $result = InModuleScope $MiraModuleName -Parameters @{ Pairs = $pairs; Kvp = $kvp } {
            param($Pairs, $Kvp)
            Protect-MiraLogData -Data @{ Pairs = $Pairs; Single = $Kvp; Plain = [System.Collections.Generic.KeyValuePair[string, int]]::new('Port', 161) }
        }

        $json = $result | ConvertTo-Json -Depth 12 -Compress
        $json | Should-NotBeLikeString '*MIRA-CANARY*'
        $result['Single']['Key'] | Should-Be 'AuthPassword'
        $result['Single']['Value'] | Should-Be '[redacted]'
        $result['Plain']['Value'] | Should-Be 161
    }

    It 'writes an exception and an error record as type and message, without the stack trace' {
        $caught = $null
        try {
            throw [System.InvalidOperationException]::new('boom')
        } catch {
            $caught = $_
        }

        $result = InModuleScope $MiraModuleName -Parameters @{ Caught = $caught } {
            param($Caught)
            Protect-MiraLogData -Data @{ Error = $Caught.Exception; Record = $Caught }
        }

        $result['Error'] | Should-Be 'System.InvalidOperationException: boom'
        $result['Record'] | Should-Be 'System.InvalidOperationException: boom'
    }

    It 'writes the type name of any other object, not its text or properties' {
        $result = InModuleScope $MiraModuleName {
            Protect-MiraLogData -Data @{
                Secure  = [System.Net.NetworkCredential]::new('', 'MIRA-CANARY-secure').SecurePassword
                Network = [System.Net.NetworkCredential]::new('user', 'MIRA-CANARY-network')
                Uri     = [uri]'https://user:MIRA-CANARY-uri@example.invalid/'
            }
        }

        $result['Secure'] | Should-Be 'System.Security.SecureString'
        $result['Network'] | Should-Be 'System.Net.NetworkCredential'
        $result['Uri'] | Should-Be 'System.Uri'
    }

    It 'keeps numbers, Booleans and $null as they are' {
        $result = InModuleScope $MiraModuleName { Protect-MiraLogData -Data @{ Count = 3; Alive = $true; Name = $null } }

        $result['Count'] | Should-Be 3
        $result['Alive'] | Should-BeTrue
        $result['Name'] | Should-BeNull
    }
}
