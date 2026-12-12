function Get-PocMarker {
    # A module function that a worker would like to call. Workers in runspaces cannot (plan section 5.6).
    [CmdletBinding()]
    [OutputType([string])]
    param()

    'real'
}
