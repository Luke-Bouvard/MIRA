BeforeDiscovery {
    # Every script of the module, listed at discovery for -ForEach. Workers in Private/Workers are
    # included (plan section 5.10): they cannot call Get-MiraString, so they hold no text for the
    # user at all and only enqueue event codes and arguments.
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $moduleRoot = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$(Get-MiraTestModuleName)"
    $folders = @(
        foreach ($folder in @('Private', 'Providers', 'Storage', 'Public')) {
            [string] $path = Join-Path -Path $moduleRoot -ChildPath $folder
            if (Test-Path -LiteralPath $path -PathType Container) {
                $path
            }
        }
    )
    $script:moduleScripts = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $folders -Filter '*.ps1' -File -Recurse)) {
            @{ Relative = [System.IO.Path]::GetRelativePath($moduleRoot, $file.FullName).Replace('\', '/') }
        }
    )
}

BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    Import-MiraTestModule
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:sourcePath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$(Get-MiraTestModuleName)"
    $script:catalog = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $sourcePath -ChildPath 'Data/events.psd1')
    $script:strings = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $sourcePath -ChildPath 'en-US/Mira.Strings.psd1')
    $script:eventCodePattern = '\A[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\z'

    # Every script of the module, parsed once.
    $script:sourceFiles = @(
        foreach ($file in @(Get-ChildItem -LiteralPath $sourcePath -Include '*.ps1', '*.psm1' -File -Recurse)) {
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$parseErrors)
            [pscustomobject]@{
                Relative = [System.IO.Path]::GetRelativePath($sourcePath, $file.FullName).Replace('\', '/')
                Ast      = $ast
                Errors   = @($parseErrors)
            }
        }
    )

    function Get-SourceLocation {
        param($Node, $File)
        "$($File.Relative):$($Node.Extent.StartLineNumber)"
    }

    function Test-InsideFunction {
        # True when the node sits in the definition of the named function.
        param($Node, [string] $Name)
        for ($parent = $Node.Parent; $null -ne $parent; $parent = $parent.Parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $parent.Name -eq $Name) {
                return $true
            }
        }
        $false
    }

    function Get-ParameterArgument {
        # Returns the argument AST of a named parameter of a command, or $null.
        param([System.Management.Automation.Language.CommandAst] $Command, [string] $Name)
        $elements = $Command.CommandElements
        for ($index = 1; $index -lt $elements.Count; $index++) {
            $element = $elements[$index]
            if ($element -is [System.Management.Automation.Language.CommandParameterAst] -and $element.ParameterName -eq $Name) {
                if ($null -ne $element.Argument) {
                    return $element.Argument
                }
                if ($index + 1 -lt $elements.Count) {
                    return $elements[$index + 1]
                }
            }
        }
        $null
    }

    # Every call of Get-MiraString, New-MiraErrorRecord, Write-MiraLog and Write-MiraLogStream. The
    # functions that pass on the code and case they were given (New-MiraErrorRecord, Write-MiraLog,
    # Write-MiraLogStream, and Sync-MiraLog with the entries of the log queue) may name the key with
    # a variable or a splatted table. Their calls with a constant key are checked like all others.
    $script:forwardingFunctions = @('New-MiraErrorRecord', 'Write-MiraLog', 'Write-MiraLogStream', 'Sync-MiraLog')
    $script:usages = @(
        foreach ($file in $sourceFiles) {
            $calls = $file.Ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -in @('Get-MiraString', 'New-MiraErrorRecord', 'Write-MiraLog', 'Write-MiraLogStream')
                }, $true)
            foreach ($call in $calls) {
                $keyName = if ($call.GetCommandName() -eq 'Get-MiraString') { 'Key' } else { 'EventCode' }
                $keyAst = Get-ParameterArgument -Command $call -Name $keyName
                $caseAst = Get-ParameterArgument -Command $call -Name 'Case'
                $isForwarding = @($forwardingFunctions | Where-Object { Test-InsideFunction -Node $call -Name $_ }).Count -gt 0
                if ($isForwarding -and $keyAst -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    continue
                }
                [pscustomobject]@{
                    Command       = $call.GetCommandName()
                    Location      = Get-SourceLocation -Node $call -File $file
                    Key           = if ($keyAst -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $keyAst.Value } else { $null }
                    Case          = if ($caseAst -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $caseAst.Value } else { $null }
                    IsConstant    = $keyAst -is [System.Management.Automation.Language.StringConstantExpressionAst] -and ($null -eq $caseAst -or $caseAst -is [System.Management.Automation.Language.StringConstantExpressionAst])
                }
            }

            # Every log entry written as a table with an EventCode key, as workers queue them (plan
            # section 5.6). Outside the forwarding functions, its code and case are constant text too.
            $tables = $file.Ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.HashtableAst] -and
                    @($node.KeyValuePairs | Where-Object { $_.Item1.Extent.Text -eq 'EventCode' }).Count -gt 0
                }, $true)
            foreach ($table in $tables) {
                if (@($forwardingFunctions | Where-Object { Test-InsideFunction -Node $table -Name $_ }).Count -gt 0) {
                    continue
                }
                $keyAst = $null
                $caseAst = $null
                foreach ($pair in $table.KeyValuePairs) {
                    # The value of a pair is a statement. A constant text is its only expression.
                    $value = $pair.Item2
                    if ($value -is [System.Management.Automation.Language.PipelineAst] -and $null -ne $value.GetPureExpression()) {
                        $value = $value.GetPureExpression()
                    }
                    if ($pair.Item1.Extent.Text -eq 'EventCode') {
                        $keyAst = $value
                    } elseif ($pair.Item1.Extent.Text -eq 'Case') {
                        $caseAst = $value
                    }
                }
                [pscustomobject]@{
                    Command    = 'LogQueue'
                    Location   = Get-SourceLocation -Node $table -File $file
                    Key        = if ($keyAst -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $keyAst.Value } else { $null }
                    Case       = if ($caseAst -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $caseAst.Value } else { $null }
                    IsConstant = $keyAst -is [System.Management.Automation.Language.StringConstantExpressionAst] -and ($null -eq $caseAst -or $caseAst -is [System.Management.Automation.Language.StringConstantExpressionAst])
                }
            }
        }
    )

    # Every constant text in the module that looks like an event code or a strings key.
    $script:codeLiterals = @(
        foreach ($file in $sourceFiles) {
            $constants = $file.Ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $node.Value -cmatch $eventCodePattern
                }, $true)
            foreach ($constant in $constants) {
                [pscustomobject]@{ Value = $constant.Value; Location = Get-SourceLocation -Node $constant -File $file }
            }
        }
    )

    # Every text of the strings file with its place, for the format and shape checks.
    $script:texts = @(
        foreach ($key in $strings.Keys) {
            foreach ($part in @('Message', 'Remediation')) {
                if ($strings[$key].ContainsKey($part)) {
                    [pscustomobject]@{ Place = "$key.$part"; Text = $strings[$key][$part] }
                }
            }
            if ($strings[$key].ContainsKey('Cases')) {
                foreach ($case in $strings[$key]['Cases'].Keys) {
                    foreach ($part in @('Message', 'Remediation')) {
                        if ($strings[$key]['Cases'][$case].ContainsKey($part)) {
                            [pscustomobject]@{ Place = "$key.Cases.$case.$part"; Text = $strings[$key]['Cases'][$case][$part] }
                        }
                    }
                }
            }
        }
    )
}

AfterAll {
    Remove-Module -Name $MiraModuleName -Force -ErrorAction SilentlyContinue
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Event catalog and strings' {
    It 'parses every script of the module' {
        $broken = @($sourceFiles | Where-Object { $_.Errors.Count -gt 0 } | ForEach-Object { $_.Relative })

        Assert-MiraTestSequence -Actual $broken -Expected @()
    }

    It 'finds the calls of <Command>' -ForEach @(
        @{ Command = 'Get-MiraString' }
        @{ Command = 'New-MiraErrorRecord' }
        @{ Command = 'Write-MiraLog' }
        @{ Command = 'Write-MiraLogStream' }
        @{ Command = 'LogQueue' }
    ) {
        @($usages | Where-Object { $_.Command -eq $Command }).Count | Should-BeGreaterThan 0
    }

    It 'names the key and the case of every Get-MiraString, New-MiraErrorRecord, Write-MiraLog and Write-MiraLogStream call and every queued log entry as constant text' {
        $dynamic = @($usages | Where-Object { -not $_.IsConstant } | ForEach-Object { $_.Location })

        Assert-MiraTestSequence -Actual $dynamic -Expected @()
    }

    It 'uses only keys and cases that en-US/Mira.Strings.psd1 has' {
        $missing = @(
            foreach ($usage in @($usages | Where-Object { $_.IsConstant })) {
                if (-not $strings.ContainsKey($usage.Key)) {
                    "$($usage.Key) at $($usage.Location)"
                } elseif ($null -ne $usage.Case -and -not ($strings[$usage.Key].ContainsKey('Cases') -and $strings[$usage.Key]['Cases'].ContainsKey($usage.Case))) {
                    "$($usage.Key).$($usage.Case) at $($usage.Location)"
                }
            }
        )

        Assert-MiraTestSequence -Actual $missing -Expected @()
    }

    It 'uses only event codes that are in both Data/events.psd1 and the strings file' {
        $missing = @(
            foreach ($literal in $codeLiterals) {
                $isEvent = $literal.Value -notlike 'TEXT_*' -and $literal.Value -notlike 'ARGUMENT_*'
                if (-not $strings.ContainsKey($literal.Value) -or ($isEvent -and -not $catalog.ContainsKey($literal.Value))) {
                    "$($literal.Value) at $($literal.Location)"
                }
            }
        )

        Assert-MiraTestSequence -Actual $missing -Expected @()
    }

    It 'gives New-MiraErrorRecord, Write-MiraLog and Write-MiraLogStream only event codes, no TEXT_ or ARGUMENT_ keys' {
        $wrong = @($usages | Where-Object { $_.Command -ne 'Get-MiraString' -and -not $catalog.ContainsKey("$($_.Key)") } | ForEach-Object { $_.Location })

        Assert-MiraTestSequence -Actual $wrong -Expected @()
    }

    It 'holds the same event codes in Data/events.psd1 and the strings file' {
        $catalogCodes = @($catalog.Keys | Sort-Object)
        $stringCodes = @($strings.Keys | Where-Object { $_ -notlike 'TEXT_*' -and $_ -notlike 'ARGUMENT_*' } | Sort-Object)

        Assert-MiraTestSequence -Actual $stringCodes -Expected $catalogCodes
    }

    It 'uses every key and every case of the strings file' {
        $usedKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        $usedCases = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($usage in @($usages | Where-Object { $_.IsConstant })) {
            $null = $usedKeys.Add($usage.Key)
            if ($null -ne $usage.Case) {
                $null = $usedCases.Add("$($usage.Key).$($usage.Case)")
            }
        }
        foreach ($literal in $codeLiterals) {
            $null = $usedKeys.Add($literal.Value)
        }

        $unused = @(
            foreach ($key in $strings.Keys) {
                if (-not $usedKeys.Contains($key)) {
                    $key
                }
                if ($strings[$key].ContainsKey('Cases')) {
                    foreach ($case in $strings[$key]['Cases'].Keys) {
                        if (-not $usedCases.Contains("$key.$case")) {
                            "$key.$case"
                        }
                    }
                }
            }
        )

        Assert-MiraTestSequence -Actual @($unused | Sort-Object) -Expected @()
    }

    It 'gives every event code a level that the log knows' {
        $wrong = @($catalog.Keys | Where-Object { $catalog[$_] -cnotin @('Debug', 'Information', 'Warning', 'Error') })

        Assert-MiraTestSequence -Actual $wrong -Expected @()
    }

    It 'names event codes and strings keys in upper snake case' {
        $wrong = @(@($catalog.Keys) + @($strings.Keys) | Where-Object { $_ -cnotmatch $eventCodePattern })

        Assert-MiraTestSequence -Actual $wrong -Expected @()
    }

    It 'gives every entry a Message, every event and ARGUMENT_ entry a Remediation, and nothing else' {
        $wrong = @(
            foreach ($key in $strings.Keys) {
                $entry = $strings[$key]
                $allowed = @('Message', 'Remediation', 'Cases')
                $extra = @($entry.Keys | Where-Object { $_ -cnotin $allowed })
                if ($extra.Count -gt 0) {
                    "$key has $($extra -join ', ')"
                }
                if (-not ($entry['Message'] -is [string])) {
                    "$key has no Message"
                }
                if ($key -notlike 'TEXT_*' -and -not ($entry['Remediation'] -is [string])) {
                    "$key has no Remediation"
                }
                if ($key -like 'TEXT_*' -and $entry.ContainsKey('Remediation')) {
                    "$key is a TEXT_ entry with a Remediation"
                }
                if ($entry.ContainsKey('Cases')) {
                    foreach ($case in $entry['Cases'].Keys) {
                        $caseEntry = $entry['Cases'][$case]
                        if ($caseEntry -isnot [hashtable] -or -not ($caseEntry['Message'] -is [string])) {
                            "$key.$case has no Message"
                            continue
                        }
                        $caseExtra = @($caseEntry.Keys | Where-Object { $_ -cnotin @('Message', 'Remediation') })
                        if ($caseExtra.Count -gt 0) {
                            "$key.$case has $($caseExtra -join ', ')"
                        }
                        if ($key -like 'TEXT_*' -and $caseEntry.ContainsKey('Remediation')) {
                            "$key.$case is a TEXT_ case with a Remediation"
                        }
                    }
                }
            }
        )

        Assert-MiraTestSequence -Actual $wrong -Expected @()
    }

    It 'has only texts that are not empty and are valid format strings' {
        $arguments = [object[]]@(0..9 | ForEach-Object { "arg$_" })
        $wrong = @(
            foreach ($item in $texts) {
                if ([string]::IsNullOrWhiteSpace($item.Text)) {
                    "$($item.Place) is empty"
                    continue
                }
                try {
                    $null = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, $item.Text, $arguments)
                } catch [System.FormatException] {
                    "$($item.Place): $($_.Exception.Message)"
                }
            }
        )

        Assert-MiraTestSequence -Actual $wrong -Expected @()
    }
}

Describe 'User-facing text in the module code' {
    It 'keeps user-facing text out of <Relative>' -ForEach $moduleScripts {
        $Ast = @($sourceFiles | Where-Object { $_.Relative -eq $Relative })[0].Ast
        # Text of two or more words. Allowed inline (plan section 5.10): Write-Verbose and Write-Debug
        # messages, validation messages of private functions and other attribute arguments, and the
        # message of an UnreachableException, which only a MIRA bug can raise.
        $wordPattern = '\p{L}{2,} +\p{L}{2,}'
        $nodes = $Ast.FindAll({
                param($node)
                if ($node -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    return $node.Value -match $wordPattern
                }
                if ($node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                    # Only the literal parts: code in $(...) is checked as its own nodes.
                    $literal = $node.Extent.Text
                    foreach ($nested in $node.NestedExpressions) {
                        $literal = $literal.Replace($nested.Extent.Text, ' ')
                    }
                    return $literal -match $wordPattern
                }
                $false
            }, $true)
        $inline = @(
            foreach ($node in $nodes) {
                $allowed = $false
                for ($parent = $node.Parent; $null -ne $parent; $parent = $parent.Parent) {
                    if ($parent -is [System.Management.Automation.Language.AttributeAst]) {
                        $allowed = $true
                    } elseif ($parent -is [System.Management.Automation.Language.CommandAst] -and $parent.GetCommandName() -in @('Write-Verbose', 'Write-Debug')) {
                        $allowed = $true
                    } elseif ($parent -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                        $parent.Expression -is [System.Management.Automation.Language.TypeExpressionAst] -and
                        $parent.Expression.TypeName.FullName -in @('System.Diagnostics.UnreachableException', 'Diagnostics.UnreachableException')) {
                        $allowed = $true
                    }
                    if ($allowed) {
                        break
                    }
                }
                if (-not $allowed) {
                    "line $($node.Extent.StartLineNumber): $($node.Extent.Text)"
                }
            }
        )

        Assert-MiraTestSequence -Actual $inline -Expected @()
    }
}
