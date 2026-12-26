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

Describe 'Merge-MiraAddressRange' {
    It 'handles <Reason>' -ForEach @(
        @{ Reason = 'no ranges'; Range = @(); Expected = @() }
        @{ Reason = 'one range'; Range = @('1-4'); Expected = @('1-4') }
        @{ Reason = 'ranges out of order'; Range = @('20-29', '1-4'); Expected = @('1-4', '20-29') }
        @{ Reason = 'ranges that overlap'; Range = @('1-6', '4-9'); Expected = @('1-9') }
        @{ Reason = 'ranges that touch'; Range = @('1-4', '5-9'); Expected = @('1-9') }
        @{ Reason = 'ranges one address apart'; Range = @('1-4', '6-9'); Expected = @('1-4', '6-9') }
        @{ Reason = 'a range inside another'; Range = @('1-9', '3-4', '8-8'); Expected = @('1-9') }
        @{ Reason = 'the same range twice'; Range = @('1-4', '1-4'); Expected = @('1-4') }
        @{ Reason = 'the highest address'; Range = @('4294967295-4294967295', '4294967290-4294967294'); Expected = @('4294967290-4294967295') }
    ) {
        $merged = InModuleScope $MiraModuleName -Parameters @{ Range = $Range } {
            param($Range)
            $objects = @(foreach ($text in $Range) { $first, $last = $text.Split('-'); [pscustomobject]@{ First = [long]$first; Last = [long]$last } })
            Merge-MiraAddressRange -Range $objects | ForEach-Object { "$($_.First)-$($_.Last)" }
        }

        Assert-MiraTestSequence -Actual @($merged) -Expected $Expected
    }

    It 'leaves the ranges it was given unchanged' {
        $first = InModuleScope $MiraModuleName {
            $range = [pscustomobject]@{ First = 1; Last = 4 }
            $null = Merge-MiraAddressRange -Range $range, ([pscustomobject]@{ First = 3; Last = 9 })
            $range
        }

        $first.Last | Should-Be 4
    }
}
