@{
    RootModule           = 'Mira.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = '1c390012-eaed-41a2-885b-4d7079d483db'
    Author               = 'Luke Bouvard'
    Copyright            = '(c) 2026 Luke Bouvard. MIT License.'
    Description          = 'MIRA: network discovery, inventory, hierarchical topology and change reporting without a server.'
    PowerShellVersion    = '7.6'
    CompatiblePSEditions = @('Core')
    # lib/SharpSnmpLib.dll is not in Git: run ./build/build.ps1 -Task Fetch before importing.
    RequiredAssemblies   = @('lib/SharpSnmpLib.dll')
    FormatsToProcess     = @('Formats/Mira.format.ps1xml')
    FunctionsToExport    = @('Compare-MiraScan', 'Get-MiraDevice', 'Get-MiraScan', 'New-MiraSnmpCredential')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            Tags         = @('network', 'inventory', 'discovery', 'snmp', 'lldp', 'topology', 'PSEdition_Core', 'Windows', 'Linux', 'MacOS')
            LicenseUri   = 'https://github.com/Luke-Bouvard/MIRA/blob/main/LICENSE'
            ProjectUri   = 'https://github.com/Luke-Bouvard/MIRA'
            ReleaseNotes = 'https://github.com/Luke-Bouvard/MIRA/blob/main/CHANGELOG.md'
        }
    }
}
