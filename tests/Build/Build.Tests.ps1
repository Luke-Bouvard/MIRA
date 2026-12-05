BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:realBuildScript = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'build/build.ps1'

    function Initialize-TestRepository {
        # Creates a minimal repository under TestDrive: build.ps1 finds the root from its own folder.
        param([string[]] $Export, [string[]] $PublicFile, [string] $Component)
        $root = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path "$root/build", "$root/src/Mira/Public"
        Copy-Item -LiteralPath $script:realBuildScript -Destination "$root/build/build.ps1"
        $exportList = (@($Export) | ForEach-Object { "'$_'" }) -join ', '
        Set-Content -LiteralPath "$root/src/Mira/Mira.psd1" -Encoding utf8NoBOM -Value @(
            '@{'
            "    RootModule = 'Mira.psm1'"
            "    ModuleVersion = '0.1.0'"
            "    FunctionsToExport = @($exportList)"
            '}'
        )
        foreach ($name in @($PublicFile)) {
            Set-Content -LiteralPath "$root/src/Mira/Public/$name.ps1" -Value "function $name { }" -Encoding utf8NoBOM
        }
        Set-Content -LiteralPath "$root/build/dependencies.psd1" -Encoding utf8NoBOM -Value @(
            '@{'
            $Component
            "    DevModules = @{ Pester = '6.2.0'; PSScriptAnalyzer = '1.25.0' }"
            '}'
        )
        $root
    }

    function Get-ErrorMessage {
        # Runs the script block and returns the message of the error it throws, or $null.
        param([scriptblock] $ScriptBlock)
        try {
            & $ScriptBlock
        } catch {
            return $_.Exception.Message
        }
        $null
    }
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task Build' {
    It 'fails and names both sides when FunctionsToExport does not match the files in Public/' {
        $root = Initialize-TestRepository -Export @('Get-MiraX') -PublicFile @('Get-MiraY')

        $message = Get-ErrorMessage { & "$root/build/build.ps1" -Task Build -InformationAction Ignore }

        $message | Should-BeLikeString '*FunctionsToExport*Only in the manifest: `[Get-MiraX`]*Only in Public/: `[Get-MiraY`]*'
        Test-Path -LiteralPath "$root/out" | Should-BeFalse
    }

    It 'fails before writing out/ when a fetched file is missing' {
        $component = @(
            '    Fake = @{'
            "        Package = 'fake-pkg'; Version = '1.2.3'; Url = 'https://example.invalid/fake-{0}.nupkg'"
            "        Sha256 = '$('ab' * 32)'; Extract = 'lib/Fake.dll'; License = 'MIT'"
            "        TargetPath = 'src/Mira/lib/Fake.dll'"
            '    }'
        ) -join "`n"
        $root = Initialize-TestRepository -Export @() -PublicFile @() -Component $component

        $message = Get-ErrorMessage { & "$root/build/build.ps1" -Task Build -InformationAction Ignore }

        $message | Should-BeLikeString '*fake-pkg*src/Mira/lib/Fake.dll*missing*Run ./build/build.ps1 -Task Fetch first*'
        Test-Path -LiteralPath "$root/out" | Should-BeFalse
    }
}
