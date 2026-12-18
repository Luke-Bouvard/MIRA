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

Describe 'Test-MiraFileInUseError' {
    It 'recognises the error that opening a file held by another process gives' {
        $path = Join-Path -Path $TestDrive -ChildPath 'held.lock'
        $handle = [System.IO.File]::Open($path, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        $exception = $null
        try {
            $second = [System.IO.File]::Open($path, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            $second.Dispose()
        } catch [System.IO.IOException] {
            $exception = $_.Exception
            if ($exception -is [System.Management.Automation.MethodInvocationException]) {
                $exception = $exception.InnerException
            }
        } finally {
            $handle.Dispose()
        }

        $exception | Should-NotBeNull
        InModuleScope $MiraModuleName -Parameters @{ Exception = $exception } { param($Exception) Test-MiraFileInUseError -Exception $Exception } | Should-BeTrue
    }

    It 'accepts the code <Code> on <Platform>' -ForEach @(
        @{ Platform = 'Windows'; Code = [int]0x80070020; Applies = $IsWindows }
        @{ Platform = 'Windows'; Code = [int]0x80070021; Applies = $IsWindows }
        @{ Platform = 'Linux'; Code = 11; Applies = $IsLinux }
        @{ Platform = 'macOS'; Code = 35; Applies = $IsMacOS }
    ) {
        $exception = [System.IO.IOException]::new('in use', $Code)

        $result = InModuleScope $MiraModuleName -Parameters @{ Exception = $exception } { param($Exception) Test-MiraFileInUseError -Exception $Exception }

        $result | Should-Be $Applies
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'an I/O error with another code'; Exception = [System.IO.IOException]::new('disk full', 28) }
        @{ Name = 'a missing file'; Exception = [System.IO.FileNotFoundException]::new('missing') }
        @{ Name = 'a missing folder'; Exception = [System.IO.DirectoryNotFoundException]::new('missing') }
        @{ Name = 'denied access'; Exception = [System.UnauthorizedAccessException]::new('denied') }
    ) {
        InModuleScope $MiraModuleName -Parameters @{ Exception = $Exception } { param($Exception) Test-MiraFileInUseError -Exception $Exception } | Should-BeFalse
    }

    It 'rejects a derived I/O error that carries the code of a file in use' {
        $code = if ($IsWindows) { [int]0x80070020 } elseif ($IsMacOS) { 35 } else { 11 }
        $exception = [System.IO.FileNotFoundException]::new('missing')
        $exception.HResult = $code

        InModuleScope $MiraModuleName -Parameters @{ Exception = $exception } { param($Exception) Test-MiraFileInUseError -Exception $Exception } | Should-BeFalse
    }
}
