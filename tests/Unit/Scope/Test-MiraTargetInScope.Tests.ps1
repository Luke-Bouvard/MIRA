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

Describe 'Test-MiraTargetInScope' {
    BeforeAll {
        function Test-TestTarget {
            param([object] $Address, [string[]] $Subnet = @('198.18.1.0/24', '198.18.5.0/30', '198.18.9.9'), [string[]] $Exclude = @('198.18.1.100', '198.18.1.128/25'))
            InModuleScope $MiraModuleName -Parameters @{ Address = $Address; Subnet = $Subnet; Exclude = $Exclude } {
                param($Address, $Subnet, $Exclude)
                Test-MiraTargetInScope -Address $Address -Scope (Resolve-MiraScope -Subnet $Subnet -Exclude $Exclude -MaxAddressCount 65536)
            }
        }
    }

    It 'accepts <Address>' -ForEach @(
        @{ Address = '198.18.1.1' }
        @{ Address = '198.18.1.99' }
        @{ Address = '198.18.1.101' }
        @{ Address = '198.18.1.127' }
        @{ Address = '198.18.5.1' }
        @{ Address = '198.18.5.2' }
        @{ Address = '198.18.9.9' }
    ) {
        $result = Test-TestTarget -Address $Address

        Should-HaveType -Actual $result -Expected ([bool])
        $result | Should-BeTrue
    }

    It 'refuses <Reason>' -ForEach @(
        @{ Reason = 'an address below every range'; Address = '10.0.0.1' }
        @{ Reason = 'an address above every range'; Address = '203.0.113.1' }
        @{ Reason = 'an address between two ranges'; Address = '198.18.3.1' }
        @{ Reason = 'the network address'; Address = '198.18.1.0' }
        @{ Reason = 'the broadcast address'; Address = '198.18.5.3' }
        @{ Reason = 'an excluded address'; Address = '198.18.1.100' }
        @{ Reason = 'an address in an excluded subnet'; Address = '198.18.1.200' }
        @{ Reason = 'the first address of an excluded subnet'; Address = '198.18.1.128' }
        @{ Reason = 'a neighbor of a single address'; Address = '198.18.9.10' }
        @{ Reason = 'empty text'; Address = '' }
        @{ Reason = '$null'; Address = $null }
        @{ Reason = 'an IPv6 address'; Address = 'fe80::1' }
        @{ Reason = 'a host name'; Address = 'core1' }
        @{ Reason = 'a subnet'; Address = '198.18.1.1/32' }
        @{ Reason = 'an address with a leading zero'; Address = '198.18.1.01' }
    ) {
        $result = Test-TestTarget -Address $Address

        Should-HaveType -Actual $result -Expected ([bool])
        $result | Should-BeFalse
    }

    It 'refuses every address of an empty scope' {
        Test-TestTarget -Address '198.18.1.1' -Subnet '198.18.1.0/24' -Exclude '198.18.1.0/24' | Should-BeFalse
    }

    It 'refuses every address when the scope is <Reason>' -ForEach @(
        @{ Reason = '$null, as before step 1 of a scan'; Scope = $null }
        @{ Reason = 'another object'; Scope = [pscustomobject]@{ Ranges = @([pscustomobject]@{ First = 0; Last = 4294967295 }) } }
        @{ Reason = 'text'; Scope = '198.18.1.0/24' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Scope = $Scope } { param($Scope) Test-MiraTargetInScope -Address '198.18.1.1' -Scope $Scope }

        Should-HaveType -Actual $result -Expected ([bool])
        $result | Should-BeFalse
    }

    It 'agrees with the addresses of the scope' {
        $wrong = InModuleScope $MiraModuleName {
            $scope = Resolve-MiraScope -Subnet '198.18.0.0/27', '198.18.0.40/29', '198.18.0.63' -Exclude '198.18.0.8/30', '198.18.0.42' -MaxAddressCount 65536
            $expected = [System.Collections.Generic.HashSet[string]]::new([string[]]@(Get-MiraScopeAddress -Scope $scope))
            foreach ($number in 0..80) {
                if ((Test-MiraTargetInScope -Address "198.18.0.$number" -Scope $scope) -ne $expected.Contains("198.18.0.$number")) { $number }
            }
        }

        Should-BeCollection -Actual @($wrong) -Expected @()
    }
}
