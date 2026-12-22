-- ServerMinimapClient/Scripts/config.lua
-- Visual style & controls inspired by MaximumMiniMaps (top-left gold-trimmed radar).
return {
    -- Hotkeys
    cycleShapeKey = Key.F5,       -- Cycle: square -> round -> off
    toggleRotKey  = Key.F10,      -- Toggle North-up / rotating camera-aligned
    zoomInKey     = Key.HOME,     -- Zoom in
    zoomOutKey    = Key.END,      -- Zoom out
    toggleCaves   = Key.K,        -- Show/hide Tier 1-3 caves

    -- Layout (left edge, below talent/solo points — red highlight position)
    marginX       = 12,
    marginY       = 168,          -- fallback for 1080p
    marginYRatio  = 0.155,        -- scales with screen height (canvas.SizeY * 0.155)
    sizePx        = 216,
    initialMode   = 2,            -- 1 = square, 2 = round, 0 = off
    rotateMap     = false,        -- false = North-up, true = camera-aligned

    -- Zoom (world radius in cm shown from center to edge)
    radiusCm      = 50400,        -- 1 grid square (504 m) default
    minRadiusCm   = 18000,
    maxRadiusCm   = 180000,
    zoomStep      = 0.78,         -- multiplier per press

    -- Layers
    showCaves     = true,
    caveTiers     = { [1] = true, [2] = true, [3] = true },
    showGrid      = true,
}
