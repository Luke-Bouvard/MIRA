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

Describe 'ConvertFrom-MiraSubnet' {
    It 'reads <Value>' -ForEach @(
        @{ Value = '10.0.0.0/24'; Network = '10.0.0.0'; Last = '10.0.0.255'; Prefix = 24 }
        @{ Value = '10.0.0.4/30'; Network = '10.0.0.4'; Last = '10.0.0.7'; Prefix = 30 }
        @{ Value = '10.0.0.4/31'; Network = '10.0.0.4'; Last = '10.0.0.5'; Prefix = 31 }
        @{ Value = '10.0.0.5/32'; Network = '10.0.0.5'; Last = '10.0.0.5'; Prefix = 32 }
        @{ Value = '10.0.0.5'; Network = '10.0.0.5'; Last = '10.0.0.5'; Prefix = 32 }
        @{ Value = '10.0.0.0/8'; Network = '10.0.0.0'; Last = '10.255.255.255'; Prefix = 8 }
        @{ Value = '0.0.0.0/0'; Network = '0.0.0.0'; Last = '255.255.255.255'; Prefix = 0 }
        @{ Value = '10.0.0.77/24'; Network = '10.0.0.0'; Last = '10.0.0.255'; Prefix = 24 }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Value = $Value } {
            param($Value)
            $subnet = ConvertFrom-MiraSubnet -Value $Value
            [pscustomobject]@{
                Address = ConvertTo-MiraIpAddress -Number $subnet.Address
                Prefix  = $subnet.PrefixLength
                First   = ConvertTo-MiraIpAddress -Number $subnet.First
                Last    = ConvertTo-MiraIpAddress -Number $subnet.Last
            }
        }

        $result.Address | Should-Be ($Value -split '/')[0]
        $result.Prefix | Should-Be $Prefix
        $result.First | Should-Be $Network
        $result.Last | Should-Be $Last
    }
}

Describe 'Assert-MiraSubnet' {
    It 'returns $true for <Value>' -ForEach @(
        @{ Value = '10.0.0.0/24' }
        @{ Value = '10.0.0.4/31' }
        @{ Value = '10.0.0.5/32' }
        @{ Value = '10.0.0.5' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Assert-MiraSubnet -Value $Value }

        Should-HaveType -Actual $result -Expected ([bool])
        $result | Should-BeTrue
    }

    It 'rejects <Reason> with an example' -ForEach @(
        @{ Reason = 'empty text'; Value = '' }
        @{ Reason = 'a prefix above 32'; Value = '10.0.0.0/33' }
        @{ Reason = 'a negative prefix'; Value = '10.0.0.0/-1' }
        @{ Reason = 'a prefix with a leading zero'; Value = '10.0.0.0/08' }
        @{ Reason = 'a missing prefix'; Value = '10.0.0.0/' }
        @{ Reason = 'a subnet mask'; Value = '10.0.0.0/255.255.255.0' }
        @{ Reason = 'two prefixes'; Value = '10.0.0.0/24/24' }
        @{ Reason = 'a short address'; Value = '10.0/16' }
        @{ Reason = 'a start and an end'; Value = '10.0.0.1-10.0.0.9' }
        @{ Reason = 'a trailing newline'; Value = "10.0.0.0/24`n" }
        @{ Reason = 'a space'; Value = '10.0.0.0 /24' }
        @{ Reason = 'two subnets in one text'; Value = '10.0.0.0/24,10.0.1.0/24' }
        @{ Reason = 'an IPv6 subnet'; Value = '2001:db8::/64' }
        @{ Reason = 'a host name'; Value = 'core1' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Assert-MiraSubnet -Value $Value }
        }

        $message | Should-BeLikeString '*is not an IPv4 subnet or address*10.0.0.0/24*10.0.0.5*'
    }

    It 'rejects <Value>, whose address is not the network address, and names both meanings' -ForEach @(
        @{ Value = '198.18.1.77/24'; Subnet = '198.18.1.0/24'; Address = '198.18.1.77' }
        @{ Value = '198.18.1.5/31'; Subnet = '198.18.1.4/31'; Address = '198.18.1.5' }
        @{ Value = '198.18.1.0/16'; Subnet = '198.18.0.0/16'; Address = '198.18.1.0' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Assert-MiraSubnet -Value $Value }
        }

        $message | Should-BeLikeString "*'$Value' is not a network address*Use $Subnet for *or $Address for *"
    }

    It 'rejects <Value> for a scan, because it holds addresses that belong to no single device' -ForEach @(
        @{ Value = '224.0.0.0' }
        @{ Value = '239.1.2.0/24' }
        @{ Value = '240.0.0.0/4' }
        @{ Value = '255.255.255.255' }
        @{ Value = '255.255.255.254/31' }
        @{ Value = '192.0.0.0/2' }
        @{ Value = '0.0.0.0/0' }
    ) {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Assert-MiraSubnet -Value $Value -ForScan }
        }

        $message | Should-BeLikeString "*'$Value' holds addresses from 224.0.0.0*10.0.0.0/24*10.0.0.5*"
    }

    It 'returns $true for <Value> in a scan' -ForEach @(
        @{ Value = '198.18.1.5' }
        @{ Value = '198.18.1.5/32' }
        @{ Value = '223.255.255.0/24' }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Value = $Value } { param($Value) Assert-MiraSubnet -Value $Value -ForScan } | Should-BeTrue
    }

    It 'returns $true for multicast addresses outside a scan, as in an exclusion' {
        InModuleScope $MiraModuleName { Assert-MiraSubnet -Value '224.0.0.0/4' } | Should-BeTrue
    }

    It 'shows control characters in the rejected value as text' {
        $message = Get-MiraTestErrorMessage -ScriptBlock {
            InModuleScope $MiraModuleName { Assert-MiraSubnet -Value "a$([char]0x1B)[31m" }
        }

        $message.Contains('a\u001B[31m') | Should-BeTrue
        $message.Contains([string][char]0x1B) | Should-BeFalse
    }

    It 'never returns $true for input that is not valid when errors are silenced' {
        # SilentlyContinue and Ignore also silence throw: the function then goes on after it.
        $result = Invoke-MiraInNewProcess -Command 'foreach ($preference in @("SilentlyContinue", "Ignore")) { foreach ($value in @("198.18.1.5/24", "junk", "224.0.0.1")) { [bool](Assert-MiraSubnet -Value $value -ForScan -ErrorAction $preference) } }'

        $result.Output | Should-Be 'False False False False False False'
    }
}
