# Generates the ReaPack repository index (index.xml) for MuScriptor.
#
# ReaPack users add this repository once:
#   https://github.com/JacobShigaru/MuScriptor-REAPER/raw/main/index.xml
# and then receive MuScriptor through Extensions -> ReaPack -> Browse packages.
#
# The index is committed next to the sources so the URL above always resolves.
# Release builds point every source at the immutable tag/asset of the current
# VERSION, therefore a published index keeps working even after new commits.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-reapack.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-reapack.ps1 `
#       -Version 1.2.3 -Repo owner/name -Time 2026-11-27T18:00:00Z
#
# Messages are ASCII-only on purpose: Windows PowerShell 5.1 cannot read
# BOM-less UTF-8 scripts reliably.

[CmdletBinding()]
param(
    [string]$Version,
    [string]$Repo,
    [string]$Time,
    [string]$Out
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'installer\common.ps1')

if (-not $Version) {
    $Version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw -Encoding ASCII).Trim()
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "Version must look like 1.2.3, got: $Version"
}

if (-not $Repo) {
    $Repo = 'JacobShigaru/MuScriptor-REAPER'
    $git = Get-Command 'git.exe' -ErrorAction SilentlyContinue
    if ($git) {
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $remote = (& $git.Source -C $root remote get-url origin 2>$null)
        }
        catch {
            $remote = $null
        }
        finally {
            $ErrorActionPreference = $previous
        }
        if ($remote -and ($remote -match 'github\.com[:/]([^/]+)/([^/]+?)(\.git)?$')) {
            $Repo = $Matches[1] + '/' + $Matches[2]
        }
    }
}
if ($Repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
    throw "Repository must be owner/name on GitHub, got: $Repo"
}
$author = $Repo.Split('/')[0]

if (-not $Time) {
    $Time = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}
if ($Time -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') {
    throw "Time must be an ISO 8601 UTC timestamp (yyyy-MM-ddTHH:mm:ssZ), got: $Time"
}

if (-not $Out) { $Out = Join-Path $root 'index.xml' }
$tag = 'v' + $Version

# Local files that ReaPack installs into Scripts\<repository>\Transcription.
# The main file must stay first and must carry main="main".
$sources = @(
    @{ file = 'MuScriptor.lua'; main = $true; local = $true; url = "https://raw.githubusercontent.com/$Repo/$tag/MuScriptor.lua" },
    @{ file = 'muscriptor_worker.exe'; main = $false; local = $false; url = "https://github.com/$Repo/releases/download/$tag/muscriptor_worker.exe" },
    @{ file = 'muscriptor_bp.py'; main = $false; local = $true; url = "https://raw.githubusercontent.com/$Repo/$tag/muscriptor_bp.py" },
    @{ file = 'muscriptor_transkun.py'; main = $false; local = $true; url = "https://raw.githubusercontent.com/$Repo/$tag/muscriptor_transkun.py" },
    @{ file = 'logo_muscriptor_final.png'; main = $false; local = $true; url = "https://raw.githubusercontent.com/$Repo/$tag/logo_muscriptor_final.png" }
)
foreach ($source in $sources) {
    if ($source.local -and -not (Test-Path -LiteralPath (Join-Path $root $source.file) -PathType Leaf)) {
        throw "Source file is missing: $($source.file)"
    }
}

function Get-ChangelogSection {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Version
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $lines = $text -split "`r?`n"
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+(\d+\.\d+\.\d+)') {
            if ($Matches[1] -eq $Version) { $start = $i + 1; break }
        }
    }
    if ($start -lt 0) { return '' }

    $result = New-Object System.Collections.Generic.List[string]
    for ($i = $start; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -match '^##\s+') { break }
        if ($line -match '^###\s+(.*)$') {
            $result.Add('')
            $result.Add($Matches[1] + ':')
            continue
        }
        $result.Add(($line -replace '\*\*', '').TrimEnd())
    }
    $collapsed = New-Object System.Collections.Generic.List[string]
    foreach ($line in $result) {
        if ($line -eq '' -and $collapsed.Count -gt 0 -and $collapsed[$collapsed.Count - 1] -eq '') { continue }
        $collapsed.Add($line)
    }
    while ($collapsed.Count -gt 0 -and $collapsed[0] -eq '') { $collapsed.RemoveAt(0) }
    while ($collapsed.Count -gt 0 -and $collapsed[$collapsed.Count - 1] -eq '') { $collapsed.RemoveAt($collapsed.Count - 1) }
    return ($collapsed -join "`n")
}

$changelog = Get-ChangelogSection -Path (Join-Path $root 'CHANGELOG.md') -Version $Version
if ($changelog -match '\]\]>') {
    throw 'Changelog contains the CDATA terminator ]]>; rewrite that line.'
}

# RTF description shown in ReaPack. ASCII only: ReaPack renders it as rich text
# and non-ASCII characters would need \u escapes.
$description = @(
    '{\rtf1\ansi\deff0{\fonttbl{\f0 Calibri;}}'
    '\f0\fs22 MuScriptor turns audio into separate MIDI tracks inside REAPER using the MuScriptor C++ model running in its own worker process (Vulkan or CPU).'
    '\par'
    '\par'
    '\b Highlights:\b0'
    '\par'
    '- One MIDI track per detected instrument below the source audio, with program changes and a single undo step.'
    '\par'
    '- 35 instrument groups, GGUF v1 models Small / Medium / Large downloaded from Settings.'
    '\par'
    '- Optional solo analysis: Basic Pitch velocities and Transkun V2 pedal, dynamics and keyboard microtiming.'
    '\par'
    '\par'
    '\b Requirements:\b0 Windows 10/11 x64, REAPER 7.x, ReaImGui, ffmpeg in PATH. This package includes the worker executable; the offline installer stays available on GitHub Releases.'
    '\par'
    '\par'
    'Models and analyzer environments download on demand into the package folder (Scripts\\MuScriptor\\Transcription).'
    '\par'
    '}'
) -join "`n"
if ($description -match '\]\]>') { throw 'Description contains the CDATA terminator ]]>. ' }

$shortDescription = 'MuScriptor - audio to separate MIDI tracks (C++ worker, Vulkan/CPU)'

$sourceLines = New-Object System.Collections.Generic.List[string]
foreach ($source in $sources) {
    $mainAttribute = ''
    if ($source.main) { $mainAttribute = ' main="main"' }
    $sourceLines.Add("        <source platform=`"win64`" file=`"$($source.file)`"$mainAttribute>$($source.url)</source>")
}

$template = @'
<?xml version="1.0" encoding="utf-8"?>
<index version="1" name="MuScriptor">
  <metadata>
    <link rel="website" href="https://github.com/__REPO__">GitHub</link>
    <link rel="screenshot">https://raw.githubusercontent.com/__REPO__/main/logo_muscriptor_final.png</link>
  </metadata>
  <category name="Transcription">
    <reapack name="MuScriptor.lua" type="script" desc="__SHORT_DESC__">
      <metadata>
        <description><![CDATA[__DESCRIPTION__]]></description>
        <link rel="website" href="https://github.com/__REPO__">GitHub</link>
        <link rel="screenshot">https://raw.githubusercontent.com/__REPO__/main/logo_muscriptor_final.png</link>
      </metadata>
      <version name="__VERSION__" author="__AUTHOR__" time="__TIME__">
        <changelog><![CDATA[__CHANGELOG__]]></changelog>
__SOURCES__
      </version>
    </reapack>
  </category>
</index>
'@

$xml = $template.Replace('__REPO__', $Repo)
$xml = $xml.Replace('__SHORT_DESC__', $shortDescription)
$xml = $xml.Replace('__DESCRIPTION__', $description)
$xml = $xml.Replace('__VERSION__', $Version)
$xml = $xml.Replace('__AUTHOR__', $author)
$xml = $xml.Replace('__TIME__', $Time)
$xml = $xml.Replace('__CHANGELOG__', $changelog)
$xml = $xml.Replace('__SOURCES__', ($sourceLines -join "`n"))
$xml = ($xml -replace "`r`n", "`n").TrimEnd() + "`n"

# Fail early on malformed XML instead of shipping a broken repository.
[void][xml]$xml

Write-Utf8NoBom -Path $Out -Content $xml
Write-Ok ("ReaPack index: " + $Out)
Write-Ok ("Repository: https://github.com/" + $Repo + "/raw/main/index.xml")
Write-Ok ("Package: MuScriptor.lua " + $Version + " (" + $sources.Count + " files, tag " + $tag + ")")
exit 0
