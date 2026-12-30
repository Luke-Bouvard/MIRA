BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    Import-MiraBuiltModule
    $script:builtPath = Get-MiraBuiltModulePath
    $script:manifestData = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $builtPath -ChildPath "$MiraModuleName.psd1")
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Built module in out/' {
    It 'is loaded from the build output, not from src/' {
        $module = Get-Module -Name $MiraModuleName
        @($module).Count | Should-Be 1
        [System.IO.Path]::GetFullPath($module.ModuleBase) | Should-Be ([System.IO.Path]::GetFullPath($builtPath))
    }

    It 'exports exactly the functions listed in the manifest' {
        $exported = @((Get-Module -Name $MiraModuleName).ExportedFunctions.Keys | Sort-Object)
        $expected = @($manifestData.FunctionsToExport | Sort-Object)
        ($exported -join ',') | Should-Be ($expected -join ',')
    }

    It 'has one merged root module that starts with strict mode 3.0' {
        $rootModule = Join-Path -Path $builtPath -ChildPath "$MiraModuleName.psm1"
        $firstLine = @(Get-Content -LiteralPath $rootModule -TotalCount 1)[0]
        $firstLine | Should-Be 'Set-StrictMode -Version 3.0'
        $dotSourced = Select-String -LiteralPath $rootModule -Pattern '^\s*\.\s+\$' -Quiet
        $dotSourced | Should-BeFalse
    }

    It 'ends the merged root module with Initialize-MiraModule' {
        $rootModule = Join-Path -Path $builtPath -ChildPath "$MiraModuleName.psm1"
        $lastLine = @(Get-Content -LiteralPath $rootModule | Where-Object { $_.Trim() })[-1]

        $lastLine | Should-Be 'Initialize-MiraModule'
    }

    It 'ran Initialize-MiraModule on import and loaded the catalog and strings from its own folder' {
        $loaded = InModuleScope $MiraModuleName { @{ Catalog = $script:MiraEventCatalog; Strings = $script:MiraStrings } }
        $record = InModuleScope $MiraModuleName { New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'FileNotFound' -ArgumentList '/x.psd1' }

        $loaded.Catalog['CONFIG_INVALID'] | Should-Be 'Error'
        $record.Exception.Message | Should-Be "Configuration file '/x.psd1' was not found."
        $record.ErrorDetails.RecommendedAction | Should-Be 'Check the path given to -ConfigPath.'
    }

    It 'registered one provider per file in Providers/ of the source, as the source module does' {
        $providerFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Providers"
        $expected = [string[]]@(Get-ChildItem -LiteralPath $providerFolder -Filter '*.ps1' -File | ForEach-Object -Process { $_.BaseName } | Sort-Object)

        $registered = [string[]]@(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } } | Sort-Object)

        Assert-MiraTestSequence -Actual $registered -Expected $expected
    }

    It 'loaded every vendor profile of the source from its own Data folder' {
        $vendorFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Data/vendors"
        $expected = [string[]]@(Get-ChildItem -LiteralPath $vendorFolder -Filter '*.json' -File | ForEach-Object -Process { $_.BaseName } | Sort-Object)

        $loaded = [string[]]@(InModuleScope $MiraModuleName { $script:MiraVendorProfiles | ForEach-Object -Process { $_.Name } } | Sort-Object)

        Assert-MiraTestSequence -Actual $loaded -Expected $expected
    }

    It 'reads the default configuration from its own Data folder' {
        $config = InModuleScope $MiraModuleName { Get-MiraConfiguration }

        $config['Snmp']['TimeoutMs'] | Should-Be 2000
        $config['Icmp']['Method'] | Should-Be 'PingAsync'
    }

    It 'checks a configuration file against its rules' {
        $validPath = Join-Path -Path $TestDrive -ChildPath 'valid.psd1'
        Set-Content -LiteralPath $validPath -Value '@{ Snmp = @{ TimeoutMs = 5000 } }'
        $invalidPath = Join-Path -Path $TestDrive -ChildPath 'invalid.psd1'
        Set-Content -LiteralPath $invalidPath -Value '@{ Snmp = @{ TimeoutMs = 0 } }'

        $config = InModuleScope $MiraModuleName -Parameters @{ Path = $validPath } { param($Path) Get-MiraConfiguration -ConfigPath $Path }
        $message = Get-MiraTestErrorMessage -ScriptBlock { InModuleScope $MiraModuleName -Parameters @{ Path = $invalidPath } { param($Path) Get-MiraConfiguration -ConfigPath $Path } }

        $config['Snmp']['TimeoutMs'] | Should-Be 5000
        $message | Should-BeLikeString '*Snmp.TimeoutMs must be between 100 and 60000, got 0*'
    }

    It 'loads the format views from its own Formats folder and shows a device as a table' {
        $device = InModuleScope $MiraModuleName { New-MiraDevice -Alias 'ip:198.18.0.1' -Source 'Icmp' -PrimaryIp '198.18.0.1' }

        $formatFile = @((Get-Module -Name $MiraModuleName).ExportedFormatFiles)
        $text = $device | Out-String -Width 120

        $formatFile.Count | Should-Be 1
        [System.IO.Path]::GetFullPath($formatFile[0]) | Should-Be ([System.IO.Path]::GetFullPath((Join-Path -Path $builtPath -ChildPath 'Formats/Mira.format.ps1xml')))
        $text | Should-BeLikeString '*DisplayName*PrimaryIp*Role*Level*Model*MacAddresses*Sources*'
    }

    It 'loads SharpSnmpLib through RequiredAssemblies' {
        Assert-MiraTestSequence -Actual @($manifestData.RequiredAssemblies) -Expected @('lib/SharpSnmpLib.dll')
        $assembly = [System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq 'SharpSnmpLib' }
        @($assembly).Count | Should-Be 1
        ('Lextm.SharpSnmpLib.ObjectIdentifier' -as [type]) | Should-NotBeNull
    }

    It 'makes SharpSnmpLib types usable in ForEach-Object -Parallel runspaces' {
        # Plan section 5.6 and PoC 1: a worker is rebuilt from its source text in each runspace,
        # converts the SecureString it gets in its item and builds SharpSnmpLib objects there.
        $workerText = {
            param([hashtable] $Item)
            $phrase = [Lextm.SharpSnmpLib.OctetString]::new([System.Net.NetworkCredential]::new('', $Item.Secret).Password)
            $auth = [Lextm.SharpSnmpLib.Security.SHA1AuthenticationProvider]::new($phrase)
            $privacy = [Lextm.SharpSnmpLib.Security.AESPrivacyProvider]::new($phrase, $auth)
            [pscustomobject]@{
                Oid      = [Lextm.SharpSnmpLib.ObjectIdentifier]::new($Item.Oid).ToString()
                Privacy  = $privacy.GetType().FullName
                Assembly = [Lextm.SharpSnmpLib.ObjectIdentifier].Assembly.Location
                Runspace = [runspace]::DefaultRunspace.InstanceId
            }
        }.ToString()
        $secret = [securestring]::new()
        foreach ($character in 'MIRA-CANARY-parallel-worker'.ToCharArray()) {
            $secret.AppendChar($character)
        }
        $items = foreach ($index in 1..4) {
            @{ Oid = "1.3.6.1.2.1.1.$index.0"; Secret = $secret }
        }

        $results = @($items | ForEach-Object -ThrottleLimit 4 -Parallel {
                $worker = [scriptblock]::Create($using:workerText)
                & $worker -Item $_
            })

        $results.Count | Should-Be 4
        Assert-MiraTestSequence -Actual @($results.Oid | Sort-Object) -Expected @('1.3.6.1.2.1.1.1.0', '1.3.6.1.2.1.1.2.0', '1.3.6.1.2.1.1.3.0', '1.3.6.1.2.1.1.4.0')
        Assert-MiraTestSequence -Actual @($results.Privacy | Sort-Object -Unique) -Expected @('Lextm.SharpSnmpLib.Security.AESPrivacyProvider')
        Assert-MiraTestSequence -Actual @($results.Assembly | Sort-Object -Unique) -Expected @([Lextm.SharpSnmpLib.ObjectIdentifier].Assembly.Location)
        @($results.Runspace | Where-Object { $_ -eq [runspace]::DefaultRunspace.InstanceId }).Count | Should-Be 0
        ($results | ConvertTo-Json -Depth 5).Contains('MIRA-CANARY') | Should-BeFalse
    }

    It 'ships <RelativePath>' -ForEach @(
        @{ RelativePath = 'lib/SharpSnmpLib.dll' }
        @{ RelativePath = 'Data/defaults.psd1' }
        @{ RelativePath = 'Data/events.psd1' }
        @{ RelativePath = 'Data/schema/snapshot.v1.schema.json' }
        @{ RelativePath = 'Data/schema/vendor-profile.v1.schema.json' }
        @{ RelativePath = 'Data/vendors/generic.json' }
        @{ RelativePath = 'Data/vendors/netsnmp.json' }
        @{ RelativePath = 'en-US/Mira.Strings.psd1' }
        @{ RelativePath = 'Formats/Mira.format.ps1xml' }
        @{ RelativePath = 'Data/report/vendor/vis-network.min.js' }
        @{ RelativePath = 'Data/report/vendor/vis-network.LICENSE-MIT' }
        @{ RelativePath = 'LICENSE' }
        @{ RelativePath = 'THIRD-PARTY-NOTICES.md' }
    ) {
        Test-Path -LiteralPath (Join-Path -Path $builtPath -ChildPath $RelativePath) -PathType Leaf | Should-BeTrue
    }

    It 'ships no .gitkeep placeholders' {
        $placeholders = @(Get-ChildItem -LiteralPath $builtPath -Recurse -Force -File -Filter '.gitkeep')
        $placeholders.Count | Should-Be 0
    }
}
