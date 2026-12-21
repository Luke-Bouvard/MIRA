function Get-MiraLocalNeighborRaw {
    <#
    .SYNOPSIS
        Reads the IPv4 neighbor table (the ARP cache) of this machine with the command of its
        platform.

    .DESCRIPTION
        The transport of the local ARP provider and one of the two mock boundaries of the unit
        tests (plan section 7.3): tests mock this function and hand fixtures to the parsers. It
        reads only the table of this machine and sends nothing over the network.

        * Windows: Get-NetNeighbor -AddressFamily IPv4. Output holds one object per entry with
          IPAddress, LinkLayerAddress and State as text.
        * Linux: ip -4 -j neigh show. Output is its JSON text.
        * macOS: arp -an. Output is its text.

        The commands ip and arp are looked up as programs only, so a function or alias with the
        same name is never run. The result has Platform (Windows, Linux, MacOS or Unsupported),
        Command (the command that ran), ExitCode (0 on Windows) and Output. On another platform
        nothing runs: Platform is Unsupported and the other properties are $null. When the program
        is missing or Get-NetNeighbor fails, the function throws.

    .EXAMPLE
        $raw = Get-MiraLocalNeighborRaw
        ConvertFrom-MiraLocalNeighbor -Platform $raw.Platform -InputObject $raw.Output

        Reads the neighbor table and keeps its usable entries.

    .EXAMPLE
        (Get-MiraLocalNeighborRaw).ExitCode

        Returns the exit code of ip or arp, 0 when the table was read.

    .OUTPUTS
        System.Management.Automation.PSCustomObject
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    if ($IsWindows) {
        [object[]] $neighbors = @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction Stop)
        # Text, so the parser reads the state alike whether it comes as a name or a number.
        [object[]] $output = @(foreach ($neighbor in $neighbors) {
                [pscustomobject]@{
                    IPAddress        = [string]$neighbor.IPAddress
                    LinkLayerAddress = [string]$neighbor.LinkLayerAddress
                    State            = [string]$neighbor.State
                }
            })
        return [pscustomobject]@{ Platform = 'Windows'; Command = 'Get-NetNeighbor'; ExitCode = 0; Output = $output }
    }

    if ($IsLinux) {
        [string] $platform = 'Linux'
        [string] $name = 'ip'
        [string[]] $arguments = @('-4', '-j', 'neigh', 'show')
    } elseif ($IsMacOS) {
        [string] $platform = 'MacOS'
        [string] $name = 'arp'
        [string[]] $arguments = @('-an')
    } else {
        return [pscustomobject]@{ Platform = 'Unsupported'; Command = $null; ExitCode = $null; Output = $null }
    }

    [System.Management.Automation.ApplicationInfo] $application = @(Get-Command -Name $name -CommandType Application -ErrorAction Stop)[0]
    [string[]] $lines = @(& $application.Source @arguments 2>$null)
    [int] $exitCode = $LASTEXITCODE
    [pscustomobject]@{
        Platform = $platform
        Command  = $application.Source
        ExitCode = $exitCode
        Output   = $lines -join "`n"
    }
}
