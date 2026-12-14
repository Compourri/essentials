param (
    [switch]$Run
)

$OFS = "`r`n"

# Variable to sync between runspaces
$sync = [Hashtable]::Synchronized(@{})
$sync.configs = @{}

$script = (Get-Content -Path scripts\start.ps1) -replace '#{replaceme}', (Get-Date -Format 'yy.MM.dd')
$isLocalCompile = -not [string]::Equals($env:GITHUB_ACTIONS, "true", [StringComparison]::OrdinalIgnoreCase)
$script = $script -replace '#{islocalcompile}', $isLocalCompile.ToString().ToLowerInvariant()

$script += Get-ChildItem -Path functions -Recurse -File | ForEach-Object {
    Get-Content -Path $_.FullName -Raw
}

Get-ChildItem config -File -Filter *.json | ForEach-Object {
    $obj = Get-Content -Path $_.FullName -Raw | ConvertFrom-Json

    if ($_.Name -eq "applications.json") {
        $fixed = [ordered]@{}
        foreach ($p in $obj.PSObject.Properties) {
            $fixed["WPFInstall$($p.Name)"] = $p.Value
        }
        $obj = [pscustomobject]$fixed
    }

    $json = $obj | ConvertTo-Json -Depth 10

    $sync.configs[$_.BaseName] = $obj
    $script += "`$sync.configs.$($_.BaseName) = @'`r`n$json`r`n'@ | ConvertFrom-Json"
}

# Embed the bundled app icons so the Install tab never waits on a favicon service.
$icons = [ordered]@{}
Get-ChildItem -Path (Join-Path $PSScriptRoot "config\icons") -Filter *.png -File -ErrorAction SilentlyContinue | ForEach-Object {
    $icons[$_.BaseName] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName))
}
$iconsJson = ([pscustomobject]$icons) | ConvertTo-Json -Compress
$script += "`$sync.configs.icons = @'`r`n$iconsJson`r`n'@ | ConvertFrom-Json"

$xaml = Get-Content -Path xaml\inputXML.xaml -Raw
$script += "`$inputXML = @'`r`n$xaml`r`n'@"

# Embed the Compourri logo PNG so the UI never downloads it at runtime.
# A remote BitmapImage ctor on the transient off-thread asset runspace throws
# "COM object that has been separated from its underlying RCW" and can kill
# the interface thread; bytes + OnLoad + Freeze is thread-safe and offline-capable.
$logoBytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot "essentials.png"))
$script += ("`$sync.CompourriLogoPng = '" + [Convert]::ToBase64String($logoBytes) + "'")
$autounattendXml = Get-Content -Path tools\autounattend.xml -Raw
$script += "`$WinUtilAutounattendXml = @'`r`n$autounattendXml`r`n'@"

$script += Get-Content -Path scripts\main.ps1 -Raw

Set-Content -Path winutil.ps1 -Value $script

if ($Run) {
    .\Winutil.ps1
}
