# Prepares the local git repository and optionally pushes it to GitHub.
# Regenerates index.xml (the ReaPack repository) before committing, so the
# published repository always matches VERSION.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\publish.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\publish.ps1 -Push
#
# The default remote is https://github.com/JacobShigaru/MuScriptor-REAPER.git.
# Create the empty repository on GitHub first (or use gh repo create) and make
# sure your git user.name/user.email are configured.

[CmdletBinding()]
param(
    [string]$Repo = 'JacobShigaru/MuScriptor-REAPER',
    [string]$Tag,
    [string]$Message,
    [switch]$Push
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'installer\common.ps1')

$git = Get-Command 'git.exe' -ErrorAction SilentlyContinue
if (-not $git) { throw 'git.exe was not found in PATH.' }

$version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw -Encoding ASCII).Trim()
if (-not $Tag) { $Tag = "v$version" }
if (-not $Message) { $Message = "MuScriptor $version" }

function Invoke-Git {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    & $git.Source -C $root @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw ("git " + ($Arguments -join ' ') + " failed with exit code $LASTEXITCODE")
    }
}

function Invoke-GitCapture {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    # git writes normal "not configured" answers to stderr; with
    # $ErrorActionPreference = 'Stop' PowerShell 5.1 turns that into a
    # terminating NativeCommandError. Capture quietly instead.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        return (& $git.Source -C $root @Arguments 2>$null)
    }
    finally {
        $ErrorActionPreference = $previous
    }
}

$name = Invoke-GitCapture -Arguments @('config', 'user.name')
$email = Invoke-GitCapture -Arguments @('config', 'user.email')
if (-not $name -or -not $email) {
    throw @"
git user.name/user.email are not configured. Run:
  git config --global user.name  "Your Name"
  git config --global user.email "you@example.com"
Then run this script again.
"@
}

if (-not (Test-Path -LiteralPath (Join-Path $root '.git'))) {
    Write-Step 'Initializing git repository'
    Invoke-Git -Arguments @('init', '-b', 'main')
}
else {
    Write-Ok 'Git repository already initialized.'
}

$remote = Invoke-GitCapture -Arguments @('remote', 'get-url', 'origin')
if (-not $remote) {
    Write-Step "Adding remote origin -> https://github.com/$Repo.git"
    Invoke-Git -Arguments @('remote', 'add', 'origin', "https://github.com/$Repo.git")
}
else {
    Write-Ok "Remote origin: $remote"
}

Write-Step 'Generating the ReaPack index'
$makeReapack = Join-Path $PSScriptRoot 'make-reapack.ps1'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $makeReapack -Version $version -Repo $Repo
if ($LASTEXITCODE -ne 0) {
    throw "tools\make-reapack.ps1 failed with exit code $LASTEXITCODE"
}

Write-Step 'Creating the release commit'
Invoke-Git -Arguments @('add', '-A')
$status = Invoke-GitCapture -Arguments @('status', '--porcelain')
if ($status) {
    Invoke-Git -Arguments @('commit', '-m', $Message)
}
else {
    Write-Ok 'Nothing to commit.'
}

$existing = Invoke-GitCapture -Arguments @('tag', '--list', $Tag)
if ($existing) {
    Write-Warn "Tag $Tag already exists locally; leaving it unchanged."
}
else {
    Invoke-Git -Arguments @('tag', '-a', $Tag, '-m', $Message)
    Write-Ok "Tag $Tag created."
}

if ($Push) {
    Write-Step 'Pushing to GitHub'
    Invoke-Git -Arguments @('push', '-u', 'origin', 'HEAD')
    Invoke-Git -Arguments @('push', 'origin', $Tag)
    Write-Ok 'Pushed. The release workflow will build the worker and attach the setup ZIP, worker asset and SHA256SUMS.'
}
else {
    Write-Host ''
    Write-Host 'Next steps' -ForegroundColor White
    Write-Host "  1. Create an empty repository: https://github.com/new  (name: $Repo)"
    Write-Host '  2. Push the branch and the tag:'
    Write-Host "       git push -u origin main"
    Write-Host "       git push origin $Tag"
    Write-Host '  3. Or rerun this script with -Push.'
    Write-Host '  4. The release workflow builds the worker and publishes the setup ZIP.'
}
exit 0

