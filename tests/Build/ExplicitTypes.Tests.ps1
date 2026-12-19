BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:repositoryRoot = Get-MiraTestRepositoryRoot

    # The types that go by their short name, and the spelling that must not be used (plan section 4.2).
    $script:wrongSpelling = @{
        'System.String'                                = 'string'
        'System.Int32'                                 = 'int'
        'System.Int64'                                 = 'long'
        'System.Boolean'                               = 'bool'
        'System.Object'                                = 'object'
        'System.Guid'                                  = 'guid'
        'System.DateTime'                              = 'datetime'
        'System.DateTimeOffset'                        = 'datetimeoffset'
        'System.TimeSpan'                              = 'timespan'
        'System.Version'                               = 'version'
        'System.Uri'                                   = 'uri'
        'System.Math'                                  = 'math'
        'System.Collections.Hashtable'                 = 'hashtable'
        'System.Text.RegularExpressions.Regex'         = 'regex'
        'System.Management.Automation.ScriptBlock'     = 'scriptblock'
        'System.Management.Automation.SwitchParameter' = 'switch'
        'cultureinfo'                                  = 'System.Globalization.CultureInfo'
        'ipaddress'                                    = 'System.Net.IPAddress'
    }

    function Get-AssignedVariable {
        # The variable an assignment sets, without its type, or $null for a property or an index.
        param([System.Management.Automation.Language.AssignmentStatementAst] $Assignment)
        $target = $Assignment.Left
        while ($target -is [System.Management.Automation.Language.AttributedExpressionAst]) { $target = $target.Child }
        if ($target -is [System.Management.Automation.Language.VariableExpressionAst]) { $target }
    }

    function Test-VisibleType {
        # True when the left side declares the type, or the right side is a cast or a ::new() call.
        param([System.Management.Automation.Language.AssignmentStatementAst] $Assignment)
        if ($Assignment.Left -is [System.Management.Automation.Language.ConvertExpressionAst]) { return $true }
        if ($Assignment.Right -isnot [System.Management.Automation.Language.CommandExpressionAst]) { return $false }
        $value = $Assignment.Right.Expression
        $value -is [System.Management.Automation.Language.ConvertExpressionAst] -or
        ($value -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $value.Static -and "$($value.Member)" -eq 'new')
    }

    function Test-UntypedReason {
        # True when the comment lines directly above the line hold "# Untyped: <reason>".
        param([string[]] $Line, [int] $LineNumber)
        for ($index = $LineNumber - 2; $index -ge 0 -and $Line[$index] -match '^\s*#'; $index--) {
            if ($Line[$index] -cmatch '^\s*# Untyped: \S') { return $true }
        }
        $false
    }

    function Get-ImplicitCode {
        # One text per place in the code that leaves a type or a parameter name to the reader.
        param([string] $Code, [string] $Name)
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$null, [ref]$null)
        $lines = $Code -split '\r?\n'

        foreach ($parameter in $ast.FindAll({ param([System.Management.Automation.Language.Ast] $Node) $Node -is [System.Management.Automation.Language.ParameterAst] }, $true)) {
            if (@($parameter.Attributes | Where-Object { $_ -is [System.Management.Automation.Language.TypeConstraintAst] }).Count -eq 0) {
                "${Name}:$($parameter.Extent.StartLineNumber) parameter $($parameter.Name) has no type"
            }
        }

        # The first assignment in each script block. Parameters, and variables of the module that a
        # function only sets, are declared elsewhere.
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($assignment in $ast.FindAll({ param([System.Management.Automation.Language.Ast] $Node) $Node -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
            $variable = Get-AssignedVariable -Assignment $assignment
            if ($null -eq $variable) { continue }
            $variableName = $variable.VariablePath.UserPath
            if ($variableName -eq 'null' -or $variableName -like '*Preference' -or $variable.VariablePath.IsDriveQualified) { continue }
            $block = $assignment.Parent
            while ($block -isnot [System.Management.Automation.Language.ScriptBlockAst]) { $block = $block.Parent }
            if ($variable.VariablePath.IsScript -and $null -ne $block.Parent) { continue }
            $declared = if ($null -ne $block.ParamBlock) { @($block.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) } else { @() }
            if ($variableName -in $declared -or -not $seen.Add("$($block.Extent.StartOffset) $variableName")) { continue }
            $lineNumber = $assignment.Extent.StartLineNumber
            if (-not (Test-VisibleType -Assignment $assignment) -and -not (Test-UntypedReason -Line $lines -LineNumber $lineNumber)) {
                "${Name}:$lineNumber variable $variable has no type"
            }
        }

        foreach ($call in $ast.FindAll({ param([System.Management.Automation.Language.Ast] $Node) $Node -is [System.Management.Automation.Language.CommandAst] -and ($Node.InvocationOperator -ne 'Unknown' -or $Node.GetCommandName() -like '*-*') }, $true)) {
            $afterName = $false
            foreach ($element in @($call.CommandElements | Select-Object -Skip 1)) {
                $isName = $element -is [System.Management.Automation.Language.CommandParameterAst]
                $isSplat = $element -is [System.Management.Automation.Language.VariableExpressionAst] -and $element.Splatted
                if (-not $isName -and -not $isSplat -and -not $afterName) {
                    "${Name}:$($call.Extent.StartLineNumber) call '$call' has a positional argument"
                    break
                }
                $afterName = $isName -and $null -eq $element.Argument
            }
        }

        foreach ($type in $ast.FindAll({ param([System.Management.Automation.Language.Ast] $Node) $Node -is [System.Management.Automation.Language.TypeExpressionAst] -or $Node -is [System.Management.Automation.Language.TypeConstraintAst] }, $true)) {
            $typeName = $type.TypeName.FullName -replace '\[\]\z'
            if ($wrongSpelling.ContainsKey($typeName)) {
                "${Name}:$($type.Extent.StartLineNumber) type [$typeName] must be written [$($wrongSpelling[$typeName])]"
            }
        }
    }
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'Explicit types and parameter names (plan section 4.2)' {
    It 'shows every type and parameter name in src, build and lab' {
        $checked = 0
        $findings = foreach ($folder in @('src', 'build', 'lab')) {
            $path = Join-Path -Path $repositoryRoot -ChildPath $folder
            foreach ($file in @(Get-ChildItem -LiteralPath $path -Recurse -File -Include '*.ps1', '*.psm1')) {
                $checked++
                Get-ImplicitCode -Code ([System.IO.File]::ReadAllText($file.FullName)) -Name ([System.IO.Path]::GetRelativePath($repositoryRoot, $file.FullName))
            }
        }

        $checked | Should-BeGreaterThan 0
        @($findings) -join "`n" | Should-Be ''
    }

    It 'reports <Reason>' -ForEach @(
        @{ Reason = 'a parameter without a type'; Code = 'function Get-Thing { param($Name) $Name }'; Expected = 'test:1 parameter $Name has no type' }
        @{ Reason = 'a variable without a type'; Code = '$count = 1'; Expected = 'test:1 variable $count has no type' }
        @{ Reason = 'a variable set by a static method'; Code = '$path = [System.IO.Path]::GetTempPath()'; Expected = 'test:1 variable $path has no type' }
        @{ Reason = 'a module variable declared without a type'; Code = '$script:Cache = $null'; Expected = 'test:1 variable $script:Cache has no type' }
        @{ Reason = 'an Untyped comment without a reason'; Code = "# Untyped:`n`$name = `$null"; Expected = 'test:2 variable $name has no type' }
        @{ Reason = 'an Untyped comment with code in between'; Code = "# Untyped: may be `$null.`n[int] `$one = 1`n`$name = `$null"; Expected = 'test:3 variable $name has no type' }
        @{ Reason = 'a positional argument of a script block'; Code = '& $quote $Name'; Expected = "test:1 call '& `$quote `$Name' has a positional argument" }
        @{ Reason = 'a positional argument of a command'; Code = 'Get-Process | Where-Object { $_.Id }'; Expected = "test:1 call 'Where-Object { `$_.Id }' has a positional argument" }
        @{ Reason = 'a second spelling of a type'; Code = '[System.DateTime] $now = [datetime]::UtcNow'; Expected = 'test:1 type [System.DateTime] must be written [datetime]' }
    ) {
        Should-BeCollection -Actual @(Get-ImplicitCode -Code $Code -Name 'test') -Expected @($Expected)
    }

    It 'accepts <Reason>' -ForEach @(
        @{ Reason = 'a typed variable that is set again'; Code = "[int] `$count = 1`n`$count = 2" }
        @{ Reason = 'a cast on the right side'; Code = '$entry = [ordered]@{}' }
        @{ Reason = 'a constructor on the right side'; Code = '$list = [System.Collections.Generic.List[string]]::new()' }
        @{ Reason = 'a variable with the reason it has no type'; Code = "# Untyped: `$null means unknown,`n# and [string] would make it empty text.`n`$name = `$null" }
        @{ Reason = 'a parameter that gets a new value'; Code = 'function Get-Thing { param([string] $Name) $Name = $Name.Trim() }' }
        @{ Reason = 'a function that sets a module variable'; Code = "[hashtable] `$script:Cache = `$null`nfunction Set-Thing { `$script:Cache = @{} }" }
        @{ Reason = 'named and splatted arguments of a script block'; Code = '& $quote -Text $Name @rest' }
        @{ Reason = 'a property, $null and an environment variable'; Code = "`$item.Name = 1`n`$null = 1`n`$env:MIRA_HOME = 'x'" }
    ) {
        Should-BeCollection -Actual @(Get-ImplicitCode -Code $Code -Name 'test') -Expected @()
    }
}
