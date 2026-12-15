BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task Build' {
    It 'fails and names both sides when FunctionsToExport does not match the files in Public/' {
        $root = Initialize-MiraTestRepository -Parent $TestDrive -Export @('Get-MiraX') -PublicFile @('Get-MiraY')

        $message = Get-MiraTestErrorMessage { & "$root/build/build.ps1" -Task Build -InformationAction Ignore }

        $message | Should-BeLikeString '*FunctionsToExport*Only in the manifest: `[Get-MiraX`]*Only in Public/: `[Get-MiraY`]*'
        Test-Path -LiteralPath "$root/out" | Should-BeFalse
    }

    Context 'with a fetched component' {
        BeforeEach {
            $script:root = Initialize-MiraTestRepository -Parent $TestDrive
            $script:buildScript = "$root/build/build.ps1"
            $script:cachePath = "$root/.cache"
            $null = New-Item -ItemType Directory -Path $cachePath
            $script:archive = "$cachePath/fake-pkg-1.2.3.nupkg"
            Write-MiraTestArchive -Path $archive -Entries @{ 'lib/net8.0/Fake.dll' = 'payload'; 'LICENSE.txt' = 'license text' }
            Write-MiraTestDependencyFile -Path "$root/build/dependencies.psd1" -Url 'https://example.invalid/fake-pkg-{0}.nupkg' `
                -Sha256 (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -Extract 'lib/net8.0/Fake.dll' `
                -TargetPath 'src/Mira/lib/Fake.dll' -LicenseFiles 'LICENSE.txt'
            & $buildScript -Task Fetch -CachePath $cachePath -Offline -InformationAction Ignore
        }

        It 'builds and ships the fetched files when they match the hash-checked archive' {
            & $buildScript -Task Build -CachePath $cachePath -InformationAction Ignore

            Get-Content -LiteralPath "$root/out/Mira/lib/Fake.dll" -Raw | Should-Be 'payload'
            Get-Content -LiteralPath "$root/out/Mira/lib/fake-pkg.LICENSE.txt" -Raw | Should-Be 'license text'
        }

        It 'merges the scripts into one root module that ends with Initialize-MiraModule' {
            $null = New-Item -ItemType Directory -Path "$root/src/Mira/Private/Core"
            Set-Content -LiteralPath "$root/src/Mira/Private/Core/Initialize-MiraModule.ps1" -Value 'function Initialize-MiraModule { }' -Encoding utf8NoBOM

            & $buildScript -Task Build -CachePath $cachePath -InformationAction Ignore
            $lines = @(Get-Content -LiteralPath "$root/out/Mira/Mira.psm1" | Where-Object { $_.Trim() })

            $lines[0] | Should-Be 'Set-StrictMode -Version 3.0'
            ($lines -ccontains '# Source: Private/Core/Initialize-MiraModule.ps1') | Should-BeTrue
            $lines[-1] | Should-Be 'Initialize-MiraModule'
        }

        It 'fails before writing out/ when a fetched file was removed' {
            Remove-Item -LiteralPath "$root/src/Mira/lib/Fake.dll"

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Build -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*fake-pkg*src/Mira/lib/Fake.dll*missing*Run ./build/build.ps1 -Task Fetch first*'
            Test-Path -LiteralPath "$root/out" | Should-BeFalse
        }

        It 'fails before writing out/ when a fetched <File> differs from the archive' -ForEach @(
            @{ File = 'Fake.dll' }
            @{ File = 'fake-pkg.LICENSE.txt' }
        ) {
            Set-Content -LiteralPath "$root/src/Mira/lib/$File" -Value 'tampered' -NoNewline

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Build -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString "*src/Mira/lib/$File*does not match*fake-pkg-1.2.3.nupkg*Run ./build/build.ps1 -Task Fetch*"
            Test-Path -LiteralPath "$root/out" | Should-BeFalse
        }

        It 'fails before writing out/ when the folder of a fetched file holds a file the dependency file does not name' {
            Set-Content -LiteralPath "$root/src/Mira/lib/Extra.dll" -Value 'unexpected'

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Build -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*src/Mira/lib/Extra.dll*not named in dependencies.psd1*'
            Test-Path -LiteralPath "$root/out" | Should-BeFalse
        }

        It 'fails before writing out/ when the cached archive is gone' {
            Remove-Item -LiteralPath $archive

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Build -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*fake-pkg-1.2.3.nupkg*not in the cache*Run ./build/build.ps1 -Task Fetch*'
            Test-Path -LiteralPath "$root/out" | Should-BeFalse
        }

        It 'fails before writing out/ when the cached archive no longer matches its hash' {
            Write-MiraTestArchive -Path "$cachePath/other.nupkg" -Entries @{ 'lib/net8.0/Fake.dll' = 'other payload' }
            Move-Item -LiteralPath "$cachePath/other.nupkg" -Destination $archive -Force

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Build -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*SHA-256 mismatch*fake-pkg 1.2.3*'
            Test-Path -LiteralPath "$root/out" | Should-BeFalse
        }
    }
}
