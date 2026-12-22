# Icarus Minimap Client

Native baked-in minimap HUD for *Icarus* (RE-UE4SS v4.0.0 only, no `.pak`, no `Mods Detected` popup).

## First-Time Install
1. Extract the full zip into a folder.
2. Double-click **`Setup-1Click.bat`**.
   - Auto-finds *Icarus*
   - Installs RE-UE4SS v4.0.0 if missing
   - Enables **`Ctrl + R`** hot reload
   - Installs `ServerMinimapClient` (real in-game player arrow, 21 ore medallions, 707 caves, real-map pings)
3. Launch *Icarus*. *(Tip: use **Borderless** display mode to avoid black blink on Alt+Tab.)*

## Updating Later
1. Double-click **`Update-Minimap.bat`** (pulls latest version from GitHub; instant if already up to date).
2. Press **`Ctrl + R`** in-game to hot-reload without restarting.

## Hotkeys
| Key | Action |
| :--- | :--- |
| `F5` | Cycle Round / Off / Square |
| `F10` | Toggle North-up / rotating camera-aligned |
| `Home` / `End` or `Page Up` / `Page Down` | Zoom in / out |
| `K` | Toggle Tier 1–3 cave icons |

## Uninstall
Delete `<Icarus>\Icarus\Binaries\Win64\ue4ss\Mods\ServerMinimapClient`.
