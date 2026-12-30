# Rules for every public command, read from the manifest, so later commands are covered too.

BeforeDiscovery {
    Import-Module -Name "$PSScriptRoot/../../Helpers/TestHelpers.psm1" -Force
    $name = Get-MiraTestModuleName
    $manifestPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$name/$name.psd1"
    $script:commandNames = [string[]](Import-PowerShellDataFile -LiteralPath $manifestPath).FunctionsToExport
}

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

Describe 'Scan id parameters of the public commands' {
    BeforeAll {
        # Every parameter whose name ends in ScanId, such as ReferenceScanId.
        $script:scanIdParameters = @(
            foreach ($command in (Get-Module -Name $MiraModuleName).ExportedFunctions.Values) {
                foreach ($parameter in $command.Parameters.Values) {
                    if ($parameter.Name -like '*ScanId') { @{ Command = $command.Name; Parameter = $parameter } }
                }
            }
        )
    }

    It 'exist' {
        $scanIdParameters.Count | Should-BeGreaterThan 3
    }

    It 'are all checked with Assert-MiraScanId' {
        $wrong = @(
            foreach ($item in $scanIdParameters) {
                $checks = @($item.Parameter.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateScriptAttribute] })
                if ($checks.Count -ne 1 -or "$($checks[0].ScriptBlock)".Trim() -cne 'Assert-MiraScanId -Value $_') {
                    "$($item.Command) -$($item.Parameter.Name)"
                }
            }
        )

        Assert-MiraTestSequence -Actual $wrong -Expected @()
    }

    It 'all refuse <Reason>' -ForEach @(
        @{ Reason = 'a line end after the id'; Value = "20261230T101500Z-1a2b3c4d`n" }
        @{ Reason = 'upper case'; Value = '20261230T101500Z-1A2B3C4D' }
        @{ Reason = 'digits of another script'; Value = "2026123$([char]0x0660)T101500Z-1a2b3c4d" }
        @{ Reason = 'a path'; Value = '../20261230T101500Z-1a2b3c4d' }
        @{ Reason = 'empty text'; Value = '' }
    ) {
        foreach ($item in $scanIdParameters) {
            $arguments = @{ $item.Parameter.Name = $Value }
            $problem = $null
            try { $null = & $item.Command @arguments } catch { $problem = $_ }

            $problem.FullyQualifiedErrorId | Should-Be "ParameterArgumentValidationError,$($item.Command)"
            $problem.Exception.Message | Should-BeLikeString '*is not a scan id*'
        }
    }
}

Describe 'Help of <_>' -ForEach $commandNames {
    It 'is complete' {
        $help = Get-Help -Name $_ -Full

        $help.Synopsis | Should-NotBeLikeString "*$_*"
        foreach ($part in @('description', 'inputTypes', 'returnValues', 'relatedLinks')) {
            @($help.$part).Count | Should-BeGreaterThan 0
        }
        $examples = @($help.examples.example)
        $examples.Count | Should-BeGreaterThan 1
        foreach ($example in $examples) {
            "$($example.remarks.Text)".Trim() | Should-NotBeEmptyString
        }
        foreach ($parameter in @($help.parameters.parameter)) {
            "$($parameter.description.Text)".Trim() | Should-NotBeEmptyString
        }
    }
}
