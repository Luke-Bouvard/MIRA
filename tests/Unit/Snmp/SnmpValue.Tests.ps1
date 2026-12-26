# Tests of the helpers that the SNMP parsers share (P3.2): the table reader, the converters of one
# value and the log entry for values that cannot be read.

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'

    # Runs a converter with a new list of decode errors, and returns the value and that list.
    function Invoke-TestConverter {
        param([string] $Name, [hashtable] $Parameters)
        InModuleScope $MiraModuleName -Parameters @{ Name = $Name; Parameters = $Parameters } {
            param([string] $Name, [hashtable] $Parameters)
            $decodeErrors = [ordered]@{}
            $value = & $Name @Parameters -Column 'test' -DecodeError $decodeErrors
            [pscustomobject]@{ Value = $value; Errors = @($decodeErrors.Values) }
        }
    }
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'ConvertTo-MiraSnmpTable' {
    It 'reads columns by index and a scalar under the empty index, and ignores other OIDs' {
        InModuleScope $MiraModuleName {
            $varbinds = @(
                New-MiraTestVarbind -Oid '1.3.1.0' -Text 'scalar'
                New-MiraTestVarbind -Oid '1.3.2.1.5' -Text 'five'
                New-MiraTestVarbind -Oid '1.3.2.10.5' -Text 'other column'
                New-MiraTestVarbind -Oid '1.3.2.1.198.18.1.1' -Text 'long index'
                New-MiraTestVarbind -Oid '1.3' -Text 'short'
            )

            $table = ConvertTo-MiraSnmpTable -Varbind $varbinds -Oid @{ scalar = '1.3.1.0'; column = '1.3.2.1' } -Column 'scalar', 'column'

            Assert-MiraTestSequence -Actual @($table.Keys | Sort-Object) -Expected @('', '198.18.1.1', '5')
            $table['']['scalar'].Text | Should-Be 'scalar'
            $table['5']['column'].Text | Should-Be 'five'
        }
    }

    It 'treats <_> as no value' -ForEach @('Null', 'NoSuchObject', 'NoSuchInstance', 'EndOfMibView') {
        InModuleScope $MiraModuleName -Parameters @{ Type = $_ } {
            param([string] $Type)
            $table = ConvertTo-MiraSnmpTable -Varbind (New-MiraTestVarbind -Oid '1.3.1.0' -Type $Type) -Oid @{ scalar = '1.3.1.0' } -Column 'scalar'

            $table.Count | Should-Be 0
        }
    }

    It 'fails as a MIRA bug for a column without an OID' {
        InModuleScope $MiraModuleName {
            { ConvertTo-MiraSnmpTable -Varbind @() -Oid @{} -Column 'sysName' } | Should-Throw -ExceptionType ([System.Diagnostics.UnreachableException])
        }
    }
}

Describe 'ConvertFrom-MiraSnmpText' {
    It 'returns $null for <Case>' -ForEach @(
        @{ Case = 'a missing value'; Hex = $null }
        @{ Case = 'empty text'; Hex = '' }
        @{ Case = 'only NUL bytes'; Hex = '0000' }
    ) {
        $varbind = if ($null -eq $Hex) { $null } else { New-MiraTestVarbind -Hex $Hex }
        InModuleScope $MiraModuleName -Parameters @{ Varbind = $varbind } {
            param([object] $Varbind)
            ConvertFrom-MiraSnmpText -Varbind $Varbind | Should-BeNull
        }
    }

    It 'keeps a NUL byte and spaces inside the text' {
        InModuleScope $MiraModuleName {
            $text = ConvertFrom-MiraSnmpText -Varbind (New-MiraTestVarbind -Hex '610062200000')

            [string]::Equals($text, "a`0b ", [System.StringComparison]::Ordinal) | Should-BeTrue
        }
    }

    It 'keeps a text of <Length> characters whole' -ForEach @(
        @{ Length = 255 }
        @{ Length = 4096 }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Length = $Length } {
            param([int] $Length)
            ConvertFrom-MiraSnmpText -Varbind (New-MiraTestVarbind -Text ('x' * $Length)) | Should-Be ('x' * $Length)
        }
    }

    It 'cuts a longer text at 4096 characters and shows that with three dots' {
        InModuleScope $MiraModuleName {
            ConvertFrom-MiraSnmpText -Varbind (New-MiraTestVarbind -Text ('x' * 65000)) | Should-Be (('x' * 4096) + '...')
        }
    }

    It 'does not cut a character of two UTF-16 units in half' {
        InModuleScope $MiraModuleName {
            $text = ('x' * 4095) + [char]::ConvertFromUtf32(0x1F600) + 'yy'

            ConvertFrom-MiraSnmpText -Varbind (New-MiraTestVarbind -Text $text) | Should-Be (('x' * 4095) + '...')
        }
    }
}

Describe 'ConvertFrom-MiraSnmpNumber' {
    It 'reads <Text> (<Type>)' -ForEach @(
        @{ Type = 'Integer32'; Text = '0' }
        @{ Type = 'Gauge32'; Text = '4294967295' }
        @{ Type = 'Unsigned32'; Text = '7' }
        @{ Type = 'TimeTicks'; Text = '100' }
    ) {
        $parameters = @{ Varbind = (New-MiraTestVarbind -Type $Type -Text $Text); Minimum = 0; Maximum = 4294967295 }

        $result = Invoke-TestConverter -Name 'ConvertFrom-MiraSnmpNumber' -Parameters $parameters

        $result.Value | Should-Be ([long]$Text)
        Should-HaveType -Actual $result.Value -Expected ([long])
        $result.Errors.Count | Should-Be 0
    }

    It 'gives $null and a decode error for <Text> (<Type>)' -ForEach @(
        @{ Type = 'Integer32'; Text = '-1' }
        @{ Type = 'Integer32'; Text = '101' }
        @{ Type = 'Integer32'; Text = '' }
        @{ Type = 'OctetString'; Text = '5' }
        @{ Type = 'Counter64'; Text = '18446744073709551615' }
    ) {
        $parameters = @{ Varbind = (New-MiraTestVarbind -Type $Type -Text $Text); Minimum = 0; Maximum = 100 }

        $result = Invoke-TestConverter -Name 'ConvertFrom-MiraSnmpNumber' -Parameters $parameters

        $result.Value | Should-BeNull
        $result.Errors.Count | Should-Be 1
        $result.Errors[0].Value | Should-Be $Text
    }

    It 'gives $null without a decode error for a missing value' {
        $result = Invoke-TestConverter -Name 'ConvertFrom-MiraSnmpNumber' -Parameters @{ Varbind = $null; Minimum = 0; Maximum = 1 }

        $result.Value | Should-BeNull
        $result.Errors.Count | Should-Be 0
    }

    It 'shortens a long bad value to 64 characters' {
        $parameters = @{ Varbind = (New-MiraTestVarbind -Text ('x' * 500)); Minimum = 0; Maximum = 1 }

        $result = Invoke-TestConverter -Name 'ConvertFrom-MiraSnmpNumber' -Parameters $parameters

        $result.Errors[0].Value | Should-Be (('x' * 64) + '...')
    }
}

Describe 'ConvertFrom-MiraSnmpMacAddress' {
    It 'reads <Case> as <Expected>, without a decode error' -ForEach @(
        @{ Case = 'six bytes'; Hex = '00005E0053A5'; Expected = '00005e0053a5' }
        @{ Case = 'all zeros'; Hex = '000000000000'; Expected = '000000000000' }
        @{ Case = 'the text 00-00-5E-00-53-A5'; Hex = '30302D30302D35452D30302D35332D4135'; Expected = '00005e0053a5' }
        @{ Case = 'the text 0:0:5e:0:53:a5 with a NUL byte'; Hex = '303A303A35653A303A35333A613500'; Expected = '00005e0053a5' }
        @{ Case = 'no bytes'; Hex = ''; Expected = $null }
        @{ Case = 'an 8-byte address'; Hex = '00005E00530000A2'; Expected = $null }
        @{ Case = 'a 20-byte InfiniBand address'; Hex = '0000000000000000000000000000000000000001'; Expected = $null }
    ) {
        $result = Invoke-TestConverter -Name 'ConvertFrom-MiraSnmpMacAddress' -Parameters @{ Varbind = (New-MiraTestVarbind -Hex $Hex) }

        $result.Value | Should-Be $Expected
        $result.Errors.Count | Should-Be 0
    }

    It 'with -MacOnly gives $null and a decode error with the bytes for <Case>' -ForEach @(
        @{ Case = 'an 8-byte address'; Hex = '00005E00530000A2' }
        @{ Case = 'text that is no address'; Hex = '6E6F2061646472657373' }
    ) {
        $result = Invoke-TestConverter -Name 'ConvertFrom-MiraSnmpMacAddress' -Parameters @{ Varbind = (New-MiraTestVarbind -Hex $Hex); MacOnly = $true }

        $result.Value | Should-BeNull
        $result.Errors.Count | Should-Be 1
        $result.Errors[0].Value | Should-Be $Hex
    }

    It 'with -MacOnly still reads <Case> without a decode error' -ForEach @(
        @{ Case = 'six bytes'; Hex = '00005E0053A5'; Expected = '00005e0053a5' }
        @{ Case = 'no bytes'; Hex = ''; Expected = $null }
    ) {
        $result = Invoke-TestConverter -Name 'ConvertFrom-MiraSnmpMacAddress' -Parameters @{ Varbind = (New-MiraTestVarbind -Hex $Hex); MacOnly = $true }

        $result.Value | Should-Be $Expected
        $result.Errors.Count | Should-Be 0
    }
}

Describe 'Write-MiraSnmpDecodeError' {
    It 'logs one warning per column with the address as target' {
        InModuleScope $MiraModuleName {
            Mock -CommandName Write-MiraLog
            $decodeErrors = @(
                [pscustomobject]@{ Column = 'ifType'; Value = '0'; Count = 2 }
                [pscustomobject]@{ Column = 'ifOperStatus'; Value = '9'; Count = 1 }
            )

            Write-MiraSnmpDecodeError -Address '198.18.1.11' -DecodeError $decodeErrors

            Should -Invoke -CommandName Write-MiraLog -Times 2 -Exactly
            Should -Invoke -CommandName Write-MiraLog -Times 1 -Exactly -ParameterFilter {
                $EventCode -eq 'SNMP_DECODE_ERROR' -and $Case -eq 'Value' -and $Target -eq '198.18.1.11' -and $Provider -eq 'Snmp' -and
                ($ArgumentList -join '|') -eq '198.18.1.11|ifType|0|2'
            }
        }
    }

    It 'shows a readable warning with control characters escaped' {
        InModuleScope $MiraModuleName {
            $decodeErrors = @([pscustomobject]@{ Column = 'ifType'; Value = "$([char]0x1B)[2J"; Count = 1 })

            Write-MiraSnmpDecodeError -Address '198.18.1.11' -DecodeError $decodeErrors -WarningVariable 'warnings' -WarningAction SilentlyContinue

            @($warnings).Count | Should-Be 1
            "$warnings" | Should-MatchString 'ifType'
            "$warnings" | Should-MatchString '\\u001B'
        }
    }

    It 'logs nothing without decode errors' {
        InModuleScope $MiraModuleName {
            Mock -CommandName Write-MiraLog

            Write-MiraSnmpDecodeError -Address '198.18.1.11' -DecodeError @()

            Should -Invoke -CommandName Write-MiraLog -Times 0 -Exactly
        }
    }
}
