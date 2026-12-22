<#
.SYNOPSIS
    1-Click client installer for Icarus Native Minimap HUD (UE4SS-only, no .pak needed).
    Enables UE4SS hot reload (Ctrl+R) and installs ServerMinimapClient.
#>
$ErrorActionPreference = "Stop"

$PkgRoot = Split-Path $PSScriptRoot -Parent
$SrcMod  = [System.IO.Path]::Combine($PkgRoot, "ServerMinimapClient")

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

Write-Host "=== Icarus Minimap - 1-Click Install ===" -ForegroundColor Cyan

if (-not (Test-Path $SrcMod)) {
    throw "ServerMinimapClient folder missing next to Setup-1Click.bat. Extract the full zip first."
}

$IcarusRoot = Find-IcarusRoot
if (-not $IcarusRoot) {
    $IcarusRoot = Read-Host "Enter Icarus install folder (containing Icarus\Binaries\Win64)"
}
$Win64 = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Binaries\Win64")
if (-not (Test-Path ([System.IO.Path]::Combine($Win64, "Icarus-Win64-Shipping.exe")))) {
    throw "Icarus-Win64-Shipping.exe not found at $Win64"
}
Write-Host "Found Icarus: $IcarusRoot" -ForegroundColor Green

$Ue4ssDir = [System.IO.Path]::Combine($Win64, "ue4ss")
$ModsDir  = [System.IO.Path]::Combine($Ue4ssDir, "Mods")
$Dwmapi   = [System.IO.Path]::Combine($Win64, "dwmapi.dll")

# Install RE-UE4SS v4.0.0 stable if missing
if (-not (Test-Path $Dwmapi) -or -not (Test-Path $ModsDir)) {
    Write-Host "Downloading RE-UE4SS v4.0.0..." -ForegroundColor Yellow
    $zipUrl = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/UE4SS_v4.0.0.zip"
    $tmpZip = [System.IO.Path]::Combine($env:TEMP, "UE4SS_v4.0.0.zip")
    $tmpExt = [System.IO.Path]::Combine($env:TEMP, "UE4SS_v4.0.0_ext")
    Invoke-WebRequest -Uri $zipUrl -OutFile $tmpZip -UseBasicParsing
    if (Test-Path $tmpExt) { Remove-Item $tmpExt -Recurse -Force }
    Expand-Archive -Path $tmpZip -DestinationPath $tmpExt -Force
    Copy-Item -Path ([System.IO.Path]::Combine($tmpExt, "*")) -Destination $Win64 -Recurse -Force
    Remove-Item $tmpZip -Force -ErrorAction SilentlyContinue
    Remove-Item $tmpExt -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "Installed RE-UE4SS v4.0.0 -> $Win64" -ForegroundColor Green
} else {
    Write-Host "RE-UE4SS already installed at $Win64" -ForegroundColor Green
}

# Enable UE4SS hot reload (Ctrl + R in-game)
$IniPath = [System.IO.Path]::Combine($Ue4ssDir, "UE4SS-settings.ini")
if (Test-Path $IniPath) {
    $ini = Get-Content $IniPath
    $ini = $ini | ForEach-Object {
        if ($_ -match "^\s*EnableHotReloadSystem\s*=") { "EnableHotReloadSystem = 1" } else { $_ }
    }
    $ini | Set-Content $IniPath -Encoding UTF8
    Write-Host "Enabled hot reload (Ctrl + R) in UE4SS-settings.ini" -ForegroundColor Green
}

# Disable stock cheat/console mods in mods.txt if present
$ModsTxt = [System.IO.Path]::Combine($ModsDir, "mods.txt")
if (Test-Path $ModsTxt) {
    $content = Get-Content $ModsTxt
    $updated = $content | ForEach-Object {
        if ($_ -match "^\s*(CheatManagerEnablerMod|ConsoleCommandsMod|ConsoleEnablerMod)\s*:\s*1") {
            $_ -replace ":\s*1", ": 0"
        } else {
            $_
        }
    }
    $updated | Set-Content $ModsTxt -Encoding UTF8
}

# Remove legacy ServerMinimap_P.pak if an older setup left one behind (prevents "Mods Detected" popup)
$OldPak = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Content\Paks\mods\ServerMinimap_P.pak")
if (Test-Path $OldPak) {
    Remove-Item $OldPak -Force
    Write-Host "Removed old ServerMinimap_P.pak (no longer needed)." -ForegroundColor Yellow
}

# Install ServerMinimapClient
$DstMod = [System.IO.Path]::Combine($ModsDir, "ServerMinimapClient")
if (Test-Path $DstMod) { Remove-Item $DstMod -Recurse -Force }
Copy-Item -Path $SrcMod -Destination $DstMod -Recurse -Force

# Record installed version so Update-Minimap.bat skips unchanged files
$ManifestPath = [System.IO.Path]::Combine($PkgRoot, "manifest.json")
if (Test-Path $ManifestPath) {
    $m = ([System.IO.File]::ReadAllText($ManifestPath).TrimStart([char]0xFEFF)) | ConvertFrom-Json
    [System.IO.File]::WriteAllText([System.IO.Path]::Combine($DstMod, ".version"), $m.version, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "Installed ServerMinimapClient v$($m.version) -> $DstMod" -ForegroundColor Green
} else {
    Write-Host "Installed ServerMinimapClient -> $DstMod" -ForegroundColor Green
}

Write-Host "`nDone! Launch Icarus and join the server." -ForegroundColor Cyan
Write-Host "Tip: Set Display Mode to Borderless to avoid black blink on Alt+Tab." -ForegroundColor Gray
Write-Host "Updates: run Update-Minimap.bat, then press Ctrl + R in-game." -ForegroundColor Gray
Write-Host "Hotkeys: F5 = Round/Off/Square | F10 = Rotate | Home/End or PgUp/PgDn = Zoom | K = Caves" -ForegroundColor Gray
