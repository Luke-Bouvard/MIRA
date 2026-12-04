Set-StrictMode -Version 3.0

# Development loader. The Build task (plan section 8.1) replaces this file with one merged Mira.psm1.
foreach ($folder in @('Private', 'Providers', 'Storage', 'Public')) {
    $folderPath = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (Test-Path -LiteralPath $folderPath) {
        $files = Get-ChildItem -LiteralPath $folderPath -Filter '*.ps1' -File -Recurse | Sort-Object -Property FullName
        foreach ($file in $files) {
            . $file.FullName
        }
    }
}

# Initialize-MiraModule is called here once a task adds it (plan section 8.2).
