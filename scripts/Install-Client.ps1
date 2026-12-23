<#
.SYNOPSIS
    1-Click client installer for Icarus Native Minimap HUD (UE4SS-only, no .pak needed).
    Writes UTF-8 WITHOUT BOM to UE4SS-settings.ini and mods.txt, disables
    bUseUObjectArrayCache (prevents Icarus startup crashes), and installs ServerMinimapClient.
#>
param(
    [string]$IcarusRoot = ""
)
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$PkgRoot   = Split-Path $PSScriptRoot -Parent
$SrcMod    = [System.IO.Path]::Combine($PkgRoot, "ServerMinimapClient")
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

Write-Host "=== Icarus Minimap - 1-Click Install ===" -ForegroundColor Cyan

if (-not (Test-Path $SrcMod)) {
    throw "ServerMinimapClient folder missing next to Setup-1Click.bat. Extract the full zip first."
}

if (-not $IcarusRoot) { $IcarusRoot = Find-IcarusRoot }
if (-not $IcarusRoot) {
    $IcarusRoot = Read-Host "Enter Icarus install folder (containing Icarus\Binaries\Win64)"
}
$IcarusRoot = $IcarusRoot.Trim().Trim('"')
$Win64 = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Binaries\Win64")
if (-not (Test-Path ([System.IO.Path]::Combine($Win64, "Icarus-Win64-Shipping.exe")))) {
    throw "Icarus-Win64-Shipping.exe not found at $Win64"
}
Write-Host "Found Icarus: $IcarusRoot" -ForegroundColor Green

$Ue4ssDir = [System.IO.Path]::Combine($Win64, "ue4ss")
$ModsDir  = [System.IO.Path]::Combine($Ue4ssDir, "Mods")
$Dwmapi   = [System.IO.Path]::Combine($Win64, "dwmapi.dll")

# Disable conflicting legacy UE4SS proxy (xinput1_3.dll + dwmapi.dll together crashes on launch)
$OldProxy = [System.IO.Path]::Combine($Win64, "xinput1_3.dll")
if (Test-Path $OldProxy) {
    Rename-Item -Path $OldProxy -NewName "xinput1_3.dll.bak" -Force -ErrorAction SilentlyContinue
    Write-Host "Disabled conflicting legacy proxy xinput1_3.dll -> xinput1_3.dll.bak" -ForegroundColor Yellow
}

# Install RE-UE4SS v4.0.0 stable if missing or incomplete
$Ue4ssDll = [System.IO.Path]::Combine($Ue4ssDir, "UE4SS.dll")
if (-not (Test-Path $Dwmapi) -or -not (Test-Path $Ue4ssDll) -or -not (Test-Path $ModsDir)) {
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

# Apply crash-safe UE4SS-settings.ini flags WITHOUT UTF-8 BOM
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
    Write-Host "Configured UE4SS-settings.ini (bUseUObjectArrayCache=false, no BOM)" -ForegroundColor Green
}

# Disable stock cheat/console mods in mods.txt WITHOUT UTF-8 BOM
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

# Remove legacy ServerMinimap_P.pak if an older setup left one behind
$OldPak = [System.IO.Path]::Combine($IcarusRoot, "Icarus\Content\Paks\mods\ServerMinimap_P.pak")
if (Test-Path $OldPak) {
    Remove-Item $OldPak -Force
    Write-Host "Removed old ServerMinimap_P.pak (no longer needed)." -ForegroundColor Yellow
}

# Install ServerMinimapClient
$DstMod = [System.IO.Path]::Combine($ModsDir, "ServerMinimapClient")
if (Test-Path $DstMod) { Remove-Item $DstMod -Recurse -Force }
Copy-Item -Path $SrcMod -Destination $DstMod -Recurse -Force

$ManifestPath = [System.IO.Path]::Combine($PkgRoot, "manifest.json")
if (Test-Path $ManifestPath) {
    $m = ([System.IO.File]::ReadAllText($ManifestPath).TrimStart([char]0xFEFF)) | ConvertFrom-Json
    [System.IO.File]::WriteAllText([System.IO.Path]::Combine($DstMod, ".version"), $m.version, $Utf8NoBom)
    Write-Host "Installed ServerMinimapClient v$($m.version) -> $DstMod" -ForegroundColor Green
} else {
    Write-Host "Installed ServerMinimapClient -> $DstMod" -ForegroundColor Green
}

Write-Host "`nDone! Launch Icarus and join the server." -ForegroundColor Cyan
Write-Host "Tip: Set Display Mode to Borderless to avoid black blink on Alt+Tab." -ForegroundColor Gray
Write-Host "Updates: run Update-Minimap.bat, then press Ctrl + R in-game." -ForegroundColor Gray
Write-Host "Hotkeys: F5 = Round/Off/Square | F10 = Rotate | Home/End or PgUp/PgDn = Zoom | K = Caves" -ForegroundColor Gray
