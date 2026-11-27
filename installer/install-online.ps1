# MuScriptor for REAPER - online installer.
#
# Downloads the newest setup ZIP from GitHub Releases, verifies it against the
# published SHA256SUMS.txt, extracts it to a temporary folder and runs the
# offline installer from there. Pass -ReaperPath to install into a portable
# REAPER folder.

[CmdletBinding()]
param(
    [string]$Repo = 'JacobShigaru/MuScriptor-REAPER',
    [string]$ReaperPath,
    [switch]$KeepDownload
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

try {
    Write-Host ''
    Write-Host '  MuScriptor for REAPER - online installer' -ForegroundColor White
    Write-Host "  Repository: $Repo" -ForegroundColor DarkGray

    Write-Step 'Looking up the latest release'
    $headers = @{ 'User-Agent' = 'MuScriptor-Installer' }
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers
    if (-not $release -or -not $release.assets) {
        throw "No release assets found for $Repo. Publish a release first or use the offline setup ZIP."
    }

    $zipAsset = $release.assets | Where-Object { $_.name -match '^MuScriptor-.*-setup\.zip$' } | Select-Object -First 1
    if (-not $zipAsset) {
        throw "The latest release ($($release.tag_name)) has no *-setup.zip asset."
    }
    $sumsAsset = $release.assets | Where-Object { $_.name -eq 'SHA256SUMS.txt' } | Select-Object -First 1

    $temp = Join-Path $env:TEMP ('MuScriptor-online-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp -Force | Out-Null
    $zipPath = Join-Path $temp $zipAsset.name

    Write-Step "Downloading $($zipAsset.name)"
    Invoke-WebRequest -Uri $zipAsset.browser_download_url -OutFile $zipPath -UseBasicParsing -Headers $headers
    Write-Ok ("downloaded " + [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1) + ' MB')

    if ($sumsAsset) {
        $sumsPath = Join-Path $temp 'SHA256SUMS.txt'
        Invoke-WebRequest -Uri $sumsAsset.browser_download_url -OutFile $sumsPath -UseBasicParsing -Headers $headers
        $line = Get-Content -LiteralPath $sumsPath | Where-Object { $_ -match [regex]::Escape($zipAsset.name) } | Select-Object -First 1
        if ($line) {
            $expected = ($line -split '\s+')[0].ToLowerInvariant()
            $actual = Get-FileSha256 -Path $zipPath
            if ($expected -ne $actual) {
                throw "SHA256 mismatch for $($zipAsset.name). Download it manually from the Releases page."
            }
            Write-Ok 'SHA256 verified.'
        }
        else {
            Write-Warn "SHA256SUMS.txt has no entry for $($zipAsset.name); skipping verification."
        }
    }
    else {
        Write-Warn 'SHA256SUMS.txt is not attached to the release; skipping verification.'
    }

    Write-Step 'Extracting'
    $expanded = Join-Path $temp 'expanded'
    Expand-Archive -LiteralPath $zipPath -DestinationPath $expanded -Force
    $installer = Join-Path $expanded 'installer\install.ps1'
    if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        $installer = Get-ChildItem -LiteralPath $expanded -Filter 'install.ps1' -File -Recurse | Select-Object -First 1 -ExpandProperty FullName
    }
    if (-not $installer) {
        throw 'The downloaded package has no installer/install.ps1.'
    }
    $payload = Join-Path $expanded 'payload'
    if (-not (Test-Path -LiteralPath $payload -PathType Container)) {
        throw 'The downloaded package has no payload folder.'
    }

    Write-Step 'Running the installer'
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer, '-Payload', $payload)
    if ($ReaperPath) {
        $arguments += @('-ReaperPath', $ReaperPath)
    }
    $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -NoNewWindow -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw "Installer exited with code $($process.ExitCode)."
    }

    if (-not $KeepDownload) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
    else {
        Write-Note "Download kept at $temp"
    }
    Write-Ok "MuScriptor $($release.tag_name) installed."
    exit 0
}
catch {
    Write-Fail $_.Exception.Message
    exit 1
}
