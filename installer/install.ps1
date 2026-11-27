# MuScriptor for REAPER - offline installer.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -ReaperPath "D:\REAPER"
#   powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Payload "C:\download\payload"
#
# The script copies the MuScriptor files next to the REAPER scripts folder,
# keeps a timestamped backup of replaced files, verifies every payload hash
# from manifest.json, and never touches models, analyzer environments, logs or
# the user's REAPER configuration.

[CmdletBinding()]
param(
    [string]$ReaperPath,
    [string]$InstallDir,
    [string]$Payload,
    [switch]$NoBackup,
    [switch]$Force,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

function Show-Banner {
    if ($Quiet) { return }
    Write-Host ''
    Write-Host '  MuScriptor for REAPER - installer' -ForegroundColor White
    Write-Host '  Audio to MIDI with per-instrument tracks' -ForegroundColor DarkGray
}

function Get-PayloadPath {
    param([string]$Explicit)

    if ($Explicit) {
        if (-not (Test-Path -LiteralPath $Explicit -PathType Container)) {
            throw "Payload folder not found: $Explicit"
        }
        return (Resolve-Path -LiteralPath $Explicit).Path
    }

    $roots = @($PSScriptRoot, (Split-Path -Parent $PSScriptRoot))
    foreach ($root in $roots) {
        $bundled = Join-Path $root 'payload'
        if (Test-Path -LiteralPath $bundled -PathType Container) {
            return (Resolve-Path -LiteralPath $bundled).Path
        }
        if (Test-Path -LiteralPath (Join-Path $root 'MuScriptor.lua') -PathType Leaf) {
            return (Resolve-Path -LiteralPath $root).Path
        }
    }

    throw 'Payload folder not found. Put install.ps1 next to a payload folder, or pass -Payload <folder>.'
}

function Get-PayloadFileSource {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if ($Name -eq 'MUSCRIPTOR_JOBS_RU.md') {
        # Release payloads ship the guide under its installed name. In a git
        # checkout the same file lives in docs/USER_GUIDE_RU.md.
        foreach ($candidate in @((Join-Path $Root $Name), (Join-Path $Root 'docs\USER_GUIDE_RU.md'))) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
    return (Join-Path $Root $Name)
}

function Test-Payload {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Manifest
    )

    $required = @(
        'MuScriptor.lua',
        'muscriptor_worker.exe',
        'muscriptor_bp.py',
        'muscriptor_transkun.py',
        'logo_muscriptor_final.png',
        'MUSCRIPTOR_JOBS_RU.md'
    )

    $missing = @()
    foreach ($name in $required) {
        $path = Get-PayloadFileSource -Root $Root -Name $name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            $missing += $name
        }
        elseif ((Get-Item -LiteralPath $path).Length -le 0) {
            $missing += "$name (empty file)"
        }
    }
    if ($missing.Count -gt 0) {
        throw ("The package is incomplete. Missing: " + ($missing -join ', ') + '. Download the setup ZIP from the Releases page.')
    }

    if ($Manifest -and $Manifest.files) {
        $bad = @()
        foreach ($entry in $Manifest.files) {
            $relative = [string]$entry.path
            if ([System.IO.Path]::GetFileName($relative) -ne $relative) {
                throw "Refusing manifest path outside the payload: $relative"
            }
            $path = Join-Path $Root $relative
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                $bad += "$relative (missing)"
                continue
            }
            $actual = Get-FileSha256 -Path $path
            if ($actual -ne ([string]$entry.sha256).ToLowerInvariant()) {
                $bad += "$relative (sha256 mismatch)"
            }
        }
        if ($bad.Count -gt 0) {
            if ($Force) {
                Write-Warn ("Hash verification failed, continuing because -Force is set: " + ($bad -join '; '))
            }
            else {
                throw ("Package integrity check failed: " + ($bad -join '; ') + '. Re-download the setup ZIP, or pass -Force to install anyway.')
            }
        }
        else {
            Write-Ok "Package integrity verified ($($Manifest.files.Count) files)."
        }
    }
    else {
        Write-Warn 'manifest.json not found; installing without hash verification.'
    }
}

function Test-Prerequisites {
    param([Parameter(Mandatory = $true)][string]$ResourcePath)

    $pluginDir = Join-Path $ResourcePath 'UserPlugins'
    $imgui = @()
    if (Test-Path -LiteralPath $pluginDir -PathType Container) {
        $imgui = @(Get-ChildItem -LiteralPath $pluginDir -Filter 'reaper_imgui-*.dll' -File -ErrorAction SilentlyContinue)
    }
    if ($imgui.Count -eq 0) {
        Write-Warn 'ReaImGui was not found in UserPlugins. Install it with ReaPack first, otherwise MuScriptor stops on start.'
        Write-Note 'REAPER: Extensions -> ReaPack -> Browse packages -> search "ReaImGui" -> Install.'
    }
    else {
        Write-Ok ("ReaImGui found: " + (($imgui | ForEach-Object { $_.Name }) -join ', '))
    }

    $ffmpeg = Get-Command 'ffmpeg.exe' -ErrorAction SilentlyContinue
    if (-not $ffmpeg) {
        Write-Warn 'ffmpeg is not in PATH. MuScriptor needs it to prepare 16 kHz float WAV audio.'
        Write-Note 'Install it with: winget install Gyan.FFmpeg    (then restart REAPER)'
    }
    else {
        Write-Ok ("ffmpeg found: " + $ffmpeg.Source)
    }

    $uv = Get-Command 'uv.exe' -ErrorAction SilentlyContinue
    if (-not $uv) {
        Write-Warn 'uv is not in PATH. Basic Pitch and Transkun V2 cannot be installed from the Settings window without it.'
        Write-Note 'Optional: winget install astral-sh.uv    (or https://docs.astral.sh/uv/)'
    }
    else {
        Write-Ok ("uv found: " + $uv.Source)
    }
}

function Install-Payload {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Target,
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)][string]$ResourcePath
    )

    $names = @(
        'MuScriptor.lua',
        'muscriptor_worker.exe',
        'muscriptor_bp.py',
        'muscriptor_transkun.py',
        'logo_muscriptor_final.png',
        'MUSCRIPTOR_JOBS_RU.md'
    )

    $backupDir = Join-Path $Target ('_MuScriptor-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $backedUp = New-Object System.Collections.Generic.List[string]
    $installed = New-Object System.Collections.Generic.List[object]

    foreach ($name in $names) {
        $source = Get-PayloadFileSource -Root $Root -Name $name
        $destination = Join-Path $Target $name

        if ([System.IO.Path]::GetFullPath($source) -eq [System.IO.Path]::GetFullPath($destination)) {
            Write-Ok "$name is already in place."
            $item = Get-Item -LiteralPath $destination
            $installed.Add([pscustomobject]@{ name = $name; size = $item.Length; sha256 = (Get-FileSha256 -Path $destination) })
            continue
        }

        $same = $false
        if (Test-Path -LiteralPath $destination -PathType Leaf) {
            $same = ((Get-FileSha256 -Path $destination) -eq (Get-FileSha256 -Path $source))
        }

        if ($same) {
            Write-Ok "$name is up to date."
            $item = Get-Item -LiteralPath $destination
            $installed.Add([pscustomobject]@{ name = $name; size = $item.Length; sha256 = (Get-FileSha256 -Path $destination) })
            continue
        }

        if ((Test-Path -LiteralPath $destination -PathType Leaf) -and (-not $NoBackup)) {
            if (-not (Test-Path -LiteralPath $backupDir -PathType Container)) {
                New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
            }
            Copy-Item -LiteralPath $destination -Destination (Join-Path $backupDir $name) -Force
            $backedUp.Add($name)
        }

        $temporary = $destination + '.new'
        try {
            Copy-Item -LiteralPath $source -Destination $temporary -Force
            Move-Item -LiteralPath $temporary -Destination $destination -Force
        }
        finally {
            if (Test-Path -LiteralPath $temporary) {
                Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
            }
        }
        Write-Ok "installed $name"
        $item = Get-Item -LiteralPath $destination
        $installed.Add([pscustomobject]@{ name = $name; size = $item.Length; sha256 = (Get-FileSha256 -Path $destination) })
    }

    if ($backedUp.Count -gt 0) {
        Write-Ok ("Previous files backed up to " + $backupDir)
    }

    $installRecord = [ordered]@{
        name          = 'MuScriptor'
        version       = $Version
        installedAt   = (Get-Date).ToString('o')
        resourcePath  = $ResourcePath
        installDir    = $Target
        installSource = $Root
        files         = $installed
    }
    $json = $installRecord | ConvertTo-Json -Depth 6
    Write-Utf8NoBom -Path (Join-Path $Target 'MuScriptor.install.json') -Content $json
}

function Show-NextSteps {
    param([Parameter(Mandatory = $true)][string]$Target)

    $script = Join-Path $Target 'MuScriptor.lua'
    Write-Host ''
    Write-Host 'Next steps' -ForegroundColor White
    Write-Host '  1. Start REAPER (restart it if it is running).'
    Write-Host '  2. Actions -> Show action list -> New action -> Load ReaScript...'
    Write-Host "     Choose: $script"
    Write-Host '  3. Select an audio item on a track, choose instruments, press "Transcribe".'
    Write-Host '  4. Open Settings once and download a model (Small is enough for CPU).'
    Write-Host ''
    Write-Host 'Models, analyzers, logs and settings stay next to the script and are'
    Write-Host 'not removed by updates. Run uninstall.ps1 to remove the installed files.'
}

try {
    Show-Banner

    $payloadPath = Get-PayloadPath -Explicit $Payload
    $manifest = Read-MuScriptorManifest -Payload $payloadPath
    $version = Get-MuScriptorVersion -Payload $payloadPath -Manifest $manifest

    Write-Step 'Checking the package'
    Test-Payload -Root $payloadPath -Manifest $manifest
    Write-Ok "MuScriptor $version payload found at $payloadPath"

    $resource = Get-ReaperResourcePath -Explicit $ReaperPath
    if (-not $resource) {
        throw 'REAPER resource folder not found. Pass -ReaperPath "C:\Users\<you>\AppData\Roaming\REAPER" (or your portable REAPER folder).'
    }

    $scripts = Join-Path $resource 'Scripts'
    if (-not (Test-Path -LiteralPath $scripts -PathType Container)) {
        New-Item -ItemType Directory -Path $scripts -Force | Out-Null
    }

    if ($InstallDir) {
        if ([System.IO.Path]::IsPathRooted($InstallDir)) {
            $target = [System.IO.Path]::GetFullPath($InstallDir)
        }
        else {
            $target = [System.IO.Path]::GetFullPath((Join-Path $scripts $InstallDir))
        }
    }
    else {
        $target = [System.IO.Path]::GetFullPath($scripts)
    }
    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
        New-Item -ItemType Directory -Path $target -Force | Out-Null
    }

    Assert-NoWorkerRunning

    Write-Step "Installing into $target"
    $free = Get-FreeSpaceGb -Path $target
    if ($free -ne $null -and $free -lt 4) {
        Write-Warn "Only $free GB free on this drive. Large models need about 3.5 GB, analyzer environments several hundred MB."
    }

    if (Get-Process -Name 'reaper' -ErrorAction SilentlyContinue) {
        Write-Warn 'REAPER is running. Files can be replaced, but restart REAPER or reload the Action after installation.'
    }

    Test-Prerequisites -ResourcePath $resource
    Install-Payload -Root $payloadPath -Target $target -Version $version -ResourcePath $resource
    Write-Ok 'MuScriptor installed.'
    Show-NextSteps -Target $target

    exit 0
}
catch {
    Write-Fail $_.Exception.Message
    Write-Host ''
    Write-Host 'Installation aborted. Nothing outside the backup folder was deleted.' -ForegroundColor Red
    exit 1
}

