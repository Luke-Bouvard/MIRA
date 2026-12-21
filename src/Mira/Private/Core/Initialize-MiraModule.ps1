# The event catalog (code to default level) and the user-facing texts, loaded by Initialize-MiraModule.
[hashtable] $script:MiraEventCatalog = @{}
[hashtable] $script:MiraStrings = @{}

# The providers of the module, in the order of the scan (plan section 5.1), registered by
# Initialize-MiraModule. One entry per file in Providers/, added by the task that brings the
# provider. A provider entry is data about a function, so it lives in this one list, where the run
# order of the whole scan can be read. A worker is code, so its file registers it (Register-MiraWorker).
[hashtable[]] $script:MiraProviderList = @(
    @{ Name = 'Icmp'; Phase = 'Discovery'; Order = 10; Command = 'Invoke-MiraIcmpProvider' }
    @{ Name = 'Arp'; Phase = 'Discovery'; Order = 20; Command = 'Invoke-MiraArpProvider' }
)

function Initialize-MiraModule {
    <#
    .SYNOPSIS
        Loads the event catalog and the user-facing texts of the module.

    .DESCRIPTION
        The development loader Mira.psm1 and the merged root module of the build call this function
        once, after every script is loaded (plan section 8.2). It reads the default level of every
        event code from Data/events.psd1, and the messages and remediation texts from
        Mira.Strings.psd1 in the folder of the current UI culture, with Import-LocalizedData. When
        that culture and its parent cultures have no strings file, it loads the en-US file. Then it
        registers every provider of $script:MiraProviderList, in the order of the scan, with
        Register-MiraProvider into a new registry, so a second run gives the same registry. Later
        tasks add vendor profiles and storage registration here.

        Both files are read as PowerShell data files: they hold only constant values and nothing in
        them runs. The function sends nothing over the network and writes no file. When a file is
        missing or not valid, or a registration fails, it fails and the tables and the provider
        registry loaded before stay as they were.

    .PARAMETER ModuleBase
        The folder that holds Data/ and the culture folders. The default is the folder of the module.

    .EXAMPLE
        Initialize-MiraModule

        Loads the event catalog and the strings of the module, as the module loader does.

    .EXAMPLE
        [System.Globalization.CultureInfo]::CurrentUICulture = 'nl-BE'
        Initialize-MiraModule

        Loads nl-BE/Mira.Strings.psd1 when the module has it, else the en-US texts.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateScript({ [System.IO.Path]::IsPathFullyQualified($_) }, ErrorMessage = 'ModuleBase "{0}" is not a full path.')]
        [string] $ModuleBase = $ExecutionContext.SessionState.Module.ModuleBase
    )

    [hashtable] $catalog = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $ModuleBase -ChildPath 'Data' -AdditionalChildPath 'events.psd1') -ErrorAction Stop

    # Import-LocalizedData looks in the folders of the current UI culture and its parent cultures.
    # The plan (section 5.10) asks for an explicit retry with en-US when that finds no file.
    [hashtable] $strings = $null
    [hashtable] $stringsParameters = @{
        BindingVariable = 'strings'
        BaseDirectory   = $ModuleBase
        FileName        = 'Mira.Strings.psd1'
        ErrorAction     = 'Stop'
    }
    try {
        Import-LocalizedData @stringsParameters
    } catch [System.Management.Automation.PSInvalidOperationException] {
        Write-Verbose -Message "No Mira.Strings.psd1 for UI culture '$([System.Globalization.CultureInfo]::CurrentUICulture.Name)': $($_.Exception.Message) Loading en-US."
        Import-LocalizedData @stringsParameters -UICulture 'en-US'
    }

    # Providers (plan section 5.6, decision 2026-12-21): a new run fills a new registry. When a
    # registration fails, the registry of before is put back, so nothing changes.
    [System.Collections.Generic.Dictionary[string, object]] $previousProviders = $script:MiraProviders
    $script:MiraProviders = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($provider in $script:MiraProviderList) {
            Register-MiraProvider @provider
        }
    } catch {
        $script:MiraProviders = $previousProviders
        throw
    }

    $script:MiraEventCatalog = $catalog
    $script:MiraStrings = $strings
}
