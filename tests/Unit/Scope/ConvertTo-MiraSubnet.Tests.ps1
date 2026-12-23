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

Describe 'ConvertTo-MiraSubnet' {
    It 'gives <Expected> for <Address> with <Netmask>' -ForEach @(
        @{ Address = '198.18.10.77'; Netmask = '255.255.255.0'; Expected = '198.18.10.0/24' }
        @{ Address = '198.18.10.200'; Netmask = '255.255.255.128'; Expected = '198.18.10.128/25' }
        @{ Address = '198.18.10.5'; Netmask = '255.255.255.254'; Expected = '198.18.10.4/31' }
        @{ Address = '198.19.1.1'; Netmask = '255.254.0.0'; Expected = '198.18.0.0/15' }
        @{ Address = '200.1.1.1'; Netmask = '128.0.0.0'; Expected = '128.0.0.0/1' }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Address = $Address; Netmask = $Netmask } {
            param($Address, $Netmask)
            ConvertTo-MiraSubnet -Address $Address -Netmask $Netmask
        } | Should-Be $Expected
    }

    It 'gives $null for <Name>' -ForEach @(
        @{ Name = 'a netmask with a gap'; Address = '198.18.10.5'; Netmask = '255.0.255.0' }
        @{ Name = 'a wildcard mask'; Address = '198.18.10.5'; Netmask = '0.0.0.255' }
        @{ Name = 'a single address'; Address = '198.18.10.5'; Netmask = '255.255.255.255' }
        @{ Name = 'a netmask of zeros'; Address = '198.18.10.5'; Netmask = '0.0.0.0' }
        @{ Name = 'no netmask'; Address = '198.18.10.5'; Netmask = $null }
        @{ Name = 'text as netmask'; Address = '198.18.10.5'; Netmask = 'none' }
        @{ Name = 'text as address'; Address = 'none'; Netmask = '255.255.255.0' }
        @{ Name = 'loopback'; Address = '127.0.0.1'; Netmask = '255.0.0.0' }
        @{ Name = 'the unspecified address'; Address = '0.0.0.0'; Netmask = '255.255.255.0' }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Address = $Address; Netmask = $Netmask } {
            param($Address, $Netmask)
            ConvertTo-MiraSubnet -Address $Address -Netmask $Netmask
        } | Should-BeNull
    }
}
