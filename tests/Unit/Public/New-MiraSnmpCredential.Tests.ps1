BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:community = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-community'
    $script:authPassword = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-auth'
    $script:privacyPassword = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-privacy'
    # One character below the minimum. Too short to hold the canary prefix.
    $script:shortPassword = ConvertTo-MiraTestSecureString -Text ('x' * 7)
    $script:propertyNames = @('Name', 'Version', 'Community', 'UserName', 'SecurityLevel', 'AuthProtocol', 'AuthPassword', 'PrivacyProtocol', 'PrivacyPassword')

    function Get-PlainText {
        param([securestring] $Secure)
        [System.Net.NetworkCredential]::new('', $Secure).Password
    }

    function Get-V3Parameter {
        # The parameters of a complete authPriv credential, with changes. A $null value removes one.
        param([hashtable] $Change = @{})
        $parameters = @{
            UserName        = 'mira-ro'
            AuthProtocol    = 'SHA256'
            AuthPassword    = $authPassword
            PrivacyProtocol = 'AES128'
            PrivacyPassword = $privacyPassword
        }
        foreach ($key in $Change.Keys) {
            if ($null -eq $Change[$key]) { $parameters.Remove($key) } else { $parameters[$key] = $Change[$key] }
        }
        $parameters
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'New-MiraSnmpCredential' {
    Context 'SNMPv2c' {
        It 'builds a credential with every property and no v3 values' {
            $credential = New-MiraSnmpCredential -Community $community

            $credential.PSObject.TypeNames[0] | Should-Be 'Mira.SnmpCredential'
            Assert-MiraTestSequence -Actual @($credential.PSObject.Properties.Name) -Expected $propertyNames
            $credential.Name | Should-Be 'V2c'
            $credential.Version | Should-Be 'V2c'
            Get-PlainText -Secure $credential.Community | Should-Be 'MIRA-CANARY-community'
            foreach ($name in @('UserName', 'SecurityLevel', 'AuthProtocol', 'AuthPassword', 'PrivacyProtocol', 'PrivacyPassword')) {
                $credential.$name | Should-BeNull
            }
        }

        It 'takes the name from -Name' {
            (New-MiraSnmpCredential -Community $community -Name 'Branch offices').Name | Should-Be 'Branch offices'
        }

        It 'rejects an empty community' {
            $message = Get-MiraTestErrorMessage -ScriptBlock { New-MiraSnmpCredential -Community ([securestring]::new()) }

            $message | Should-BeLikeString "*parameter 'Community'*community is empty*"
        }
    }

    Context 'SNMPv3' {
        It 'builds an AuthPriv credential with every property, without a warning' {
            $parameters = Get-V3Parameter

            $output = @(New-MiraSnmpCredential @parameters 3>&1)

            $output.Count | Should-Be 1
            $credential = $output[0]
            $credential.PSObject.TypeNames[0] | Should-Be 'Mira.SnmpCredential'
            Assert-MiraTestSequence -Actual @($credential.PSObject.Properties.Name) -Expected $propertyNames
            $credential.Name | Should-Be 'mira-ro'
            $credential.Version | Should-Be 'V3'
            $credential.Community | Should-BeNull
            $credential.UserName | Should-Be 'mira-ro'
            $credential.SecurityLevel | Should-Be 'AuthPriv'
            $credential.AuthProtocol | Should-Be 'SHA256'
            Get-PlainText -Secure $credential.AuthPassword | Should-Be 'MIRA-CANARY-auth'
            $credential.PrivacyProtocol | Should-Be 'AES128'
            Get-PlainText -Secure $credential.PrivacyPassword | Should-Be 'MIRA-CANARY-privacy'
        }

        It 'takes the name from -Name and keeps the user name' {
            $parameters = Get-V3Parameter -Change @{ Name = 'Core switches' }

            $credential = New-MiraSnmpCredential @parameters

            $credential.Name | Should-Be 'Core switches'
            $credential.UserName | Should-Be 'mira-ro'
        }

        It 'accepts <Auth> with <Privacy>' -ForEach @(
            foreach ($auth in 'SHA1', 'SHA256', 'SHA384', 'SHA512') {
                foreach ($privacy in 'AES128', 'AES192', 'AES256') {
                    @{ Auth = $auth; Privacy = $privacy }
                }
            }
        ) {
            $parameters = Get-V3Parameter -Change @{ AuthProtocol = $Auth; PrivacyProtocol = $Privacy }

            $credential = New-MiraSnmpCredential @parameters

            $credential.AuthProtocol | Should-Be $Auth
            $credential.PrivacyProtocol | Should-Be $Privacy
        }

        It 'stores protocol names in upper case, however they are typed' {
            $parameters = Get-V3Parameter -Change @{ AuthProtocol = 'sha512'; PrivacyProtocol = 'aes256' }

            $credential = New-MiraSnmpCredential @parameters

            $credential.AuthProtocol | Should-BeString -CaseSensitive 'SHA512'
            $credential.PrivacyProtocol | Should-BeString -CaseSensitive 'AES256'
        }

        It 'stores the plain protocol name when the input holds <Name>' -ForEach @(
            # ValidateSet ignores these characters, for example in a name pasted from a web page.
            @{ Name = 'a zero width space'; Character = [char]0x200B }
            @{ Name = 'a soft hyphen'; Character = [char]0x00AD }
            @{ Name = 'a null character'; Character = [char]0x0000 }
        ) {
            $parameters = Get-V3Parameter -Change @{ AuthProtocol = "SHA256$Character"; PrivacyProtocol = "AES$($Character)256" }

            $credential = New-MiraSnmpCredential @parameters

            [string]::Equals($credential.AuthProtocol, 'SHA256', [System.StringComparison]::Ordinal) | Should-BeTrue
            [string]::Equals($credential.PrivacyProtocol, 'AES256', [System.StringComparison]::Ordinal) | Should-BeTrue
        }

        It 'does not accept <Value> for <Parameter>' -ForEach @(
            @{ Parameter = 'AuthProtocol'; Value = 'MD5' }
            @{ Parameter = 'AuthProtocol'; Value = 'SHA224' }
            @{ Parameter = 'AuthProtocol'; Value = 'None' }
            @{ Parameter = 'PrivacyProtocol'; Value = 'DES' }
            @{ Parameter = 'PrivacyProtocol'; Value = '3DES' }
            @{ Parameter = 'PrivacyProtocol'; Value = 'None' }
        ) {
            $parameters = Get-V3Parameter -Change @{ $Parameter = $Value }

            $message = Get-MiraTestErrorMessage -ScriptBlock { New-MiraSnmpCredential @parameters }

            $message | Should-BeLikeString "*parameter '$Parameter'*`"$Value`"*"
        }

        It 'rejects a <Parameter> shorter than 8 characters' -ForEach @(
            @{ Parameter = 'AuthPassword' }
            @{ Parameter = 'PrivacyPassword' }
        ) {
            $parameters = Get-V3Parameter -Change @{ $Parameter = $shortPassword }

            $message = Get-MiraTestErrorMessage -ScriptBlock { New-MiraSnmpCredential @parameters }

            $message | Should-BeLikeString "*parameter '$Parameter'*at least 8 characters*"
        }

        It 'rejects a blank <Parameter>' -ForEach @(
            @{ Parameter = 'UserName' }
            @{ Parameter = 'Name' }
        ) {
            $parameters = Get-V3Parameter -Change @{ $Parameter = ' ' }

            $message = Get-MiraTestErrorMessage -ScriptBlock { New-MiraSnmpCredential @parameters }

            $message | Should-BeLikeString "*parameter '$Parameter'*"
        }

        It 'has no default for <Parameter>: it is mandatory' -ForEach @(
            @{ Parameter = 'UserName' }
            @{ Parameter = 'AuthProtocol' }
            @{ Parameter = 'AuthPassword' }
        ) {
            $metadata = (Get-Command -Name 'New-MiraSnmpCredential').Parameters[$Parameter]

            $metadata.ParameterSets['V3'].IsMandatory | Should-BeTrue
        }

        It 'stops when only <Given> is given and names <Missing>' -ForEach @(
            @{ Given = 'PrivacyProtocol'; Missing = 'PrivacyPassword' }
            @{ Given = 'PrivacyPassword'; Missing = 'PrivacyProtocol' }
        ) {
            $parameters = Get-V3Parameter -Change @{ $Missing = $null }

            $output = $null
            $record = $null
            try {
                $output = New-MiraSnmpCredential @parameters 3>&1
            } catch {
                $record = $_
            }

            $output | Should-BeNull
            ($record.FullyQualifiedErrorId -split ',')[0] | Should-Be 'ARGUMENT_SNMP_PRIVACY'
            $record.Exception.Message | Should-BeLikeString "*-$Missing is missing*"
            "$($record.CategoryInfo.Category)" | Should-Be 'InvalidArgument'
        }

        It 'builds an AuthNoPriv credential without both privacy parameters, and warns' {
            $parameters = Get-V3Parameter -Change @{ PrivacyProtocol = $null; PrivacyPassword = $null }

            $output = @(New-MiraSnmpCredential @parameters 3>&1)

            $output.Count | Should-Be 2
            Should-HaveType -Actual $output[0] -Expected ([System.Management.Automation.WarningRecord])
            $output[0].Message | Should-BeLikeString "*'mira-ro'*not encrypted*-PrivacyPassword*"
            $output[1].SecurityLevel | Should-Be 'AuthNoPriv'
            $output[1].PrivacyProtocol | Should-BeNull
            $output[1].PrivacyPassword | Should-BeNull
        }

        It 'logs the warning as SNMP_NO_PRIVACY' {
            $parameters = Get-V3Parameter -Change @{ PrivacyProtocol = $null; PrivacyPassword = $null }
            Mock -CommandName Write-MiraLog -ModuleName $MiraModuleName

            $null = New-MiraSnmpCredential @parameters

            Should -Invoke -CommandName Write-MiraLog -ModuleName $MiraModuleName -ParameterFilter { $EventCode -eq 'SNMP_NO_PRIVACY' } -Times 1 -Exactly
        }
    }

    It 'does not accept a community together with a user name' {
        $parameters = Get-V3Parameter -Change @{ Community = $community }

        { New-MiraSnmpCredential @parameters } | Should-Throw -FullyQualifiedErrorId 'AmbiguousParameterSet,New-MiraSnmpCredential'
    }

    It 'returns no credential for refused input outside a try block, whatever -ErrorAction says' {
        # 'end' shows that the process got past every refused call.
        $result = Invoke-MiraInNewProcess -Command @'
$empty = [securestring]::new()
$long = [securestring]::new()
foreach ($number in 1..8) { $long.AppendChar('x') }
$v3 = @{ UserName = 'mira-ro'; AuthProtocol = 'SHA256' }
foreach ($action in 'SilentlyContinue', 'Ignore', 'Continue') {
    New-MiraSnmpCredential -Community $empty -ErrorAction $action
    New-MiraSnmpCredential @v3 -AuthPassword $empty -ErrorAction $action
    New-MiraSnmpCredential @v3 -AuthPassword $long -PrivacyProtocol 'AES128' -PrivacyPassword $empty -ErrorAction $action
    New-MiraSnmpCredential @v3 -AuthPassword $long -PrivacyProtocol 'AES128' -ErrorAction $action
    New-MiraSnmpCredential @v3 -AuthPassword $long -PrivacyPassword $long -ErrorAction $action
}
'end'
'@

        $result.Output | Should-Be 'end'
    }

    It 'keeps its own read-only copy of the secrets' {
        $own = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-own'
        $v2c = New-MiraSnmpCredential -Community $own
        $parameters = Get-V3Parameter
        $v3 = New-MiraSnmpCredential @parameters

        $own.Dispose()

        Get-PlainText -Secure $v2c.Community | Should-Be 'MIRA-CANARY-own'
        $v2c.Community.IsReadOnly() | Should-BeTrue
        $v3.AuthPassword.IsReadOnly() | Should-BeTrue
        $v3.PrivacyPassword.IsReadOnly() | Should-BeTrue
        $authPassword.IsReadOnly() | Should-BeFalse
    }

    Context 'Secrets' {
        It 'never shows a secret in <Name>' -ForEach @(
            @{ Name = 'the default view'; Render = { param($InputObject) $InputObject | Out-String -Width 400 } }
            @{ Name = 'a list of all properties'; Render = { param($InputObject) $InputObject | Format-List -Property * -Force | Out-String -Width 400 } }
            @{ Name = 'text'; Render = { param($InputObject) "$InputObject" } }
            @{ Name = 'JSON'; Render = { param($InputObject) $InputObject | ConvertTo-Json -Depth 10 } }
            @{ Name = 'CSV'; Render = { param($InputObject) $InputObject | ConvertTo-Csv } }
        ) {
            $parameters = Get-V3Parameter
            $credentials = @((New-MiraSnmpCredential -Community $community), (New-MiraSnmpCredential @parameters))

            foreach ($credential in $credentials) {
                $text = (& $Render -InputObject $credential) -join "`n"

                $text.Length | Should-BeGreaterThan 0
                $text.Contains('MIRA-CANARY') | Should-BeFalse
            }
        }

        It 'never shows a secret in any stream' {
            $parameters = Get-V3Parameter -Change @{ PrivacyProtocol = $null; PrivacyPassword = $null }

            $text = New-MiraSnmpCredential @parameters -Verbose -Debug *>&1 | Out-String -Width 400

            $text | Should-BeLikeString '*not encrypted*'
            $text.Contains('MIRA-CANARY') | Should-BeFalse
        }

        It 'never shows a secret in the error for plain text as <Parameter>' -ForEach @(
            @{ Parameter = 'Community' }
            @{ Parameter = 'AuthPassword' }
            @{ Parameter = 'PrivacyPassword' }
        ) {
            $parameters = if ($Parameter -eq 'Community') { @{} } else { Get-V3Parameter }
            $parameters[$Parameter] = 'MIRA-CANARY-plain'

            $record = $null
            try { $null = New-MiraSnmpCredential @parameters } catch { $record = $_ }

            $record | Should-NotBeNull
            # The whole record: exception with inner exceptions, details, target and position.
            $text = @(
                "$($record.Exception)"
                "$($record.ErrorDetails)"
                "$($record.TargetObject)"
                $record.InvocationInfo.PositionMessage
                $record | Format-List -Property * -Force | Out-String -Width 400
                $record | Get-Error | Out-String -Width 400
            ) -join "`n"
            $text.Contains('MIRA-CANARY') | Should-BeFalse
        }

        It 'is converted to plain text only in the SnmpWalk worker (plan section 7.6)' {
            $source = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName"
            $worker = Join-Path -Path $source -ChildPath 'Private/Workers/SnmpWalk.ps1'
            $pattern = 'ConvertFrom-SecureString|SecureStringTo|PtrToString|NetworkCredential'
            $files = @(
                Get-ChildItem -LiteralPath $source -Include '*.ps1', '*.psm1' -File -Recurse |
                    Where-Object { $_.FullName -ne $worker -and [System.IO.File]::ReadAllText($_.FullName) -match $pattern } |
                    ForEach-Object { $_.Name }
            )

            Assert-MiraTestSequence -Actual $files -Expected @()
        }
    }

    Context 'Help' {
        BeforeAll {
            $script:help = Get-Help -Name 'New-MiraSnmpCredential' -Full
            $script:helpText = ($help | Out-String -Width 400) -replace '\s+', ' '
        }

        It 'has a synopsis, a description, inputs, outputs, a link and two examples with an explanation' {
            $help.Synopsis | Should-NotBeLikeString '*New-MiraSnmpCredential*'
            @($help.description).Count | Should-BeGreaterThan 0
            @($help.inputTypes).Count | Should-BeGreaterThan 0
            @($help.returnValues).Count | Should-BeGreaterThan 0
            @($help.relatedLinks).Count | Should-BeGreaterThan 0
            $examples = @($help.examples.example)
            $examples.Count | Should-BeGreaterThan 1
            foreach ($example in $examples) {
                ("$($example.remarks.Text)").Trim() | Should-NotBeEmptyString
            }
        }

        It 'describes the parameter <_>' -ForEach @('Name', 'Community', 'UserName', 'AuthProtocol', 'AuthPassword', 'PrivacyProtocol', 'PrivacyPassword') {
            $parameter = Get-Help -Name 'New-MiraSnmpCredential' -Parameter $_

            ("$($parameter.description.Text)").Trim() | Should-NotBeEmptyString
        }

        It 'explains the limit of SHA-1 with AES-192 and AES-256 and recommends SHA-256 or longer' {
            $helpText | Should-BeLikeString '*SHA-1 with AES-192 or AES-256*Reeder*Blumenthal*'
            $helpText | Should-BeLikeString '*Use SHA-256 or longer*'
        }
    }
}
