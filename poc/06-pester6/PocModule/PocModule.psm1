Set-StrictMode -Version 3.0

# Development loader shaped like src/Mira/Mira.psm1 (plan section 8.2): every file is dot-sourced,
# so coverage has to map hits to the dot-sourced files, not to this one.
foreach ($folder in @('Private', 'Providers', 'Public')) {
    $folderPath = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (Test-Path -LiteralPath $folderPath) {
        $files = Get-ChildItem -LiteralPath $folderPath -Filter '*.ps1' -File -Recurse | Sort-Object -Property FullName
        foreach ($file in $files) {
            . $file.FullName
        }
    }
}

# Mode of Invoke-PocWorker: Parallel (ForEach-Object -Parallel), ThreadJob (Start-ThreadJob) or Loop.
$script:PocConfig = @{ Mode = 'Parallel' }
