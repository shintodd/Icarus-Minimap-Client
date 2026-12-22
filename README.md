# Icarus Minimap Client

Native baked-in minimap HUD for *Icarus* (RE-UE4SS v4.0.0 only, no `.pak`, no `Mods Detected` popup).

## First-Time Install
1. Download/extract this repo.
2. Double-click **`Setup-1Click.bat`** (auto-finds *Icarus*, installs RE-UE4SS v4.0.0 if missing, enables **`Ctrl + R`** hot reload, installs `ServerMinimapClient`).
3. Launch *Icarus*. *(Tip: use Borderless display mode to avoid black blink on Alt+Tab.)*

## Updating Later
1. Double-click **`Update-Minimap.bat`** (pulls latest files directly from GitHub).
2. Press **`Ctrl + R`** in-game to hot-reload without restarting.

## Hotkeys
| Key | Action |
| :--- | :--- |
| `F5` | Cycle Round / Off / Square |
| `F10` | Toggle North-up / rotating camera-aligned |
| `Home` / `End` | Zoom in / out |
| `K` | Toggle Tier 1–3 cave icons |

## Uninstall
Delete `<Icarus>\Icarus\Binaries\Win64\ue4ss\Mods\ServerMinimapClient`.
