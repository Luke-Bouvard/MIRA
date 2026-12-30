# Tests of the evidence check for devices that share a chassis id that is only a name (plan section 5.4).

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Test-TestConflict {
        # Builds one device per table, with the keys Mac and Ip, and runs the check on them.
        param([hashtable[]] $Evidence)
        InModuleScope $MiraModuleName -Parameters @{ Evidence = $Evidence } {
            param([hashtable[]] $Evidence)
            [object[]] $devices = @(foreach ($item in $Evidence) {
                    New-MiraDevice -Alias 'chassis:7:eth0' -Source 'Snmp' -MacAddress $item['Mac'] -IpAddress $item['Ip']
                })
            Test-MiraIdentityConflict -Device $devices
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Test-MiraIdentityConflict' {
    It 'finds different devices when <Name>' -ForEach @(
        @{ Name = 'both list MAC addresses and share none'; Evidence = @(@{ Mac = '00a0c9000001' }, @{ Mac = '00a0c9000002' }) }
        @{ Name = 'they share an address, but no MAC address'; Evidence = @(@{ Mac = '00a0c9000001'; Ip = '10.0.0.1' }, @{ Mac = '00a0c9000002'; Ip = '10.0.0.1' }) }
        @{ Name = 'they share only the MAC address of a VRRP group'; Evidence = @(@{ Mac = '00005e00010a', '00a0c9000001' }, @{ Mac = '00005e00010a', '00a0c9000002' }) }
        @{ Name = 'one lists no MAC address and they share no address'; Evidence = @(@{ Mac = '00a0c9000001'; Ip = '198.18.1.1' }, @{ Ip = '198.18.1.2' }) }
        @{ Name = 'none lists a MAC address and they share no address'; Evidence = @(@{ Ip = '198.18.1.1' }, @{ Ip = '198.18.1.2' }) }
        @{ Name = 'they share only a loopback address'; Evidence = @(@{ Ip = '127.0.0.1', '198.18.1.1' }, @{ Ip = '127.0.0.1', '198.18.1.2' }) }
        @{ Name = 'only the third one is different'; Evidence = @(@{ Mac = '00a0c9000001' }, @{ Mac = '00a0c9000001' }, @{ Mac = '00a0c9000002' }) }
    ) {
        Test-TestConflict -Evidence $Evidence | Should-BeTrue
    }

    It 'finds one device when <Name>' -ForEach @(
        @{ Name = 'there is only one'; Evidence = @(@{ Mac = '00a0c9000001'; Ip = '198.18.1.1' }) }
        @{ Name = 'they share a MAC address'; Evidence = @(@{ Mac = '00a0c9000001', '00a0c9000002'; Ip = '198.18.1.1' }, @{ Mac = '00a0c9000002'; Ip = '198.18.1.2' }) }
        @{ Name = 'one lists no MAC address and they share an address'; Evidence = @(@{ Mac = '00a0c9000001'; Ip = '198.18.1.1', '198.18.1.2' }, @{ Ip = '198.18.1.2' }) }
        @{ Name = 'one lists nothing'; Evidence = @(@{ Mac = '00a0c9000001'; Ip = '198.18.1.1' }, @{}) }
        @{ Name = 'one lists only a loopback address'; Evidence = @(@{ Ip = '198.18.1.1' }, @{ Ip = '127.0.0.1' }) }
        @{ Name = 'a third one links two that share nothing'; Evidence = @(@{ Mac = '00a0c9000001' }, @{ Mac = '00a0c9000003' }, @{ Mac = '00a0c9000001', '00a0c9000003' }) }
    ) {
        Test-TestConflict -Evidence $Evidence | Should-BeFalse
    }

    It 'gives the same answer in the other order' {
        Test-TestConflict -Evidence @{ Ip = '198.18.1.2' }, @{ Mac = '00a0c9000001'; Ip = '198.18.1.1' } | Should-BeTrue
        Test-TestConflict -Evidence @{ Ip = '198.18.1.2' }, @{ Mac = '00a0c9000001'; Ip = '198.18.1.1', '198.18.1.2' } | Should-BeFalse
    }

    It 'refuses an object that is not a device' {
        { InModuleScope $MiraModuleName { Test-MiraIdentityConflict -Device ([pscustomobject]@{ MacAddresses = @() }) } } |
            Should-Throw -ExceptionMessage '*Mira.Device*'
    }
}
