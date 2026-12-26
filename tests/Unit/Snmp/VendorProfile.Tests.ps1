# Tests of the vendor profiles (P3.5): the shipped files, the loader with the schema, the selection by
# sysObjectID and the model from sysDescr. No test uses the network (plan section 7.3).

BeforeDiscovery {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    $vendorFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$(Get-MiraTestModuleName)/Data/vendors"
    $script:shippedProfiles = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $vendorFolder -Filter '*.json' -File)) {
            @{ Name = $file.BaseName }
        }
    )
}

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:dataPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Data"
    $script:folderCount = 0

    function Get-TestProfileContent {
        # Returns a valid profile as a hashtable, with the given keys replaced.
        param([hashtable] $Change = @{})
        $content = @{
            schemaVersion = 1
            name          = 'example'
            match         = @{ sysObjectIdPrefixes = @('1.3.6.1.4.1.32473.') }
            priority      = 10
        }
        foreach ($key in $Change.Keys) {
            $content[$key] = $Change[$key]
        }
        $content
    }

    function Initialize-TestVendorFolder {
        # Creates a folder with the shipped generic.json and the given files: name to profile or text.
        param([hashtable] $File = @{}, [switch] $NoGeneric)
        $script:folderCount++
        $folder = Join-Path -Path $TestDrive -ChildPath "vendors$($script:folderCount)"
        $null = New-Item -ItemType Directory -Path $folder
        if (-not $NoGeneric) {
            Copy-Item -LiteralPath (Join-Path -Path $dataPath -ChildPath 'vendors/generic.json') -Destination $folder
        }
        foreach ($name in $File.Keys) {
            $text = $File[$name] -is [string] ? $File[$name] : ($File[$name] | ConvertTo-Json -Depth 6)
            Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath "$name.json") -Value $text -NoNewline
        }
        $folder
    }

    function Import-TestProfile {
        # Runs the loader on a folder. Returns the profiles and the warnings.
        param([Parameter(Mandatory)] [string] $Folder)
        $profiles = InModuleScope $MiraModuleName -Parameters @{ Folder = $Folder; Schema = (Join-Path -Path $dataPath -ChildPath 'schema/vendor-profile.v1.schema.json') } {
            param($Folder, $Schema)
            Import-MiraVendorProfile -Path $Folder -SchemaPath $Schema -WarningVariable warnings -WarningAction SilentlyContinue
            $script:testWarnings = @($warnings | ForEach-Object -Process { $_.Message })
        }
        [pscustomobject]@{
            Profiles = @($profiles)
            Warnings = @(InModuleScope $MiraModuleName { $script:testWarnings })
        }
    }

    function Get-TestImportError {
        # Runs the loader and returns the parts of the error that stops it, or $null.
        param([Parameter(Mandatory)] [string] $Folder, [string] $SchemaPath = (Join-Path -Path $dataPath -ChildPath 'schema/vendor-profile.v1.schema.json'))
        InModuleScope $MiraModuleName -Parameters @{ Paths = @{ Path = $Folder; SchemaPath = $SchemaPath } } {
            param($Paths)
            try {
                $null = Import-MiraVendorProfile @Paths
            } catch {
                [pscustomobject]@{
                    Code    = ($_.FullyQualifiedErrorId -split ',')[0]
                    Message = $_.Exception.Message
                    Advice  = $_.ErrorDetails.RecommendedAction
                }
            }
        }
    }

    function Select-TestProfile {
        # Selects among the given profiles and returns the name of the one that wins.
        param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Profiles, [AllowNull()] [object] $SysObjectId)
        InModuleScope $MiraModuleName -Parameters @{ Profiles = $Profiles; SysObjectId = $SysObjectId } {
            param($Profiles, $SysObjectId)
            $saved = $script:MiraVendorProfiles
            $script:MiraVendorProfiles = $Profiles
            try {
                $selected = Select-MiraVendorProfile -SysObjectId $SysObjectId
                ($null -eq $selected) ? $null : $selected.Name
            } finally {
                $script:MiraVendorProfiles = $saved
            }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'The shipped vendor profiles' {
    It 'loads <Name>.json when the module is imported' -ForEach $shippedProfiles {
        $names = @(InModuleScope $MiraModuleName { $script:MiraVendorProfiles | ForEach-Object -Process { $_.Name } })

        ($names -ccontains $Name) | Should-BeTrue
    }

    It 'gives no warning' {
        $loaded = Import-TestProfile -Folder (Join-Path -Path $dataPath -ChildPath 'vendors')

        Assert-MiraTestSequence -Actual $loaded.Warnings -Expected @()
    }

    It 'uses netsnmp for a Net-SNMP agent, without a model from sysDescr' {
        # Decision 2026-12-23: sysDescr holds the kernel release, which is not a model.
        $result = InModuleScope $MiraModuleName {
            $vendorProfile = Select-MiraVendorProfile -SysObjectId '1.3.6.1.4.1.8072.3.2.10'
            $description = 'Linux server1 6.1.0-13-amd64 #1 SMP PREEMPT_DYNAMIC Debian 6.1.55-1 (2023-09-29) x86_64'
            @{
                Name  = $vendorProfile.Name
                Model = Resolve-MiraDeviceModel -ChassisModel $null -Description $description -VendorProfile $vendorProfile
            }
        }

        $result.Name | Should-Be 'netsnmp'
        $result.Model | Should-BeNull
    }

    It 'uses generic for <Case>' -ForEach @(
        @{ Case = 'an unknown vendor'; SysObjectId = '1.3.6.1.4.1.32473.1.1' }
        @{ Case = 'a device without a sysObjectID'; SysObjectId = $null }
        @{ Case = 'an empty sysObjectID'; SysObjectId = '' }
    ) {
        $name = InModuleScope $MiraModuleName -Parameters @{ SysObjectId = $SysObjectId } {
            param($SysObjectId)
            (Select-MiraVendorProfile -SysObjectId $SysObjectId).Name
        }

        $name | Should-Be 'generic'
    }

    It 'gives the parsers the same OIDs as the oids section of generic.json' {
        $expected = Get-MiraTestSnmpOid
        $actual = InModuleScope $MiraModuleName { (Select-MiraVendorProfile -SysObjectId $null).Oids }

        $actual.Count | Should-Be $expected.Count
        foreach ($name in $expected.Keys) {
            $actual[$name] | Should-Be $expected[$name]
        }
    }
}

Describe 'Import-MiraVendorProfile' {
    It 'returns every property, with defaults for the sections a profile leaves out' {
        $loaded = Import-TestProfile -Folder (Initialize-TestVendorFolder -File @{ example = (Get-TestProfileContent) })

        Assert-MiraTestSequence -Actual $loaded.Warnings -Expected @()
        Assert-MiraTestSequence -Actual @($loaded.Profiles.Name) -Expected @('generic', 'example')
        $example = $loaded.Profiles[1]
        Assert-MiraTestSequence -Actual @($example.PSObject.Properties.Name) -Expected @('Name', 'Priority', 'SysObjectIdPrefixes', 'ExtraWalks', 'ModelRegex', 'Oids')
        $example.Priority | Should-Be 10
        Assert-MiraTestSequence -Actual $example.SysObjectIdPrefixes -Expected @('1.3.6.1.4.1.32473.')
        Assert-MiraTestSequence -Actual $example.ExtraWalks -Expected @()
        $example.ModelRegex | Should-BeNull
    }

    It 'reads extraWalks and adds the last dot of a prefix' {
        $content = Get-TestProfileContent -Change @{ match = @{ sysObjectIdPrefixes = @('1.3.6.1.4.1.32473.7') }; extraWalks = @('1.3.6.1.4.1.32473.9') }

        $example = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File @{ example = $content })).Profiles[1]

        Assert-MiraTestSequence -Actual $example.SysObjectIdPrefixes -Expected @('1.3.6.1.4.1.32473.7.')
        Assert-MiraTestSequence -Actual $example.ExtraWalks -Expected @('1.3.6.1.4.1.32473.9')
    }

    It 'replaces and adds OIDs by name, and leaves generic and the other profiles as they are' {
        $files = @{
            example = Get-TestProfileContent -Change @{ oids = @{ entPhysicalModelName = '1.3.6.1.4.1.32473.2'; exampleFan = '1.3.6.1.4.1.32473.3' } }
            other   = Get-TestProfileContent -Change @{ name = 'other' }
        }

        $profiles = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File $files)).Profiles

        $profiles[1].Oids['entPhysicalModelName'] | Should-Be '1.3.6.1.4.1.32473.2'
        $profiles[1].Oids['exampleFan'] | Should-Be '1.3.6.1.4.1.32473.3'
        $profiles[1].Oids['sysName'] | Should-Be '1.3.6.1.2.1.1.5.0'
        foreach ($index in 0, 2) {
            $profiles[$index].Oids['entPhysicalModelName'] | Should-Be '1.3.6.1.2.1.47.1.1.1.1.13'
            $profiles[$index].Oids.ContainsKey('exampleFan') | Should-BeFalse
        }
    }

    It 'keeps every OID when one has the name of a hashtable property' {
        $content = Get-TestProfileContent -Change @{ oids = @{ Keys = '1.3.7'; Count = '1.3.8'; sysName = '1.3.9' } }

        $example = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File @{ example = $content })).Profiles[1]

        $example.Oids['Keys'] | Should-Be '1.3.7'
        $example.Oids['sysName'] | Should-Be '1.3.9'
        $example.Oids['sysDescr'] | Should-Be '1.3.6.1.2.1.1.1.0'
    }

    It 'skips a profile with <Case> with one warning and loads the others' -ForEach @(
        @{ Case = 'text that is not JSON'; Content = '{ "schemaVersion": 1,'; Expected = '*LineNumber*' }
        @{ Case = 'no text'; Content = ''; Expected = '*JSON*' }
        @{ Case = 'the same key twice'; Content = '{ "schemaVersion": 1, "name": "example", "name": "example" }'; Expected = '*same key*' }
        @{ Case = 'a missing section'; Content = @{ schemaVersion = 1; name = 'example'; priority = 10 }; Expected = '*match*' }
        @{ Case = 'an unknown key'; Change = @{ colour = 'red' }; Expected = '*/colour*' }
        @{ Case = 'a newer schema version'; Change = @{ schemaVersion = 2 }; Expected = '*/schemaVersion*' }
        @{ Case = 'a priority above 1000'; Change = @{ priority = 1001 }; Expected = '*/priority*' }
        @{ Case = 'a prefix that is not an OID'; Change = @{ match = @{ sysObjectIdPrefixes = @('1.3.x.') } }; Expected = '*/match/sysObjectIdPrefixes/0*' }
        @{ Case = 'an OID that ends in a line break'; Change = @{ oids = @{ sysName = "1.3.6`n" } }; Expected = '*/oids/sysName*' }
        @{ Case = 'an extra walk that ends in a dot'; Change = @{ extraWalks = @('1.3.6.') }; Expected = '*/extraWalks/0*' }
        @{ Case = 'a field that MIRA does not know'; Change = @{ fields = @{ Colour = @{ sysDescrRegex = '(?<value>a)' } } }; Expected = '*/fields/Colour*' }
        @{ Case = 'a regex with a syntax error'; Change = @{ fields = @{ Model = @{ sysDescrRegex = '(?<value>' } } }; Expected = '*(?<value>*' }
        @{ Case = 'a regex that needs backtracking'; Change = @{ fields = @{ Model = @{ sysDescrRegex = '(?<value>a)(?=b)' } } }; Expected = '*NonBacktracking*' }
        @{ Case = 'a regex without the group value'; Change = @{ fields = @{ Model = @{ sysDescrRegex = '^(?<Value>a)' } } }; Expected = "*'value'*" }
        @{ Case = 'a number above 32 bits in an OID'; Change = @{ oids = @{ sysName = '1.3.4294967296' } }; Expected = "*'1.3.4294967296'*" }
        @{ Case = 'a number above 32 bits in an extra walk'; Change = @{ extraWalks = @('1.3.4294967296') }; Expected = "*'1.3.4294967296'*" }
        @{ Case = 'a vendor number above 32 bits'; Change = @{ match = @{ sysObjectIdPrefixes = @('1.3.6.1.4.1.4294967296.') } }; Expected = "*'1.3.6.1.4.1.4294967296'*" }
        @{ Case = 'a prefix for every device'; Change = @{ match = @{ sysObjectIdPrefixes = @('1.3') } }; Expected = '*/match/sysObjectIdPrefixes/0*' }
        @{ Case = 'a prefix for every vendor'; Change = @{ match = @{ sysObjectIdPrefixes = @('1.3.6.1.4.1.32473.', '1.3.6.1.4.1.') } }; Expected = '*/match/sysObjectIdPrefixes/1*' }
        @{ Case = 'a name other than the file name'; Change = @{ name = 'other' }; Expected = "*'other'*" }
        @{ Case = 'no prefix'; Change = @{ match = @{ sysObjectIdPrefixes = @() } }; Expected = '*generic.json*' }
    ) {
        $content = $_.ContainsKey('Content') ? $_['Content'] : (Get-TestProfileContent -Change $_['Change'])
        $folder = Initialize-TestVendorFolder -File @{ example = $content; second = (Get-TestProfileContent -Change @{ name = 'second' }) }

        $loaded = Import-TestProfile -Folder $folder

        Assert-MiraTestSequence -Actual @($loaded.Profiles.Name) -Expected @('generic', 'second')
        $loaded.Warnings.Count | Should-Be 1
        $loaded.Warnings[0] | Should-BeLikeString '*example.json*'
        $loaded.Warnings[0] | Should-BeLikeString $Expected
    }

    It 'fails when generic.json is <Case>' -ForEach @(
        @{ Case = 'missing'; Content = $null }
        @{ Case = 'not valid'; Content = '{' }
        @{ Case = 'limited to a prefix'; Content = @{ schemaVersion = 1; name = 'generic'; match = @{ sysObjectIdPrefixes = @('1.3.6.1.4.1.32473.') }; priority = 0; oids = @{ sysName = '1.3.6.1.2.1.1.5.0' } } }
        @{ Case = 'above priority 0'; Content = @{ schemaVersion = 1; name = 'generic'; match = @{ sysObjectIdPrefixes = @() }; priority = 1; oids = @{ sysName = '1.3.6.1.2.1.1.5.0' } } }
        @{ Case = 'without an oids section'; Content = @{ schemaVersion = 1; name = 'generic'; match = @{ sysObjectIdPrefixes = @() }; priority = 0 } }
        @{ Case = 'without any OID'; Content = @{ schemaVersion = 1; name = 'generic'; match = @{ sysObjectIdPrefixes = @() }; priority = 0; oids = @{} } }
    ) {
        $files = @{ example = (Get-TestProfileContent) }
        if ($null -ne $Content) {
            $files['generic'] = $Content
        }

        $failure = Get-TestImportError -Folder (Initialize-TestVendorFolder -File $files -NoGeneric)

        $failure.Code | Should-Be 'VENDOR_PROFILE_INVALID'
        $failure.Message | Should-BeLikeString '*generic.json*'
        $failure.Advice | Should-BeLikeString '*install MIRA again*'
    }

    It 'fails when the folder or the schema is missing' {
        $folder = Initialize-TestVendorFolder

        foreach ($failure in @((Get-TestImportError -Folder "$folder-none"), (Get-TestImportError -Folder $folder -SchemaPath "$folder/none.json"))) {
            $failure.Code | Should-Be 'VENDOR_PROFILE_INVALID'
            $failure.Message | Should-BeLikeString '*none*'
            $failure.Advice | Should-BeLikeString '*install MIRA again*'
        }
    }

    It 'fails when the schema is <Case>, instead of accepting every file' -ForEach @(
        # Test-Json answers "valid" for a schema that it cannot read.
        @{ Case = 'cut off'; Schema = '{ "type": ' }
        @{ Case = 'not a schema'; Schema = '{ "type": "nonsense" }' }
        @{ Case = 'without any rule'; Schema = '{}' }
        @{ Case = 'empty'; Schema = '' }
    ) {
        $folder = Initialize-TestVendorFolder
        $schemaPath = Join-Path -Path $folder -ChildPath 'damaged.schema'
        Set-Content -LiteralPath $schemaPath -Value $Schema -NoNewline

        $failure = Get-TestImportError -Folder $folder -SchemaPath $schemaPath

        $failure.Code | Should-Be 'VENDOR_PROFILE_INVALID'
        $failure.Message | Should-BeLikeString '*damaged.schema*'
        $failure.Advice | Should-BeLikeString '*install MIRA again*'
    }
}

Describe 'Select-MiraVendorProfile' {
    BeforeAll {
        function Get-TestCandidate {
            param([string] $Name, [int] $Priority, [string[]] $Prefix = @())
            [pscustomobject]@{ Name = $Name; Priority = $Priority; SysObjectIdPrefixes = $Prefix }
        }
        $script:generic = Get-TestCandidate -Name 'generic' -Priority 0
    }

    It 'matches whole numbers of the prefix: <SysObjectId> gives <Expected>' -ForEach @(
        @{ SysObjectId = '1.3.6.1.4.1.8072.3.2.10'; Expected = 'example' }
        @{ SysObjectId = '1.3.6.1.4.1.8072'; Expected = 'example' }
        @{ SysObjectId = '1.3.6.1.4.1.80721.1'; Expected = 'generic' }
        @{ SysObjectId = '1.3.6.1.4.1.807'; Expected = 'generic' }
        @{ SysObjectId = '0.0'; Expected = 'generic' }
    ) {
        $candidates = @($generic, (Get-TestCandidate -Name 'example' -Priority 10 -Prefix '1.3.6.1.4.1.8072.'))

        Select-TestProfile -Profiles $candidates -SysObjectId $SysObjectId | Should-Be $Expected
    }

    It 'takes the highest priority before the longest prefix' {
        $candidates = @(
            $generic
            Get-TestCandidate -Name 'long' -Priority 10 -Prefix '1.3.6.1.4.1.9.1.5.'
            Get-TestCandidate -Name 'high' -Priority 20 -Prefix '1.3.6.1.4.1.9.'
        )

        Select-TestProfile -Profiles $candidates -SysObjectId '1.3.6.1.4.1.9.1.5' | Should-Be 'high'
    }

    It 'takes the longest matching prefix at the same priority' {
        $candidates = @(
            $generic
            Get-TestCandidate -Name 'a-vendor' -Priority 10 -Prefix '1.3.6.1.4.1.9.', '1.3.6.1.4.1.77777.1.2.3.4.5.'
            Get-TestCandidate -Name 'b-product' -Priority 10 -Prefix '1.3.6.1.4.1.9.1.'
        )

        Select-TestProfile -Profiles $candidates -SysObjectId '1.3.6.1.4.1.9.1.5' | Should-Be 'b-product'
    }

    It 'takes the first name in the order of loading when priority and prefix are the same' {
        $files = @{
            zeta  = Get-TestProfileContent -Change @{ name = 'zeta' }
            alpha = Get-TestProfileContent -Change @{ name = 'alpha' }
        }
        $profiles = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File $files)).Profiles

        Select-TestProfile -Profiles $profiles -SysObjectId '1.3.6.1.4.1.32473.1' | Should-Be 'alpha'
    }

    It 'returns nothing when no profile is loaded' {
        Select-TestProfile -Profiles @() -SysObjectId '1.3.6.1' | Should-BeNull
    }
}

Describe 'Resolve-MiraDeviceModel' {
    BeforeAll {
        function Resolve-TestModel {
            param([AllowNull()] [object] $ChassisModel, [AllowNull()] [object] $Description, [string] $Pattern = '^Example (?<value>[^,]*)')
            $content = Get-TestProfileContent -Change @{ fields = @{ Model = @{ sysDescrRegex = $Pattern } } }
            $example = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File @{ example = $content })).Profiles[1]
            InModuleScope $MiraModuleName -Parameters @{ Parameters = @{ ChassisModel = $ChassisModel; Description = $Description; VendorProfile = $example } } {
                param($Parameters)
                Resolve-MiraDeviceModel @Parameters
            }
        }
    }

    It 'prefers the chassis model of ENTITY-MIB' {
        Resolve-TestModel -ChassisModel 'EX-24' -Description 'Example X1, Version 1' | Should-Be 'EX-24'
    }

    It 'takes the group value of the regex, without spaces around it' {
        Resolve-TestModel -ChassisModel $null -Description 'Example  X1 , Version 1' | Should-Be 'X1'
    }

    It 'gives $null for <Case>' -ForEach @(
        @{ Case = 'a description that does not match'; Description = 'Other X1, Version 1' }
        @{ Case = 'a match with only spaces'; Description = 'Example  , Version 1' }
        @{ Case = 'no description'; Description = $null }
    ) {
        Resolve-TestModel -ChassisModel $null -Description $Description | Should-BeNull
    }

    It 'gives $null without a profile' {
        $model = InModuleScope $MiraModuleName { Resolve-MiraDeviceModel -ChassisModel $null -Description 'Example X1' -VendorProfile $null }

        $model | Should-BeNull
    }

    It 'stays fast on a long description from a hostile device' {
        # This pattern takes exponential time in the normal, backtracking mode of .NET. The mode is
        # checked first, so the test fails instead of running without end when it is lost.
        $content = Get-TestProfileContent -Change @{ fields = @{ Model = @{ sysDescrRegex = '^(?<value>(a+)+)b$' } } }
        $loaded = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File @{ example = $content })).Profiles[1]
        $loaded.ModelRegex.Options.HasFlag([System.Text.RegularExpressions.RegexOptions]::NonBacktracking) | Should-BeTrue

        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $model = Resolve-TestModel -ChassisModel $null -Description ('a' * 4096) -Pattern '^(?<value>(a+)+)b$'

        $model | Should-BeNull
        $watch.Elapsed.TotalSeconds | Should-BeLessThan 10
    }

    It 'warns once and stops using a badly written expression that is slow anyway' {
        # Nested counted repeats are slow without backtracking too: this one did not finish in 20 s.
        # A second match with the same object did not even stop at its time limit.
        $random = [System.Random]::new(1)
        $description = -join @(foreach ($index in 1..255) { 'ab'[$random.Next(2)] })
        $content = Get-TestProfileContent -Change @{ fields = @{ Model = @{ sysDescrRegex = '(?<value>([ab]{1,90}){1,90}c)' } } }
        $example = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File @{ example = $content })).Profiles[1]
        $example.ModelRegex.MatchTimeout.TotalSeconds | Should-Be 1

        $result = InModuleScope $MiraModuleName -Parameters @{ Example = $example; Description = $description } {
            param($Example, $Description)
            $model = Resolve-MiraDeviceModel -ChassisModel $null -Description $Description -VendorProfile $Example -WarningVariable warnings -WarningAction SilentlyContinue
            @{ Model = $model; Warnings = @($warnings | ForEach-Object -Process { $_.Message }) }
        }

        $result.Model | Should-BeNull
        $result.Warnings.Count | Should-Be 1
        $result.Warnings[0] | Should-BeLikeString "*'example'*"
        # Checked before the next device, so the test fails instead of running without end.
        $example.ModelRegex | Should-BeNull

        $next = InModuleScope $MiraModuleName -Parameters @{ Example = $example; Description = $description } {
            param($Example, $Description)
            $models = @(foreach ($chassisModel in $null, 'EX-24') {
                    Resolve-MiraDeviceModel -ChassisModel $chassisModel -Description $Description -VendorProfile $Example -WarningVariable +warnings -WarningAction SilentlyContinue
                })
            @{ Models = $models; WarningCount = @($warnings).Count }
        }

        Assert-MiraTestSequence -Actual $next.Models -Expected @($null, 'EX-24')
        $next.WarningCount | Should-Be 0
    }

    It 'uses a new expression object for each device' {
        $content = Get-TestProfileContent -Change @{ fields = @{ Model = @{ sysDescrRegex = '^Example (?<value>[^,]*)' } } }
        $example = (Import-TestProfile -Folder (Initialize-TestVendorFolder -File @{ example = $content })).Profiles[1]
        # A Regex object that fails when it is used itself: only a copy of it can match.
        $example.ModelRegex = $example.ModelRegex | Add-Member -MemberType ScriptMethod -Name 'Match' -Value { throw 'reused' } -Force -PassThru

        $models = @(InModuleScope $MiraModuleName -Parameters @{ Example = $example } {
                param($Example)
                foreach ($description in 'Example X1, 1', 'Example X2, 1') {
                    Resolve-MiraDeviceModel -ChassisModel $null -Description $description -VendorProfile $Example
                }
            })

        Assert-MiraTestSequence -Actual $models -Expected @('X1', 'X2')
    }
}

Describe 'A new vendor profile file' {
    It 'changes the model of a fixture device without code changes' {
        # A copy of the module folder without its code: only the data that Initialize-MiraModule reads.
        $source = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName"
        $base = Join-Path -Path $TestDrive -ChildPath 'module'
        $null = New-Item -ItemType Directory -Path $base
        foreach ($folder in @('Data', 'en-US')) {
            Copy-Item -LiteralPath (Join-Path -Path $source -ChildPath $folder) -Destination $base -Recurse
        }
        # The switch of the fixture without its ENTITY-MIB: sysDescr is the only source of a model.
        $fixture = Get-MiraTestSnmpFixture -Name 'switch'
        $varbinds = @(foreach ($varbind in $fixture) { if (-not $varbind.Oid.StartsWith('1.3.6.1.2.1.47.')) { $varbind } })
        $readDevice = {
            InModuleScope $MiraModuleName -Parameters @{ Base = $base; Varbinds = $varbinds } {
                param($Base, $Varbinds)
                Initialize-MiraModule -ModuleBase $Base
                $system = ConvertFrom-MiraSnmpSystem -Varbind $Varbinds -Oid (Select-MiraVendorProfile -SysObjectId $null).Oids
                $vendorProfile = Select-MiraVendorProfile -SysObjectId $system.SysObjectId
                $chassis = ConvertFrom-MiraSnmpChassis -Varbind $Varbinds -Oid $vendorProfile.Oids
                [pscustomobject]@{
                    Name    = $system.Name
                    Profile = $vendorProfile.Name
                    Model   = Resolve-MiraDeviceModel -ChassisModel $chassis.Model -Description $system.Description -VendorProfile $vendorProfile
                }
            }
        }
        try {
            $before = & $readDevice
            $content = Get-TestProfileContent -Change @{ fields = @{ Model = @{ sysDescrRegex = '^(?<value>Example Switch) Software' } } }
            Set-Content -LiteralPath (Join-Path -Path $base -ChildPath 'Data/vendors/example.json') -Value ($content | ConvertTo-Json -Depth 6)
            $after = & $readDevice
        } finally {
            InModuleScope $MiraModuleName { Initialize-MiraModule }
        }

        $before.Name | Should-Be 'core1'
        $before.Profile | Should-Be 'generic'
        $before.Model | Should-BeNull
        $after.Profile | Should-Be 'example'
        $after.Model | Should-Be 'Example Switch'
    }
}
