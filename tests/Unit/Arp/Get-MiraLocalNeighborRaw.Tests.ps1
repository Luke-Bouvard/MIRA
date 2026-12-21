# Get-MiraLocalNeighborRaw is the mock boundary of the local ARP provider (plan section 7.3). These
# tests run it for real on their own platform: it reads the neighbor table of this machine and
# sends nothing over the network. Every other test mocks it.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraLocalNeighborRaw' {
    It 'reads the table with ip -4 -j neigh show on Linux, as JSON that the parser reads' -Skip:(-not $IsLinux) {
        $raw = InModuleScope $MiraModuleName { Get-MiraLocalNeighborRaw }

        $raw.Platform | Should-Be 'Linux'
        [System.IO.Path]::GetFileName($raw.Command) | Should-Be 'ip'
        $raw.ExitCode | Should-Be 0
        Should-HaveType -Actual $raw.Output -Expected ([string])
        # Throws when the text is not JSON.
        $null = InModuleScope $MiraModuleName -Parameters @{ Output = $raw.Output } { param($Output) ConvertFrom-MiraLocalNeighbor -Platform 'Linux' -InputObject $Output }
    }

    It 'reads the table with Get-NetNeighbor on Windows, as objects that the parser reads' -Skip:(-not $IsWindows) {
        $raw = InModuleScope $MiraModuleName { Get-MiraLocalNeighborRaw }

        $raw.Platform | Should-Be 'Windows'
        $raw.Command | Should-Be 'Get-NetNeighbor'
        $raw.ExitCode | Should-Be 0
        # The properties the parser reads. ifIndex and PolicyStore are columns of the table only.
        foreach ($neighbor in @($raw.Output)) {
            [string[]] $names = @($neighbor.PSObject.Properties.Name)
            [string[]] $missing = @(@('IPAddress', 'LinkLayerAddress', 'State') | Where-Object -FilterScript { $_ -notin $names })
            Should-BeCollection -Actual $missing -Expected @()
        }
        # Throws when the parser cannot read the objects.
        $null = InModuleScope $MiraModuleName -Parameters @{ Output = $raw.Output } { param($Output) ConvertFrom-MiraLocalNeighbor -Platform 'Windows' -InputObject $Output }
    }

    It 'reads the table with arp -an on macOS' -Skip:(-not $IsMacOS) {
        $raw = InModuleScope $MiraModuleName { Get-MiraLocalNeighborRaw }

        $raw.Platform | Should-Be 'MacOS'
        [System.IO.Path]::GetFileName($raw.Command) | Should-Be 'arp'
        $raw.ExitCode | Should-Be 0
    }

    It 'runs the program, never a function with the same name' -Skip:($IsWindows) {
        $raw = InModuleScope $MiraModuleName {
            function ip { throw 'the function ran' }
            function arp { throw 'the function ran' }
            Get-MiraLocalNeighborRaw
        }

        [System.IO.Path]::IsPathRooted($raw.Command) | Should-BeTrue
    }

    It 'runs Get-NetNeighbor of NetTCPIP, never an alias or a function with the same name' -Skip:(-not $IsWindows) {
        $raw = InModuleScope $MiraModuleName {
            function Get-ForgedNeighbor { throw 'the alias ran' }
            Set-Alias -Name 'Get-NetNeighbor' -Value 'Get-ForgedNeighbor' -Scope Script
            try {
                Get-MiraLocalNeighborRaw
            } finally {
                Remove-Alias -Name 'Get-NetNeighbor' -Scope Script
            }
        }

        $raw.Platform | Should-Be 'Windows'
    }

    It 'runs ip from a system folder, not a program with the same name earlier in PATH' -Skip:(-not $IsLinux) {
        # The planted program is never run: it only has to exist and be executable.
        $folder = Join-Path -Path $TestDrive -ChildPath 'planted'
        $null = New-Item -ItemType Directory -Path $folder
        $planted = Join-Path -Path $folder -ChildPath 'ip'
        Set-Content -LiteralPath $planted -Value "#!/bin/sh`nexit 3"
        [System.IO.File]::SetUnixFileMode($planted, [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
        $previousPath = $env:PATH
        $env:PATH = $folder + [System.IO.Path]::PathSeparator + $env:PATH
        try {
            $raw = InModuleScope $MiraModuleName { Get-MiraLocalNeighborRaw }
        } finally {
            $env:PATH = $previousPath
        }

        $raw.Command -in @('/usr/sbin/ip', '/sbin/ip', '/usr/bin/ip', '/bin/ip') | Should-BeTrue
        $raw.ExitCode | Should-Be 0
    }
}
