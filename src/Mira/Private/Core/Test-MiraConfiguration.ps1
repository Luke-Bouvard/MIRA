# One rule per configuration key, keyed by its dotted path (plan section 5.11). Keys are matched
# without regard to case, like the hashtables Import-PowerShellDataFile returns. A unit test checks
# that these paths and the keys of Data/defaults.psd1 are the same set.
$script:MiraConfigurationRule = [System.Collections.Generic.Dictionary[string, hashtable]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($rule in @(
        @{ Path = 'SchemaVersion'; Kind = 'Integer'; Minimum = 1; Maximum = 1 }
        @{ Path = 'Parallel'; Kind = 'Boolean' }
        @{ Path = 'Scope'; Kind = 'Section' }
        @{ Path = 'Scope.MaxAddresses'; Kind = 'Integer'; Minimum = 1; Maximum = 16777216 }
        @{ Path = 'Icmp'; Kind = 'Section' }
        @{ Path = 'Icmp.Method'; Kind = 'Choice'; Values = @('PingAsync', 'Ping', 'TestConnection') }
        @{ Path = 'Icmp.TimeoutMs'; Kind = 'Integer'; Minimum = 100; Maximum = 60000 }
        @{ Path = 'Icmp.ThrottleLimit'; Kind = 'Integer'; Minimum = 1; Maximum = 1024 }
        @{ Path = 'Arp'; Kind = 'Section' }
        @{ Path = 'Arp.Enabled'; Kind = 'Boolean' }
        @{ Path = 'Snmp'; Kind = 'Section' }
        @{ Path = 'Snmp.Port'; Kind = 'Integer'; Minimum = 1; Maximum = 65535 }
        @{ Path = 'Snmp.ProbeTimeoutMs'; Kind = 'Integer'; Minimum = 100; Maximum = 60000 }
        @{ Path = 'Snmp.ProbeThrottleLimit'; Kind = 'Integer'; Minimum = 1; Maximum = 256 }
        @{ Path = 'Snmp.TimeoutMs'; Kind = 'Integer'; Minimum = 100; Maximum = 60000 }
        @{ Path = 'Snmp.Retries'; Kind = 'Integer'; Minimum = 0; Maximum = 10 }
        @{ Path = 'Snmp.BackoffBaseMs'; Kind = 'Integer'; Minimum = 0; Maximum = 10000 }
        @{ Path = 'Snmp.MaxRepetitions'; Kind = 'Integer'; Minimum = 1; Maximum = 100 }
        @{ Path = 'Snmp.ThrottleLimit'; Kind = 'Integer'; Minimum = 1; Maximum = 256 }
        @{ Path = 'Snmp.DeviceTimeBudgetSeconds'; Kind = 'Integer'; Minimum = 1; Maximum = 3600 }
        @{ Path = 'Snmp.DiscoveryPasses'; Kind = 'Integer'; Minimum = 1; Maximum = 5 }
        @{ Path = 'Topology'; Kind = 'Section' }
        @{ Path = 'Topology.CoreDevices'; Kind = 'NameList' }
        @{ Path = 'Storage'; Kind = 'Section' }
        @{ Path = 'Storage.Backend'; Kind = 'Choice'; Values = @('Json') }
        @{ Path = 'Storage.SnapshotRetention'; Kind = 'Integer'; Minimum = 0; Maximum = 100000 }
        @{ Path = 'Logging'; Kind = 'Section' }
        @{ Path = 'Logging.Level'; Kind = 'Choice'; Values = @('Debug', 'Information', 'Warning', 'Error') }
        @{ Path = 'Logging.RetentionDays'; Kind = 'Integer'; Minimum = 1; Maximum = 3650 }
        @{ Path = 'Report'; Kind = 'Section' }
        @{ Path = 'Report.Formats'; Kind = 'ChoiceList'; Values = @('Html', 'Csv') }
        @{ Path = 'Diff'; Kind = 'Section' }
        @{ Path = 'Diff.Properties'; Kind = 'ChoiceList'; Values = @('Name', 'Model', 'Description', 'SerialNumber', 'IpAddresses', 'MacAddresses', 'Interfaces', 'Level', 'Neighbors', 'SnmpReachable') }
    )) {
    $script:MiraConfigurationRule[$rule.Path] = $rule
}

function Test-MiraConfiguration {
    <#
    .SYNOPSIS
        Checks the types and ranges of a MIRA configuration.

    .DESCRIPTION
        Checks every key of a configuration hashtable against the rules of plan section 5.11 and
        returns $true when all values are valid. The configuration may be partial, as in a user's
        mira.config.psd1: keys that are left out are not checked, because the defaults fill them.

        Each invalid value writes a non-terminating CONFIG_INVALID error whose message starts with
        the full key path, for example "Snmp.TimeoutMs must be between 100 and 60000, got 0", and
        whose TargetObject is that key path. Every invalid key is reported, not only the first.

        A key that MIRA does not know writes a warning with its full key path and does not make
        the configuration invalid. Merge-MiraConfiguration leaves such keys out.

        Whole numbers must be Int32 or Int64 values: text such as '2000' and numbers with a
        fraction are invalid. A list setting also accepts a single value.

        Messages show text from the file only for choices and lists, where it helps to find the
        typo, with control characters replaced by '?' and cut to 40 characters. Text given where a
        number, a Boolean or a section belongs is named by its type only, so a secret in the wrong
        place does not show up. Unknown keys are named by their path, never with their value.

    .PARAMETER Configuration
        The configuration to check, as Import-PowerShellDataFile returns it.

    .PARAMETER Source
        The file the configuration came from. Warnings name it.

    .EXAMPLE
        Test-MiraConfiguration -Configuration @{ Snmp = @{ TimeoutMs = 0 } }

        Writes the error "Snmp.TimeoutMs must be between 100 and 60000, got 0" and returns $false.

    .EXAMPLE
        $settings = Import-PowerShellDataFile -LiteralPath $path
        Test-MiraConfiguration -Configuration $settings -Source $path -ErrorAction SilentlyContinue -ErrorVariable configErrors

        Checks a user's configuration file and collects the errors in $configErrors.

    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.IDictionary] $Configuration,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string] $Source
    )

    # Quotes text from the file for a message: control characters become '?', so no escape
    # sequence reaches the terminal, and long text is cut to 40 characters. \p{C} also matches
    # surrogate halves, so an emoji becomes '??' and the cut can never split one.
    [scriptblock] $quote = {
        param([string] $Text)
        [string] $clean = [regex]::Replace($Text, '\p{C}', '?')
        if ($clean.Length -gt 40) {
            $clean = $clean.Substring(0, 40) + '...'
        }
        "'$clean'"
    }

    # Describes a value of the wrong type. Text is named only by its type: a secret put in the
    # wrong place, such as a community, must not show up in the error or in a log.
    [scriptblock] $describe = {
        param([AllowNull()] [object] $Value)
        if ($null -eq $Value) {
            return Get-MiraString -Key 'CONFIG_INVALID' -Case 'ValueNull'
        }
        [string] $typeName = $Value.GetType().Name
        if ($Value -is [string]) {
            return Get-MiraString -Key 'CONFIG_INVALID' -Case 'ValueText' -ArgumentList $typeName
        }
        if ($Value -is [System.Collections.IDictionary]) {
            return Get-MiraString -Key 'CONFIG_INVALID' -Case 'ValueSection' -ArgumentList $typeName
        }
        if ($Value -is [System.Collections.IList]) {
            return Get-MiraString -Key 'CONFIG_INVALID' -Case 'ValueList' -ArgumentList $typeName
        }
        if ($Value -is [bool] -or $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) {
            return Get-MiraString -Key 'CONFIG_INVALID' -Case 'ValueScalar' -ArgumentList "$Value", $typeName
        }
        # Anything else, such as a script block, is named by its type: its text could hold a secret.
        Get-MiraString -Key 'CONFIG_INVALID' -Case 'ValueOther' -ArgumentList $typeName
    }

    [bool] $valid = $true
    $pending = [System.Collections.Generic.Queue[object]]::new()
    $pending.Enqueue(@{ Prefix = ''; Section = $Configuration })

    while ($pending.Count -gt 0) {
        [hashtable] $item = $pending.Dequeue()
        foreach ($key in @($item.Section.Keys)) {
            [string] $userPath = $item.Prefix + $key
            [hashtable] $rule = $null
            if (-not $script:MiraConfigurationRule.TryGetValue($userPath, [ref]$rule)) {
                # CONFIG_UNKNOWN_KEY: Write-MiraLog (P1.4) will log it and mirror it to the warning stream.
                [string] $warningText = if ($Source) {
                    Get-MiraString -Key 'CONFIG_UNKNOWN_KEY' -Case 'InFile' -ArgumentList (& $quote -Text $userPath), $Source
                } else {
                    Get-MiraString -Key 'CONFIG_UNKNOWN_KEY' -ArgumentList (& $quote -Text $userPath)
                }
                Write-Warning -Message "$warningText $(Get-MiraString -Key 'CONFIG_UNKNOWN_KEY' -Part Remediation)"
                continue
            }

            [string] $path = $rule.Path
            [object] $value = $item.Section[$key]
            # The CONFIG_INVALID error record when the value breaks the rule.
            [System.Management.Automation.ErrorRecord] $problem = $null
            switch ($rule.Kind) {
                'Section' {
                    if ($value -is [System.Collections.IDictionary]) {
                        $pending.Enqueue(@{ Prefix = "$path."; Section = $value })
                    } else {
                        $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'NotSection' -ArgumentList $path, (& $describe -Value $value) -Category InvalidData -TargetObject $path
                    }
                }
                'Integer' {
                    if ($value -isnot [int] -and $value -isnot [long]) {
                        $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'NotInteger' -ArgumentList $path, (& $describe -Value $value) -Category InvalidData -TargetObject $path
                    } elseif ($value -lt $rule.Minimum -or $value -gt $rule.Maximum) {
                        $problem = if ($rule.Minimum -eq $rule.Maximum) {
                            New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'IntegerNotExact' -ArgumentList $path, "$($rule.Minimum)", "$value" -Category InvalidData -TargetObject $path
                        } else {
                            New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'IntegerOutOfRange' -ArgumentList $path, "$($rule.Minimum)", "$($rule.Maximum)", "$value" -Category InvalidData -TargetObject $path
                        }
                    }
                }
                'Boolean' {
                    if ($value -isnot [bool]) {
                        $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'NotBoolean' -ArgumentList $path, (& $describe -Value $value) -Category InvalidData -TargetObject $path
                    }
                }
                'Choice' {
                    if ($value -isnot [string] -or $rule.Values -notcontains $value) {
                        [string] $shown = if ($value -is [string]) { & $quote -Text $value } else { & $describe -Value $value }
                        $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'NotChoice' -ArgumentList $path, ($rule.Values -join ', '), $shown -Category InvalidData -TargetObject $path
                    }
                }
                'ChoiceList' {
                    [object[]] $entries = @($value)
                    if ($entries.Count -eq 0) {
                        $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'ChoiceListEmpty' -ArgumentList $path, ($rule.Values -join ', ') -Category InvalidData -TargetObject $path
                        break
                    }
                    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    foreach ($entry in $entries) {
                        if ($entry -isnot [string] -or $rule.Values -notcontains $entry) {
                            [string] $shown = if ($entry -is [string]) { & $quote -Text $entry } else { & $describe -Value $entry }
                            $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'ChoiceListInvalid' -ArgumentList $path, ($rule.Values -join ', '), $shown -Category InvalidData -TargetObject $path
                            break
                        }
                        if (-not $seen.Add($entry)) {
                            $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'ChoiceListRepeated' -ArgumentList $path, (& $quote -Text $entry) -Category InvalidData -TargetObject $path
                            break
                        }
                    }
                }
                'NameList' {
                    foreach ($entry in @($value)) {
                        if ($entry -isnot [string] -or [string]::IsNullOrWhiteSpace($entry)) {
                            [string] $shown = if ($entry -is [string]) { & $quote -Text $entry } else { & $describe -Value $entry }
                            $problem = New-MiraErrorRecord -EventCode 'CONFIG_INVALID' -Case 'NameListInvalid' -ArgumentList $path, $shown -Category InvalidData -TargetObject $path
                            break
                        }
                    }
                }
                default {
                    throw [System.Diagnostics.UnreachableException]::new("Configuration rule '$path' has the unknown kind '$($rule.Kind)'.")
                }
            }

            if ($null -ne $problem) {
                $valid = $false
                Write-Error -ErrorRecord $problem
            }
        }
    }

    $valid
}
