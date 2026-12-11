#Requires -Version 7.4
<#
.SYNOPSIS
    PoC 4 (task P0.7): builds offline HTML pages that render a generated topology with vis-network under the strict CSP of plan 5.9.

.DESCRIPTION
    Generates a synthetic topology in the shape of plan 5.5: one core, distribution and access
    switches, subnet nodes linked to the distribution switch that routes them, and endpoints
    linked to their subnet node. Levels follow 5.5: core 0, distribution 1, access 2,
    subnet 3, endpoint 4. One endpoint carries a device name with markup.

    The pages are built the way plan 5.9 builds the report: template.html with the four
    placeholders, the model as JSON from ConvertTo-Json -EscapeHandling EscapeHtml, vis-network
    and the PoC script inline, and a CSP meta element with the SHA-256 hash of each script.
    Placeholders that insert trusted text are replaced first and the model JSON last, so text in
    the data can never be taken for a placeholder. Script text is normalized to LF before it
    is hashed and embedded, because the HTML parser turns CRLF and a lone CR into LF before the
    browser hashes the script.

    Pages written to -OutputPath:

    * report-500.html: 25 switches, 465 endpoints, 10 subnets (the PoC 4 scale). Eight modes,
      three runs each, nothing rendered when the page opens.
    * report-5600.html: 500 switches, 5 000 endpoints, 100 subnets (the large lab, plan 7.2).
      Six modes, one run each, cheapest first, nothing rendered when the page opens.
    * control-crlf-raw-hash.html: the 500 page with the PoC script in CRLF and its hash taken
      over the CRLF text. The browser should block the PoC script.
    * control-crlf-lf-hash.html: the same CRLF script with the hash taken over the LF text. The
      browser should run it.

    After writing, every page is checked: each inline script is hashed the way the browser does
    (CRLF and CR as LF) and compared with the CSP, and the raw device name must not appear in the page.

.PARAMETER OutputPath
    Folder for the pages. Created when missing.

.PARAMETER VisPath
    vis-network.min.js as Fetch extracts it.

.EXAMPLE
    pwsh -NoProfile -File ./poc/04-report/New-ReportPoc.ps1

    Writes the four pages to out/poc04.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string] $OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../out/poc04'),

    [ValidateNotNullOrEmpty()]
    [string] $VisPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../src/Mira/Data/report/vendor/vis-network.min.js')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

$payload = '</script><script>window.pocPwned=true</script><img src=x onerror="window.pocPwned=true">'
$placeholders = @('<!--MIRA:CSP-->', '/*MIRA:VIS*/', '/*MIRA:APP*/', '{{MIRA_DATA}}', '{{POC_HEADING}}')

function Get-PocNode {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string] $Label,
        [Parameter(Mandatory)] [int] $Level,
        [Parameter(Mandatory)] [string] $Group,
        [string] $Ip,
        [string] $Mac,
        [string] $Model
    )

    [ordered]@{ id = $Id; label = $Label; level = $Level; group = $Group; ip = $Ip; mac = $Mac; model = $Model }
}

function Get-PocMac {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [int] $Number)

    '02:00:00:{0:x2}:{1:x2}:{2:x2}' -f (($Number -shr 16) -band 255), (($Number -shr 8) -band 255), ($Number -band 255)
}

function Get-PocSwitchIp {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [int] $Number)

    '198.19.{0}.{1}' -f [Math]::Floor($Number / 250), (($Number % 250) + 1)
}

function Get-PocTopology {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [ValidateRange(4, 10000)] [int] $Switches,
        [Parameter(Mandatory)] [ValidateRange(1, 100000)] [int] $Hosts,
        [Parameter(Mandatory)] [ValidateRange(1, 250)] [int] $Subnets,
        [Parameter(Mandatory)] [string] $VisVersion,
        [Parameter(Mandatory)] [string[]] $RunModes,
        [Parameter(Mandatory)] [ValidateRange(1, 10)] [int] $RunsPerMode,
        [string] $InitialMode
    )

    $nodes = [System.Collections.Generic.List[object]]::new()
    $edges = [System.Collections.Generic.List[object]]::new()
    $distributionCount = [Math]::Max(2, [int][Math]::Round($Switches / 25))
    $accessCount = $Switches - 1 - $distributionCount
    $switchNumber = 0

    $switchNumber++
    $nodes.Add((Get-PocNode -Id 'core-01' -Label 'core-01' -Level 0 -Group 'core' -Ip (Get-PocSwitchIp -Number $switchNumber) -Mac (Get-PocMac -Number $switchNumber) -Model 'Router model C'))
    for ($d = 1; $d -le $distributionCount; $d++) {
        $switchNumber++
        $id = 'dist-{0:d2}' -f $d
        $nodes.Add((Get-PocNode -Id $id -Label $id -Level 1 -Group 'distribution' -Ip (Get-PocSwitchIp -Number $switchNumber) -Mac (Get-PocMac -Number $switchNumber) -Model 'Switch model D'))
        $edges.Add([ordered]@{ from = 'core-01'; to = $id })
    }
    for ($a = 1; $a -le $accessCount; $a++) {
        $switchNumber++
        $id = 'acc-{0:d3}' -f $a
        $nodes.Add((Get-PocNode -Id $id -Label $id -Level 2 -Group 'access' -Ip (Get-PocSwitchIp -Number $switchNumber) -Mac (Get-PocMac -Number $switchNumber) -Model 'Switch model A'))
        $edges.Add([ordered]@{ from = ('dist-{0:d2}' -f ((($a - 1) % $distributionCount) + 1)); to = $id })
        if ($a % 2 -eq 0) {
            $edges.Add([ordered]@{ from = ('dist-{0:d2}' -f (($a % $distributionCount) + 1)); to = $id })
        }
    }

    $memberCount = [int[]]::new($Subnets)
    for ($h = 0; $h -lt $Hosts; $h++) { $memberCount[$h % $Subnets]++ }
    for ($s = 0; $s -lt $Subnets; $s++) {
        $id = 'net-198.18.{0}.0/24' -f ($s + 1)
        $subnet = Get-PocNode -Id $id -Label ('198.18.{0}.0/24' -f ($s + 1)) -Level 3 -Group 'subnet'
        $subnet['memberCount'] = $memberCount[$s]
        $nodes.Add($subnet)
        $edges.Add([ordered]@{ from = ('dist-{0:d2}' -f (($s % $distributionCount) + 1)); to = $id })
    }
    for ($h = 0; $h -lt $Hosts; $h++) {
        $s = $h % $Subnets
        $hostIndex = [Math]::Floor($h / $Subnets)
        $id = 'host-{0:d5}' -f ($h + 1)
        $label = if ($h -eq 0) { $payload } else { $id }
        $nodes.Add((Get-PocNode -Id $id -Label $label -Level 4 -Group 'endpoint' -Ip ('198.18.{0}.{1}' -f ($s + 1), ($hostIndex + 10)) -Mac (Get-PocMac -Number (100000 + $h)) -Model 'Workstation'))
        $edges.Add([ordered]@{ from = ('net-198.18.{0}.0/24' -f ($s + 1)); to = $id })
    }

    [ordered]@{
        meta  = [ordered]@{
            name          = $Name
            visVersion    = $VisVersion
            nodeCount     = $nodes.Count
            edgeCount     = $edges.Count
            subnetCount   = $Subnets
            runModes      = $RunModes
            runsPerMode   = $RunsPerMode
            initialMode   = $InitialMode
            payload       = $payload
            payloadNodeId = 'host-00001'
        }
        nodes = $nodes
        edges = $edges
    }
}

function Get-PocCspHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Text)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    [Convert]::ToBase64String([System.Security.Cryptography.SHA256]::HashData($bytes))
}

function ConvertTo-PocPage {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Template,
        [Parameter(Mandatory)] [string] $VisText,
        [Parameter(Mandatory)] [string] $AppText,
        [Parameter(Mandatory)] [string] $DataJson,
        [Parameter(Mandatory)] [string] $Heading,
        [ValidateSet('Lf', 'CrlfRawHash', 'CrlfLfHash')] [string] $Variant = 'Lf'
    )

    foreach ($placeholder in $placeholders) {
        $count = ([regex]::Matches($Template, [regex]::Escape($placeholder))).Count
        if ($count -ne 1) { throw "template.html must contain $placeholder exactly once, found $count." }
    }
    $vis = $VisText.Replace("`r`n", "`n").Replace("`r", "`n")
    $app = $AppText.Replace("`r`n", "`n").Replace("`r", "`n")
    foreach ($script in @($vis, $app)) {
        foreach ($forbidden in @($placeholders + '</script' + '<!--')) {
            if ($script.IndexOf($forbidden, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                throw "A script contains '$forbidden', which would break the page."
            }
        }
    }

    $appHashText = $app
    if ($Variant -ne 'Lf') {
        $app = $app.Replace("`n", "`r`n")
        if ($Variant -eq 'CrlfRawHash') { $appHashText = $app }
    }
    $csp = "default-src 'none'; script-src 'sha256-{0}' 'sha256-{1}'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'" -f (Get-PocCspHash -Text $vis), (Get-PocCspHash -Text $appHashText)
    $cspMeta = '<meta http-equiv="Content-Security-Policy" content="{0}">' -f $csp

    # Trusted text first, the model JSON last.
    $Template.
    Replace('<!--MIRA:CSP-->', $cspMeta).
    Replace('{{POC_HEADING}}', [System.Net.WebUtility]::HtmlEncode($Heading)).
    Replace('/*MIRA:VIS*/', $vis).
    Replace('/*MIRA:APP*/', $app).
    Replace('{{MIRA_DATA}}', $DataJson)
}

function Test-PocPage {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Html
    )

    $csp = [regex]::Match($Html, 'http-equiv="Content-Security-Policy" content="([^"]*)"').Groups[1].Value
    $allowed = [System.Collections.Generic.List[string]]::new()
    $blocked = [System.Collections.Generic.List[string]]::new()
    $index = 0
    foreach ($match in [regex]::Matches($Html, '(?s)<script>(.*?)</script>')) {
        $index++
        $text = $match.Groups[1].Value.Replace("`r`n", "`n").Replace("`r", "`n")
        $label = 'script {0} ({1} chars)' -f $index, $text.Length
        if ($csp.Contains("'sha256-$(Get-PocCspHash -Text $text)'")) { $allowed.Add($label) } else { $blocked.Add($label) }
    }
    [pscustomobject]@{
        Page          = $Name
        SizeKB        = [Math]::Round([System.Text.Encoding]::UTF8.GetByteCount($Html) / 1KB)
        Allowed       = $allowed -join ', '
        Blocked       = $blocked -join ', '
        RawPayloadHit = $Html.Contains($payload)
    }
}

$resolvedVis = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($VisPath)
if (-not (Test-Path -LiteralPath $resolvedVis -PathType Leaf)) {
    throw "vis-network not found at $resolvedVis. Run: pwsh -NoProfile -Command './build/build.ps1 -Task Fetch'"
}
$visText = [System.IO.File]::ReadAllText($resolvedVis)
$visVersion = [regex]::Match($visText, '@version\s+(\S+)').Groups[1].Value
$template = [System.IO.File]::ReadAllText((Join-Path -Path $PSScriptRoot -ChildPath 'template.html'))
$appText = [System.IO.File]::ReadAllText((Join-Path -Path $PSScriptRoot -ChildPath 'poc.js'))
$outputFolder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutputPath)
$null = New-Item -ItemType Directory -Path $outputFolder -Force
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$allModes = @('hier', 'hier-static', 'hier-cluster', 'hier-cluster-each', 'hier-ondemand', 'hier-static-ondemand', 'free', 'free-cluster')
# Cheapest first, one run each: a mode that lays out all 5 600 nodes may freeze the page.
$largeModes = @('hier-static-ondemand', 'hier-ondemand', 'free-cluster', 'hier-cluster', 'free', 'hier-static')
$small = Get-PocTopology -Name 'report-500' -Switches 25 -Hosts 465 -Subnets 10 -VisVersion $visVersion -RunModes $allModes -RunsPerMode 3
$large = Get-PocTopology -Name 'report-5600' -Switches 500 -Hosts 5000 -Subnets 100 -VisVersion $visVersion -RunModes $largeModes -RunsPerMode 1

$pages = @(
    @{ File = 'report-500.html'; Model = $small; Variant = 'Lf'; Heading = 'MIRA PoC 4: 500 nodes' }
    @{ File = 'report-5600.html'; Model = $large; Variant = 'Lf'; Heading = 'MIRA PoC 4: 5 600 nodes (large lab)' }
    @{ File = 'control-crlf-raw-hash.html'; Model = $small; Variant = 'CrlfRawHash'; Heading = 'Control: PoC script in CRLF, hash over the CRLF text. Expected: the PoC script is blocked' }
    @{ File = 'control-crlf-lf-hash.html'; Model = $small; Variant = 'CrlfLfHash'; Heading = 'Control: PoC script in CRLF, hash over the LF text. Expected: the PoC script runs' }
)
foreach ($page in $pages) {
    $json = $page.Model | ConvertTo-Json -Depth 12 -Compress -EscapeHandling EscapeHtml
    $html = ConvertTo-PocPage -Template $template -VisText $visText -AppText $appText -DataJson $json -Heading $page.Heading -Variant $page.Variant
    $path = Join-Path -Path $outputFolder -ChildPath $page.File
    [System.IO.File]::WriteAllText($path, $html, $utf8NoBom)
    $check = Test-PocPage -Name $page.File -Html $html
    $check | Add-Member -NotePropertyName Nodes -NotePropertyValue $page.Model.meta.nodeCount
    $check | Add-Member -NotePropertyName Edges -NotePropertyValue $page.Model.meta.edgeCount
    $check
}
