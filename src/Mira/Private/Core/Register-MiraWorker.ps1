# The workers of plan section 5.6 by name, filled at module load. Each file in Private/Workers calls
# Register-MiraWorker once. The loader and the build load Private/Core before Private/Workers.
$script:MiraWorkers = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)

function Register-MiraWorker {
    <#
    .SYNOPSIS
        Adds a worker script block to the module, for Invoke-MiraWorker.

    .DESCRIPTION
        A worker is the part of a provider that contacts a target (plan section 5.6). It runs in
        other runspaces, so it is a self-contained script block: it calls no module function and
        reads nothing outside its parameters. Each worker sits in its own file in
        Private/Workers, which calls this function once at module load. Workers register in their
        own file because the entry is the code itself and has no place in a run order. Providers
        differ: their entry is data about a function, so Initialize-MiraModule registers them from
        one list (Register-MiraProvider).

        The registry keeps the script block and its mode, so Invoke-MiraWorker knows how to call
        it (plan section 5.6 leaves to P2.1 where the mode is stored):

        * PerItem, the default: Invoke-MiraWorker calls the worker once per work item, in parallel
          runspaces or in a plain loop. The worker has an Item parameter and no ThrottleLimit.
        * AllItems (-AllItems): Invoke-MiraWorker calls the worker once, in the runspace of the
          caller, with every item. The worker has the parameters Item, for the array of items,
          and ThrottleLimit, and keeps at most that many requests in flight itself.

        A second worker with the same name, whatever its case, or a script block without the
        parameters of its mode, is a MIRA bug: the function throws an UnreachableException and
        registers nothing.

    .PARAMETER Name
        The name of the worker, in PascalCase, such as IcmpPing or SnmpWalk.

    .PARAMETER ScriptBlock
        The worker. Invoke-MiraWorker runs its text, not the block itself, in parallel runspaces.

    .PARAMETER AllItems
        Registers an all-items worker instead of a per-item worker.

    .EXAMPLE
        Register-MiraWorker -Name 'IcmpPing' -ScriptBlock { param([hashtable] $Item) ... }

        Registers a per-item worker.

    .EXAMPLE
        Register-MiraWorker -Name 'IcmpPingAsync' -AllItems -ScriptBlock { param([hashtable[]] $Item, [int] $ThrottleLimit) ... }

        Registers an all-items worker that keeps up to ThrottleLimit pings in flight.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[A-Z][A-Za-z0-9]*\z', Options = 'None', ErrorMessage = 'Name "{0}" is not a worker name in PascalCase, such as IcmpPing.')]
        [string] $Name,

        [Parameter(Mandatory)]
        [scriptblock] $ScriptBlock,

        [Parameter()]
        [switch] $AllItems
    )

    if ($script:MiraWorkers.ContainsKey($Name)) {
        throw [System.Diagnostics.UnreachableException]::new("The worker '$Name' is already registered.")
    }

    [string[]] $parameterNames = if ($null -eq $ScriptBlock.Ast.ParamBlock) {
        @()
    } else {
        @(foreach ($parameter in $ScriptBlock.Ast.ParamBlock.Parameters) { $parameter.Name.VariablePath.UserPath })
    }
    if ('Item' -notin $parameterNames) {
        throw [System.Diagnostics.UnreachableException]::new("The worker '$Name' has no Item parameter in its param block.")
    }
    if ($AllItems -and 'ThrottleLimit' -notin $parameterNames) {
        throw [System.Diagnostics.UnreachableException]::new("The all-items worker '$Name' has no ThrottleLimit parameter in its param block.")
    }
    if (-not $AllItems -and 'ThrottleLimit' -in $parameterNames) {
        throw [System.Diagnostics.UnreachableException]::new("The per-item worker '$Name' has a ThrottleLimit parameter. Register it with -AllItems if it runs every item itself.")
    }

    $script:MiraWorkers[$Name] = [pscustomobject]@{
        ScriptBlock = $ScriptBlock
        Mode        = $AllItems ? 'AllItems' : 'PerItem'
    }
}
