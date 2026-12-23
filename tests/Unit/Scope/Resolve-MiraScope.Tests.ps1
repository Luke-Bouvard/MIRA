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

Describe 'Resolve-MiraScope' {
    BeforeAll {
        function Get-TestScope {
            # Resolves a scope in the module. Returns the scope and its addresses as text.
            param([string[]] $Subnet, [string[]] $Exclude = @(), [int] $MaxAddressCount = 65536)
            InModuleScope $MiraModuleName -Parameters @{ Subnet = $Subnet; Exclude = $Exclude; MaxAddressCount = $MaxAddressCount } {
                param($Subnet, $Exclude, $MaxAddressCount)
                $scope = Resolve-MiraScope -Subnet $Subnet -Exclude $Exclude -MaxAddressCount $MaxAddressCount
                [pscustomobject]@{ Scope = $scope; Addresses = @(Get-MiraScopeAddress -Scope $scope) }
            }
        }
    }

    It 'builds a Mira.Scope with every property' {
        $scope = (Get-TestScope -Subnet '198.18.1.0/24' -Exclude '198.18.1.7').Scope

        $scope.PSObject.TypeNames[0] | Should-Be 'Mira.Scope'
        Assert-MiraTestSequence -Actual @($scope.PSObject.Properties.Name) -Expected @('Subnets', 'Exclude', 'Ranges', 'AddressCount')
        Assert-MiraTestSequence -Actual $scope.Subnets -Expected @('198.18.1.0/24')
        Assert-MiraTestSequence -Actual $scope.Exclude -Expected @('198.18.1.7')
        Should-HaveType -Actual $scope.Ranges -Expected ([object[]])
        Should-HaveType -Actual $scope.AddressCount -Expected ([long])
        $scope.AddressCount | Should-Be 253
    }

    It 'turns <Subnet> into <Count> addresses, <First> to <Last>' -ForEach @(
        @{ Subnet = '198.18.1.5'; Count = 1; First = '198.18.1.5'; Last = '198.18.1.5' }
        @{ Subnet = '198.18.1.5/32'; Count = 1; First = '198.18.1.5'; Last = '198.18.1.5' }
        @{ Subnet = '198.18.1.4/31'; Count = 2; First = '198.18.1.4'; Last = '198.18.1.5' }
        @{ Subnet = '198.18.1.4/30'; Count = 2; First = '198.18.1.5'; Last = '198.18.1.6' }
        @{ Subnet = '198.18.1.0/24'; Count = 254; First = '198.18.1.1'; Last = '198.18.1.254' }
        @{ Subnet = '198.18.0.0/16'; Count = 65534; First = '198.18.0.1'; Last = '198.18.255.254' }
    ) {
        $result = Get-TestScope -Subnet $Subnet

        $result.Scope.AddressCount | Should-Be $Count
        $result.Addresses.Count | Should-Be $Count
        $result.Addresses[0] | Should-Be $First
        $result.Addresses[-1] | Should-Be $Last
    }

    It 'sorts the addresses and counts overlapping subnets once' {
        $result = Get-TestScope -Subnet '198.18.1.4/30', '198.18.1.0/29', '198.18.0.9', '198.18.1.0/29'

        Assert-MiraTestSequence -Actual $result.Addresses -Expected @('198.18.0.9', '198.18.1.1', '198.18.1.2', '198.18.1.3', '198.18.1.4', '198.18.1.5', '198.18.1.6')
        $result.Scope.AddressCount | Should-Be 7
    }

    It 'keeps the network and broadcast addresses between two adjacent subnets out' {
        $result = Get-TestScope -Subnet '198.18.1.0/30', '198.18.1.4/30'

        Assert-MiraTestSequence -Actual $result.Addresses -Expected @('198.18.1.1', '198.18.1.2', '198.18.1.5', '198.18.1.6')
    }

    It 'keeps a network address that is also given as a single address' {
        $result = Get-TestScope -Subnet '198.18.1.0/30', '198.18.1.0'

        Assert-MiraTestSequence -Actual $result.Addresses -Expected @('198.18.1.0', '198.18.1.1', '198.18.1.2')
    }

    It 'applies exclusions: <Reason>' -ForEach @(
        @{ Reason = 'one address in the middle'; Exclude = @('198.18.1.3'); Expected = @('198.18.1.1', '198.18.1.2', '198.18.1.4', '198.18.1.5', '198.18.1.6') }
        @{ Reason = 'the first and the last address'; Exclude = @('198.18.1.6', '198.18.1.1'); Expected = @('198.18.1.2', '198.18.1.3', '198.18.1.4', '198.18.1.5') }
        @{ Reason = 'a whole subnet, with its own network and broadcast address'; Exclude = @('198.18.1.4/30'); Expected = @('198.18.1.1', '198.18.1.2', '198.18.1.3') }
        @{ Reason = 'exclusions that overlap'; Exclude = @('198.18.1.2/31', '198.18.1.0/30', '198.18.1.5'); Expected = @('198.18.1.4', '198.18.1.6') }
        @{ Reason = 'an exclusion outside the scope'; Exclude = @('198.18.9.0/24'); Expected = @('198.18.1.1', '198.18.1.2', '198.18.1.3', '198.18.1.4', '198.18.1.5', '198.18.1.6') }
        @{ Reason = 'everything'; Exclude = @('198.18.0.0/16'); Expected = @() }
    ) {
        $result = Get-TestScope -Subnet '198.18.1.0/29' -Exclude $Exclude

        Assert-MiraTestSequence -Actual $result.Addresses -Expected $Expected
        $result.Scope.AddressCount | Should-Be @($Expected).Count
        Should-HaveType -Actual $result.Scope.Ranges -Expected ([object[]])
    }

    It 'applies one exclusion to several subnets' {
        $result = Get-TestScope -Subnet '198.18.1.0/30', '198.18.2.0/30', '198.18.3.0/30' -Exclude '198.18.1.2/31', '198.18.2.0/24'

        Assert-MiraTestSequence -Actual $result.Addresses -Expected @('198.18.1.1', '198.18.3.1', '198.18.3.2')
    }

    It 'has no exclusions by default' {
        $scope = InModuleScope $MiraModuleName { Resolve-MiraScope -Subnet '198.18.1.0/30' -MaxAddressCount 2 }

        Should-HaveType -Actual $scope.Exclude -Expected ([string[]])
        $scope.Exclude.Count | Should-Be 0
    }

    Context 'The size limit' {
        It 'accepts a scope of exactly the limit' {
            (Get-TestScope -Subnet '198.18.1.0/24' -MaxAddressCount 254).Scope.AddressCount | Should-Be 254
        }

        It 'counts the addresses that are left after the exclusions' {
            (Get-TestScope -Subnet '198.18.1.0/24' -Exclude '198.18.1.128/25' -MaxAddressCount 127).Scope.AddressCount | Should-Be 127
        }

        It 'fails with SCOPE_TOO_LARGE above the limit and tells how to raise it' {
            $failure = InModuleScope $MiraModuleName {
                try { Resolve-MiraScope -Subnet '198.18.1.0/24' -MaxAddressCount 253 } catch { $_ }
            }

            $failure.FullyQualifiedErrorId | Should-Be 'SCOPE_TOO_LARGE,Resolve-MiraScope'
            $failure.CategoryInfo.Category | Should-Be 'LimitsExceeded'
            $failure.Exception.Message | Should-BeLikeString '*254 addresses*limit of 253*'
            $failure.ErrorDetails.RecommendedAction | Should-BeLikeString '*-Exclude*@{ Scope = @{ MaxAddresses = 254 } }*'
        }

        It 'does not suggest a limit that the configuration refuses' {
            $highest = InModuleScope $MiraModuleName { (Get-Command -Name 'Resolve-MiraScope').Parameters['MaxAddressCount'].Attributes.Where({ $_ -is [System.Management.Automation.ValidateRangeAttribute] })[0].MaxRange }
            $failure = InModuleScope $MiraModuleName {
                try { Resolve-MiraScope -Subnet '0.0.0.0/1' -MaxAddressCount 65536 } catch { $_ }
            }

            $failure.FullyQualifiedErrorId | Should-Be 'SCOPE_TOO_LARGE,Resolve-MiraScope'
            $failure.Exception.Message | Should-BeLikeString '*2147483646 addresses*'
            $failure.ErrorDetails.RecommendedAction.Contains('MaxAddresses =') | Should-BeFalse
            $failure.ErrorDetails.RecommendedAction | Should-BeLikeString "*cannot be higher than $highest.*"
        }

        It 'uses the highest limit that Test-MiraConfiguration accepts' {
            $highest = InModuleScope $MiraModuleName { (Get-Command -Name 'Resolve-MiraScope').Parameters['MaxAddressCount'].Attributes.Where({ $_ -is [System.Management.Automation.ValidateRangeAttribute] })[0].MaxRange }
            $problems = InModuleScope $MiraModuleName -Parameters @{ Highest = $highest } {
                param($Highest)
                foreach ($value in @($Highest, ($Highest + 1))) {
                    $path = Join-Path -Path $env:MIRA_HOME -ChildPath "limit-$value.psd1"
                    $null = [System.IO.Directory]::CreateDirectory($env:MIRA_HOME)
                    [System.IO.File]::WriteAllText($path, "@{ Scope = @{ MaxAddresses = $value } }")
                    try { $null = Get-MiraConfiguration -ConfigPath $path; 'accepted' } catch { 'refused' }
                }
            }

            Assert-MiraTestSequence -Actual $problems -Expected @('accepted', 'refused')
        }

        It 'returns no scope when no try surrounds the call' {
            $result = Invoke-MiraInNewProcess -Command '$scope = Resolve-MiraScope -Subnet "198.18.1.0/24" -MaxAddressCount 1; "scope: $($null -ne $scope)"'

            $result.Output | Should-Be 'scope: False'
            $result.ErrorId | Should-Be 'SCOPE_TOO_LARGE,Resolve-MiraScope'
        }
    }

    Context 'Invalid input' {
        It 'fails the validation of <Parameter> with an example' -ForEach @(
            @{ Parameter = 'Subnet'; Arguments = @{ Subnet = @('198.18.1.0/24', '198.18.1.0/33') } }
            @{ Parameter = 'Subnet'; Arguments = @{ Subnet = @('') } }
            @{ Parameter = 'Exclude'; Arguments = @{ Subnet = @('198.18.1.0/24'); Exclude = @('198.18.1.1-198.18.1.9') } }
        ) {
            $failure = InModuleScope $MiraModuleName -Parameters @{ Arguments = $Arguments } {
                param($Arguments)
                try { Resolve-MiraScope @Arguments -MaxAddressCount 65536 } catch { $_ }
            }

            $failure.FullyQualifiedErrorId | Should-Be 'ParameterArgumentValidationError,Resolve-MiraScope'
            $failure.Exception.Message | Should-BeLikeString "*parameter '$Parameter'*is not an IPv4 subnet or address*10.0.0.0/24*"
        }

        It 'refuses a multicast address as a subnet' {
            $failure = InModuleScope $MiraModuleName { try { Resolve-MiraScope -Subnet '198.18.1.5', '224.0.0.1' -MaxAddressCount 65536 } catch { $_ } }

            $failure.FullyQualifiedErrorId | Should-Be 'ParameterArgumentValidationError,Resolve-MiraScope'
            $failure.Exception.Message | Should-BeLikeString "*parameter 'Subnet'*224.0.0.1*"
        }

        It 'accepts multicast addresses as an exclusion' {
            (Get-TestScope -Subnet '198.18.1.5' -Exclude '224.0.0.0/4').Scope.AddressCount | Should-Be 1
        }

        It 'returns no scope when an exclusion is not valid and no try surrounds the call' {
            $result = Invoke-MiraInNewProcess -Command '$scope = Resolve-MiraScope -Subnet "198.18.1.0/24" -Exclude "198.18.1.5/24" -MaxAddressCount 65536; "scope: $($null -ne $scope)"'

            $result.Output | Should-Be 'scope: False'
            $result.ErrorId | Should-Be 'ParameterArgumentValidationError,Resolve-MiraScope'
        }

        It 'returns no scope when the exclusions cannot be applied and no try surrounds the call' {
            # A failure inside the function must never leave a scope without its exclusions.
            $result = Invoke-MiraInNewProcess -Command 'function script:Merge-MiraAddressRange { [CmdletBinding()] param($Range) if (@($Range).Count -eq 1) { $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("test"), "TEST_FAILURE", "NotSpecified", $null)) } $Range }; $scope = Resolve-MiraScope -Subnet "198.18.1.0/30", "198.18.2.0/30" -Exclude "198.18.1.1" -MaxAddressCount 65536; "scope: $($null -ne $scope)"'

            $result.Output | Should-Be 'scope: False'
            $result.ErrorId | Should-BeLikeString 'TEST_FAILURE*'
        }
    }

    Context 'Silenced errors' {
        It 'returns no scope for any refusal under SilentlyContinue and Ignore' {
            $result = Invoke-MiraInNewProcess -Command 'foreach ($preference in @("SilentlyContinue", "Ignore")) { foreach ($case in @(@{ Subnet = "198.18.1.5/24" }, @{ Subnet = "198.18.1.0/24"; Exclude = "198.18.1.5/24" }, @{ Subnet = "198.18.0.0/16" })) { $scope = $null; $scope = Resolve-MiraScope @case -MaxAddressCount 300 -ErrorAction $preference; $null -eq $scope } }'

            $result.Output | Should-Be 'True True True True True True'
        }
    }

    Context 'The log entry' {
        It 'logs once how many addresses the exclusions leave out' {
            InModuleScope $MiraModuleName {
                Mock Write-MiraLog
                $null = Resolve-MiraScope -Subnet '198.18.1.0/24' -Exclude '198.18.1.0/25', '198.18.1.200' -MaxAddressCount 65536

                Should -Invoke Write-MiraLog -Times 1 -Exactly
                # 198.18.1.0 is no target, so 127 of the 128 addresses of the /25 count, plus one.
                Should -Invoke Write-MiraLog -Times 1 -Exactly -ParameterFilter { $EventCode -eq 'SCOPE_EXCLUDED' -and $ArgumentList[0] -eq 128 -and $ArgumentList[1] -eq 126 }
            }
        }

        It 'logs nothing without exclusions' {
            InModuleScope $MiraModuleName {
                Mock Write-MiraLog
                $null = Resolve-MiraScope -Subnet '198.18.1.0/24' -MaxAddressCount 65536

                Should -Invoke Write-MiraLog -Times 0 -Exactly
            }
        }

        It 'shows the entry in the verbose stream' {
            $verbose = InModuleScope $MiraModuleName {
                Resolve-MiraScope -Subnet '198.18.1.0/24' -Exclude '198.18.1.7' -MaxAddressCount 65536 -Verbose 4>&1 | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] }
            }

            "$verbose" | Should-BeLikeString '*left out of the scan: 1.*left to scan: 253.*'
        }
    }
}
