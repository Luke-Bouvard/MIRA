BeforeAll {
    Import-Module -Name "$PSScriptRoot/../Helpers/TestHelpers.psm1" -Force
    $script:previousHome = $env:MIRA_HOME
    $env:MIRA_HOME = Join-Path -Path $TestDrive -ChildPath 'mira'
    $script:requirementsPath = Join-Path -Path (Get-MiraTestRepositoryRoot) -ChildPath 'lab/requirements.txt'

    function Get-UnpinnedRequirement {
        # Returns every requirement in pip requirements text that is not 'name==version' with at
        # least one full sha256 hash (plan section 6: pip --require-hashes). Joins continuation lines.
        param([string] $Text)
        $joined = $Text -replace '\\\r?\n', ' '
        foreach ($line in ($joined -split '\r?\n')) {
            $content = ($line -replace '(^|\s)#.*$', '').Trim()
            if (-not $content) { continue }
            $pinned = $content -match '^[A-Za-z0-9][A-Za-z0-9._-]*==[A-Za-z0-9.]+(\s+--hash=sha256:[0-9a-f]{64})+$'
            if (-not $pinned) { $content }
        }
    }
}

AfterAll {
    $env:MIRA_HOME = $script:previousHome
}

Describe 'lab/requirements.txt' {
    It 'pins every package with == and at least one sha256 hash' {
        $text = [System.IO.File]::ReadAllText($requirementsPath)
        @([regex]::Matches($text, '(?m)^[A-Za-z0-9]')).Count | Should-BeGreaterThan 0

        Should-BeEquivalent -Expected @() -Actual @(Get-UnpinnedRequirement -Text $text)
    }

    It 'flags <Case>' -ForEach @(
        @{ Case = 'a minimum version'; Line = 'snmpsim>=1.3.0 --hash=sha256:' + ('a' * 64) }
        @{ Case = 'a pin without hash'; Line = 'snmpsim==1.3.0' }
        @{ Case = 'a short hash'; Line = 'snmpsim==1.3.0 --hash=sha256:abc' }
        @{ Case = 'an editable install'; Line = '-e git+https://example.invalid/snmpsim.git' }
        @{ Case = 'a bare name'; Line = 'snmpsim' }
    ) {
        $text = "# comment`npyasn1==0.6.5 \`n    --hash=sha256:$('b' * 64)`n$Line`n"

        Should-BeEquivalent -Expected @($Line) -Actual @(Get-UnpinnedRequirement -Text $text)
    }
}
