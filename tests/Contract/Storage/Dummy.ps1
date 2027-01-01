# Contract fixture of the dummy storage backend (P6.1): proves that the suite in
# tests/Contract/Storage.Contract.Tests.ps1 runs before any real backend exists.
#
# Every backend has one fixture file here. The suite runs it and reads:
# * Name: the name of the registered backend.
# * Setup (optional): runs in the module scope before the suite. Only the dummy needs it, because
#   the module does not register it. Real backends are registered by Initialize-MiraModule.
# * Damage: a script block that makes one stored snapshot unreadable. It gets the path that Save
#   returned and the scan id, so a backend that keeps all snapshots in one file can use the id.
# * DamageStart: a script block with the same parameters that only sets StartedAt of a stored
#   snapshot, to 31 February. The snapshot can still be read, but gives no summary.
# * RaiseVersion: a script block with the same parameters that sets SchemaVersion of a stored
#   snapshot to 99, as if a newer MIRA made it.
#
# The dummy does only what the contract asks. It is no example for a real backend: it checks no
# schema, and it reads whole files to list them.
@{
    Name   = 'Dummy'
    Setup  = {
        function script:Get-MiraDummyPath {
            param([string] $ScanId)
            Join-Path -Path (Get-MiraDataRoot) -ChildPath 'dummy' -AdditionalChildPath "$ScanId.dat"
        }

        # Not New-MiraErrorRecord: the catalog of the module holds only codes that src/ uses.
        function script:Get-MiraDummyError {
            param([string] $Code, [string] $Message)
            [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new($Message), $Code, 'NotSpecified', $null)
        }

        function script:Save-MiraDummySnapshot {
            [CmdletBinding()]
            [OutputType([string])]
            param([Parameter(Mandatory)] [PSTypeName('Mira.Snapshot')] [pscustomobject] $Snapshot)

            $null = Assert-MiraScanId -Value $Snapshot.ScanId
            $path = Get-MiraDummyPath -ScanId $Snapshot.ScanId
            New-MiraDirectory -Path (Split-Path -Path $path -Parent)
            Write-MiraFileAtomic -Path $path -Content (ConvertTo-Json -InputObject $Snapshot -Depth 12)
            $path
        }

        function script:Read-MiraDummySnapshot {
            [CmdletBinding()]
            [OutputType('Mira.Snapshot')]
            param([Parameter(Mandatory)] [ValidateScript({ Assert-MiraScanId -Value $_ })] [string] $ScanId)

            $path = Get-MiraDummyPath -ScanId $ScanId
            if (-not (Test-Path -LiteralPath $path)) {
                $PSCmdlet.ThrowTerminatingError((Get-MiraDummyError -Code 'SNAPSHOT_NOT_FOUND' -Message "No scan $ScanId."))
            }
            try {
                $snapshot = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -DateKind String -ErrorAction Stop
            } catch {
                $PSCmdlet.ThrowTerminatingError((Get-MiraDummyError -Code 'SNAPSHOT_INVALID' -Message "$path is not valid."))
            }
            if ($snapshot.SchemaVersion -gt 1) {
                $PSCmdlet.ThrowTerminatingError((Get-MiraDummyError -Code 'SNAPSHOT_VERSION_UNSUPPORTED' -Message "$path has a newer version."))
            }
            $snapshot.PSObject.TypeNames.Insert(0, 'Mira.Snapshot')
            foreach ($device in $snapshot.Devices) {
                $device.PSObject.TypeNames.Insert(0, 'Mira.Device')
                foreach ($interface in $device.Interfaces) { $interface.PSObject.TypeNames.Insert(0, 'Mira.Interface') }
            }
            foreach ($link in $snapshot.Links) { $link.PSObject.TypeNames.Insert(0, 'Mira.Link') }
            $snapshot
        }

        function script:Get-MiraDummyScanSummary {
            [CmdletBinding()]
            [OutputType('Mira.ScanSummary')]
            param()

            $folder = Split-Path -Path (Get-MiraDummyPath -ScanId 'x') -Parent
            foreach ($file in @(Get-ChildItem -LiteralPath $folder -File -ErrorAction Ignore | Sort-Object -Property 'Name' -Descending)) {
                try {
                    $snapshot = Read-MiraDummySnapshot -ScanId $file.BaseName
                    $scan = @{
                        ScanId             = $snapshot.ScanId
                        StartedAt          = $snapshot.StartedAt
                        FinishedAt         = $snapshot.FinishedAt
                        Subnet             = $snapshot.Parameters.Subnets
                        Exclude            = $snapshot.Parameters.Exclude
                        AddressesInScope   = $snapshot.Summary.AddressesInScope
                        DevicesFound       = $snapshot.Summary.DevicesFound
                        UnmanagedNeighbors = $snapshot.Summary.UnmanagedNeighbors
                        SnmpDevices        = $snapshot.Summary.SnmpDevices
                        WarningCount       = $snapshot.Summary.WarningCount
                        ErrorCount         = $snapshot.Summary.ErrorCount
                        TopologyMode       = $snapshot.Summary.TopologyMode
                        SnapshotPath       = $file.FullName
                    }
                    New-MiraScanSummary @scan
                } catch {
                    Write-MiraLog -EventCode 'SNAPSHOT_INVALID' -ArgumentList $_.Exception.Message
                }
            }
        }

        function script:Remove-MiraDummySnapshot {
            [CmdletBinding(SupportsShouldProcess)]
            param([Parameter(Mandatory)] [ValidateScript({ Assert-MiraScanId -Value $_ })] [string] $ScanId)

            $path = Get-MiraDummyPath -ScanId $ScanId
            if (-not (Test-Path -LiteralPath $path)) {
                $PSCmdlet.ThrowTerminatingError((Get-MiraDummyError -Code 'SNAPSHOT_NOT_FOUND' -Message "No scan $ScanId."))
            }
            if ($PSCmdlet.ShouldProcess($path)) {
                Remove-Item -LiteralPath $path
            }
        }

        Register-MiraStorage -Name 'Dummy'
    }
    Damage = {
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
