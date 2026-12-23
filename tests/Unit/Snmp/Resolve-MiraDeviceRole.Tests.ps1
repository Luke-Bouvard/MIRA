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

Describe 'Resolve-MiraDeviceRole' {
    It 'gives <Role> for <Name>' -ForEach @(
        @{ Name = 'a router'; Forwarding = $true; Capability = @('Router'); HasServices = $true; Role = 'Router' }
        @{ Name = 'a layer 3 switch that forwards'; Forwarding = $true; Capability = @('Bridge', 'Router'); HasServices = $true; Role = 'Router' }
        @{ Name = 'a layer 3 switch that does not forward'; Forwarding = $false; Capability = @('Bridge', 'Router'); HasServices = $true; Role = 'Switch' }
        @{ Name = 'a switch without ipForwarding'; Forwarding = $null; Capability = @('Bridge'); HasServices = $true; Role = 'Switch' }
        @{ Name = 'a Linux host with Docker, which forwards'; Forwarding = $true; Capability = @(); HasServices = $true; Role = 'Host' }
        @{ Name = 'an access point that bridges'; Forwarding = $false; Capability = @('Bridge', 'WlanAccessPoint'); HasServices = $true; Role = 'Host' }
        @{ Name = 'a telephone with a second port'; Forwarding = $false; Capability = @('Bridge', 'Telephone'); HasServices = $false; Role = 'Host' }
        @{ Name = 'a router capability without forwarding'; Forwarding = $null; Capability = @('Router'); HasServices = $true; Role = 'Host' }
        @{ Name = 'a device with only LLDP capabilities'; Forwarding = $null; Capability = @('StationOnly'); HasServices = $false; Role = 'Host' }
        @{ Name = 'a device that says nothing about its layers'; Forwarding = $null; Capability = @(); HasServices = $false; Role = 'Unknown' }
        @{ Name = 'a device that forwards and says nothing else'; Forwarding = $true; Capability = @(); HasServices = $false; Role = 'Unknown' }
    ) {
        [hashtable] $parameters = @{ IpForwarding = $Forwarding; Capability = $Capability; HasServices = $HasServices }

        InModuleScope $MiraModuleName -Parameters @{ Parameters = $parameters } { param($Parameters) Resolve-MiraDeviceRole @Parameters } | Should-Be $Role
    }
}
