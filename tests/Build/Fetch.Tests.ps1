BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:buildScript = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'build/build.ps1'
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.ZipFile, System.Formats.Tar

    function Write-TestArchive {
        # Writes a .nupkg (zip) or .tgz (gzip tar) whose entries hold the given texts.
        param([string] $Path, [hashtable] $Entries)
        if ($Path.EndsWith('.tgz')) {
            $file = [System.IO.File]::Create($Path)
            $gzip = [System.IO.Compression.GZipStream]::new($file, [System.IO.Compression.CompressionLevel]::Optimal)
            $writer = [System.Formats.Tar.TarWriter]::new($gzip, [System.Formats.Tar.TarEntryFormat]::Pax, $false)
            try {
                foreach ($name in $Entries.Keys) {
                    $entry = [System.Formats.Tar.PaxTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, $name)
                    $entry.DataStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($Entries[$name]))
                    $writer.WriteEntry($entry)
                }
            } finally {
                $writer.Dispose()
                $gzip.Dispose()
                $file.Dispose()
            }
        } else {
            $zip = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($name in $Entries.Keys) {
                    $stream = $zip.CreateEntry($name).Open()
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Entries[$name])
                    $stream.Write($bytes, 0, $bytes.Length)
                    $stream.Dispose()
                }
            } finally {
                $zip.Dispose()
            }
        }
    }

    function Write-TestDependencyFile {
        # Writes a dependencies.psd1 with one shipped component, shaped like build/dependencies.psd1.
        param([string] $Path, [string] $Url, [string] $Sha256, [string] $Extract, [string] $TargetPath, [string[]] $LicenseFiles)
        $quote = { param($Text) "'" + $Text.Replace("'", "''") + "'" }
        $licenses = (@($LicenseFiles) | ForEach-Object { & $quote $_ }) -join ', '
        $lines = @(
            '@{'
            '    Fake       = @{'
            "        Package      = 'fake-pkg'"
            "        Version      = '1.2.3'"
            "        Url          = $(& $quote $Url)"
            "        Sha256       = $(& $quote $Sha256)"
            "        Extract      = $(& $quote $Extract)"
            "        LicenseFiles = @($licenses)"
            "        License      = 'MIT'"
            "        TargetPath   = $(& $quote $TargetPath)"
            '    }'
            '    DevModules = @{'
            "        Pester           = '6.2.0'"
            "        PSScriptAnalyzer = '1.25.0'"
            '    }'
            '}'
        )
        Set-Content -LiteralPath $Path -Value $lines -Encoding utf8NoBOM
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

Describe 'build.ps1 -Task Fetch' {
    Context 'with a cached <Kind> package' -ForEach @(
        @{ Kind = 'NuGet'; Extension = 'nupkg'; Extract = 'lib/net8.0/Fake.dll'; LicenseEntry = 'LICENSE.txt' }
        @{ Kind = 'npm'; Extension = 'tgz'; Extract = 'package/standalone/umd/fake.min.js'; LicenseEntry = 'package/LICENSE-MIT' }
    ) {
        BeforeEach {
            $script:caseRoot = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
            $script:cachePath = Join-Path -Path $script:caseRoot -ChildPath 'cache'
            $script:targetDir = Join-Path -Path $script:caseRoot -ChildPath 'target'
            $null = New-Item -ItemType Directory -Path $script:cachePath, $script:targetDir
            $script:targetPath = Join-Path -Path $script:targetDir -ChildPath ([System.IO.Path]::GetFileName($Extract))
            $script:licenseTarget = Join-Path -Path $script:targetDir -ChildPath ('fake-pkg.' + [System.IO.Path]::GetFileName($LicenseEntry))
            $script:archive = Join-Path -Path $script:cachePath -ChildPath "fake-pkg-1.2.3.$Extension"
            Write-TestArchive -Path $script:archive -Entries @{
                $Extract = 'payload'
                $LicenseEntry = 'license text'
                'package/note' = 'not extracted'
            }
            $script:actualHash = (Get-FileHash -LiteralPath $script:archive -Algorithm SHA256).Hash.ToLowerInvariant()
            $script:depsPath = Join-Path -Path $script:caseRoot -ChildPath 'dependencies.psd1'
            $script:url = "https://example.invalid/fake-pkg-{0}.$Extension"
        }

        It 'extracts the file and its license text when the hash matches' {
            Write-TestDependencyFile -Path $depsPath -Url $url -Sha256 $actualHash -Extract $Extract -TargetPath $targetPath -LicenseFiles $LicenseEntry

            & $buildScript -Task Fetch -DependencyFile $depsPath -CachePath $cachePath -Offline -InformationAction Ignore

            Get-Content -LiteralPath $targetPath -Raw | Should-Be 'payload'
            Get-Content -LiteralPath $licenseTarget -Raw | Should-Be 'license text'
        }

        It 'accepts the hash in upper case' {
            Write-TestDependencyFile -Path $depsPath -Url $url -Sha256 $actualHash.ToUpperInvariant() -Extract $Extract -TargetPath $targetPath -LicenseFiles $LicenseEntry

            & $buildScript -Task Fetch -DependencyFile $depsPath -CachePath $cachePath -Offline -InformationAction Ignore

            Test-Path -LiteralPath $targetPath -PathType Leaf | Should-BeTrue
        }

        It 'fails with a message naming the package and both hashes when the hash is wrong' {
            $wrongHash = 'ab' * 32
            Write-TestDependencyFile -Path $depsPath -Url $url -Sha256 $wrongHash -Extract $Extract -TargetPath $targetPath -LicenseFiles $LicenseEntry

            $message = Get-ErrorMessage { & $buildScript -Task Fetch -DependencyFile $depsPath -CachePath $cachePath -Offline -InformationAction Ignore }

            $message | Should-BeLikeString '*SHA-256 mismatch*fake-pkg 1.2.3*'
            $message | Should-BeLikeString "*$wrongHash*"
            $message | Should-BeLikeString "*$actualHash*"
            Test-Path -LiteralPath $targetPath | Should-BeFalse
        }

        It 'deletes a download whose hash is wrong and extracts nothing' {
            # The archive is served by the mocked download instead of sitting in the cache.
            $served = Join-Path -Path $caseRoot -ChildPath "served.$Extension"
            Move-Item -LiteralPath $archive -Destination $served
            Mock Invoke-WebRequest { Copy-Item -LiteralPath $served -Destination $OutFile }
            $wrongHash = 'ef' * 32
            Write-TestDependencyFile -Path $depsPath -Url $url -Sha256 $wrongHash -Extract $Extract -TargetPath $targetPath -LicenseFiles $LicenseEntry

            $message = Get-ErrorMessage { & $buildScript -Task Fetch -DependencyFile $depsPath -CachePath $cachePath -InformationAction Ignore }

            $message | Should-BeLikeString '*SHA-256 mismatch*fake-pkg 1.2.3*download was deleted*'
            $message | Should-BeLikeString "*$wrongHash*"
            $message | Should-BeLikeString "*$actualHash*"
            Should -Invoke Invoke-WebRequest -Times 1 -Exactly
            Should-BeEquivalent -Expected @() -Actual @(Get-ChildItem -LiteralPath $cachePath -Force)
            Test-Path -LiteralPath $targetPath | Should-BeFalse
        }

        It 'fails and names the entry when the archive lacks the file to extract' {
            Write-TestDependencyFile -Path $depsPath -Url $url -Sha256 $actualHash -Extract 'lib/net9.0/Missing.dll' -TargetPath $targetPath -LicenseFiles $LicenseEntry

            $message = Get-ErrorMessage { & $buildScript -Task Fetch -DependencyFile $depsPath -CachePath $cachePath -Offline -InformationAction Ignore }

            $message | Should-BeLikeString '*lib/net9.0/Missing.dll*'
        }
    }

    It 'fails offline when the package is not in the cache' {
        $caseRoot = Join-Path -Path $TestDrive -ChildPath 'offline-miss'
        $null = New-Item -ItemType Directory -Path $caseRoot
        $depsPath = Join-Path -Path $caseRoot -ChildPath 'dependencies.psd1'
        Write-TestDependencyFile -Path $depsPath -Url 'https://example.invalid/fake-pkg-{0}.nupkg' -Sha256 ('cd' * 32) -Extract 'lib/Fake.dll' -TargetPath (Join-Path -Path $caseRoot -ChildPath 'Fake.dll') -LicenseFiles @()

        $message = Get-ErrorMessage { & $buildScript -Task Fetch -DependencyFile $depsPath -CachePath (Join-Path -Path $caseRoot -ChildPath 'cache') -Offline -InformationAction Ignore }

        $message | Should-BeLikeString '*fake-pkg-1.2.3.nupkg*not in the cache*'
    }

    It 'rejects a dependency entry whose hash is not 64 hexadecimal characters' -ForEach @(
        @{ Sha256 = '<sha256 of the .nupkg>' }
        @{ Sha256 = 'abc123' }
    ) {
        $caseRoot = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('n'))
        $null = New-Item -ItemType Directory -Path $caseRoot
        $depsPath = Join-Path -Path $caseRoot -ChildPath 'dependencies.psd1'
        Write-TestDependencyFile -Path $depsPath -Url 'https://example.invalid/fake-pkg-{0}.nupkg' -Sha256 $Sha256 -Extract 'lib/Fake.dll' -TargetPath (Join-Path -Path $caseRoot -ChildPath 'Fake.dll') -LicenseFiles @()

        $message = Get-ErrorMessage { & $buildScript -Task Fetch -DependencyFile $depsPath -CachePath (Join-Path -Path $caseRoot -ChildPath 'cache') -Offline -InformationAction Ignore }

        $message | Should-BeLikeString '*Fake*Sha256*64 hexadecimal*'
    }
}
