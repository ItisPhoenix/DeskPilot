[CmdletBinding()]
param([switch]$BuildCharlie)
# Intended for an owner at their own Windows console. No remote task endpoint,
# policy overrides, startup changes, or automatic tunnel launch.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$install = Join-Path $env:LOCALAPPDATA 'Programs\DeskPilot'
$server = Join-Path $install 'server'
$dest = Join-Path $server 'dist'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = Join-Path $server "dist.rollback-$stamp"
$stage = Join-Path $server "dist.candidate-$stamp"

function Invoke-Checked([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program exited with code $LASTEXITCODE. Update stopped."
    }
}
function Assert-Stopped {
    $running = @(Get-Process -Name 'DeskPilot','tunnel-client' -ErrorAction SilentlyContinue)
    if ($running.Count -ne 0) {
        throw 'DeskPilot or tunnel-client is still running. Exit DeskPilot from its tray, then rerun this command.'
    }
}
if (!(Test-Path -LiteralPath (Join-Path $install 'DeskPilot.exe') -PathType Leaf) -or
    !(Test-Path -LiteralPath (Join-Path $dest 'index.js') -PathType Leaf) -or
    !(Test-Path -LiteralPath (Join-Path $server 'node_modules') -PathType Container)) {
    throw 'Expected existing DeskPilot installation not found. Use the official installer.'
}
if ((Get-FileHash -LiteralPath (Join-Path $repo 'package.json')).Hash -ne
    (Get-FileHash -LiteralPath (Join-Path $server 'package.json')).Hash) {
    throw 'Package manifests differ. A complete reviewed release upgrade is required.'
}
Write-Host 'Local DeskPilot update: build, managed-security tests, backup, install.'
Write-Host 'Managed remote command policy will remain unchanged.'
Write-Host 'Review the current source changes before authorizing installation.'
Push-Location $repo
try {
    git status --short
    git diff -- src/tools/improved-process-tools.ts
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect source changes.' }
    if ((Read-Host 'Type UPDATE to build and install this local source') -cne 'UPDATE') {
        throw 'Cancelled by operator.'
    }
    Invoke-Checked 'npm' @('run','build')
    Invoke-Checked 'node' @('test/run-all-tests.js','--no-build','test-managed-permission.js','test-command-check-corpus.js','test-command-check-answers.js','test-command-check-unreadable.js','test-managed-command-environment.js')
    Invoke-Checked 'npm' @('run','test:managed-policy')
    if (!(Test-Path -LiteralPath 'dist/index.js' -PathType Leaf)) { throw 'Built server missing.' }
    Write-Host 'All selected DeskPilot checks passed.'
    if ($BuildCharlie) {
        Push-Location 'D:\Charlie-Buddy\app'
        try {
            Invoke-Checked 'npm' @('test')
            Invoke-Checked 'npm' @('run','tauri:build')
            Write-Host 'Charlie frontend tests and installer build passed.'
        } finally { Pop-Location }
    }
    Write-Host 'Exit DeskPilot through the tray before installing the server update.'
    if ((Read-Host 'After exiting DeskPilot, type INSTALL') -cne 'INSTALL') {
        throw 'Installation cancelled; no installed files changed.'
    }
    Assert-Stopped
    if ((Test-Path -LiteralPath $stage) -or (Test-Path -LiteralPath $backup)) { throw 'Staging or backup path already exists.' }
    Copy-Item -LiteralPath (Join-Path $repo 'dist') -Destination $stage -Recurse
    if (!(Test-Path -LiteralPath (Join-Path $stage 'index.js') -PathType Leaf)) { throw 'Staged server incomplete.' }
    # Existing installation remains available until staging succeeds.
    Assert-Stopped
    Move-Item -LiteralPath $dest -Destination $backup
    try {
        Move-Item -LiteralPath $stage -Destination $dest
        $built = (Get-FileHash -LiteralPath (Join-Path $repo 'dist\tools\improved-process-tools.js')).Hash
        $installed = (Get-FileHash -LiteralPath (Join-Path $dest 'tools\improved-process-tools.js')).Hash
        if ($built -ne $installed) { throw 'Installed diagnostic checksum mismatch.' }
    } catch {
        if (Test-Path -LiteralPath $dest) {
            Move-Item -LiteralPath $dest -Destination ($stage + '.failed')
        }
        Move-Item -LiteralPath $backup -Destination $dest
        throw
    }
    Write-Host "DESKPILOT_SERVER_UPDATE_PASS"
    Write-Host "Rollback copy: $backup"
    Write-Host 'Start DeskPilot normally when ready. No tunnel or permission settings were changed.'
} finally { Pop-Location }
