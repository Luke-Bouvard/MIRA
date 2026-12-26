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

Describe 'ConvertTo-MiraVisibleText' {
    It 'shows <Reason> as <Expected>' -ForEach @(
        @{ Reason = 'an escape character'; Text = "a$([char]0x1B)[31m"; Expected = 'a\u001B[31m' }
        @{ Reason = 'a line break'; Text = "a`r`nb"; Expected = 'a\u000D\u000Ab' }
        @{ Reason = 'a C1 control character'; Text = "a$([char]0x9B)b"; Expected = 'a\u009Bb' }
        @{ Reason = 'a right-to-left override'; Text = "a$([char]0x202E)b"; Expected = 'a\u202Eb' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Text = $Text } { param($Text) ConvertTo-MiraVisibleText -Text $Text }

        $result | Should-BeString -CaseSensitive $Expected
    }

    It 'keeps <Reason> as it is' -ForEach @(
        @{ Reason = 'plain text'; Text = 'core1 (10.0.0.1/24)' }
        @{ Reason = 'letters of other scripts'; Text = "caf$([char]0xE9) $([char]0x03A9) $([char]0x65E5)" }
        @{ Reason = 'a backslash and braces'; Text = 'C:\u001B {0}' }
        @{ Reason = 'empty text'; Text = '' }
    ) {
        $result = InModuleScope $MiraModuleName -Parameters @{ Text = $Text } { param($Text) ConvertTo-MiraVisibleText -Text $Text }

        Should-HaveType -Actual $result -Expected ([string])
        $result | Should-BeString -CaseSensitive $Text
    }

    It 'is the only place in the module code with this rule, next to the JSON escapes of Sync-MiraLog' {
        $source = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath "src/$MiraModuleName"
        $files = @(Get-ChildItem -LiteralPath $source -Include '*.ps1', '*.psm1' -File -Recurse |
                Where-Object { [System.IO.File]::ReadAllText($_.FullName).Contains('\p{Cf}') } |
                ForEach-Object { $_.Name } | Sort-Object)

        Assert-MiraTestSequence -Actual $files -Expected @('ConvertTo-MiraVisibleText.ps1', 'Sync-MiraLog.ps1')
    }
}
