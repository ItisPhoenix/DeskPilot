[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('DeskPilot','Charlie')]
    [string]$Project,
    [ValidateSet('Test','Build','TestAndBuild')]
    [string]$Task = 'TestAndBuild'
)

# Local owner workflow only. Never invoke through an MCP terminal or simulated input.
# The remote tunnel must be closed before any package script is executed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-TunnelStopped {
    $running = @(Get-Process -Name 'DeskPilot','tunnel-client' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        throw 'Exit DeskPilot through the tray and close tunnel-client before running this local task.'
    }
}

Assert-TunnelStopped
$root = switch ($Project) {
    'DeskPilot' { Split-Path -Parent $PSScriptRoot }
    'Charlie' { 'D:\Charlie-Buddy\app' }
}
$expectedName = if ($Project -eq 'DeskPilot') { 'deskpilot' } else { 'charliebuddy-desktop' }
$manifest = Join-Path $root 'package.json'
if (!(Test-Path -LiteralPath $manifest -PathType Leaf)) {
    throw "Project package.json not found: $manifest"
}
$package = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
if ($package.name -cne $expectedName) { throw 'Unexpected package identity.' }

$buildScript = if ($Project -eq 'Charlie') { 'tauri:build' } else { 'build' }
$steps = switch ($Task) {
    'Test' { 'test' }
    'Build' { $buildScript }
    'TestAndBuild' { 'test'; $buildScript }
}
$manifestHash = (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash

# packageManager selects the authoritative JavaScript lockfile. Older projects
# without that field may use a single unambiguous root lockfile (DeskPilot).
$lockCandidates = @(Get-ChildItem -LiteralPath $root -File | Where-Object {
    $_.Name -in @('package-lock.json','pnpm-lock.yaml','yarn.lock','bun.lock','bun.lockb')
})
$managerProperty = $package.PSObject.Properties['packageManager']
$managerDeclaration = if ($null -ne $managerProperty) { [string]$managerProperty.Value } else { '' }
$managerVersion = $null
if ([string]::IsNullOrWhiteSpace($managerDeclaration)) {
    if ($lockCandidates.Count -ne 1) {
        throw 'Ambiguous package lockfiles. Declare packageManager in package.json; do not delete lockfiles.'
    }
    $selectedLock = $lockCandidates[0]
    $packageManager = switch ($selectedLock.Name) {
        'package-lock.json' { 'npm' }
        'pnpm-lock.yaml' { 'pnpm' }
        'yarn.lock' { 'yarn' }
        { $_ -in @('bun.lock','bun.lockb') } { 'bun' }
        default { throw 'Unsupported package lockfile.' }
    }
} else {
    $managerMatch = [regex]::Match($managerDeclaration, '^(npm|pnpm|yarn|bun)@([^+]+)(?:\+.*)?$')
    if (!$managerMatch.Success) {
        throw "Unsupported packageManager declaration: $managerDeclaration"
    }
    $packageManager = $managerMatch.Groups[1].Value
    $managerVersion = $managerMatch.Groups[2].Value
    $expectedLockName = switch ($packageManager) {
        'npm' { 'package-lock.json' }
        'pnpm' { 'pnpm-lock.yaml' }
        'yarn' { 'yarn.lock' }
        'bun' {
            if (Test-Path -LiteralPath (Join-Path $root 'bun.lock') -PathType Leaf) { 'bun.lock' }
            elseif (Test-Path -LiteralPath (Join-Path $root 'bun.lockb') -PathType Leaf) { 'bun.lockb' }
            else { 'bun.lock' }
        }
    }
    $selectedLockPath = Join-Path $root $expectedLockName
    if (!(Test-Path -LiteralPath $selectedLockPath -PathType Leaf)) {
        throw "The declared $packageManager manager requires $expectedLockName."
    }
    $selectedLock = Get-Item -LiteralPath $selectedLockPath
}

# Keep JavaScript and native Rust dependency graphs pinned independently.
$lockFiles = @(foreach ($candidate in $lockCandidates) {
    [pscustomobject]@{
        Name = $candidate.Name
        Path = $candidate.FullName
        Hash = (Get-FileHash -LiteralPath $candidate.FullName -Algorithm SHA256).Hash
    }
})
if ($Project -eq 'Charlie') {
    $cargoLockPath = Join-Path $root 'src-tauri\Cargo.lock'
    if (!(Test-Path -LiteralPath $cargoLockPath -PathType Leaf)) {
        throw "Charlie native dependency lockfile not found: $cargoLockPath"
    }
    $cargoLock = Get-Item -LiteralPath $cargoLockPath
    $lockFiles += [pscustomobject]@{
        Name = 'src-tauri\Cargo.lock'
        Path = $cargoLock.FullName
        Hash = (Get-FileHash -LiteralPath $cargoLock.FullName -Algorithm SHA256).Hash
    }
}
$alternateLocks = @($lockCandidates | Where-Object { $_.Name -ne $selectedLock.Name })
if ($alternateLocks.Count -gt 0) {
    Write-Warning ("Preserving non-authoritative package lockfile(s); packageManager selects {0}: {1}" -f $selectedLock.Name, (($alternateLocks | ForEach-Object { $_.Name }) -join ', '))
}

Write-Host "Project: $Project"
Write-Host "Directory: $root"
Write-Host "Package manager: $packageManager$(if ($managerVersion) { '@' + $managerVersion })"
Write-Host "Package SHA256: $manifestHash"
foreach ($lockFile in $lockFiles) {
    Write-Host "$($lockFile.Name) SHA256: $($lockFile.Hash)"
}
foreach ($step in $steps) {
    $entry = $package.scripts.PSObject.Properties[$step]
    if ($null -eq $entry -or [string]::IsNullOrWhiteSpace([string]$entry.Value)) {
        throw "Missing package script: $step"
    }
    Write-Host ("$packageManager run " + $step + " -> " + $entry.Value)
}
Write-Host 'Review the source, dependencies and lifecycle scripts before continuing.'
Write-Host 'These scripts run with your Windows account privileges. This is not a sandbox.'
if ((Read-Host 'Type RUN to authorize these local tasks') -cne 'RUN') {
    throw 'Cancelled by local operator.'
}

function Assert-InputsUnchanged {
    Assert-TunnelStopped
    if ((Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash -cne $manifestHash) {
        throw 'Package manifest changed after review. Re-run and review again.'
    }
    foreach ($lockFile in $lockFiles) {
        if (!(Test-Path -LiteralPath $lockFile.Path -PathType Leaf) -or
            (Get-FileHash -LiteralPath $lockFile.Path -Algorithm SHA256).Hash -cne $lockFile.Hash) {
            throw "Dependency lockfile changed after review: $($lockFile.Name). Re-run and review again."
        }
    }
}

$started = Get-Date
Push-Location -LiteralPath $root
try {
    Assert-InputsUnchanged
    $managerArgs = @()
    if ($packageManager -eq 'pnpm') {
        # Refuse dependency drift rather than automatically installing updates.
        $managerArgs = @('--config.verifyDepsBeforeRun=error','--config.frozenLockfile=true')
        Write-Host 'pnpm automatic dependency updates disabled for this task.'
    }
    if ($managerVersion) {
        $actualManagerVersion = (& $packageManager @managerArgs --version 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $actualManagerVersion -cne $managerVersion) {
            throw "Declared package manager $packageManager@$managerVersion does not match installed version '$actualManagerVersion'."
        }
        Assert-InputsUnchanged
    }
    foreach ($step in $steps) {
        Assert-InputsUnchanged
        Write-Host "Running $Project / $step"
        & $packageManager @managerArgs run $step
        if ($LASTEXITCODE -ne 0) {
            throw "Task $step failed with exit code $LASTEXITCODE."
        }
        Assert-InputsUnchanged
        Write-Host "TASK_PASS $Project/$step"
    }
    if ($Project -eq 'Charlie' -and $Task -ne 'Test') {
        $bundle = Join-Path $root 'src-tauri\target\release\bundle\nsis\CharlieBuddy_0.1.0_x64-setup.exe'
        if (!(Test-Path -LiteralPath $bundle -PathType Leaf) -or
            (Get-Item -LiteralPath $bundle).LastWriteTime -lt $started) {
            throw 'Expected fresh Charlie installer was not found.'
        }
        Get-FileHash -LiteralPath $bundle -Algorithm SHA256 | Format-List
    }
    Write-Host "LOCAL_DEVELOPMENT_TASK_PASS $Project/$Task"
} finally {
    Pop-Location
}
Write-Host 'Restart DeskPilot normally when ready. No permission or tunnel settings were modified.'
