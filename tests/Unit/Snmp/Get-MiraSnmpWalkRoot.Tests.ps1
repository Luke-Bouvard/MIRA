# Tests of the order in which MIRA walks a device (plan section 5.6): the system group, what tells
# whether the device is already known, then the tables of its vendor profile, and the ARP tables only
# on routers.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:systemRoots = @('1.3.6.1.2.1.1', '1.3.6.1.2.1.4.1')
    $script:identityRoots = @('1.3.6.1.2.1.17.1.1', '1.0.8802.1.1.2.1.3.1', '1.0.8802.1.1.2.1.3.2', '1.0.8802.1.1.2.1.3.6', '1.3.6.1.2.1.4.20.1.1', '1.3.6.1.2.1.2.2.1.6')
    $script:firstRoots = $systemRoots + $identityRoots
    $script:physicalRoots = @('1.3.6.1.2.1.4.35.1.4', '1.3.6.1.2.1.4.35.1.6', '1.3.6.1.2.1.4.35.1.7')
    $script:mediaRoots = @('1.3.6.1.2.1.4.22.1.2', '1.3.6.1.2.1.4.22.1.3', '1.3.6.1.2.1.4.22.1.4')
    $script:forwarding = New-MiraTestVarbind -Oid '1.3.6.1.2.1.4.1.0' -Type 'Integer32' -Text '1'

    # Returns the roots for the generic profile, changed by the entries of Oid and ExtraWalk.
    function Get-TestRoot {
        param([object[]] $Varbind = @(), [string[]] $Walked = @(), [hashtable] $Oid = @{}, [string[]] $ExtraWalk = @())
        [hashtable] $arguments = @{ Varbind = $Varbind; Walked = $Walked; Oid = $Oid; ExtraWalk = $ExtraWalk }
        , [string[]]@(
            InModuleScope $MiraModuleName -Parameters $arguments {
                param([object[]] $Varbind, [string[]] $Walked, [hashtable] $Oid, [string[]] $ExtraWalk)
                $generic = Select-MiraVendorProfile -SysObjectId $null
                [hashtable] $oids = @{}
                foreach ($key in $generic.Oids.Keys) { $oids[$key] = $generic.Oids[$key] }
                foreach ($key in $Oid.Keys) { $oids[$key] = $Oid[$key] }
                Get-MiraSnmpWalkRoot -Oid $oids -ExtraWalk $ExtraWalk -Varbind $Varbind -Walked $Walked
            }
        )
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Get-MiraSnmpWalkRoot' {
    It 'starts with the system group and ipForwarding' {
        Assert-MiraTestSequence -Actual (Get-TestRoot) -Expected $systemRoots
    }

    It 'then walks only what tells whether MIRA already knows the device, also on a router' {
        # A walk starts after its root, so a scalar is walked from the OID without its .0.
        Assert-MiraTestSequence -Actual (Get-TestRoot -Varbind $forwarding -Walked $systemRoots) -Expected $identityRoots
    }

    It 'then walks every other column once, without the ARP tables of a device that does not forward' {
        $roots = Get-TestRoot -Walked $firstRoots

        @($roots | Sort-Object -Unique).Count | Should-Be $roots.Count
        '1.3.6.1.2.1.2.2.1.2' -cin $roots | Should-BeTrue
        '1.0.8802.1.1.2.1.4.1.1.5' -cin $roots | Should-BeTrue
        @($roots | Where-Object -FilterScript { $_ -cin ($physicalRoots + $mediaRoots + $firstRoots) -or $_.EndsWith('.0') }).Count | Should-Be 0
    }

    It 'walks the new ARP table of a router last, because it can be the largest' {
        $roots = Get-TestRoot -Varbind $forwarding -Walked $firstRoots

        Assert-MiraTestSequence -Actual $roots[-3..-1] -Expected $physicalRoots
        @($roots | Where-Object -FilterScript { $_ -cin $mediaRoots }).Count | Should-Be 0
    }

    It 'covers every OID of generic.json for a router with only the old ARP table' {
        [string[]] $walked = $systemRoots
        while ($true) {
            $next = Get-TestRoot -Varbind $forwarding -Walked $walked
            if ($next.Count -eq 0) { break }
            $walked += $next
        }

        $missing = @(
            foreach ($entry in (Get-MiraTestSnmpOid).GetEnumerator()) {
                if (@($walked | Where-Object -FilterScript { "$($entry.Value).".StartsWith("$_.") }).Count -eq 0) { $entry.Key }
            }
        )
        Assert-MiraTestSequence -Actual $missing -Expected @()
    }

    It 'walks the old ARP table only when the new one has no IPv4 entry: <Name>' -ForEach @(
        @{ Name = 'an empty table'; Index = $null; Expected = 3 }
        @{ Name = 'only an IPv6 entry'; Index = '10.2.16.32.1.13.184.0.0.0.0.0.0.0.0.0.0.0.10'; Expected = 3 }
        @{ Name = 'an IPv4 entry'; Index = '10.1.4.198.18.10.5'; Expected = 0 }
    ) {
        [string[]] $walked = $firstRoots + (Get-TestRoot -Varbind $forwarding -Walked $firstRoots)
        [object[]] $varbinds = @(
            $forwarding
            if ($Index) { New-MiraTestVarbind -Oid "1.3.6.1.2.1.4.35.1.4.$Index" -Hex '00005E005305' }
        )

        $roots = Get-TestRoot -Varbind $varbinds -Walked $walked

        $roots.Count | Should-Be $Expected
        if ($Expected -gt 0) { Assert-MiraTestSequence -Actual $roots -Expected $mediaRoots }
    }

    It 'walks an OID that a vendor profile replaces, also one of the system group, and its extra walks' {
        $roots = Get-TestRoot -Walked $firstRoots -Oid @{ sysName = '1.3.6.1.4.1.32473.5.0'; entPhysicalModelName = '1.3.6.1.4.1.32473.2.1' } -ExtraWalk '1.3.6.1.4.1.32473.9'

        foreach ($expected in @('1.3.6.1.4.1.32473.5', '1.3.6.1.4.1.32473.2.1', '1.3.6.1.4.1.32473.9')) {
            $expected -cin $roots | Should-BeTrue
        }
        '1.3.6.1.2.1.47.1.1.1.1.13' -cin $roots | Should-BeFalse
    }

    It 'walks the old ARP table also when an extra walk already read the new one, which was empty' {
        [hashtable] $walk = @{ Varbind = $forwarding; ExtraWalk = '1.3.6.1.2.1.4.35' }
        [string[]] $walked = $firstRoots + (Get-TestRoot @walk -Walked $firstRoots)

        @($walked | Where-Object -FilterScript { $_ -cin $physicalRoots }).Count | Should-Be 0
        Assert-MiraTestSequence -Actual (Get-TestRoot @walk -Walked $walked) -Expected $mediaRoots
    }

    It 'gives nothing when all is walked' {
        [string[]] $walked = $firstRoots + (Get-TestRoot -Walked $firstRoots)

        (Get-TestRoot -Walked $walked).Count | Should-Be 0
    }
}
