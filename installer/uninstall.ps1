# MuScriptor for REAPER - uninstaller.
#
# By default only the files installed by install.ps1 are moved to a timestamped
# _MuScriptor-removed-* folder. Models, analyzer environments, jobs, logs and
# settings are kept. Use -PurgeData to delete those as well.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File uninstall.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File uninstall.ps1 -PurgeData -Yes

[CmdletBinding()]
param(
    [string]$ReaperPath,
    [string]$InstallDir,
    [switch]$PurgeData,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$defaultFiles = @(
    'MuScriptor.lua',
    'muscriptor_worker.exe',
    'muscriptor_bp.py',
    'muscriptor_transkun.py',
    'logo_muscriptor_final.png',
    'MUSCRIPTOR_JOBS_RU.md'
)

function Resolve-Target {
    param(
        [Parameter(Mandatory = $true)][string]$ResourcePath,
        [string]$Directory
    )

    $scripts = Join-Path $ResourcePath 'Scripts'
    if ($Directory) {
        if ([System.IO.Path]::IsPathRooted($Directory)) {
            return [System.IO.Path]::GetFullPath($Directory)
        }
        return [System.IO.Path]::GetFullPath((Join-Path $scripts $Directory))
    }
    return [System.IO.Path]::GetFullPath($scripts)
}

function Find-ManifestTarget {
    param(
        [Parameter(Mandatory = $true)][string]$ResourcePath
    )

    $scripts = Join-Path $ResourcePath 'Scripts'
    if (-not (Test-Path -LiteralPath $scripts -PathType Container)) { return $null }
    $direct = Join-Path $scripts 'MuScriptor.install.json'
    if (Test-Path -LiteralPath $direct -PathType Leaf) { return $scripts }

    $found = @(Get-ChildItem -LiteralPath $scripts -Filter 'MuScriptor.install.json' -File -Recurse -Depth 2 -ErrorAction SilentlyContinue)
    if ($found.Count -gt 0) {
        return (Split-Path -Parent $found[0].FullName)
    }
    return $null
}

function Read-InstalledFiles {
    param([Parameter(Mandatory = $true)][string]$Target)

    $metaPath = Join-Path $Target 'MuScriptor.install.json'
    if (Test-Path -LiteralPath $metaPath -PathType Leaf) {
        try {
            $meta = Get-Content -LiteralPath $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($meta.files) {
                return @($meta.files | ForEach-Object { [string]$_.name })
            }
        }
        catch {
            Write-Warn 'MuScriptor.install.json could not be read; using the default file list.'
        }
    }
    return $defaultFiles
}

try {
    Write-Host ''
    Write-Host '  MuScriptor for REAPER - uninstaller' -ForegroundColor White

    $resource = Get-ReaperResourcePath -Explicit $ReaperPath
    if (-not $resource) {
        throw 'REAPER resource folder not found. Pass -ReaperPath "C:\Users\<you>\AppData\Roaming\REAPER".'
    }

    $target = $null
    if ($InstallDir) {
        $target = Resolve-Target -ResourcePath $resource -Directory $InstallDir
    }
    else {
        $target = Find-ManifestTarget -ResourcePath $resource
        if (-not $target) {
            $target = Resolve-Target -ResourcePath $resource
        }
    }

    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
        Write-Warn "Nothing to remove: $target does not exist."
        exit 0
    }

    Assert-NoWorkerRunning

    Write-Step "Removing MuScriptor from $target"
    $files = Read-InstalledFiles -Target $target
    $removedDir = Join-Path $target ('_MuScriptor-removed-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $removed = 0
    foreach ($name in $files) {
        if ([System.IO.Path]::GetFileName($name) -ne $name) { continue }
        $path = Join-Path $target $name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        if (-not (Test-Path -LiteralPath $removedDir -PathType Container)) {
            New-Item -ItemType Directory -Path $removedDir -Force | Out-Null
        }
        Move-Item -LiteralPath $path -Destination (Join-Path $removedDir $name) -Force
        Write-Ok "removed $name"
        $removed++
    }

    $metaPath = Join-Path $target 'MuScriptor.install.json'
    if (Test-Path -LiteralPath $metaPath -PathType Leaf) {
        Move-Item -LiteralPath $metaPath -Destination (Join-Path $removedDir 'MuScriptor.install.json') -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $metaPath) { Remove-Item -LiteralPath $metaPath -Force }
    }

    if ($removed -eq 0) {
        Write-Warn 'No installed MuScriptor files were found (they may have been removed already).'
    }
    else {
        Write-Ok "Installed files moved to $removedDir"
    }

    if ($PurgeData) {
        if (-not $Yes) {
            if (-not [Environment]::UserInteractive) {
                throw 'PurgeData needs -Yes when running non-interactively.'
            }
            Write-Host ''
            Write-Host 'This deletes downloaded models, Basic Pitch/Transkun environments, job folders, logs and UI settings.' -ForegroundColor Yellow
            $answer = Read-Host 'Type YES to continue'
            if ($answer -notin @('YES', 'yes', 'Yes')) {
                Write-Warn 'Purge cancelled. Installed files are already removed.'
                exit 0
            }
        }

        Write-Step 'Purging models, tools and job data'
        $paths = @(
            (Join-Path $target 'MuScriptorTools'),
            (Join-Path $resource 'MuScriptorJobs')
        )
        foreach ($path in $paths) {
            if (Test-Path -LiteralPath $path) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
                Write-Ok "deleted $path"
            }
        }

        $patterns = @('muscriptor-*.gguf', 'muscriptor-*.gguf.part', 'muscriptor-*.gguf.download', 'muscriptor-*.gguf.done', 'muscriptor-*.gguf.error', 'MuScriptor.log', 'MuScriptor.ui.ini')
        foreach ($pattern in $patterns) {
            Get-ChildItem -LiteralPath $target -Filter $pattern -File -ErrorAction SilentlyContinue | ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                Write-Ok "deleted $($_.Name)"
            }
        }
    }
    else {
        Write-Host ''
        Write-Host 'Kept: models (*.gguf), MuScriptorTools, MuScriptorJobs, MuScriptor.log, MuScriptor.ui.ini.' -ForegroundColor DarkGray
        Write-Host 'Run again with -PurgeData to delete them.' -ForegroundColor DarkGray
    }

    exit 0
}
catch {
    Write-Fail $_.Exception.Message
    exit 1
}
