BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Initialize-TestModuleBase {
        # Creates a module folder with Data/events.psd1, one strings file per given culture, and the
        # shipped vendor profiles with their schema.
        param([Parameter(Mandatory)] [string] $Name, [string[]] $Culture = @('en-US'), [switch] $NoCatalog)
        $base = Join-Path -Path $TestDrive -ChildPath $Name
        $null = New-Item -ItemType Directory -Path (Join-Path -Path $base -ChildPath 'Data')
        $sourceData = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Data"
        foreach ($folder in @('schema', 'vendors')) {
            Copy-Item -LiteralPath (Join-Path -Path $sourceData -ChildPath $folder) -Destination (Join-Path -Path $base -ChildPath 'Data') -Recurse
        }
        if (-not $NoCatalog) {
            Set-Content -LiteralPath (Join-Path -Path $base -ChildPath 'Data/events.psd1') -Value "@{ TEST_EVENT = 'Warning' }"
        }
        foreach ($name in $Culture) {
            $folder = New-Item -ItemType Directory -Path (Join-Path -Path $base -ChildPath $name)
            Set-Content -LiteralPath (Join-Path -Path $folder.FullName -ChildPath 'Mira.Strings.psd1') -Value "@{ TEST_EVENT = @{ Message = 'from $name'; Remediation = 'none' } }"
        }
        $base
    }

    function Invoke-Initialize {
        # Runs Initialize-MiraModule on the given folder under the given UI culture and returns the
        # loaded tables. What was loaded from the real module folder is restored afterwards.
        param([Parameter(Mandatory)] [string] $ModuleBase, [string] $UICulture = 'en-US')
        InModuleScope $MiraModuleName -Parameters @{ ModuleBase = $ModuleBase; UICulture = $UICulture } {
            param($ModuleBase, $UICulture)
            $previousCulture = [System.Globalization.CultureInfo]::CurrentUICulture
            $previousCatalog = $script:MiraEventCatalog
            $previousTable = $script:MiraStrings
            $previousProfiles = $script:MiraVendorProfiles
            [System.Globalization.CultureInfo]::CurrentUICulture = $UICulture
            try {
                Initialize-MiraModule -ModuleBase $ModuleBase
                @{ Catalog = $script:MiraEventCatalog; Strings = $script:MiraStrings }
            } finally {
                [System.Globalization.CultureInfo]::CurrentUICulture = $previousCulture
                $script:MiraEventCatalog = $previousCatalog
                $script:MiraStrings = $previousTable
                $script:MiraVendorProfiles = $previousProfiles
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Initialize-MiraModule' {
    It 'has loaded the event catalog and the en-US strings when the module was imported' {
        $loaded = InModuleScope $MiraModuleName { @{ Catalog = $script:MiraEventCatalog; Strings = $script:MiraStrings } }

        $loaded.Catalog['CONFIG_INVALID'] | Should-Be 'Error'
        $loaded.Catalog['STORAGE_ROOT_EXPOSED'] | Should-Be 'Warning'
        $loaded.Strings['CONFIG_INVALID']['Message'] | Should-Be 'The MIRA configuration is not valid.'
    }

    It 'loads the strings of the current UI culture when the module has them' {
        $base = Initialize-TestModuleBase -Name 'two-cultures' -Culture 'en-US', 'nl-BE'

        $loaded = Invoke-Initialize -ModuleBase $base -UICulture 'nl-BE'

        $loaded.Catalog['TEST_EVENT'] | Should-Be 'Warning'
        $loaded.Strings['TEST_EVENT']['Message'] | Should-Be 'from nl-BE'
    }

    It 'falls back to the en-US strings for a culture the module does not have' {
        $base = Initialize-TestModuleBase -Name 'english-only'

        $loaded = Invoke-Initialize -ModuleBase $base -UICulture 'nl-BE'

        $loaded.Strings['TEST_EVENT']['Message'] | Should-Be 'from en-US'
    }

    It 'falls back to the en-US strings under the invariant culture' {
        $base = Initialize-TestModuleBase -Name 'invariant'

        $loaded = Invoke-Initialize -ModuleBase $base -UICulture ''

        $loaded.Strings['TEST_EVENT']['Message'] | Should-Be 'from en-US'
    }

    It 'fails and keeps the loaded tables when the strings file is missing' {
        $base = Initialize-TestModuleBase -Name 'no-strings' -Culture @()

        $message = Get-MiraTestErrorMessage { Invoke-Initialize -ModuleBase $base }
        $after = InModuleScope $MiraModuleName { $script:MiraStrings['CONFIG_INVALID']['Message'] }

        $message | Should-BeLikeString '*Mira.Strings.psd1*'
        $after | Should-Be 'The MIRA configuration is not valid.'
    }

    It 'fails when the event catalog is missing' {
        $base = Initialize-TestModuleBase -Name 'no-catalog' -NoCatalog

        $message = Get-MiraTestErrorMessage { Invoke-Initialize -ModuleBase $base }

        $message | Should-BeLikeString '*events.psd1*'
    }
}

Describe 'Initialize-MiraModule and the vendor profiles' {
    BeforeAll {
        function Copy-TestModuleBase {
            # Creates a module folder with the shipped Data and en-US folders, so that errors have
            # their real event code and texts.
            param([Parameter(Mandatory)] [string] $Name)
            $source = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName"
            $base = Join-Path -Path $TestDrive -ChildPath $Name
            $null = New-Item -ItemType Directory -Path $base
            foreach ($folder in @('Data', 'en-US')) {
                Copy-Item -LiteralPath (Join-Path -Path $source -ChildPath $folder) -Destination $base -Recurse
            }
            $base
        }
    }

    It 'fails and keeps everything loaded before when the folder of the profiles is missing' {
        $base = Copy-TestModuleBase -Name 'no-vendors'
        Remove-Item -LiteralPath (Join-Path -Path $base -ChildPath 'Data/vendors') -Recurse -Force

        # Not with Invoke-Initialize: that restores the tables itself.
        $result = InModuleScope $MiraModuleName -Parameters @{ Base = $base } {
            param($Base)
            $before = @($script:MiraEventCatalog, $script:MiraStrings, $script:MiraProviders, $script:MiraStorages, $script:MiraVendorProfiles)
            $failure = try { Initialize-MiraModule -ModuleBase $Base } catch { $_ }
            $after = @($script:MiraEventCatalog, $script:MiraStrings, $script:MiraProviders, $script:MiraStorages, $script:MiraVendorProfiles)
            @{
                Code    = $failure.FullyQualifiedErrorId
                Message = $failure.Exception.Message
                Same    = @(foreach ($index in 0..4) { [object]::ReferenceEquals($before[$index], $after[$index]) })
            }
        }

        $result.Code | Should-BeLikeString 'VENDOR_PROFILE_INVALID,*'
        $result.Message | Should-BeLikeString '*generic.json*'
        Assert-MiraTestSequence -Actual $result.Same -Expected @($true, $true, $true, $true, $true)
    }

    It 'loads the module and skips a profile that is not valid, with a warning in the texts of that module folder' {
        $base = Copy-TestModuleBase -Name 'bad-profile'
        Set-Content -LiteralPath (Join-Path -Path $base -ChildPath 'Data/vendors/broken.json') -Value '{'

        try {
            $result = InModuleScope $MiraModuleName -Parameters @{ Base = $base } {
                param($Base)
                Initialize-MiraModule -ModuleBase $Base -WarningVariable warnings -WarningAction SilentlyContinue
                @{ Names = @($script:MiraVendorProfiles.Name); Warnings = @($warnings | ForEach-Object -Process { $_.Message }) }
            }
        } finally {
            InModuleScope $MiraModuleName { Initialize-MiraModule }
        }

        Assert-MiraTestSequence -Actual $result.Names -Expected @('generic', 'netsnmp')
        $result.Warnings.Count | Should-Be 1
        $result.Warnings[0] | Should-BeLikeString '*broken.json*'
    }
}

Describe 'Initialize-MiraModule and the providers' {
    BeforeAll {
        InModuleScope $MiraModuleName {
            function script:Invoke-MiraLeftoverProvider { [CmdletBinding()] param() }
            function script:Invoke-MiraEarlyProvider { [CmdletBinding()] param() }
            function script:Invoke-MiraLateProvider { [CmdletBinding()] param() }
        }
        # Plan section 5.6: one file Providers/<Name>.ps1 per provider.
        $script:providerFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Providers"
        $script:providerFiles = [string[]]@(Get-ChildItem -LiteralPath $script:providerFolder -Filter '*.ps1' -File | ForEach-Object -Process { $_.BaseName } | Sort-Object)

        # Runs Initialize-MiraModule with another list of providers and gives back the error, if
        # any. The real list is put back and registered again afterwards.
        function Invoke-InitializeWithList {
            param([hashtable[]] $List)
            InModuleScope $MiraModuleName -Parameters @{ List = $List } {
                param($List)
                $saved = $script:MiraProviderList
                $script:MiraProviderList = $List
                try {
                    Initialize-MiraModule
                    $null
                } catch {
                    $_.Exception.Message
                } finally {
                    $script:MiraProviderList = $saved
                }
            }
        }
    }

    AfterEach {
        InModuleScope $MiraModuleName { Initialize-MiraModule }
    }

    It 'has registered one provider per file in Providers/ when the module was imported' {
        $names = [string[]]@(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } } | Sort-Object)

        Assert-MiraTestSequence -Actual $names -Expected $script:providerFiles
    }

    It 'finds in each file of Providers/ exactly one function, the provider command of its file name' {
        foreach ($file in @(Get-ChildItem -LiteralPath $script:providerFolder -Filter '*.ps1' -File)) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $functions = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object -Process { $_.Name })

            Assert-MiraTestSequence -Actual $functions -Expected @("Invoke-Mira$($file.BaseName)Provider")
        }
    }

    It 'registers the providers of its list in the order of the scan' {
        $failure = Invoke-InitializeWithList -List @(
            @{ Name = 'Late'; Phase = 'Discovery'; Order = 30; Command = 'Invoke-MiraLateProvider' }
            @{ Name = 'Early'; Phase = 'Discovery'; Order = 10; Command = 'Invoke-MiraEarlyProvider' }
        )
        $names = [string[]]@(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } })

        $failure | Should-BeNull
        Assert-MiraTestSequence -Actual $names -Expected @('Early', 'Late')
    }

    It 'keeps the providers registered before when a registration fails' {
        $null = Invoke-InitializeWithList -List @(@{ Name = 'Leftover'; Phase = 'Discovery'; Order = 99; Command = 'Invoke-MiraLeftoverProvider' })

        $failure = Invoke-InitializeWithList -List @(
            @{ Name = 'Early'; Phase = 'Discovery'; Order = 10; Command = 'Invoke-MiraEarlyProvider' }
            @{ Name = 'Missing'; Phase = 'Discovery'; Order = 20; Command = 'Invoke-MiraMissingProvider' }
        )
        $names = [string[]]@(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } })

        $failure | Should-BeLikeString "*'Invoke-MiraMissingProvider'*"
        Assert-MiraTestSequence -Actual $names -Expected @('Leftover')
    }

    It 'starts from an empty registry, so a second run registers each provider once' {
        $names = [string[]]@(InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'Leftover' -Phase 'Discovery' -Order 99 -Command 'Invoke-MiraLeftoverProvider'
                Initialize-MiraModule
                Initialize-MiraModule
                Get-MiraProvider | ForEach-Object -Process { $_.Name } | Sort-Object
            })

        Assert-MiraTestSequence -Actual $names -Expected $script:providerFiles
    }

    It 'keeps the registered providers when a file is missing' {
        $base = Initialize-TestModuleBase -Name 'no-catalog-providers' -NoCatalog
        InModuleScope $MiraModuleName {
            Register-MiraProvider -Name 'Leftover' -Phase 'Discovery' -Order 99 -Command 'Invoke-MiraLeftoverProvider'
        }

        $null = Get-MiraTestErrorMessage { Invoke-Initialize -ModuleBase $base }
        $names = InModuleScope $MiraModuleName {
            [string[]]@(Get-MiraProvider | ForEach-Object -Process { $_.Name })
            Initialize-MiraModule
        }

        'Leftover' -in $names | Should-BeTrue
    }
}

Describe 'Initialize-MiraModule and the storage backends' {
    BeforeAll {
        InModuleScope $MiraModuleName {
            foreach ($name in @('Early', 'Late')) {
                foreach ($command in @("Save-Mira${name}Snapshot", "Read-Mira${name}Snapshot", "Get-Mira${name}ScanSummary", "Remove-Mira${name}Snapshot")) {
                    Set-Item -Path "function:script:$command" -Value { }
                }
            }
        }

        # Runs Initialize-MiraModule with the given list of backends. Returns the error, if any, and
        # the names that are registered afterwards. The real list is put back.
        function Invoke-InitializeWithStorage {
            param([hashtable[]] $List)
            InModuleScope $MiraModuleName -Parameters @{ List = $List } {
                param($List)
                $saved = $script:MiraStorageList
                $script:MiraStorageList = $List
                $failure = $null
                try {
                    Initialize-MiraModule
                } catch {
                    $failure = $_.Exception.Message
                } finally {
                    $script:MiraStorageList = $saved
                }
                @{ Failure = $failure; Names = [string[]]@(Get-MiraStorage | ForEach-Object -Process { $_.Name }) }
            }
        }
    }

    AfterEach {
        InModuleScope $MiraModuleName { Initialize-MiraModule }
    }

    It 'has registered one backend per file in Storage/ when the module was imported' {
        $folder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Storage"
        $files = [string[]]@(Get-ChildItem -LiteralPath $folder -Filter '*.ps1' -File | ForEach-Object -Process { $_.BaseName } | Sort-Object)
        $names = [string[]]@(InModuleScope $MiraModuleName { Get-MiraStorage | ForEach-Object -Process { $_.Name } })

        Assert-MiraTestSequence -Actual $names -Expected $files
    }

    It 'registers the backends of its list, and a second run registers each one once' {
        $null = Invoke-InitializeWithStorage -List @(@{ Name = 'Late' }, @{ Name = 'Early' })
        $result = Invoke-InitializeWithStorage -List @(@{ Name = 'Late' }, @{ Name = 'Early' })

        $result.Failure | Should-BeNull
        Assert-MiraTestSequence -Actual $result.Names -Expected @('Early', 'Late')
    }

    It 'keeps the backends registered before when a registration fails' {
        $null = Invoke-InitializeWithStorage -List @(@{ Name = 'Late' })

        $result = Invoke-InitializeWithStorage -List @(@{ Name = 'Early' }, @{ Name = 'Missing' })

        $result.Failure | Should-BeLikeString "*'Save-MiraMissingSnapshot'*"
        Assert-MiraTestSequence -Actual $result.Names -Expected @('Late')
    }
}
