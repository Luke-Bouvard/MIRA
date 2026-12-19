BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    function Get-RenderedLine {
        # Renders objects as PowerShell shows them in a terminal of the given width: the lines with text.
        param([Parameter(Mandatory)] [object[]] $InputObject, [int] $Width = 120)
        $previous = $PSStyle.OutputRendering
        try {
            $PSStyle.OutputRendering = 'PlainText'
            $text = $InputObject | Out-String -Width $Width
        } finally {
            $PSStyle.OutputRendering = $previous
        }
        @($text -split '\r?\n' | Where-Object { $_.Trim() } | ForEach-Object { $_.TrimEnd() })
    }

    function Get-ColumnName {
        param([Parameter(Mandatory)] [string] $HeaderLine)
        @($HeaderLine.Trim() -split '\s+')
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Format views' {
    It 'shows <TypeName> as a table with the columns <Columns>' -ForEach @(
        @{ TypeName = 'Mira.Device'; Columns = 'DisplayName', 'PrimaryIp', 'Role', 'Level', 'Model', 'MacAddresses', 'Sources' }
        @{ TypeName = 'Mira.Interface'; Columns = 'IfIndex', 'Name', 'Alias', 'AdminStatus', 'OperStatus', 'SpeedMbps', 'MacAddress' }
        @{ TypeName = 'Mira.Link'; Columns = 'SourceId', 'SourcePort', 'TargetId', 'TargetPort', 'Kind' }
    ) {
        $object = InModuleScope $MiraModuleName -Parameters @{ TypeName = $TypeName } {
            param($TypeName)
            switch ($TypeName) {
                'Mira.Device' { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' }
                'Mira.Interface' { New-MiraInterface -IfIndex 1 }
                'Mira.Link' { New-MiraLink -Id 'x' -SourceId 'a' -TargetId 'b' -Kind 'Subnet' }
            }
        }

        $errorCount = $global:Error.Count
        $lines = Get-RenderedLine -InputObject $object
        $global:Error.Count | Should-Be $errorCount

        $lines.Count | Should-Be 3
        Should-BeCollection -Actual (Get-ColumnName -HeaderLine $lines[0]) -Expected $Columns
    }

    It 'shows the values of a device, with lists joined by a comma' {
        $device = InModuleScope $MiraModuleName {
            New-MiraDevice -Alias 'ip:198.18.0.1' -Source 'Icmp', 'Snmp' -Name 'sw-core-01' -PrimaryIp '198.18.0.1' -Role 'Switch' -Level 0 -Model 'EX-4800' -MacAddress '00a0c9123456'
        }

        $row = (Get-RenderedLine -InputObject $device)[2]

        ($row -replace '\s{2,}', '  ') | Should-Be 'sw-core-01  198.18.0.1  Switch  0 EX-4800  00a0c9123456  Icmp, Snmp'
    }

    It 'shows the values of an interface' {
        $interface = InModuleScope $MiraModuleName {
            New-MiraInterface -IfIndex 436207616 -Name 'Gi1/0/3' -Alias 'uplink' -AdminStatus 'Up' -OperStatus 'LowerLayerDown' -SpeedMbps 100000 -MacAddress '00a0c9123456'
        }

        $row = (Get-RenderedLine -InputObject $interface)[2]

        ($row.Trim() -replace '\s+', ' ') | Should-Be '436207616 Gi1/0/3 uplink Up LowerLayerDown 100000 00a0c9123456'
    }

    It 'shows the values of a link' {
        $link = InModuleScope $MiraModuleName {
            New-MiraLink -Id 'x' -SourceId 'mac:00a0c9000001' -SourcePort 'Gi1/0/1' -TargetId 'mac:00a0c9000002' -TargetPort 'Te1/1/1' -Kind 'Lldp'
        }

        $row = (Get-RenderedLine -InputObject $link)[2]

        ($row -replace '\s+', ' ') | Should-Be 'mac:00a0c9000001 Gi1/0/1 mac:00a0c9000002 Te1/1/1 Lldp'
    }

    It 'shows control and format characters in device texts as text: <Name>' -ForEach @(
        @{ Name = 'an escape sequence'; Text = "a$([char]0x1B)[31mb"; Expected = 'a\u001B[31mb' }
        @{ Name = 'a right-to-left override'; Text = "a$([char]0x202E)b"; Expected = 'a\u202Eb' }
        @{ Name = 'a line end'; Text = "a`r`nb"; Expected = 'a\u000D\u000Ab' }
    ) {
        $objects = InModuleScope $MiraModuleName -Parameters @{ Text = $Text } {
            param($Text)
            New-MiraDevice -Alias 'ip:198.18.0.1' -Source 'Snmp' -Name $Text -PrimaryIp '198.18.0.1'
            New-MiraDevice -Alias 'ip:198.18.0.1' -Source 'Snmp' -Model $Text
            New-MiraInterface -IfIndex 1 -Name $Text
            New-MiraInterface -IfIndex 1 -Alias $Text
            New-MiraLink -Id 'x' -SourceId $Text -TargetId 'b' -Kind 'Lldp'
            New-MiraLink -Id 'x' -SourceId 'a' -SourcePort $Text -TargetId 'b' -Kind 'Lldp'
            New-MiraLink -Id 'x' -SourceId 'a' -TargetId $Text -Kind 'Lldp'
            New-MiraLink -Id 'x' -SourceId 'a' -TargetId 'b' -TargetPort $Text -Kind 'Lldp'
        }

        foreach ($object in $objects) {
            $lines = Get-RenderedLine -InputObject $object
            $lines.Count | Should-Be 3
            $lines[2].Contains($Expected) | Should-BeTrue
        }
    }
}
