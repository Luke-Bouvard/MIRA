# Contract fixture of the JSON storage backend, Storage/Json.ps1. Dummy.ps1 explains the fields.
@{
    Name        = 'Json'
    Damage      = {
        param([string] $Path, [string] $ScanId)
        Set-Content -LiteralPath $Path -Value "{ `"ScanId`": `"$ScanId`", "
    }
    DamageStart = {
        param([string] $Path, [string] $ScanId)
        $snapshot = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -DateKind String
        if ($snapshot.ScanId -cne $ScanId) { throw "$Path does not hold the scan $ScanId." }
        $snapshot.StartedAt = '2026-02-31T10:15:00.0000000Z'
        Set-Content -LiteralPath $Path -Value (ConvertTo-Json -InputObject $snapshot -Depth 12)
    }
    RaiseVersion = {
        param([string] $Path, [string] $ScanId)
        $snapshot = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -DateKind String
        if ($snapshot.ScanId -cne $ScanId) { throw "$Path does not hold the scan $ScanId." }
        $snapshot.SchemaVersion = 99
        Set-Content -LiteralPath $Path -Value (ConvertTo-Json -InputObject $snapshot -Depth 12)
    }
}
