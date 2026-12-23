BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:secret = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-format'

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
        @{ TypeName = 'Mira.SnmpCredential'; Columns = 'Name', 'Version', 'UserName', 'SecurityLevel' }
    ) {
        $object = InModuleScope $MiraModuleName -Parameters @{ TypeName = $TypeName; Secret = $secret } {
            param($TypeName, $Secret)
            switch ($TypeName) {
                'Mira.Device' { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' }
                'Mira.Interface' { New-MiraInterface -IfIndex 1 }
                'Mira.Link' { New-MiraLink -Id 'x' -SourceId 'a' -TargetId 'b' -Kind 'Subnet' }
                'Mira.SnmpCredential' { New-MiraSnmpCredential -Community $Secret }
            }
        }

        $errorCount = $global:Error.Count
        $lines = Get-RenderedLine -InputObject $object
        $global:Error.Count | Should-Be $errorCount

        $lines.Count | Should-Be 3
        Assert-MiraTestSequence -Actual (Get-ColumnName -HeaderLine $lines[0]) -Expected $Columns
    }

    It 'keeps the columns of <TypeName> readable in a terminal of 80 characters' -ForEach @(
        @{ TypeName = 'Mira.Device'; Columns = 'DisplayName', 'PrimaryIp', 'Role', 'Level', 'Model' }
        @{ TypeName = 'Mira.Interface'; Columns = 'IfIndex', 'Name', 'Alias', 'AdminStatus', 'OperStatus' }
        @{ TypeName = 'Mira.Link'; Columns = 'SourceId', 'SourcePort', 'TargetId', 'TargetPort' }
        @{ TypeName = 'Mira.SnmpCredential'; Columns = 'Name', 'Version', 'UserName', 'SecurityLevel' }
    ) {
        $object = InModuleScope $MiraModuleName -Parameters @{ TypeName = $TypeName; Secret = $secret } {
            param($TypeName, $Secret)
            switch ($TypeName) {
                'Mira.Device' { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' -Name 'sw-core-01' }
                'Mira.Interface' { New-MiraInterface -IfIndex 1 -Name 'Gi1/0/1' }
                'Mira.Link' { New-MiraLink -Id 'x' -SourceId 'a' -TargetId 'b' -Kind 'Subnet' }
                'Mira.SnmpCredential' { New-MiraSnmpCredential -Community $Secret }
            }
        }

        $lines = Get-RenderedLine -InputObject $object -Width 80

        $lines.Count | Should-Be 3
        Assert-MiraTestSequence -Actual (Get-ColumnName -HeaderLine $lines[0]) -Expected $Columns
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

    It 'shows the values of a credential, without its secrets' {
        $credential = New-MiraSnmpCredential -Name 'Core' -UserName 'mira-ro' -AuthProtocol 'SHA256' -AuthPassword $secret -PrivacyProtocol 'AES128' -PrivacyPassword $secret

        $row = (Get-RenderedLine -InputObject $credential)[2]

        ($row -replace '\s+', ' ') | Should-Be 'Core V3 mira-ro AuthPriv'
    }

    It 'shows control and format characters in device texts as text: <Name>' -ForEach @(
        @{ Name = 'an escape sequence'; Text = "a$([char]0x1B)[31mb"; Expected = 'a\u001B[31mb' }
        @{ Name = 'a right-to-left override'; Text = "a$([char]0x202E)b"; Expected = 'a\u202Eb' }
        @{ Name = 'a line end'; Text = "a`r`nb"; Expected = 'a\u000D\u000Ab' }
    ) {
        $objects = InModuleScope $MiraModuleName -Parameters @{ Text = $Text; Secret = $secret } {
            param($Text, $Secret)
            New-MiraSnmpCredential -Name $Text -Community $Secret
            New-MiraSnmpCredential -Name 'x' -UserName $Text -AuthProtocol 'SHA256' -AuthPassword $Secret -WarningAction SilentlyContinue
            New-MiraDevice -Alias 'ip:198.18.0.1' -Source 'Snmp' -Name $Text -PrimaryIp '198.18.0.1'
            # The factory refuses such an address, but a device read back from a file may hold one.
            $device = New-MiraDevice -Alias 'ip:198.18.0.1' -Source 'Snmp' -Name 'x'
            $device.PrimaryIp = $Text
            $device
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
            ($lines[2] -match '[\p{Cc}\p{Cf}]') | Should-BeFalse
        }
    }

    It 'shows a column without escaping only when its values cannot hold device text' {
        # MacAddresses and Sources are joined lists. The factories check every item of both.
        # New-MiraSnmpCredential sets Version and SecurityLevel itself, from fixed texts.
        $safe = @('IfIndex', 'Level', 'SpeedMbps', 'Role', 'AdminStatus', 'OperStatus', 'Kind', 'Version', 'SecurityLevel', 'MacAddress', "`$_.MacAddresses -join ', '", "`$_.Sources -join ', '")
        $file = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Formats/Mira.format.ps1xml"
        $xml = [xml](Get-Content -LiteralPath $file -Raw)

        $texts = @($xml.SelectNodes('//TableColumnItem/*') | ForEach-Object { $_.InnerText })
        $unsafe = @($texts | Where-Object { $_ -cnotin $safe -and -not ($_.StartsWith('[regex]::Replace(') -and $_.Contains("'[\p{Cc}\p{Cf}]'")) })

        $texts.Count | Should-BeGreaterThan 0
        Assert-MiraTestSequence -Actual $unsafe -Expected @()
    }
}
