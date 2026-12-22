<#
.SYNOPSIS
    Updates ServerMinimapClient directly from GitHub raw URLs (no re-downloading zips).
#>
param(
    [string]$Repo   = "shintodd/Icarus-Minimap-Client",
    [string]$Branch = "main"
)
$ErrorActionPreference = "Stop"

$RawBase = "https://raw.githubusercontent.com/$Repo/$Branch"

function Find-IcarusRoot {
    $candidates = @()
    $steamPath = (Get-ItemProperty -Path "HKCU:\Software\Valve\Steam" -Name "SteamPath" -ErrorAction SilentlyContinue).SteamPath
    if ($steamPath) {
        $steamPath = $steamPath -replace "/", "\"
        $candidates += [System.IO.Path]::Combine($steamPath, "steamapps\common\Icarus")
        $vdf = [System.IO.Path]::Combine($steamPath, "steamapps\libraryfolders.vdf")
        if (Test-Path $vdf) {
            Select-String -Path $vdf -Pattern '"path"\s+"([^"]+)"' | ForEach-Object {
                $lib = $_.Matches[0].Groups[1].Value -replace "\\\\", "\"
                $candidates += [System.IO.Path]::Combine($lib, "steamapps\common\Icarus")
            }
        }
    }
    foreach ($d in @("C","D","E","F","G","H")) {
        if (Test-Path "${d}:\") {
            $candidates += "${d}:\SteamLibrary\steamapps\common\Icarus"
            $candidates += "${d}:\Steam\steamapps\common\Icarus"
            $candidates += "${d}:\Games\Icarus"
        }
    }
    foreach ($c in ($candidates | Select-Object -Unique)) {
        if (Test-Path ([System.IO.Path]::Combine($c, "Icarus\Binaries\Win64\Icarus-Win64-Shipping.exe"))) {
            return $c
        }
    }
    return $null
}

Write-Host "=== Icarus Minimap - Updater ($Repo@$Branch) ===" -ForegroundColor Cyan

$IcarusRoot = Find-IcarusRoot
if (-not $IcarusRoot) {
    $IcarusRoot = Read-Host "Enter Icarus install folder (containing Icarus\Binaries\Win64)"
}
$DstMod = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Binaries\Win64\ue4ss\Mods\ServerMinimapClient")
if (-not (Test-Path (Split-Path $DstMod -Parent))) {
    throw "RE-UE4SS Mods folder not found at $(Split-Path $DstMod -Parent). Run Setup-1Click.bat first."
}

$manifestUrl = "$RawBase/manifest.json"
Write-Host "Fetching manifest..." -ForegroundColor Yellow
$manifestRaw = (Invoke-WebRequest -Uri $manifestUrl -UseBasicParsing -Headers @{ "Cache-Control" = "no-cache" }).Content
$manifest = $manifestRaw.TrimStart([char]0xFEFF) | ConvertFrom-Json

Write-Host "Version: $($manifest.version)" -ForegroundColor Green
$count = 0
foreach ($relPath in $manifest.files) {
    $url = "$RawBase/ServerMinimapClient/$relPath"
    $destFile = [System.IO.Path]::Combine($DstMod, ($relPath -replace "/", "\"))
    $destDir = Split-Path $destFile -Parent
    if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
    Invoke-WebRequest -Uri $url -OutFile $destFile -UseBasicParsing -Headers @{ "Cache-Control" = "no-cache" }
    $count++
}

# Remove legacy pak if present
$OldPak = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Content\Paks\mods\ServerMinimap_P.pak")
if (Test-Path $OldPak) {
    Remove-Item $OldPak -Force
}

Write-Host "Updated $count files -> $DstMod" -ForegroundColor Green
Write-Host "If Icarus is running, press Ctrl + R in-game to hot-reload." -ForegroundColor Cyan
