# Tests of tests/Helpers/Export-MiraSnmpFixture.ps1 (plan sections 7.2, 7.3 and 7.6). They run it on a
# small lab folder under TestDrive. Invoke-MiraWorker is mocked and the function ip simulates the
# network, so nothing is sent. tests/Integration/SnmpFixture.Tests.ps1 records from the real lab.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:exporter = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'tests/Helpers/Export-MiraSnmpFixture.ps1'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Export-MiraSnmpFixture.ps1 outside Linux' -Skip:$IsLinux {
    It 'refuses to run' {
        { & $exporter } | Should-Throw -ExceptionMessage '*only on Linux*'
    }
}

Describe 'Export-MiraSnmpFixture.ps1' -Skip:(-not $IsLinux) {
    BeforeAll {
        function ip {
            # Replaces the real command: PowerShell finds a function before a program.
            $global:LASTEXITCODE = 0
            $links = @(
                @{ ifname = 'eth0'; addr_info = @(@{ local = '198.18.1.99' }) }
                if ($null -ne $present) { @{ ifname = 'mira-lab0'; addr_info = @(foreach ($address in $present) { @{ local = $address } }) } }
            )
            ConvertTo-Json -InputObject $links -Depth 5 -Compress
        }

        function Write-TestLab {
            # A lab with an SNMPv2c device on two addresses, an SNMPv3 device, and what a test changes.
            param([string] $Community = 'MIRA-CANARY-test-community', [string] $CommunityKey = 'Community', [string] $SwitchAddress = '198.18.1.2')
            $null = New-Item -ItemType Directory -Path "$labPath/out" -Force
            $endpoints = @(
                @{ device = 'rtr-1'; address = '198.18.1.1'; credentials = @('test-v2c') }
                @{ device = 'rtr-1'; address = '198.18.10.1'; credentials = @('test-v2c') }
                @{ device = 'sw-1'; address = $SwitchAddress; credentials = @('test-v3') }
            )
            $manifest = @{ topology = 'small'; port = 1161; endpoints = $endpoints }
            Set-Content -LiteralPath "$labPath/out/lab.manifest.json" -Value (ConvertTo-Json -InputObject $manifest -Depth 5)
            Set-Content -LiteralPath "$labPath/credentials.psd1" -Value @"
@{
    scan = @{
        v3  = @{
            Name = 'test-v3'; UserName = 'test'; AuthProtocol = 'SHA256'; AuthPassword = 'MIRA-CANARY-test-auth'
            PrivacyProtocol = 'AES128'; PrivacyPassword = 'MIRA-CANARY-test-privacy'
        }
        v2c = @{ Name = 'test-v2c'; $CommunityKey = '$Community' }
    }
}
"@
        }

        function Get-TestFile {
            # The names of the files that the exporter wrote. The comma keeps an empty list a list.
            , @(Get-ChildItem -LiteralPath $outputPath -File -Force | ForEach-Object -Process { $_.Name } | Sort-Object)
        }
    }

    BeforeEach {
        $script:labPath = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        $script:outputPath = Join-Path -Path $labPath -ChildPath 'fixtures'
        $null = New-Item -ItemType Directory -Path $outputPath
        $script:present = @('198.18.1.1', '198.18.10.1', '198.18.1.2')
        Write-TestLab

        # What the worker gives for each address. A test changes it.
        $script:answers = @{
            '198.18.1.1' = @{ Errors = @(); Varbinds = @(
                    New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.1.0' -Hex '5AFC72696368000A22'
                    New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.3.0' -Type 'TimeTicks' -Text '99'
                    New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.4.0' -Text ''
                )
            }
            '198.18.1.2' = @{ Errors = @(); Varbinds = @(New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.5.0' -Text 'sw-1') }
        }
        $script:items = [System.Collections.Generic.List[hashtable]]::new()
        Mock -CommandName Invoke-MiraWorker -ModuleName $MiraModuleName -MockWith {
            foreach ($item in $InputObject) {
                $items.Add($item)
                [pscustomobject]@{ Address = $item.Address; Varbinds = $answers[$item.Address].Varbinds; Errors = $answers[$item.Address].Errors }
            }
        }
    }

    It 'writes the varbinds of the worker unchanged, one per line' {
        & $exporter -Device 'rtr-1' -LabPath $labPath -OutputPath $outputPath

        Assert-MiraTestSequence -Actual (Get-TestFile) -Expected @('lab-rtr-1.json')
        $text = [System.IO.File]::ReadAllText("$outputPath/lab-rtr-1.json")
        $text | Should-BeString -CaseSensitive (@(
                '['
                '  { "Oid": "1.3.6.1.2.1.1.1.0", "Type": "OctetString", "Text": "Z\ufffdrich\u0000\n\"", "Hex": "5AFC72696368000A22" },'
                '  { "Oid": "1.3.6.1.2.1.1.3.0", "Type": "TimeTicks", "Text": "99", "Hex": null },'
                '  { "Oid": "1.3.6.1.2.1.1.4.0", "Type": "OctetString", "Text": "", "Hex": "" }'
                ']'
                ''
            ) -join "`n")
        $wanted = $answers['198.18.1.1'].Varbinds
        ConvertTo-Json -InputObject @($text | ConvertFrom-Json) | Should-BeString -CaseSensitive (ConvertTo-Json -InputObject $wanted)
    }

    It 'reads each device once, on its first address, with the credential and port of the lab' {
        & $exporter -Device 'rtr-1', 'sw-1' -LabPath $labPath -OutputPath $outputPath

        Assert-MiraTestSequence -Actual (Get-TestFile) -Expected @('lab-rtr-1.json', 'lab-sw-1.json')
        Assert-MiraTestSequence -Actual @($items | ForEach-Object -Process { "$($_.Mode) $($_.Address):$($_.Port) $($_.Credential.Name) $($_.Credential.Version)" }) -Expected @(
            'Walk 198.18.1.1:1161 test-v2c V2c', 'Walk 198.18.1.2:1161 test-v3 V3'
        )
    }

    It 'returns the file and writes nothing with -WhatIf' {
        $written = & $exporter -Device 'sw-1' -LabPath $labPath -OutputPath $outputPath
        $written.FullName | Should-Be (Join-Path -Path $outputPath -ChildPath 'lab-sw-1.json')
        Remove-Item -LiteralPath $written.FullName

        & $exporter -Device 'sw-1' -LabPath $labPath -OutputPath $outputPath -WhatIf | Should-BeNull
        Assert-MiraTestSequence -Actual (Get-TestFile) -Expected @()
    }

    It 'refuses a canary value in <Name>, writes no file at all and does not quote it' -ForEach @(
        @{ Name = 'the text'; Text = 'rack MIRA-CANARY-planted' }
        @{ Name = 'lower case'; Text = 'mira-canary-planted' }
    ) {
        $answers['198.18.1.2'].Varbinds = @(New-MiraTestVarbind -Oid '1.3.6.1.2.1.1.6.0' -Text $Text)

        # rtr-1 is clean and comes first.
        $message = Get-MiraTestErrorMessage -ScriptBlock { & $exporter -Device 'rtr-1', 'sw-1' -LabPath $labPath -OutputPath $outputPath }

        $message | Should-BeLikeString '*sw-1*canary value in 1.3.6.1.2.1.1.6.0*'
        $message.Contains('planted') | Should-BeFalse
        Assert-MiraTestSequence -Actual (Get-TestFile) -Expected @()
    }

    It 'leaves the old fixture as it was when it refuses the new one' {
        Set-Content -LiteralPath "$outputPath/lab-sw-1.json" -Value 'old' -NoNewline
        $answers['198.18.1.2'].Varbinds = @(New-MiraTestVarbind -Text 'MIRA-CANARY-planted')

        { & $exporter -Device 'sw-1' -LabPath $labPath -OutputPath $outputPath } | Should-Throw -ExceptionMessage '*canary*'
        [System.IO.File]::ReadAllText("$outputPath/lab-sw-1.json") | Should-Be 'old'
    }

    It 'refuses a device that gave <Name>' -ForEach @(
        @{ Name = 'only a part of its data'; Code = @('SNMP_WALK_PARTIAL'); Empty = $false; Message = '*sw-1*SNMP_WALK_PARTIAL*' }
        @{ Name = 'no data'; Code = @(); Empty = $true; Message = '*sw-1*no data*' }
    ) {
        $answers['198.18.1.2'].Errors = $Code
        if ($Empty) { $answers['198.18.1.2'].Varbinds = @() }

        { & $exporter -Device 'sw-1' -LabPath $labPath -OutputPath $outputPath } | Should-Throw -ExceptionMessage $Message
        Assert-MiraTestSequence -Actual (Get-TestFile) -Expected @()
    }

    It 'contacts no device when <Name>' -ForEach @(
        @{ Name = 'the lab does not run'; Device = 'sw-1'; Present = $null; Lab = @{}; Message = '*lab does not run*Start-MiraLab*' }
        @{ Name = 'mira-lab0 has no address'; Device = 'sw-1'; Present = @(); Lab = @{}; Message = '*lab does not run*Start-MiraLab*' }
        @{ Name = 'the address is on another interface'; Device = 'sw-1'; Present = @('198.18.1.1'); Lab = @{ SwitchAddress = '198.18.1.99' }; Message = '*lab does not run*' }
        @{ Name = 'an address is outside the lab range'; Device = 'sw-1'; Present = @('192.0.2.1'); Lab = @{ SwitchAddress = '192.0.2.1' }; Message = '*192.0.2.1*198.18.0.0/15*' }
        @{ Name = 'a credential is not a canary value'; Device = 'rtr-1'; Present = @('198.18.1.1'); Lab = @{ Community = 'a-real-one' }; Message = '*test-v2c*MIRA-CANARY-*' }
        @{ Name = 'the key of such a credential is in lower case'; Device = 'rtr-1'; Present = @('198.18.1.1'); Lab = @{ Community = 'a-real-one'; CommunityKey = 'community' }; Message = '*test-v2c*MIRA-CANARY-*' }
        @{ Name = 'the key of such a credential is cut off'; Device = 'rtr-1'; Present = @('198.18.1.1'); Lab = @{ Community = 'a-real-one'; CommunityKey = 'Commun' }; Message = '*test-v2c*MIRA-CANARY-*' }
        @{ Name = 'the lab has no such device'; Device = 'nope'; Present = @('198.18.1.1'); Lab = @{}; Message = '*nope*' }
    ) {
        $script:present = $Present
        Write-TestLab @Lab

        $text = Get-MiraTestErrorMessage -ScriptBlock { & $exporter -Device $Device -LabPath $labPath -OutputPath $outputPath }

        $text | Should-BeLikeString $Message
        $text.Contains('a-real-one') | Should-BeFalse
        ($global:Error | Out-String -Width 100000).Contains('a-real-one') | Should-BeFalse
        $items.Count | Should-Be 0
        Assert-MiraTestSequence -Actual (Get-TestFile) -Expected @()
    }

    It 'says how to start a lab that was never started' {
        Remove-Item -LiteralPath "$labPath/out" -Recurse

        { & $exporter -LabPath $labPath -OutputPath $outputPath } | Should-Throw -ExceptionMessage '*Start-MiraLab.ps1*'
    }
}
