# Builds the offline setup ZIP that is attached to a GitHub release.
# Also copies the worker to dist\muscriptor_worker.exe: ReaPack installs that
# release asset, and SHA256SUMS.txt covers both files.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-release.ps1 `
#       -WorkerExe C:\build\muscriptor_worker.exe
#
# The ZIP contains the installer, the payload, README/LICENSE/CHANGELOG and a
# manifest.json with SHA256 hashes for every installed file.

[CmdletBinding()]
param(
    [string]$Version,
    [string]$WorkerExe,
    [string]$OutDir,
    [switch]$NoZip
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'installer\common.ps1')

if (-not $OutDir) { $OutDir = Join-Path $root 'dist' }
if (-not $Version) {
    $Version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw -Encoding ASCII).Trim()
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "Version must look like 1.2.3, got: $Version"
}

if (-not $WorkerExe) {
    $candidates = @(
        (Join-Path $root 'muscriptor_worker.exe'),
        (Join-Path $root 'worker\muscriptor_worker.exe'),
        (Join-Path (Split-Path -Parent $root) 'bn\muscriptor_worker.exe'),
        (Join-Path (Split-Path -Parent $root) 'muscriptor_worker.exe')
    )
    $WorkerExe = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $WorkerExe -or -not (Test-Path -LiteralPath $WorkerExe -PathType Leaf)) {
    throw 'muscriptor_worker.exe not found. Pass -WorkerExe <path> or build it first (see docs/BUILD_WORKER.md).'
}
$WorkerExe = (Resolve-Path -LiteralPath $WorkerExe).Path

$sourceFiles = @(
    'MuScriptor.lua',
    'muscriptor_bp.py',
    'muscriptor_transkun.py',
    'logo_muscriptor_final.png'
)
foreach ($name in $sourceFiles) {
    if (-not (Test-Path -LiteralPath (Join-Path $root $name) -PathType Leaf)) {
        throw "Repository file missing: $name"
    }
}
$guide = Join-Path $root 'docs\USER_GUIDE_RU.md'
if (-not (Test-Path -LiteralPath $guide -PathType Leaf)) {
    throw 'docs\USER_GUIDE_RU.md is missing.'
}

$stageName = "MuScriptor-$Version"
$stage = Join-Path $OutDir $stageName
if (Test-Path -LiteralPath $stage) {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
$payload = Join-Path $stage 'payload'
$installerDir = Join-Path $stage 'installer'
New-Item -ItemType Directory -Path $payload -Force | Out-Null
New-Item -ItemType Directory -Path $installerDir -Force | Out-Null

Write-Step "Staging MuScriptor $Version"
foreach ($name in $sourceFiles) {
    Copy-Item -LiteralPath (Join-Path $root $name) -Destination (Join-Path $payload $name) -Force
}
Copy-Item -LiteralPath $guide -Destination (Join-Path $payload 'MUSCRIPTOR_JOBS_RU.md') -Force
Copy-Item -LiteralPath $WorkerExe -Destination (Join-Path $payload 'muscriptor_worker.exe') -Force
# ReaPack installs the worker from this release asset, so keep a copy next to
# the setup ZIP (dist\muscriptor_worker.exe) for the release workflow.
Copy-Item -LiteralPath $WorkerExe -Destination (Join-Path $OutDir 'muscriptor_worker.exe') -Force

foreach ($name in @('install.ps1', 'uninstall.ps1', 'common.ps1')) {
    Copy-Item -LiteralPath (Join-Path $root "installer\$name") -Destination (Join-Path $installerDir $name) -Force
}
foreach ($name in @('Install-MuScriptor.cmd', 'Uninstall-MuScriptor.cmd', 'README.md', 'LICENSE', 'NOTICE', 'CHANGELOG.md', 'VERSION', 'logo_muscriptor_final.png')) {
    $path = Join-Path $root $name
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Copy-Item -LiteralPath $path -Destination (Join-Path $stage $name) -Force
    }
}
$docsSource = Join-Path $root 'docs'
if (Test-Path -LiteralPath $docsSource -PathType Container) {
    Copy-Item -LiteralPath $docsSource -Destination (Join-Path $stage 'docs') -Recurse -Force
}

Write-Step 'Writing manifest'
$files = @()
foreach ($item in (Get-ChildItem -LiteralPath $payload -File | Sort-Object Name)) {
    if ($item.Name -eq 'manifest.json') { continue }
    $files += [ordered]@{
        path   = $item.Name
        size   = $item.Length
        sha256 = (Get-FileSha256 -Path $item.FullName)
    }
}
$manifest = [ordered]@{
    name      = 'MuScriptor'
    version   = $Version
    createdAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    files     = $files
}
$json = $manifest | ConvertTo-Json -Depth 6
Write-Utf8NoBom -Path (Join-Path $payload 'manifest.json') -Content $json
Write-Ok ("manifest.json: " + $files.Count + ' files')

$total = (Get-ChildItem -LiteralPath $stage -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Ok ("Staged " + [math]::Round($total / 1MB, 1) + ' MB in ' + $stage)

if ($NoZip) {
    exit 0
}

$zipName = "$stageName-setup.zip"
$zipPath = Join-Path $OutDir $zipName
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }

Write-Step "Compressing $zipName"
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zipPath -CompressionLevel Optimal
$hash = Get-FileSha256 -Path $zipPath
$workerHash = Get-FileSha256 -Path (Join-Path $OutDir 'muscriptor_worker.exe')
$sums = @(
    "$hash  $zipName",
    "$workerHash  muscriptor_worker.exe"
) -join [Environment]::NewLine
Write-Utf8NoBom -Path (Join-Path $OutDir 'SHA256SUMS.txt') -Content ($sums + [Environment]::NewLine)
Write-Ok ("ZIP: " + $zipPath)
Write-Ok ("SHA256: " + $hash)
Write-Ok ("Size: " + [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1) + ' MB')
exit 0
