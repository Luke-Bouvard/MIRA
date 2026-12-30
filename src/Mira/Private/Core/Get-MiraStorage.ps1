function Get-MiraStorage {
    <#
    .SYNOPSIS
        Returns the registered storage backends, or the one with the given name.

    .DESCRIPTION
        Returns one object per backend that Register-MiraStorage registered, sorted by name, with
        Name and the names of its four commands: Save, Read, List and Remove. Without backends it
        returns nothing.

        A name that is not registered is a MIRA bug, because the configuration accepts only known
        backends: the function then throws an UnreachableException.

    .PARAMETER Name
        The name of one backend, from Storage.Backend of the configuration.

    .EXAMPLE
        $storage = Get-MiraStorage -Name $config.Storage.Backend
        $snapshot = & $storage.Read -ScanId $ScanId

        Reads a snapshot with the backend of the configuration.

    .EXAMPLE
        (Get-MiraStorage).Name

        Lists the names of the backends.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string] $Name
    )

    if (-not $PSBoundParameters.ContainsKey('Name')) {
        return $script:MiraStorages.Values | Sort-Object -Property 'Name'
    }
    if (-not $script:MiraStorages.ContainsKey($Name)) {
        throw [System.Diagnostics.UnreachableException]::new("The storage backend '$Name' is not registered.")
    }
    $script:MiraStorages[$Name]
}
