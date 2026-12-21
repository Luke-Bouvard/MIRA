# Get-MiraLocalNeighborRaw is the mock boundary of the local ARP provider (plan section 7.3). These
# tests run it for real on their own platform: it reads the neighbor table of this machine and
# sends nothing over the network. Every other test mocks it.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../../Helpers/TestHelpers.psm1" -Force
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

    It 'reads the table with Get-NetNeighbor on Windows, as objects with text properties' -Skip:(-not $IsWindows) {
        $raw = InModuleScope $MiraModuleName { Get-MiraLocalNeighborRaw }

        $raw.Platform | Should-Be 'Windows'
        $raw.Command | Should-Be 'Get-NetNeighbor'
        $raw.ExitCode | Should-Be 0
        foreach ($neighbor in @($raw.Output)) {
            Should-BeCollection -Actual @($neighbor.PSObject.Properties.Name) -Expected @('IPAddress', 'LinkLayerAddress', 'State')
            Should-HaveType -Actual $neighbor.State -Expected ([string])
        }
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
}
