BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'build.ps1 -Task Fetch' {
    Context 'with a <Kind> package' -ForEach @(
        @{ Kind = 'NuGet'; Extension = 'nupkg'; Extract = 'lib/net8.0/Fake.dll'; LicenseEntry = 'LICENSE.txt' }
        @{ Kind = 'npm'; Extension = 'tgz'; Extract = 'package/standalone/umd/fake.min.js'; LicenseEntry = 'package/LICENSE-MIT' }
    ) {
        BeforeEach {
            # A copy of build.ps1 in a fake repository, so TargetPath stays inside that repository.
            $script:repo = Initialize-MiraTestRepository -Parent $TestDrive
            $script:buildScript = Join-Path -Path $repo -ChildPath 'build/build.ps1'
            $script:cachePath = Join-Path -Path $repo -ChildPath '.cache'
            $null = New-Item -ItemType Directory -Path $cachePath
            $script:targetRelative = 'src/Mira/lib/' + [System.IO.Path]::GetFileName($Extract)
            $script:targetPath = Join-Path -Path $repo -ChildPath $targetRelative
            $script:licenseTarget = Join-Path -Path $repo -ChildPath ('src/Mira/lib/fake-pkg.' + [System.IO.Path]::GetFileName($LicenseEntry))
            $script:archive = Join-Path -Path $cachePath -ChildPath "fake-pkg-1.2.3.$Extension"
            Write-MiraTestArchive -Path $archive -Entries @{
                $Extract       = 'payload'
                $LicenseEntry  = 'license text'
                'package/note' = 'not extracted'
            }
            $script:actualHash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
            $script:depsPath = Join-Path -Path $repo -ChildPath 'build/dependencies.psd1'
            $script:url = "https://example.invalid/fake-pkg-{0}.$Extension"
            # Moves the archive out of the cache; the mocked download serves it from there.
            $script:served = Join-Path -Path $repo -ChildPath "served.$Extension"
        }

        It 'extracts the file and its license text when the hash matches' {
            Write-MiraTestDependencyFile -Path $depsPath -Url $url -Sha256 $actualHash -Extract $Extract -TargetPath $targetRelative -LicenseFiles $LicenseEntry

            & $buildScript -Task Fetch -CachePath $cachePath -Offline -InformationAction Ignore

            Get-Content -LiteralPath $targetPath -Raw | Should-Be 'payload'
            Get-Content -LiteralPath $licenseTarget -Raw | Should-Be 'license text'
        }

        It 'accepts the hash in upper case' {
            Write-MiraTestDependencyFile -Path $depsPath -Url $url -Sha256 $actualHash.ToUpperInvariant() -Extract $Extract -TargetPath $targetRelative -LicenseFiles $LicenseEntry

            & $buildScript -Task Fetch -CachePath $cachePath -Offline -InformationAction Ignore

            Test-Path -LiteralPath $targetPath -PathType Leaf | Should-BeTrue
        }

        It 'fails with a message naming the package and both hashes when the hash is wrong' {
            $wrongHash = 'ab' * 32
            Write-MiraTestDependencyFile -Path $depsPath -Url $url -Sha256 $wrongHash -Extract $Extract -TargetPath $targetRelative -LicenseFiles $LicenseEntry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -Offline -InformationAction Ignore }

            $message | Should-BeLikeString '*SHA-256 mismatch*fake-pkg 1.2.3*'
            $message | Should-BeLikeString "*$wrongHash*"
            $message | Should-BeLikeString "*$actualHash*"
            Test-Path -LiteralPath $targetPath | Should-BeFalse
        }

        It 'downloads, caches and extracts the package when the hash matches' {
            Move-Item -LiteralPath $archive -Destination $served
            Mock Invoke-WebRequest { Copy-Item -LiteralPath $served -Destination $OutFile }
            Write-MiraTestDependencyFile -Path $depsPath -Url $url -Sha256 $actualHash -Extract $Extract -TargetPath $targetRelative -LicenseFiles $LicenseEntry

            & $buildScript -Task Fetch -CachePath $cachePath -InformationAction Ignore

            Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Uri -eq "https://example.invalid/fake-pkg-1.2.3.$Extension" }
            Should-BeEquivalent -Expected @("fake-pkg-1.2.3.$Extension") -Actual @(Get-ChildItem -LiteralPath $cachePath -Force | ForEach-Object { $_.Name })
            (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() | Should-Be $actualHash
            Get-Content -LiteralPath $targetPath -Raw | Should-Be 'payload'
            Get-Content -LiteralPath $licenseTarget -Raw | Should-Be 'license text'
        }

        It 'deletes a download whose hash is wrong and extracts nothing' {
            Move-Item -LiteralPath $archive -Destination $served
            Mock Invoke-WebRequest { Copy-Item -LiteralPath $served -Destination $OutFile }
            $wrongHash = 'ef' * 32
            Write-MiraTestDependencyFile -Path $depsPath -Url $url -Sha256 $wrongHash -Extract $Extract -TargetPath $targetRelative -LicenseFiles $LicenseEntry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*SHA-256 mismatch*fake-pkg 1.2.3*download was deleted*'
            $message | Should-BeLikeString "*$wrongHash*"
            $message | Should-BeLikeString "*$actualHash*"
            Should -Invoke Invoke-WebRequest -Times 1 -Exactly
            Should-BeEquivalent -Expected @() -Actual @(Get-ChildItem -LiteralPath $cachePath -Force)
            Test-Path -LiteralPath $targetPath | Should-BeFalse
        }

        It 'fails and names the entry when the archive lacks the file to extract' {
            Write-MiraTestDependencyFile -Path $depsPath -Url $url -Sha256 $actualHash -Extract 'lib/net9.0/Missing.dll' -TargetPath $targetRelative -LicenseFiles $LicenseEntry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -Offline -InformationAction Ignore }

            $message | Should-BeLikeString '*lib/net9.0/Missing.dll*'
        }
    }

    Context 'with a dependency entry that is not valid' {
        BeforeEach {
            $script:repo = Initialize-MiraTestRepository -Parent $TestDrive
            $script:buildScript = Join-Path -Path $repo -ChildPath 'build/build.ps1'
            $script:cachePath = Join-Path -Path $repo -ChildPath '.cache'
            $script:depsPath = Join-Path -Path $repo -ChildPath 'build/dependencies.psd1'
            $script:validEntry = @{
                Path       = $depsPath
                Url        = 'https://example.invalid/fake-pkg-{0}.nupkg'
                Sha256     = 'cd' * 32
                Extract    = 'lib/Fake.dll'
                TargetPath = 'src/Mira/lib/Fake.dll'
            }
            Mock Invoke-WebRequest { throw 'No download expected in this test.' }
        }

        It 'fails offline when the package is not in the cache' {
            Write-MiraTestDependencyFile @validEntry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -Offline -InformationAction Ignore }

            $message | Should-BeLikeString '*fake-pkg-1.2.3.nupkg*not in the cache*'
        }

        It 'rejects a hash that is not 64 hexadecimal characters: <Sha256>' -ForEach @(
            @{ Sha256 = '<sha256 of the .nupkg>' }
            @{ Sha256 = 'abc123' }
        ) {
            $entry = $validEntry.Clone()
            $entry.Sha256 = $Sha256
            Write-MiraTestDependencyFile @entry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*Fake*Sha256*64 hexadecimal*'
            Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        }

        It 'rejects a Url that is not https and downloads nothing' {
            $entry = $validEntry.Clone()
            $entry.Url = 'http://example.invalid/fake-pkg-{0}.nupkg'
            Write-MiraTestDependencyFile @entry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*Fake*http://example.invalid/fake-pkg-1.2.3.nupkg*Only https:// downloads are allowed*'
            Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        }

        It 'rejects a Url without a file name' {
            $entry = $validEntry.Clone()
            $entry.Url = 'https://example.invalid/fake-pkg/{0}/'
            Write-MiraTestDependencyFile @entry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*Fake*Url*file name*'
            Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        }

        It 'rejects a TargetPath outside src/Mira/: <TargetPath>' -ForEach @(
            @{ TargetPath = '../outside.dll' }
            @{ TargetPath = 'build/inside-repo-but-not-module.dll' }
            @{ TargetPath = '/tmp/absolute.dll' }
        ) {
            $entry = $validEntry.Clone()
            $entry.TargetPath = $TargetPath
            Write-MiraTestDependencyFile @entry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*Fake*TargetPath*src/Mira/*'
            Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        }

        It 'rejects a Package name with path characters' {
            $entry = $validEntry.Clone()
            $entry.Package = 'a/../../b'
            Write-MiraTestDependencyFile @entry

            $message = Get-MiraTestErrorMessage { & $buildScript -Task Fetch -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*Fake*Package*a/../../b*'
            Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        }
    }
}
