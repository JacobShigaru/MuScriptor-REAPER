# Verifies the ReaPack repository and simulates a ReaPack installation.
#
# ReaPack installs the package into:
#   Scripts\<repository name>\<category>\<file>
# (the repository name is the <index name="..."> value unless the user renames
# the remote). MuScriptor looks for muscriptor_worker.exe, the Python helpers
# and the logo next to MuScriptor.lua, so every source must land in that one
# directory.
#
# The script reads index.xml, resolves each <source> URL to a local file (raw
# GitHub URLs map to the repository itself, the worker URL maps to the release
# payload), copies the files into a temporary REAPER profile and verifies the
# result. No REAPER files and no network are touched.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-reapack.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-reapack.ps1 -Keep

[CmdletBinding()]
param(
    [string]$Index,
    [string]$WorkerExe,
    [switch]$Keep
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'installer\common.ps1')

if (-not $Index) { $Index = Join-Path $root 'index.xml' }
if (-not (Test-Path -LiteralPath $Index -PathType Leaf)) {
    throw "index.xml was not found at $Index. Run tools\make-reapack.ps1 first."
}

function Assert-Reapack {
    param(
        [Parameter(Mandatory = $true)][bool]$Condition,
        [Parameter(Mandatory = $true)][string]$Message
    )
    if (-not $Condition) { throw $Message }
}

$text = [System.IO.File]::ReadAllText($Index, [System.Text.Encoding]::UTF8)
[xml]$document = $text
$node = $document.index
Assert-Reapack ($node.version -eq '1') "Unexpected index version: $($node.version)"
Assert-Reapack (-not [string]::IsNullOrWhiteSpace($node.name)) 'The index has no name; ReaPack would use an empty install folder.'

$category = $node.category
Assert-Reapack ($null -ne $category) 'The index has no <category> element.'
$package = $category.reapack
Assert-Reapack ($null -ne $package) 'The index has no <reapack> package.'
Assert-Reapack ($package.type -eq 'script') "Expected a script package, got: $($package.type)"

$version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw -Encoding ASCII).Trim()
Assert-Reapack ($package.version.name -eq $version) "Index version $($package.version.name) does not match VERSION ($version)."
Assert-Reapack ($package.version.time -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') "Version time is not ISO 8601 UTC: $($package.version.time)"
Assert-Reapack ($package.name -eq 'MuScriptor.lua') "The package name must be the main script file, got: $($package.name)"

$sources = @($package.version.source)
Assert-Reapack ($sources.Count -eq 5) "Expected 5 source files, found $($sources.Count)."
$mainSources = @($sources | Where-Object { $_.main -eq 'main' })
Assert-Reapack ($mainSources.Count -eq 1) 'Exactly one source must carry main="main".'
Assert-Reapack ($mainSources[0].file -eq $package.name) 'The main source and the package name disagree.'

$expected = @('MuScriptor.lua', 'muscriptor_worker.exe', 'muscriptor_bp.py', 'muscriptor_transkun.py', 'logo_muscriptor_final.png')
$actual = @($sources | ForEach-Object { [string]$_.file })
foreach ($name in $expected) {
    Assert-Reapack ($actual -contains $name) "Source file is missing from index.xml: $name"
}
foreach ($name in $actual) {
    Assert-Reapack ($expected -contains $name) "index.xml has an unexpected source: $name"
    Assert-Reapack (($name -notmatch '\.\.') -and ($name -notmatch '^/') -and ($name -notmatch '\\')) "Source path must stay a plain file name: $name"
}

$tag = 'v' + $version
$rawPrefix = 'https://raw.githubusercontent.com/'
$releasePattern = '/releases/download/v([^/]+)/(.+)$'

function Resolve-Source {
    param(
        [Parameter(Mandatory = $true)][string]$Url
    )
    $url = [uri]::UnescapeDataString($Url)
    if ($url.StartsWith($rawPrefix)) {
        $rest = $url.Substring($rawPrefix.Length)
        $parts = $rest.Split('/')
        Assert-Reapack ($parts.Count -ge 4) "Malformed raw URL: $Url"
        Assert-Reapack ($parts[2] -eq $tag) "Raw URL does not point at $tag : $Url"
        $relative = ($parts[3..($parts.Count - 1)] -join '/')
        return (Join-Path $root $relative)
    }
    if ($url -match $releasePattern) {
        Assert-Reapack ($Matches[1] -eq $version) "Release URL does not point at v$version : $Url"
        $asset = $Matches[2]
        $candidates = @()
        if ($WorkerExe) { $candidates += $WorkerExe }
        $candidates += @(
            (Join-Path $root "dist\MuScriptor-$version\payload\$asset"),
            (Join-Path $root $asset),
            (Join-Path (Split-Path -Parent $root) "bn\$asset"),
            (Join-Path (Split-Path -Parent $root) $asset)
        )
        foreach ($candidate in $candidates) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
        throw "Cannot resolve release asset $asset. Build it first with tools\make-release.ps1 -WorkerExe <path>."
    }
    throw "Unexpected source host (only raw GitHub files and GitHub release assets are allowed): $Url"
}

$temp = Join-Path $env:TEMP ('MuScriptor-reapack-' + [guid]::NewGuid().ToString('N'))
try {
    $target = Join-Path $temp ("reaper\Scripts\" + $node.name + '\' + $category.name)
    New-Item -ItemType Directory -Path $target -Force | Out-Null

    foreach ($source in $sources) {
        $local = Resolve-Source -Url $source.InnerText
        Assert-Reapack (Test-Path -LiteralPath $local -PathType Leaf) "Source file does not exist locally: $local"
        $destination = Join-Path $target $source.file
        Copy-Item -LiteralPath $local -Destination $destination -Force
        Assert-Reapack ((Get-Item -LiteralPath $destination).Length -gt 0) "Installed file is empty: $($source.file)"
    }

    $installedMain = Join-Path $target 'MuScriptor.lua'
    $installedWorker = Join-Path $target 'muscriptor_worker.exe'
    Assert-Reapack (Test-Path -LiteralPath $installedMain) 'The main script was not installed.'
    Assert-Reapack (Test-Path -LiteralPath $installedWorker) 'The worker was not installed next to the script.'

    $header = [System.IO.File]::ReadAllBytes($installedWorker)
    Assert-Reapack ($header.Length -gt 1 -and $header[0] -eq 0x4D -and $header[1] -eq 0x5A) 'muscriptor_worker.exe is not a PE (MZ) binary.'

    $mainText = [System.IO.File]::ReadAllText($installedMain, [System.Text.Encoding]::UTF8)
    Assert-Reapack ($mainText.Contains("join(script_dir, 'muscriptor_worker.exe')")) 'MuScriptor.lua no longer resolves the worker from script_dir.'
    Assert-Reapack ($mainText.Contains("join(script_dir, 'muscriptor_bp.py')")) 'MuScriptor.lua no longer resolves muscriptor_bp.py from script_dir.'
    Assert-Reapack ($mainText.Contains("join(script_dir, 'logo_muscriptor_final.png')")) 'MuScriptor.lua no longer resolves the logo from script_dir.'

    $manifestPath = Join-Path $root "dist\MuScriptor-$version\payload\manifest.json"
    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $entry = @($manifest.files | Where-Object { $_.path -eq 'muscriptor_worker.exe' })
        if ($entry.Count -eq 1) {
            $hash = Get-FileSha256 -Path $installedWorker
            Assert-Reapack ($hash -eq $entry[0].sha256) "The worker asset does not match the installer payload hash ($hash)."
        }
    }

    $total = (Get-ChildItem -LiteralPath $target -File | Measure-Object -Property Length -Sum).Sum
    Write-Ok ("ReaPack install simulation: " + $target)
    Write-Ok ("Files: " + $sources.Count + " (" + [math]::Round($total / 1MB, 1) + " MB)")
    Write-Ok ("Package: " + $node.name + "/" + $category.name + "/" + $package.name + " " + $version)
}
finally {
    if (-not $Keep) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
    else {
        Write-Note "Kept $temp"
    }
}
exit 0
