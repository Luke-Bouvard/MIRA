# The providers of plan section 5.6 by name. Initialize-MiraModule replaces it on every run with a
# registry of the providers in $script:MiraProviderList (decision 2026-12-21).
$script:MiraProviders = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)

function Register-MiraProvider {
    <#
    .SYNOPSIS
        Adds a provider to the module: a command that finds devices in one step of a scan.

    .DESCRIPTION
        A provider is a private function Invoke-Mira<Name>Provider in Providers/<Name>.ps1 (plan
        section 5.6). Initialize-MiraModule registers every provider with this function from one
        list, once all functions of the module are defined, so the command must exist.
        Get-MiraProvider lists them in the order of the scan, and the contract suite in
        tests/Contract checks every registered provider.

        Providers are registered in that one list, not by their own files: an entry is data about
        a function, and the order is a choice about the whole scan (plan section 5.1), so it is
        read in one place. A worker is code, so its own file registers it (Register-MiraWorker).

        Each of these is a MIRA bug: a second provider with the same name, whatever its case; a
        command other than Invoke-Mira<Name>Provider; a command that the module does not have; a
        second provider with the same phase and order, because the run order would be a guess.
        The function then throws an UnreachableException and registers nothing.

    .PARAMETER Name
        The name of the provider, in PascalCase. It is also the source that its devices carry in
        Sources, such as Icmp.

    .PARAMETER Phase
        The phase of the scan the provider belongs to. Discovery is the only phase so far.

    .PARAMETER Order
        The place of the provider in its phase: lower runs first.

    .PARAMETER Command
        The name of the provider function, Invoke-Mira<Name>Provider.

    .EXAMPLE
        Register-MiraProvider -Name 'Icmp' -Phase 'Discovery' -Order 10 -Command 'Invoke-MiraIcmpProvider'

        Registers the ICMP provider as the first discovery step.

    .EXAMPLE
        Register-MiraProvider -Name 'Arp' -Phase 'Discovery' -Order 20 -Command 'Invoke-MiraArpProvider'

        Registers the local ARP provider after the ICMP provider.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('\A[A-Z][A-Za-z0-9]*\z', Options = 'None', ErrorMessage = 'Name "{0}" is not a provider name in PascalCase, such as Icmp.')]
        [string] $Name,

        [Parameter(Mandatory)]
        [ValidateSet('Discovery', IgnoreCase = $false)]
        [string] $Phase,

        [Parameter(Mandatory)]
        [ValidateRange(0, 1000)]
        [int] $Order,

        [Parameter(Mandatory)]
        [ValidatePattern('\AInvoke-Mira[A-Z][A-Za-z0-9]*Provider\z', Options = 'None', ErrorMessage = 'Command "{0}" is not a provider command such as Invoke-MiraIcmpProvider.')]
        [string] $Command
    )

    if ($script:MiraProviders.ContainsKey($Name)) {
        throw [System.Diagnostics.UnreachableException]::new("The provider '$Name' is already registered.")
    }
    [string] $expectedCommand = 'Invoke-Mira' + $Name + 'Provider'
    if ($Command -cne $expectedCommand) {
        throw [System.Diagnostics.UnreachableException]::new("The provider '$Name' names the command '$Command'. Its command is '$expectedCommand', in Providers/$Name.ps1.")
    }
    # The session state of this function is the module's, so private functions are found here.
    if ($null -eq $ExecutionContext.InvokeCommand.GetCommand($Command, [System.Management.Automation.CommandTypes]::Function)) {
        throw [System.Diagnostics.UnreachableException]::new("The provider '$Name' names the command '$Command', which the module does not have.")
    }
    foreach ($other in $script:MiraProviders.Values) {
        if ($other.Phase -ceq $Phase -and $other.Order -eq $Order) {
            throw [System.Diagnostics.UnreachableException]::new("The provider '$Name' has phase $Phase and order $Order, like the provider '$($other.Name)'. Give each provider of a phase its own order.")
        }
    }

    $script:MiraProviders[$Name] = [pscustomobject]@{
        Name    = $Name
        Phase   = $Phase
        Order   = $Order
        Command = $Command
    }
}
