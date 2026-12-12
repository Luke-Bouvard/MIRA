# A worker shaped like the SnmpWalk worker (plan section 5.6): a self-contained script block that
# takes one hashtable and returns plain data. It sends no traffic: the data comes from the item.
# It also calls a module function and a cmdlet, to show which mocks reach it in each mode.
$script:PocWorkers = @{}
$script:PocWorkers['PocWalk'] = {
    param([hashtable] $Item)

    $marker = try {
        Get-PocMarker
    } catch [System.Management.Automation.CommandNotFoundException] {
        'not available'
    }
    $name = 'host-{0}' -f $Item.Address.Replace('.', '-')
    [pscustomobject]@{
        Address  = $Item.Address
        Varbinds = @(
            @{ Oid = '1.3.6.1.2.1.1.5.0'; Type = 'OctetString'; Text = $name; Hex = [System.Convert]::ToHexString([System.Text.Encoding]::UTF8.GetBytes($name)) }
            @{ Oid = '1.3.6.1.2.1.1.3.0'; Type = 'TimeTicks'; Text = [string]($Item.Index * 100); Hex = $null }
        )
        Marker   = $marker
        Year     = (Get-Date).Year
        Runspace = [runspace]::DefaultRunspace.InstanceId.ToString()
    }
}
