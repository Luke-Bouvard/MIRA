@{
    SharpSnmpLib = @{
        Package      = 'Lextm.SharpSnmpLib'
        Version      = '12.5.8'
        Url          = 'https://api.nuget.org/v3-flatcontainer/lextm.sharpsnmplib/{0}/lextm.sharpsnmplib.{0}.nupkg'
        Sha256       = '5e22119bf999f00b81f9880320bf314499aae15d129ee681eb119ea1d5142c84'
        Extract      = 'lib/net8.0/SharpSnmpLib.dll'
        LicenseFiles = @()
        License      = 'MIT'
        TargetPath   = 'src/Mira/lib/SharpSnmpLib.dll'
    }
    VisNetwork   = @{
        Package      = 'vis-network'
        Version      = '10.1.5'
        Url          = 'https://registry.npmjs.org/vis-network/-/vis-network-{0}.tgz'
        Sha256       = '33178a58abef773d4f8e77425d7b74c0a250349102f4c75f4a9d170ca3f1f437'
        Extract      = 'package/standalone/umd/vis-network.min.js'
        LicenseFiles = @('package/LICENSE-MIT')
        License      = 'Apache-2.0 OR MIT (used under MIT)'
        TargetPath   = 'src/Mira/Data/report/vendor/vis-network.min.js'
    }
    DevModules   = @{
        Pester           = '6.2.0'
        PSScriptAnalyzer = '1.25.0'
    }
}
