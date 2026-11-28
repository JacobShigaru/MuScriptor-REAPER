# Shared helpers for the MuScriptor installer and uninstaller.
# Windows PowerShell 5.1 compatible. Keep messages ASCII-only: Windows
# PowerShell 5.1 does not read BOM-less UTF-8 scripts as UTF-8.

$ErrorActionPreference = 'Stop'

function Write-Step {
    param([Parameter(Mandatory = $true)][string]$Text)
    Write-Host ''
    Write-Host "==> $Text" -ForegroundColor Cyan
}

function Write-Ok {
    param([Parameter(Mandatory = $true)][string]$Text)
    Write-Host "  [ok]   $Text" -ForegroundColor Green
}

function Write-Warn {
    param([Parameter(Mandatory = $true)][string]$Text)
    Write-Host "  [warn] $Text" -ForegroundColor Yellow
}

function Write-Fail {
    param([Parameter(Mandatory = $true)][string]$Text)
    Write-Host "  [fail] $Text" -ForegroundColor Red
}

function Write-Note {
    param([Parameter(Mandatory = $true)][string]$Text)
    Write-Host "         $Text" -ForegroundColor DarkGray
}

function Get-FileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    # Get-FileHash is not available in every Windows PowerShell host (some
    # GitHub Actions images and trimmed installations lack the Utility
    # module), so compute the digest with .NET instead.
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash = $sha256.ComputeHash($stream)
        }
        finally {
            $sha256.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}

function Test-IsFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Test-Path -LiteralPath $Path -PathType Leaf)
}

function Get-ReaperResourcePath {
    param([string]$Explicit)

    if ($Explicit) {
        $full = [System.IO.Path]::GetFullPath($Explicit)
        if (-not (Test-Path -LiteralPath $full)) {
            throw "The REAPER resource folder does not exist: $full"
        }
        return $full
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    if ($env:APPDATA) {
        $candidates.Add((Join-Path $env:APPDATA 'REAPER'))
    }
    if (${env:ProgramFiles}) {
        $candidates.Add((Join-Path ${env:ProgramFiles} 'REAPER (x64)'))
        $candidates.Add((Join-Path ${env:ProgramFiles} 'REAPER'))
    }
    if (${env:ProgramFiles(x86)}) {
        $candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'REAPER'))
    }

    $reaper = Get-Command 'reaper.exe' -ErrorAction SilentlyContinue
    if ($reaper -and $reaper.Source) {
        $candidates.Add((Split-Path -Parent $reaper.Source))
    }

    foreach ($candidate in $candidates) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Container)) { continue }
        if (Test-Path -LiteralPath (Join-Path $candidate 'Scripts') -PathType Container) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
        # Portable installs keep reaper.ini next to reaper.exe and use that
        # folder as the resource path even before the Scripts folder exists.
        if (Test-Path -LiteralPath (Join-Path $candidate 'reaper.ini') -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    return $null
}

function Read-MuScriptorManifest {
    param([Parameter(Mandatory = $true)][string]$Payload)

    $path = Join-Path $Payload 'manifest.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
    }
    catch {
        Write-Warn "manifest.json is present but could not be parsed; skipping hash verification."
        return $null
    }
}

function Get-MuScriptorVersion {
    param(
        [Parameter(Mandatory = $true)][string]$Payload,
        $Manifest
    )
    if ($Manifest -and $Manifest.version) { return [string]$Manifest.version }
    $versionFile = Join-Path $Payload 'VERSION'
    if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
        return ((Get-Content -LiteralPath $versionFile -Raw -Encoding ASCII).Trim())
    }
    return 'dev'
}

function Assert-NoWorkerRunning {
    $worker = Get-Process -Name 'muscriptor_worker' -ErrorAction SilentlyContinue
    if ($worker) {
        throw 'A MuScriptor worker is running. Finish or stop the transcription in REAPER first, then run the installer again.'
    }
}

function Get-FreeSpaceGb {
    param([Parameter(Mandatory = $true)][string]$Path)

    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $root = [System.IO.Path]::GetPathRoot($full)
        $drive = New-Object System.IO.DriveInfo -ArgumentList $root
        return [math]::Round($drive.AvailableFreeSpace / 1GB, 1)
    }
    catch {
        return $null
    }
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

