BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Initialize-TestModuleBase {
        # Creates a module folder with Data/events.psd1 and one strings file per given culture.
        param([Parameter(Mandatory)] [string] $Name, [string[]] $Culture = @('en-US'), [switch] $NoCatalog)
        $base = Join-Path -Path $TestDrive -ChildPath $Name
        $null = New-Item -ItemType Directory -Path (Join-Path -Path $base -ChildPath 'Data')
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
        # loaded tables. The tables of the real module folder are restored afterwards.
        param([Parameter(Mandatory)] [string] $ModuleBase, [string] $UICulture = 'en-US')
        InModuleScope $MiraModuleName -Parameters @{ ModuleBase = $ModuleBase; UICulture = $UICulture } {
            param($ModuleBase, $UICulture)
            $previousCulture = [System.Globalization.CultureInfo]::CurrentUICulture
            $previousCatalog = $script:MiraEventCatalog
            $previousTable = $script:MiraStrings
            [System.Globalization.CultureInfo]::CurrentUICulture = $UICulture
            try {
                Initialize-MiraModule -ModuleBase $ModuleBase
                @{ Catalog = $script:MiraEventCatalog; Strings = $script:MiraStrings }
            } finally {
                [System.Globalization.CultureInfo]::CurrentUICulture = $previousCulture
                $script:MiraEventCatalog = $previousCatalog
                $script:MiraStrings = $previousTable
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

        Should-BeCollection -Actual $names -Expected $script:providerFiles
    }

    It 'finds in each file of Providers/ exactly one function, the provider command of its file name' {
        foreach ($file in @(Get-ChildItem -LiteralPath $script:providerFolder -Filter '*.ps1' -File)) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $functions = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object -Process { $_.Name })

            Should-BeCollection -Actual $functions -Expected @("Invoke-Mira$($file.BaseName)Provider")
        }
    }

    It 'registers the providers of its list in the order of the scan' {
        $failure = Invoke-InitializeWithList -List @(
            @{ Name = 'Late'; Phase = 'Discovery'; Order = 30; Command = 'Invoke-MiraLateProvider' }
            @{ Name = 'Early'; Phase = 'Discovery'; Order = 10; Command = 'Invoke-MiraEarlyProvider' }
        )
        $names = [string[]]@(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } })

        $failure | Should-BeNull
        Should-BeCollection -Actual $names -Expected @('Early', 'Late')
    }

    It 'keeps the providers registered before when a registration fails' {
        $null = Invoke-InitializeWithList -List @(@{ Name = 'Leftover'; Phase = 'Discovery'; Order = 99; Command = 'Invoke-MiraLeftoverProvider' })

        $failure = Invoke-InitializeWithList -List @(
            @{ Name = 'Early'; Phase = 'Discovery'; Order = 10; Command = 'Invoke-MiraEarlyProvider' }
            @{ Name = 'Missing'; Phase = 'Discovery'; Order = 20; Command = 'Invoke-MiraMissingProvider' }
        )
        $names = [string[]]@(InModuleScope $MiraModuleName { Get-MiraProvider | ForEach-Object -Process { $_.Name } })

        $failure | Should-BeLikeString "*'Invoke-MiraMissingProvider'*"
        Should-BeCollection -Actual $names -Expected @('Leftover')
    }

    It 'starts from an empty registry, so a second run registers each provider once' {
        $names = [string[]]@(InModuleScope $MiraModuleName {
                Register-MiraProvider -Name 'Leftover' -Phase 'Discovery' -Order 99 -Command 'Invoke-MiraLeftoverProvider'
                Initialize-MiraModule
                Initialize-MiraModule
                Get-MiraProvider | ForEach-Object -Process { $_.Name } | Sort-Object
            })

        Should-BeCollection -Actual $names -Expected $script:providerFiles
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
