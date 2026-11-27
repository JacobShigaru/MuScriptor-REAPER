# Local/CI checks for the MuScriptor repository.
#
# Verifies Lua and Python syntax, parses every PowerShell script, validates the
# ReaPack index and simulates its installation, and runs the
# installer/uninstaller against a fake REAPER profile. No real REAPER files are
# touched.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\check.ps1

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'installer\common.ps1')

$failures = New-Object System.Collections.Generic.List[string]

function Test-Check {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    try {
        & $Body
        Write-Ok $Name
    }
    catch {
        Write-Fail "$Name : $($_.Exception.Message)"
        $failures.Add($Name)
    }
}

function Assert-True {
    param(
        [Parameter(Mandatory = $true)][bool]$Condition,
        [Parameter(Mandatory = $true)][string]$Message
    )
    if (-not $Condition) { throw $Message }
}

Write-Host ''
Write-Host '  MuScriptor - repository checks' -ForegroundColor White

Test-Check 'Lua syntax: MuScriptor.lua' {
    $file = Join-Path $root 'MuScriptor.lua'
    $luac = Get-Command 'luac' -ErrorAction SilentlyContinue
    if ($luac) {
        & $luac.Source -p $file
        if ($LASTEXITCODE -ne 0) { throw 'luac reported a syntax error.' }
        return
    }

    $node = Get-Command 'node' -ErrorAction SilentlyContinue
    if (-not $node) { Write-Warn 'neither luac nor node is available; Lua syntax was not checked.'; return }

    $oldNodePath = $env:NODE_PATH
    $env:NODE_PATH = @(
        (Join-Path $root 'node_modules'),
        (Join-Path (Split-Path -Parent $root) 'node_modules')
    ) -join ';'
    try {
        $probe = & $node.Source -e "try { require('luaparse'); process.stdout.write('ok') } catch (e) { process.exit(3) }"
        if ($LASTEXITCODE -ne 0) {
            Write-Warn 'node is installed but luaparse is not; run "npm install --no-save luaparse" to enable the Lua check.'
            return
        }
        & $node.Source -e "const fs=require('fs'); require('luaparse').parse(fs.readFileSync(process.argv[1],'utf8'));" $file
        if ($LASTEXITCODE -ne 0) { throw 'luaparse reported a syntax error.' }
    }
    finally {
        $env:NODE_PATH = $oldNodePath
    }
}

Test-Check 'Python syntax' {
    $python = Get-Command 'python' -ErrorAction SilentlyContinue
    if (-not $python) { Write-Warn 'python is not available; Python syntax was not checked.'; return }
    foreach ($name in @('muscriptor_bp.py', 'muscriptor_transkun.py')) {
        & $python.Source -m py_compile (Join-Path $root $name)
        if ($LASTEXITCODE -ne 0) { throw "$name failed to compile." }
    }
    Remove-Item -LiteralPath (Join-Path $root '__pycache__') -Recurse -Force -ErrorAction SilentlyContinue
}

Test-Check 'PowerShell syntax' {
    $files = @(
        'installer\common.ps1',
        'installer\install.ps1',
        'installer\uninstall.ps1',
        'installer\install-online.ps1',
        'tools\make-release.ps1',
        'tools\make-reapack.ps1',
        'tools\test-reapack.ps1',
        'tools\check.ps1',
        'tools\publish.ps1'
    )
    foreach ($relative in $files) {
        $path = Join-Path $root $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        if ($errors -and $errors.Count -gt 0) {
            $first = $errors[0]
            throw "$relative line $($first.Extent.StartLineNumber): $($first.Message)"
        }
    }
}

Test-Check 'ReaPack index' {
    $indexPath = Join-Path $root 'index.xml'
    Assert-True (Test-Path -LiteralPath $indexPath -PathType Leaf) 'index.xml is missing; run tools\make-reapack.ps1'
    [xml]$document = [System.IO.File]::ReadAllText($indexPath, [System.Text.Encoding]::UTF8)
    $node = $document.index
    Assert-True ($node.version -eq '1') "unexpected index version: $($node.version)"
    Assert-True ($node.name -eq 'MuScriptor') "unexpected repository name: $($node.name)"

    $category = $node.category
    Assert-True ($null -ne $category) 'the index has no category'
    Assert-True ($category.name -eq 'Transcription') "unexpected category: $($category.name)"
    $package = $category.reapack
    Assert-True ($null -ne $package) 'the index has no package'
    Assert-True ($package.type -eq 'script') "unexpected package type: $($package.type)"
    Assert-True ($package.name -eq 'MuScriptor.lua') "unexpected package name: $($package.name)"
    Assert-True (-not [string]::IsNullOrWhiteSpace($package.desc)) 'the package has no short description'

    $version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw -Encoding ASCII).Trim()
    Assert-True ($package.version.name -eq $version) "index version $($package.version.name) does not match VERSION ($version)"
    Assert-True ([string]$package.version.time -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') "version time is not ISO 8601 UTC: $($package.version.time)"
    $website = @($node.metadata.link | Where-Object { $_.rel -eq 'website' } | Select-Object -First 1)
    Assert-True ($website.Count -eq 1) 'the index has no website link'
    $owner = ([string]$website[0].href) -replace '^https://github\.com/([^/]+)/.*$', '$1'
    Assert-True ($package.version.author -eq $owner) "package author $($package.version.author) does not match repository owner $owner"

    $sources = @($package.version.source)
    Assert-True ($sources.Count -eq 5) "expected 5 sources, found $($sources.Count)"
    $main = @($sources | Where-Object { $_.main -eq 'main' })
    Assert-True ($main.Count -eq 1) 'exactly one source must carry main="main"'
    Assert-True ($main[0].file -eq 'MuScriptor.lua') 'the main source must be MuScriptor.lua'
    Assert-True (@($sources | Where-Object { $_.platform -ne 'win64' }).Count -eq 0) 'every source must be limited to win64'

    $tag = 'v' + $version
    $expected = @('MuScriptor.lua', 'muscriptor_worker.exe', 'muscriptor_bp.py', 'muscriptor_transkun.py', 'logo_muscriptor_final.png')
    foreach ($source in $sources) {
        $file = [string]$source.file
        $url = [string]$source.InnerText
        Assert-True ($expected -contains $file) "unexpected source file: $file"
        if ($file -eq 'muscriptor_worker.exe') {
            Assert-True ($url -match "/releases/download/$tag/muscriptor_worker\.exe$") "the worker must come from the $tag release asset: $url"
        }
        else {
            Assert-True ($url -match "^https://raw\.githubusercontent\.com/[^/]+/[^/]+/$tag/$([regex]::Escape($file))$") "the source must point at the $tag tag: $url"
            Assert-True (Test-Path -LiteralPath (Join-Path $root $file) -PathType Leaf) "local file is missing: $file"
        }
    }

    $descriptionNode = $package.SelectSingleNode('./metadata/description')
    Assert-True ($null -ne $descriptionNode) 'the package has no description'
    $description = $descriptionNode.InnerText
    Assert-True ($description.StartsWith('{\rtf1')) 'the description must be RTF'
    Assert-True ([regex]::Matches($description, '\{').Count -eq [regex]::Matches($description, '\}').Count) 'the RTF description has unbalanced braces'
    $changelogNode = $package.SelectSingleNode('./version/changelog')
    Assert-True ($null -ne $changelogNode) 'the version has no changelog'
    Assert-True (-not [string]::IsNullOrWhiteSpace($changelogNode.InnerText)) 'the version has an empty changelog'
}

Test-Check 'ReaPack install simulation' {
    $ver = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw -Encoding ASCII).Trim()
    $worker = @(
        (Join-Path $root "dist\MuScriptor-$ver\payload\muscriptor_worker.exe"),
        (Join-Path (Split-Path -Parent $root) 'bn\muscriptor_worker.exe'),
        (Join-Path (Split-Path -Parent $root) 'muscriptor_worker.exe'),
        (Join-Path $root 'muscriptor_worker.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $worker) {
        Write-Warn 'worker is not built; ReaPack install simulation skipped (release builds always run it).'
        return
    }

    $script = Join-Path $root 'tools\test-reapack.ps1'
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $script + '"'), '-WorkerExe', ('"' + $worker + '"'))
    $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -NoNewWindow -Wait -PassThru
    Assert-True ($process.ExitCode -eq 0) "tools\test-reapack.ps1 exited with $($process.ExitCode)"
}

Test-Check 'Installer smoke test' {
    $temp = Join-Path $env:TEMP ('MuScriptor-check-' + [guid]::NewGuid().ToString('N'))
    try {
        $fake = Join-Path $temp 'reaper'
        $pluginDir = Join-Path $fake 'UserPlugins'
        New-Item -ItemType Directory -Path $pluginDir -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $fake 'Scripts') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $pluginDir 'reaper_imgui-x64.dll') -Value 'stub'

        $payload = Join-Path $temp 'payload'
        New-Item -ItemType Directory -Path $payload -Force | Out-Null
        foreach ($name in @('MuScriptor.lua', 'muscriptor_bp.py', 'muscriptor_transkun.py', 'logo_muscriptor_final.png')) {
            Copy-Item -LiteralPath (Join-Path $root $name) -Destination (Join-Path $payload $name) -Force
        }
        Copy-Item -LiteralPath (Join-Path $root 'docs\USER_GUIDE_RU.md') -Destination (Join-Path $payload 'MUSCRIPTOR_JOBS_RU.md') -Force
        [System.IO.File]::WriteAllBytes((Join-Path $payload 'muscriptor_worker.exe'), (New-Object byte[] 1024))

        $installer = Join-Path $root 'installer\install.ps1'
        $uninstaller = Join-Path $root 'installer\uninstall.ps1'

        function Invoke-Child {
            param([string]$Script, [string[]]$Arguments)
            $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $Arguments
            $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $all -NoNewWindow -Wait -PassThru
            return $process.ExitCode
        }

        $code = Invoke-Child -Script $installer -Arguments @('-Payload', $payload, '-ReaperPath', $fake, '-NoBackup', '-Quiet')
        Assert-True ($code -eq 0) "installer exited with $code"
        $scripts = Join-Path $fake 'Scripts'
        Assert-True (Test-Path -LiteralPath (Join-Path $scripts 'MuScriptor.lua')) 'MuScriptor.lua was not installed'
        Assert-True (Test-Path -LiteralPath (Join-Path $scripts 'MuScriptor.install.json')) 'install.json was not written'
        Assert-True ((Get-Item -LiteralPath (Join-Path $scripts 'muscriptor_worker.exe')).Length -eq 1024) 'worker was not copied'

        Add-Content -LiteralPath (Join-Path $scripts 'MuScriptor.lua') -Value '-- changed'

        $code = Invoke-Child -Script $installer -Arguments @('-Payload', $payload, '-ReaperPath', $fake, '-Quiet')
        Assert-True ($code -eq 0) "second installer run exited with $code"
        $backups = @(Get-ChildItem -LiteralPath $scripts -Directory -Filter '_MuScriptor-backup-*')
        Assert-True ($backups.Count -ge 1) 'no backup folder was created'

        $code = Invoke-Child -Script $uninstaller -Arguments @('-ReaperPath', $fake, '-Yes')
        Assert-True ($code -eq 0) "uninstaller exited with $code"
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $scripts 'MuScriptor.lua'))) 'MuScriptor.lua was not removed'
        $removed = @(Get-ChildItem -LiteralPath $scripts -Directory -Filter '_MuScriptor-removed-*')
        Assert-True ($removed.Count -ge 1) 'no removed folder was created'

        # PurgeData path on a second fake profile.
        $fake2 = Join-Path $temp 'reaper2'
        New-Item -ItemType Directory -Path (Join-Path $fake2 'Scripts') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $fake2 'UserPlugins') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $fake2 'UserPlugins\reaper_imgui-x64.dll') -Value 'stub'
        $code = Invoke-Child -Script $installer -Arguments @('-Payload', $payload, '-ReaperPath', $fake2, '-NoBackup', '-Quiet')
        Assert-True ($code -eq 0) "second-profile installer exited with $code"
        $scripts2 = Join-Path $fake2 'Scripts'
        [System.IO.File]::WriteAllBytes((Join-Path $scripts2 'muscriptor-small-f16.gguf'), (New-Object byte[] 2048))
        New-Item -ItemType Directory -Path (Join-Path $scripts2 'MuScriptorTools') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $fake2 'MuScriptorJobs') -Force | Out-Null
        $code = Invoke-Child -Script $uninstaller -Arguments @('-ReaperPath', $fake2, '-PurgeData', '-Yes')
        Assert-True ($code -eq 0) "purge uninstaller exited with $code"
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $scripts2 'muscriptor-small-f16.gguf'))) 'model was not purged'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $scripts2 'MuScriptorTools'))) 'tools were not purged'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fake2 'MuScriptorJobs'))) 'jobs were not purged'
    }
    finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
if ($failures.Count -gt 0) {
    Write-Fail ("Failed checks: " + ($failures -join ', '))
    exit 1
}
Write-Ok 'All checks passed.'
exit 0
