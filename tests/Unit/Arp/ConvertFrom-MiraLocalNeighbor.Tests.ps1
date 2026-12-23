# Parser tests of the local ARP provider (P2.3) with the fixtures of tests/Fixtures/arp, one per
# platform. Each fixture holds the same hosts (see its README), so every platform gives the same
# entries. No test reads the neighbor table of this machine (plan section 7.3).

BeforeDiscovery {
    $script:platformCases = @(
        @{ Platform = 'Windows'; File = 'windows-get-netneighbor.json' }
        @{ Platform = 'Linux'; File = 'linux-ip-neigh.json' }
        @{ Platform = 'MacOS'; File = 'macos-arp-an.txt' }
    )
}

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:fixtureFolder = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'tests/Fixtures/arp'

    # Reads a fixture in the form Get-MiraLocalNeighborRaw returns as Output: objects on Windows,
    # text elsewhere.
    function Get-TestNeighborFixture {
        param([string] $Platform, [string] $File)
        [string] $text = Get-Content -LiteralPath (Join-Path -Path $script:fixtureFolder -ChildPath $File) -Raw
        if ($Platform -eq 'Windows') {
            return , @(ConvertFrom-Json -InputObject $text)
        }
        $text
    }

    # Parses with the given platform and returns the entries as "address|mac|link-layer text", so
    # a whole result compares in one assertion.
    function Invoke-TestNeighborParser {
        param([string] $Platform, [object] $InputObject)
        [hashtable] $parameters = @{ Platform = $Platform; InputObject = $InputObject }
        [object[]] $entries = @(InModuleScope $MiraModuleName -Parameters $parameters {
                param([string] $Platform, [object] $InputObject)
                ConvertFrom-MiraLocalNeighbor -Platform $Platform -InputObject $InputObject
            })
        , [string[]]@(foreach ($entry in $entries) { '{0}|{1}|{2}' -f $entry.IpAddress, $entry.MacAddress, $entry.LinkLayerAddress })
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertFrom-MiraLocalNeighbor with the <Platform> fixture' -ForEach $script:platformCases {
    BeforeAll {
        $script:fixture = Get-TestNeighborFixture -Platform $Platform -File $File
        $script:entries = @(InModuleScope $MiraModuleName -Parameters @{ Platform = $Platform; InputObject = $script:fixture } {
                param([string] $Platform, [object] $InputObject)
                ConvertFrom-MiraLocalNeighbor -Platform $Platform -InputObject $InputObject
            })
    }

    It 'keeps the usable IPv4 entries, in the order of the table, with normalized MAC addresses' {
        [string[]] $actual = @(foreach ($entry in $script:entries) { '{0}|{1}' -f $entry.IpAddress, $entry.MacAddress })

        Assert-MiraTestSequence -Actual $actual -Expected @(
            '198.18.10.1|00005e005301'
            '198.18.10.2|00005e005302'
            '198.18.10.3|00005e005303'
            '198.18.10.4|00005e005304'
            '198.18.10.7|00005e005307'
            '198.18.11.9|'
            '198.18.20.5|00005e0053a5'
        )
    }

    It 'drops failed, incomplete and unreachable entries' {
        foreach ($address in @('198.18.10.5', '198.18.10.6')) {
            $address -in @($script:entries.IpAddress) | Should-BeFalse
        }
    }

    It 'drops entries without a link-layer address or with all zeros' {
        foreach ($address in @('198.18.10.8', '198.18.12.1')) {
            $address -in @($script:entries.IpAddress) | Should-BeFalse
        }
    }

    It 'drops broadcast and multicast entries' {
        foreach ($entry in $script:entries) {
            $entry.IpAddress | Should-NotBe '198.18.10.255'
            $entry.IpAddress | Should-NotBe '255.255.255.255'
            $entry.IpAddress -like '22[4-9].*' -or $entry.IpAddress -like '23[0-9].*' | Should-BeFalse
        }
    }

    It 'keeps an entry whose link-layer address is not a MAC, without a MAC and with its text' {
        $entry = @($script:entries | Where-Object -FilterScript { $_.IpAddress -eq '198.18.11.9' })[0]

        $entry.MacAddress | Should-BeNull
        $entry.LinkLayerAddress | Should-Be ($Platform -eq 'MacOS' ? '0:0:5e:0:53' : '198.51.100.1')
    }

    It 'returns plain data with IpAddress, MacAddress and LinkLayerAddress' {
        foreach ($entry in $script:entries) {
            Assert-MiraTestSequence -Actual @($entry.PSObject.Properties.Name) -Expected @('IpAddress', 'MacAddress', 'LinkLayerAddress')
        }
    }
}

Describe 'ConvertFrom-MiraLocalNeighbor' {
    It 'returns nothing for an empty table: <Platform>' -ForEach @(
        @{ Platform = 'Windows'; InputObject = @() }
        @{ Platform = 'Linux'; InputObject = '[]' }
        @{ Platform = 'Linux'; InputObject = '' }
        @{ Platform = 'MacOS'; InputObject = '' }
    ) {
        $result = Invoke-TestNeighborParser -Platform $Platform -InputObject $InputObject

        Assert-MiraTestSequence -Actual $result -Expected @()
    }

    It 'reads the Windows state also as its number: <State> is <Kept>' -ForEach @(
        @{ State = '0'; Kept = $false }
        @{ State = '1'; Kept = $false }
        @{ State = '2'; Kept = $true }
        @{ State = '3'; Kept = $true }
        @{ State = '4'; Kept = $true }
        @{ State = '5'; Kept = $true }
        @{ State = '6'; Kept = $true }
    ) {
        $neighbor = [pscustomobject]@{ IPAddress = '198.18.10.1'; LinkLayerAddress = '00-00-5E-00-53-01'; State = $State }

        $result = Invoke-TestNeighborParser -Platform 'Windows' -InputObject @($neighbor)

        Assert-MiraTestSequence -Actual $result -Expected @(if ($Kept) { '198.18.10.1|00005e005301|00-00-5E-00-53-01' })
    }

    It 'drops a Windows state in any letter case that the task excludes: <State>' -ForEach @(
        @{ State = 'unreachable' }
        @{ State = 'INCOMPLETE' }
    ) {
        $neighbor = [pscustomobject]@{ IPAddress = '198.18.10.1'; LinkLayerAddress = '00-00-5E-00-53-01'; State = $State }

        Assert-MiraTestSequence -Actual (Invoke-TestNeighborParser -Platform 'Windows' -InputObject @($neighbor)) -Expected @()
    }

    It 'drops addresses that are not IPv4 from <Platform>' -ForEach @(
        @{ Platform = 'Windows'; InputObject = @([pscustomobject]@{ IPAddress = 'fe80::1'; LinkLayerAddress = '00-00-5E-00-53-01'; State = 'Reachable' }) }
        @{ Platform = 'Linux'; InputObject = '[{"dst":"fe80::1","dev":"eth0","lladdr":"00:00:5e:00:53:01","state":["REACHABLE"]}]' }
        @{ Platform = 'Linux'; InputObject = '[{"dst":"198.18.10.01","dev":"eth0","lladdr":"00:00:5e:00:53:01","state":["REACHABLE"]}]' }
        @{ Platform = 'MacOS'; InputObject = '? (198.18.10.256) at 0:0:5e:0:53:1 on en0 ifscope [ethernet]' }
    ) {
        Assert-MiraTestSequence -Actual (Invoke-TestNeighborParser -Platform $Platform -InputObject $InputObject) -Expected @()
    }

    It 'skips Linux entries without a destination and keeps entries without a state' {
        [string] $json = '[{"dev":"eth0","lladdr":"00:00:5e:00:53:01","state":["REACHABLE"]},{"dst":"198.18.10.2","dev":"eth0","lladdr":"00:00:5e:00:53:02"}]'

        $result = Invoke-TestNeighborParser -Platform 'Linux' -InputObject $json

        Assert-MiraTestSequence -Actual $result -Expected @('198.18.10.2|00005e005302|00:00:5e:00:53:02')
    }

    It 'reads a single Linux entry that is not in an array' {
        [string] $json = '{"dst":"198.18.10.2","dev":"eth0","lladdr":"00:00:5e:00:53:02","state":["STALE"]}'

        Assert-MiraTestSequence -Actual (Invoke-TestNeighborParser -Platform 'Linux' -InputObject $json) -Expected @('198.18.10.2|00005e005302|00:00:5e:00:53:02')
    }

    It 'drops a Linux entry with a failed state among other flags' {
        [string] $json = '[{"dst":"198.18.10.2","dev":"eth0","lladdr":"00:00:5e:00:53:02","state":["FAILED","NOARP"]}]'

        Assert-MiraTestSequence -Actual (Invoke-TestNeighborParser -Platform 'Linux' -InputObject $json) -Expected @()
    }

    It 'throws on Linux output that is not JSON, so the provider can report the read as failed' {
        {
            InModuleScope $MiraModuleName { ConvertFrom-MiraLocalNeighbor -Platform 'Linux' -InputObject 'Object "neigh" is unknown, try "ip help".' }
        } | Should-Throw
    }

    It 'ignores macOS lines that are not entries, and reads Windows line ends' {
        [string] $text = "`r`nsome other line`r`n? (198.18.10.2) at 0:0:5e:0:53:2 on en0 ifscope [ethernet]`r`n"

        Assert-MiraTestSequence -Actual (Invoke-TestNeighborParser -Platform 'MacOS' -InputObject $text) -Expected @('198.18.10.2|00005e005302|0:0:5e:0:53:2')
    }

    It 'reads a macOS entry with a host name and without an interface' {
        [string] $text = 'printer.example (198.18.10.2) at 0:0:5e:0:53:2 [ethernet]'

        Assert-MiraTestSequence -Actual (Invoke-TestNeighborParser -Platform 'MacOS' -InputObject $text) -Expected @('198.18.10.2|00005e005302|0:0:5e:0:53:2')
    }

    It 'refuses an unknown platform as a parameter error' {
        {
            InModuleScope $MiraModuleName { ConvertFrom-MiraLocalNeighbor -Platform 'FreeBSD' -InputObject '' }
        } | Should-Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
    }
}
