<#
.SYNOPSIS
    Updates ServerMinimapClient directly from GitHub raw URLs and repairs UE4SS-settings.ini (no BOM).
#>
param(
    [string]$Repo       = "shintodd/Icarus-Minimap-Client",
    [string]$Branch     = "main",
    [string]$IcarusRoot = "",
    [switch]$Force
)
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RawBase   = "https://raw.githubusercontent.com/$Repo/$Branch"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-LinesNoBom([string]$Path, [string[]]$Lines) {
    $text = (($Lines -join "`r`n").TrimEnd("`r", "`n")) + "`r`n"
    [System.IO.File]::WriteAllText($Path, $text, $Utf8NoBom)
}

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

if (-not $IcarusRoot) { $IcarusRoot = Find-IcarusRoot }
if (-not $IcarusRoot) {
    $IcarusRoot = Read-Host "Enter Icarus install folder (containing Icarus\Binaries\Win64)"
}
$IcarusRoot = $IcarusRoot.Trim().Trim('"')
$Ue4ssDir = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Binaries\Win64\ue4ss")
$ModsDir  = [System.IO.Path]::Combine($Ue4ssDir, "Mods")
$DstMod   = [System.IO.Path]::Combine($ModsDir, "ServerMinimapClient")
if (-not (Test-Path $ModsDir)) {
    throw "RE-UE4SS Mods folder not found at $ModsDir. Run Setup-1Click.bat first."
}

# Always repair UE4SS-settings.ini & mods.txt (strip BOM, disable bUseUObjectArrayCache)
$IniPath = [System.IO.Path]::Combine($Ue4ssDir, "UE4SS-settings.ini")
if (Test-Path $IniPath) {
    $rawIni = [System.IO.File]::ReadAllText($IniPath).TrimStart([char]0xFEFF)
    $lines = $rawIni -split "\r?\n" | ForEach-Object {
        if ($_ -match "^\s*bUseUObjectArrayCache\s*=") { "bUseUObjectArrayCache = false" }
        elseif ($_ -match "^\s*EnableHotReloadSystem\s*=") { "EnableHotReloadSystem = 1" }
        elseif ($_ -match "^\s*ConsoleEnabled\s*=") { "ConsoleEnabled = 0" }
        elseif ($_ -match "^\s*GuiConsoleEnabled\s*=") { "GuiConsoleEnabled = 0" }
        else { $_ }
    }
    Write-LinesNoBom $IniPath $lines
}

$ModsTxt = [System.IO.Path]::Combine($ModsDir, "mods.txt")
if (Test-Path $ModsTxt) {
    $rawMods = [System.IO.File]::ReadAllText($ModsTxt).TrimStart([char]0xFEFF)
    $updated = $rawMods -split "\r?\n" | ForEach-Object {
        if ($_ -match "^\s*(CheatManagerEnablerMod|ConsoleCommandsMod|ConsoleEnablerMod)\s*:\s*1") {
            $_ -replace ":\s*1", ": 0"
        } else {
            $_
        }
    }
    Write-LinesNoBom $ModsTxt $updated
}

$manifestUrl = "$RawBase/manifest.json"
Write-Host "Checking GitHub for updates..." -ForegroundColor Yellow
$manifestRaw = (Invoke-WebRequest -Uri $manifestUrl -UseBasicParsing -Headers @{ "Cache-Control" = "no-cache" }).Content
$manifest = $manifestRaw.TrimStart([char]0xFEFF) | ConvertFrom-Json

$verFile = [System.IO.Path]::Combine($DstMod, ".version")
$localVer = if (Test-Path $verFile) { ("" + (Get-Content $verFile -Raw)).Trim() } else { "" }
if (-not $Force -and $localVer -and $localVer -eq $manifest.version) {
    Write-Host "Already up to date (v$localVer). Repaired UE4SS config." -ForegroundColor Green
    exit 0
}

$fromTxt = if ($localVer) { "v$localVer -> " } else { "" }
Write-Host "Updating ${fromTxt}v$($manifest.version) ($($manifest.files.Count) files)..." -ForegroundColor Green
$count = 0
foreach ($relPath in $manifest.files) {
    $url = "$RawBase/ServerMinimapClient/$relPath"
    $destFile = [System.IO.Path]::Combine($DstMod, ($relPath -replace "/", "\"))
    $destDir = Split-Path $destFile -Parent
    if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
    Invoke-WebRequest -Uri $url -OutFile $destFile -UseBasicParsing -Headers @{ "Cache-Control" = "no-cache" }
    $count++
}
[System.IO.File]::WriteAllText($verFile, $manifest.version, $Utf8NoBom)

$OldPak = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Content\Paks\mods\ServerMinimap_P.pak")
if (Test-Path $OldPak) { Remove-Item $OldPak -Force }

# Keep local updater/installer scripts in sync for future updates
foreach ($sf in @("Install-Client.ps1", "Update-Client.ps1")) {
    $localScript = [System.IO.Path]::Combine($PSScriptRoot, $sf)
    try {
        Invoke-WebRequest -Uri "$RawBase/scripts/$sf" -OutFile $localScript -UseBasicParsing -Headers @{ "Cache-Control" = "no-cache" }
    } catch {}
}

Write-Host "Updated $count files -> $DstMod (v$($manifest.version))" -ForegroundColor Green
Write-Host "If Icarus is running, press Ctrl + R in-game (or restart once if UE4SS-settings.ini changed)." -ForegroundColor Cyan
