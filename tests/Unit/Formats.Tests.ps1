BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    $script:secret = ConvertTo-MiraTestSecureString -Text 'MIRA-CANARY-format'
    $script:summaryParameters = @{
        ScanId             = '20261230T101500Z-1a2b3c4d'
        StartedAt          = '2026-12-30T10:15:00.1234567Z'
        FinishedAt         = '2026-12-30T10:16:42.0000000Z'
        Subnet             = '10.0.0.0/8', '10.1.0.7'
        AddressesInScope   = 256
        DevicesFound       = 55
        UnmanagedNeighbors = 1
        SnmpDevices        = 15
        WarningCount       = 3
        ErrorCount         = 0
        TopologyMode       = 'Hierarchical'
    }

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
        @{ TypeName = 'Mira.PropertyChange'; Columns = 'Name', 'Old', 'New' }
        @{ TypeName = 'Mira.ScanSummary'; Columns = 'ScanId', 'StartedAt', 'Subnets', 'DevicesFound', 'SnmpDevices', 'WarningCount', 'ErrorCount' }
        @{ TypeName = 'Mira.Device'; Columns = 'DisplayName', 'PrimaryIp', 'Role', 'Level', 'Model', 'MacAddresses', 'Sources' }
        @{ TypeName = 'Mira.Interface'; Columns = 'IfIndex', 'Name', 'Alias', 'AdminStatus', 'OperStatus', 'SpeedMbps', 'MacAddress' }
        @{ TypeName = 'Mira.Link'; Columns = 'SourceId', 'SourcePort', 'TargetId', 'TargetPort', 'Kind' }
        @{ TypeName = 'Mira.SnmpCredential'; Columns = 'Name', 'Version', 'UserName', 'SecurityLevel' }
        @{ TypeName = 'Mira.DeviceChange'; Columns = 'ChangeType', 'DisplayName', 'DeviceId', 'Properties' }
        @{ TypeName = 'Mira.ScanDiff'; Columns = 'ReferenceScanId', 'DifferenceScanId', 'Added', 'Removed', 'Changed', 'LinksAdded', 'LinksRemoved' }
    ) {
        $object = InModuleScope $MiraModuleName -Parameters @{ TypeName = $TypeName; Secret = $secret; SummaryParameters = $summaryParameters } {
            param($TypeName, $Secret, $SummaryParameters)
            switch ($TypeName) {
                'Mira.PropertyChange' { New-MiraPropertyChange -Name 'Model' -Old 'EX-1' -New 'EX-2' }
                'Mira.ScanSummary' { New-MiraScanSummary @SummaryParameters }
                'Mira.Device' { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' }
                'Mira.Interface' { New-MiraInterface -IfIndex 1 }
                'Mira.Link' { New-MiraLink -Id 'x' -SourceId 'a' -TargetId 'b' -Kind 'Subnet' }
                'Mira.SnmpCredential' { New-MiraSnmpCredential -Community $Secret }
                'Mira.DeviceChange' { New-MiraDeviceChange -ChangeType 'Added' -DeviceId 'ip:198.18.10.5' }
                'Mira.ScanDiff' { New-MiraScanDiff -ReferenceScanId '20261229T101500Z-1a2b3c4d' -DifferenceScanId '20261230T101500Z-1a2b3c4d' }
            }
        }

        $errorCount = $global:Error.Count
        $lines = Get-RenderedLine -InputObject $object
        $global:Error.Count | Should-Be $errorCount

        $lines.Count | Should-Be 3
        Assert-MiraTestSequence -Actual (Get-ColumnName -HeaderLine $lines[0]) -Expected $Columns
    }

    It 'keeps the columns of <TypeName> readable in a terminal of 80 characters' -ForEach @(
        @{ TypeName = 'Mira.PropertyChange'; Columns = 'Name', 'Old', 'New' }
        @{ TypeName = 'Mira.ScanSummary'; Columns = 'ScanId', 'StartedAt', 'Subnets', 'DevicesFound' }
        @{ TypeName = 'Mira.Device'; Columns = 'DisplayName', 'PrimaryIp', 'Role', 'Level', 'Model' }
        @{ TypeName = 'Mira.Interface'; Columns = 'IfIndex', 'Name', 'Alias', 'AdminStatus', 'OperStatus' }
        @{ TypeName = 'Mira.Link'; Columns = 'SourceId', 'SourcePort', 'TargetId', 'TargetPort' }
        @{ TypeName = 'Mira.SnmpCredential'; Columns = 'Name', 'Version', 'UserName', 'SecurityLevel' }
        @{ TypeName = 'Mira.DeviceChange'; Columns = 'ChangeType', 'DisplayName', 'DeviceId', 'Properties' }
        @{ TypeName = 'Mira.ScanDiff'; Columns = 'ReferenceScanId', 'DifferenceScanId', 'Added', 'Removed', 'Changed' }
    ) {
        $object = InModuleScope $MiraModuleName -Parameters @{ TypeName = $TypeName; Secret = $secret; SummaryParameters = $summaryParameters } {
            param($TypeName, $Secret, $SummaryParameters)
            switch ($TypeName) {
                'Mira.PropertyChange' { New-MiraPropertyChange -Name 'Model' -Old 'EX-1' -New 'EX-2' }
                'Mira.ScanSummary' { New-MiraScanSummary @SummaryParameters }
                'Mira.Device' { New-MiraDevice -Alias 'ip:198.18.10.5' -Source 'Icmp' -Name 'sw-core-01' }
                'Mira.Interface' { New-MiraInterface -IfIndex 1 -Name 'Gi1/0/1' }
                'Mira.Link' { New-MiraLink -Id 'x' -SourceId 'a' -TargetId 'b' -Kind 'Subnet' }
                'Mira.SnmpCredential' { New-MiraSnmpCredential -Community $Secret }
                'Mira.DeviceChange' { New-MiraDeviceChange -ChangeType 'Added' -DeviceId 'ip:198.18.10.5' }
                'Mira.ScanDiff' { New-MiraScanDiff -ReferenceScanId '20261229T101500Z-1a2b3c4d' -DifferenceScanId '20261230T101500Z-1a2b3c4d' }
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

    It 'shows the names of the changed properties of a device' {
        $change = InModuleScope $MiraModuleName {
            $properties = @(
                [pscustomobject]@{ Name = 'Model'; Old = 'EX-1'; New = 'EX-2' }
                [pscustomobject]@{ Name = 'Rebooted'; Old = 90000; New = 60 }
            )
            New-MiraDeviceChange -ChangeType 'Changed' -DeviceId 'mac:00a0c9000001' -DisplayName 'sw-core-01' -Property $properties
        }

        $row = (Get-RenderedLine -InputObject $change)[2]

        ($row -replace '\s+', ' ') | Should-Be 'Changed sw-core-01 mac:00a0c9000001 Model, Rebooted'
    }

    It 'shows a changed property as PowerShell shows it without a view: <Name>' -ForEach @(
        @{ Name = 'Rebooted'; Old = [long]9000; New = [long]60; Expected = 'Rebooted 9000 60' }
        @{ Name = 'IpAddresses'; Old = [string[]]@('198.18.1.5'); New = [string[]]@('198.18.1.5', '198.18.1.6'); Expected = 'IpAddresses {198.18.1.5} {198.18.1.5, 198.18.1.6}' }
        @{ Name = 'Interfaces'; Old = [string[]]@(); New = [string[]]@('Gi1', 'Gi2'); Expected = 'Interfaces {} {Gi1, Gi2}' }
        @{ Name = 'SnmpReachable'; Old = $true; New = $false; Expected = 'SnmpReachable True False' }
        @{ Name = 'Model'; Old = $null; New = 'EX-1'; Expected = 'Model EX-1' }
    ) {
        $change = InModuleScope $MiraModuleName -Parameters @{ Values = @{ Name = $Name; Old = $Old; New = $New } } { param($Values) New-MiraPropertyChange @Values }
        $plain = [pscustomobject]@{ Name = $Name; Old = $Old; New = $New }

        $rows = foreach ($object in @($change, $plain)) { (Get-RenderedLine -InputObject $object)[2] -replace '\s+', ' ' }

        $rows[0] | Should-Be $Expected
        $rows[1] | Should-Be $Expected
    }

    It 'shows the values of a scan, with the start in whole seconds' {
        $scan = InModuleScope $MiraModuleName -Parameters @{ SummaryParameters = $summaryParameters } { param($SummaryParameters) New-MiraScanSummary @SummaryParameters }

        $row = (Get-RenderedLine -InputObject $scan)[2]

        ($row -replace '\s+', ' ') | Should-Be '20261230T101500Z-1a2b3c4d 2026-12-30T10:15:00Z 10.0.0.0/8, 10.1.0.7 55 15 3 0'
    }

    It 'shows how many items each list of a comparison has' {
        $diff = InModuleScope $MiraModuleName {
            $lists = @{
                Added       = @(foreach ($number in 1..12) { New-MiraDeviceChange -ChangeType 'Added' -DeviceId "id-$number" })
                Removed     = @(New-MiraDeviceChange -ChangeType 'Removed' -DeviceId 'x')
                LinkRemoved = @(foreach ($number in 1..2) { New-MiraLink -Id "$number" -SourceId 'a' -TargetId 'b' -Kind 'Lldp' })
            }
            New-MiraScanDiff -ReferenceScanId '20261229T101500Z-1a2b3c4d' -DifferenceScanId '20261230T101500Z-1a2b3c4d' @lists
        }

        $row = (Get-RenderedLine -InputObject $diff)[2]

        ($row -replace '\s+', ' ') | Should-Be '20261229T101500Z-1a2b3c4d 20261230T101500Z-1a2b3c4d 12 1 0 0 2'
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
            New-MiraDeviceChange -ChangeType 'Added' -DeviceId $Text
            New-MiraDeviceChange -ChangeType 'Added' -DeviceId 'x' -DisplayName $Text
            New-MiraPropertyChange -Name 'Model' -Old $Text -New 'x'
            New-MiraPropertyChange -Name 'Model' -Old 'x' -New $Text
            New-MiraPropertyChange -Name 'Interfaces' -Old ([string[]]@('x', $Text)) -New ([string[]]@())
            New-MiraPropertyChange -Name 'Interfaces' -Old ([string[]]@()) -New ([string[]]@($Text))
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
        # New-MiraDeviceChange and New-MiraScanDiff check these. The others are numbers.
        $safe += 'ChangeType', 'ReferenceScanId', 'DifferenceScanId'
        $safe += foreach ($list in @('Added', 'Removed', 'Changed', 'LinksAdded', 'LinksRemoved')) { "`@(`$_.$list).Count" }
        # New-MiraScanSummary checks these. The others are numbers.
        $safe += 'ScanId', '$_.StartedAt -replace ''\.[0-9]+Z\z'', ''Z''', 'DevicesFound', 'SnmpDevices', 'WarningCount', 'ErrorCount'
        # Shows only a number or a Boolean as it is. Lists and all other values are escaped.
        $escape = { param($Text) "[regex]::Replace(`"$Text`", '[\p{Cc}\p{Cf}]', { param(`$match) '\u{0:X4}' -f [int]`$match.Value[0] })" }
        $safe += foreach ($name in @('Old', 'New')) {
            "if (`$_.$name -is [System.ValueType]) { `$_.$name } elseif (`$_.$name -is [array]) { , @(foreach (`$item in `$_.$name) { $(& $escape -Text '$item') }) } else { $(& $escape -Text "`$(`$_.$name)") }"
        }
        $file = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName/Formats/Mira.format.ps1xml"
        $xml = [xml](Get-Content -LiteralPath $file -Raw)

        $texts = @($xml.SelectNodes('//TableColumnItem/*') | ForEach-Object { $_.InnerText })
        $unsafe = @($texts | Where-Object { $_ -cnotin $safe -and -not ($_.StartsWith('[regex]::Replace(') -and $_.Contains("'[\p{Cc}\p{Cf}]'")) })

        $texts.Count | Should-BeGreaterThan 0
        Assert-MiraTestSequence -Actual $unsafe -Expected @()
    }
}
