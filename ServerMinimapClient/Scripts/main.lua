-- ServerMinimapClient/Scripts/main.lua
-- RE-UE4SS v4.0.0 native UCanvas minimap HUD for Icarus (UE 4.27).
-- Crash-safe architecture:
--   - Zero background LoopAsync GUObjectArray scans during loading/menu
--   - Hooks HUD:ReceiveDrawHUD via ExecuteWithDelay(3000) until Blueprint HUD is found
--   - All waypoint/icon/teammate refreshes run strictly on-thread on a 1s timer when fully in-world
--   - Cooldown-guarded texture loading (never calls LoadAsset or FindFirstOf per frame)
--   - Automatic error circuit-breaker

local okUE, UEHelpers = pcall(require, "UEHelpers")
if not okUE then UEHelpers = nil end
local config = require("config")
local okCaves, cavesByMap = pcall(require, "caves_data")
if not okCaves or type(cavesByMap) ~= "table" then
    cavesByMap = {}
end

local MOD_DIR = debug.getinfo(1, "S").source:match("^@?(.*[/\\])Scripts[/\\]") or ""
local ICON_DIR = MOD_DIR .. "icons/"

-- Exact D_WorldData bounds & built-in 8x8 map texture prefixes
local WORLD_MIN, WORLD_MAX = -403200.0, 403200.0
local TILES = 8
local TILE_SIZE = (WORLD_MAX - WORLD_MIN) / TILES -- 100,800 cm per tile

local TERRAIN_TILES = {
    Terrain_016 = "VisualMapTex_Terrain_016_OLYHeightMap",     -- Olympus
    Terrain_017 = "VisualMapTex_Terrain_017_STYXHeightMap",    -- Styx
    Terrain_019 = "VisualMapTex_Terrain_019_DLCheightmap",     -- Prometheus
    Terrain_021 = "T_VisualMapTex_Terrain_021_DLC2heightmap",  -- Elysium
}

local TERRAIN_TO_CAVE_KEY = {
    Terrain_016 = "olympus",
    Terrain_017 = "styx",
    Terrain_019 = "prometheus",
    Terrain_021 = "elysium",
}

local WHITE_PATH = "/Engine/EngineResources/WhiteSquareTexture.WhiteSquareTexture"
local PLAYER_ARROW_PATH = "/Game/Assets/2DArt/UI/Icons/Icon_PlayerP.Icon_PlayerP"

-- Normalize Icarus ore Type.RowName -> icons/ore_<stem>.png
local ORE_ALIAS = {
    aluminium = "aluminium",
    aluminum = "aluminium",
    clay = "clay",
    coal = "coal",
    copper = "copper",
    exotic = "exotic",
    exotics = "exotic",
    exotic_raw_uranium = "exotic_raw_uranium",
    exotic_uranium = "exotic_raw_uranium",
    exotic_red_raw = "exotic_red_raw",
    exotic_red = "exotic_red_raw",
    frozen_wood = "frozen_wood",
    gold = "gold",
    iron = "iron",
    limestone = "limestone",
    obsidian = "obsidian",
    oxite = "oxite",
    platinum = "platinum",
    salt = "salt",
    scoria = "scoria",
    silicon = "silicon",
    silica = "silicon",
    stone = "stone",
    sulfur = "sulfur",
    super_cooled_ice = "super_cooled_ice",
    ice = "super_cooled_ice",
    titanium = "titanium",
}

-- Runtime state (cleared on level transitions / ClientRestart)
local mode = config.initialMode or 2 -- 1 = square, 2 = round, 0 = off
local rotateMap = config.rotateMap and true or false
local radiusCm = config.radiusCm or 36000
local showCaves = config.showCaves ~= false

local currentTerrain = nil
local tilePath = nil
local tileCache = {}
local pngCache = {}
local pngRetry = {}
local whiteTex = nil
local whiteRetry = 0
local gamePlayerArrowTex = nil
local arrowRetry = 0

local waypoints = {}
local mapIcons = {}
local teammates = {}
local nextWpAt = 0
local nextIconAt = 0
local nextMateAt = 0
local drawErrors = 0
local drawPausedUntil = 0
local lastDrawClock = 0

local function valid(obj)
    if obj == nil then return false end
    local ok, v = pcall(function() return obj:IsValid() end)
    return ok and v == true
end

local function resetCaches()
    currentTerrain = nil
    tilePath = nil
    tileCache = {}
    pngCache = {}
    pngRetry = {}
    whiteTex = nil
    whiteRetry = 0
    gamePlayerArrowTex = nil
    arrowRetry = 0
    waypoints = {}
    mapIcons = {}
    teammates = {}
    local now = os.clock()
    nextWpAt = now + 2.5
    nextIconAt = now + 3.5 -- let world finish streaming before first full icon scan
    nextMateAt = now + 2.0
    drawErrors = 0
end

local function getLocalPC()
    local engine = (UEHelpers and UEHelpers.GetEngine) and UEHelpers.GetEngine() or FindFirstOf("Engine")
    if not valid(engine) then return nil end
    local gv = engine.GameViewport
    if not valid(gv) then return nil end
    local gi = gv.GameInstance
    if not valid(gi) then return nil end
    local lps = gi.LocalPlayers
    if not lps or lps:GetArrayNum() < 1 then return nil end
    local lp = lps[1]
    if not valid(lp) then return nil end
    local pc = lp.PlayerController
    if valid(pc) and pc:IsLocalPlayerController() then
        return pc
    end
    return nil
end

local function getWorldName(obj)
    if not valid(obj) then return "" end
    local okW, world = pcall(function() return obj:GetWorld() end)
    if not okW or not valid(world) then return "" end
    local okFull, full = pcall(function() return world:GetFullName() end)
    if okFull and type(full) == "string" and full ~= "" then return full end
    local okFN, fn = pcall(function() return world:GetFName() end)
    if okFN and fn then
        local okS, s = pcall(function() return fn:ToString() end)
        if okS and type(s) == "string" then return s end
    end
    return ""
end

local function isMenuWorld(name)
    local lower = string.lower(name or "")
    if lower == "" then return true end
    return lower:find("mainmenu") or lower:find("frontend") or lower:find("entry") or lower:find("splash")
end

local function detectTerrain(worldName)
    for key in pairs(TERRAIN_TILES) do
        if string.find(worldName, key, 1, true) then
            return key
        end
    end
    local lower = string.lower(worldName or "")
    if lower:find("olympus") then return "Terrain_016" end
    if lower:find("styx") then return "Terrain_017" end
    if lower:find("prometheus") then return "Terrain_019" end
    if lower:find("elysium") then return "Terrain_021" end
    return nil
end

local function ensureTerrain(worldName)
    local t = detectTerrain(worldName)
    if t ~= currentTerrain then
        currentTerrain = t
        tileCache = {}
        waypoints = {}
        mapIcons = {}
        teammates = {}
        local now = os.clock()
        nextWpAt = now + 2.0
        nextIconAt = now + 3.0
        if t and TERRAIN_TILES[t] then
            local prefix = TERRAIN_TILES[t]
            tilePath = string.format("/Game/PROC/MapTextures/%s/%s_x%%d_y%%d.%s_x%%d_y%%d", t, prefix, prefix)
            print("[ServerMinimapClient] Active terrain: " .. t)
        else
            tilePath = nil
        end
    end
end

local function loadGameTexture(path)
    local t = StaticFindObject(path)
    if valid(t) then return t end
    local ok, r = pcall(LoadAsset, path)
    if ok and valid(r) then return r end
    return nil
end

local function getWhite()
    if valid(whiteTex) then return whiteTex end
    local now = os.clock()
    if now < whiteRetry then return nil end
    whiteRetry = now + 3.0
    whiteTex = loadGameTexture(WHITE_PATH)
    return whiteTex
end

local function getGamePlayerArrow()
    if valid(gamePlayerArrowTex) then return gamePlayerArrowTex end
    local now = os.clock()
    if now < arrowRetry then return nil end
    arrowRetry = now + 5.0
    gamePlayerArrowTex = loadGameTexture(PLAYER_ARROW_PATH)
    return gamePlayerArrowTex
end

local function getPng(pc, name)
    local cached = pngCache[name]
    if valid(cached) then return cached end
    local now = os.clock()
    if pngRetry[name] and (now - pngRetry[name]) < 2.0 then return nil end
    pngRetry[name] = now
    local ok, tex = pcall(function()
        local lib = StaticFindObject("/Script/Engine.Default__KismetRenderingLibrary")
        return lib:ImportFileAsTexture2D(pc, ICON_DIR .. name .. ".png")
    end)
    if ok and valid(tex) then
        pngCache[name] = tex
        return tex
    end
    return nil
end

-- i = col (X), j = row (Y, downward). File y is inverted (y0 sits at max Y).
local function getTileTexture(i, j)
    if not tilePath then return nil end
    local fx, fy = i, TILES - 1 - j
    local key = fx .. "_" .. fy
    local cached = tileCache[key]
    if cached ~= nil then
        if cached == false then return nil end
        if valid(cached) then return cached end
    end
    local path = string.format(tilePath, fx, fy, fx, fy)
    local t = loadGameTexture(path)
    tileCache[key] = t or false
    return t
end

local function drawRect(canvas, x, y, w, h, r, g, b, a)
    local wt = getWhite()
    if not wt then return end
    canvas:K2_DrawTexture(
        wt,
        { X = x, Y = y },
        { X = w, Y = h },
        { X = 0, Y = 0 },
        { X = 1, Y = 1 },
        { R = r, G = g, B = b, A = a },
        2, 0, { X = 0.5, Y = 0.5 }
    )
end

local function drawTexCentered(canvas, tex, cx, cy, w, h, rotDeg, r, g, b, a)
    if not tex then return end
    canvas:K2_DrawTexture(
        tex,
        { X = cx - w * 0.5, Y = cy - h * 0.5 },
        { X = w, Y = h },
        { X = 0, Y = 0 },
        { X = 1, Y = 1 },
        { R = r or 1, G = g or 1, B = b or 1, A = a or 1 },
        2,
        rotDeg or 0,
        { X = 0.5, Y = 0.5 }
    )
end

local function worldToGrid(wx, wy)
    return (wx - WORLD_MIN) / TILE_SIZE, (wy - WORLD_MIN) / TILE_SIZE
end

local function getPlayerName(ps)
    if not valid(ps) then return "" end
    local ok, pn = pcall(function() return ps:GetPlayerName() end)
    if ok and pn then
        local okS, s = pcall(function() return pn:ToString() end)
        if okS and type(s) == "string" then return s end
        if type(pn) == "string" then return pn end
    end
    return ""
end

local function classifyIconRow(rowName)
    local r = string.lower(rowName or "")
    if r == "" or r == "none" then return "skip" end
    if r == "waypoint" or r:find("ping") then return "waypoint" end
    if r == "portable_beacon" or r:find("beacon") then return "beacon" end
    if r == "dropship" or r:find("pod") then return "droppod" end
    if r == "deepveinoredeposit" or r:find("drill") then return "ore" end
    if r:find("bed") or r:find("campfire") or r:find("respawn") then return "camp" end
    return "skip"
end

-- Safe on-thread periodic refresh (runs only when fully in-world, never during load/menu)
local function refreshTeammates(pc)
    local list = {}
    local localName = getPlayerName(pc.PlayerState)
    local okW, world = pcall(function() return pc:GetWorld() end)
    local gs = okW and valid(world) and world.GameState
    if valid(gs) and gs.PlayerArray then
        local arr = gs.PlayerArray
        local n = arr:GetArrayNum()
        for i = 1, n do
            local ps = arr[i]
            if valid(ps) then
                local name = getPlayerName(ps)
                if name == "" then name = "Player_" .. tostring(i) end
                if name ~= localName then
                    local pawn = ps.PawnPrivate
                    if valid(pawn) then
                        local okL, loc = pcall(function() return pawn:K2_GetActorLocation() end)
                        if okL and loc then
                            local okR, rot = pcall(function() return pawn:K2_GetActorRotation() end)
                            table.insert(list, { name = name, X = loc.X, Y = loc.Y, Yaw = (okR and rot and rot.Yaw) or 0.0 })
                        end
                    end
                end
            end
        end
    end
    teammates = list
end

local function refreshWaypoints()
    local wpList = {}
    local okWps, wps = pcall(FindAllOf, "IcarusWaypointActor")
    if okWps and wps then
        for _, wp in ipairs(wps) do
            if valid(wp) then
                local okL, loc = pcall(function() return wp:K2_GetActorLocation() end)
                if okL and loc then
                    table.insert(wpList, { X = loc.X, Y = loc.Y })
                end
            end
        end
    end
    waypoints = wpList
end

local function refreshWorldIcons()
    local wpList = waypoints
    local icons = {}
    local okIc, comps = pcall(FindAllOf, "IcarusMapIconComponent")
    if okIc and comps then
        for _, comp in ipairs(comps) do
            if valid(comp) then
                local row = ""
                local okR, rn = pcall(function() return comp.MapIconData.RowName:ToString() end)
                if okR and type(rn) == "string" then row = rn end
                local kind = classifyIconRow(row)
                if kind ~= "skip" then
                    local visible = true
                    local okV, bv = pcall(function() return comp.bIsVisible end)
                    if okV and bv == false then visible = false end
                    local okS, bs = pcall(function() return comp.bShowOnMap end)
                    if okS and bs == false then visible = false end
                    local okH, bh = pcall(function() return comp.bHidden end)
                    if okH and bh == true then visible = false end

                    if visible then
                        local loc = nil
                        local okOwner, owner = pcall(function() return comp:GetOwner() end)
                        if okOwner and valid(owner) then
                            local okL, l = pcall(function() return owner:K2_GetActorLocation() end)
                            if okL and l then loc = l end
                        end
                        if not loc then
                            local okCL, cl = pcall(function() return comp:K2_GetComponentLocation() end)
                            if okCL and cl then loc = cl end
                        end
                        if loc then
                            local dup = false
                            if kind == "waypoint" then
                                for _, wp in ipairs(wpList) do
                                    local dx, dy = loc.X - wp.X, loc.Y - wp.Y
                                    if (dx * dx + dy * dy) < (250 * 250) then dup = true; break end
                                end
                            end
                            local oreIcon = nil
                            if kind == "ore" and okOwner and valid(owner) then
                                local okT, tn = pcall(function() return owner.Type.RowName:ToString() end)
                                if okT and type(tn) == "string" and tn ~= "" and tn ~= "None" then
                                    oreIcon = ORE_ALIAS[string.lower(tn)]
                                end
                            end
                            if not dup then
                                table.insert(icons, { X = loc.X, Y = loc.Y, kind = kind, oreIcon = oreIcon })
                            end
                        end
                    end
                end
            end
        end
    end
    mapIcons = icons
end

local function drawMinimap(canvas, pc, pawn)
    local okLoc, loc = pcall(function() return pawn:K2_GetActorLocation() end)
    if not okLoc or not loc then return end
    local okRot, rot = pcall(function() return pc.ControlRotation end)
    local yaw = (okRot and rot and rot.Yaw) or 0.0

    local sz = config.sizePx
    local half = sz * 0.5
    local innerPad = 10
    local innerHalf = half - innerPad
    local innerSize = innerHalf * 2
    local x0 = config.marginX
    local y0 = (canvas.SizeY and canvas.SizeY > 0 and config.marginYRatio)
        and math.floor(canvas.SizeY * config.marginYRatio)
        or config.marginY
    local cx = x0 + half
    local cy = y0 + half

    local mapRotDeg = rotateMap and (-yaw - 90.0) or 0.0
    local mapRotRad = math.rad(mapRotDeg)
    local cosR, sinR = math.cos(mapRotRad), math.sin(mapRotRad)
    local pxPerCm = innerHalf / radiusCm

    local function worldToScreen(wx, wy)
        local dx = (wx - loc.X) * pxPerCm
        local dy = (wy - loc.Y) * pxPerCm
        local rx = dx * cosR - dy * sinR
        local ry = dx * sinR + dy * cosR
        return cx + rx, cy + ry
    end

    -- Soft dark backing
    if mode == 1 then
        drawRect(canvas, x0 + innerPad, y0 + innerPad, innerSize, innerSize, 0.05, 0.06, 0.07, 0.94)
    else
        local strips = 18
        for s = -strips, strips do
            local fy = (s / strips) * innerHalf
            local hw = math.sqrt(math.max(0, innerHalf * innerHalf - fy * fy))
            drawRect(canvas, cx - hw, cy + fy - (innerHalf / strips), hw * 2, (innerHalf / strips) * 2.2, 0.05, 0.06, 0.07, 0.92)
        end
    end

    -- Built-in Icarus 8x8 terrain tiles
    local uC, vC = worldToGrid(loc.X, loc.Y)
    local rTiles = radiusCm / TILE_SIZE
    local u0, u1 = uC - rTiles, uC + rTiles
    local v0, v1 = vC - rTiles, vC + rTiles
    local tilePx = innerHalf / rTiles

    for i = math.max(0, math.floor(u0)), math.min(TILES - 1, math.floor(u1)) do
        for j = math.max(0, math.floor(v0)), math.min(TILES - 1, math.floor(v1)) do
            local tex = getTileTexture(i, j)
            if tex then
                local a0 = math.max(u0, i)
                local b0 = math.max(v0, j)
                local a1 = math.min(u1, i + 1)
                local b1 = math.min(v1, j + 1)
                if a1 > a0 and b1 > b0 then
                    local tileW = (a1 - a0) * tilePx
                    local tileH = (b1 - b0) * tilePx
                    local drawX = (x0 + innerPad) + (a0 - u0) * tilePx
                    local drawY = (y0 + innerPad) + (b0 - v0) * tilePx
                    local tx0, tx1 = a0 - i, a1 - i
                    local ty0, ty1 = b0 - j, b1 - j

                    if mode == 1 then
                        local dcx = drawX + tileW * 0.5
                        local dcy = drawY + tileH * 0.5
                        canvas:K2_DrawTexture(
                            tex,
                            { X = dcx - tileH * 0.5, Y = dcy - tileW * 0.5 },
                            { X = tileH, Y = tileW },
                            { X = ty0, Y = 1.0 - tx1 },
                            { X = ty1 - ty0, Y = tx1 - tx0 },
                            { R = 1, G = 1, B = 1, A = 1 },
                            0,
                            90.0,
                            { X = 0.5, Y = 0.5 }
                        )
                    else
                        local stripH = 6.0
                        local syStart = math.max(drawY, cy - innerHalf)
                        local syEnd   = math.min(drawY + tileH, cy + innerHalf)
                        local sy = syStart
                        while sy < syEnd do
                            local sNext = math.min(sy + stripH, syEnd)
                            local sMid = (sy + sNext) * 0.5
                            local dy = sMid - cy
                            local rSq = innerHalf * innerHalf - dy * dy
                            if rSq > 0 then
                                local hw = math.sqrt(rSq)
                                local sx0 = math.max(drawX, cx - hw)
                                local sx1 = math.min(drawX + tileW, cx + hw)
                                if sx1 > sx0 then
                                    local fx0 = (sx0 - drawX) / tileW
                                    local fx1 = (sx1 - drawX) / tileW
                                    local fy0 = (sy - drawY) / tileH
                                    local fy1 = (sNext - drawY) / tileH
                                    local stx0 = tx0 + fx0 * (tx1 - tx0)
                                    local stx1 = tx0 + fx1 * (tx1 - tx0)
                                    local sty0 = ty0 + fy0 * (ty1 - ty0)
                                    local sty1 = ty0 + fy1 * (ty1 - ty0)
                                    local sw = sx1 - sx0
                                    local sh = (sNext - sy) + 0.6
                                    local scx = (sx0 + sx1) * 0.5
                                    canvas:K2_DrawTexture(
                                        tex,
                                        { X = scx - sh * 0.5, Y = sMid - sw * 0.5 },
                                        { X = sh, Y = sw },
                                        { X = sty0, Y = 1.0 - stx1 },
                                        { X = sty1 - sty0, Y = stx1 - stx0 },
                                        { R = 1, G = 1, B = 1, A = 1 },
                                        0,
                                        90.0,
                                        { X = 0.5, Y = 0.5 }
                                    )
                                end
                            end
                            sy = sNext
                        end
                    end
                end
            end
        end
    end

    -- Subtle grid lines (50,400 cm squares)
    if config.showGrid and mode == 1 and not rotateMap then
        local gStep = 50400.0
        local gxStart = math.ceil((loc.X - radiusCm) / gStep) * gStep
        local gxEnd   = loc.X + radiusCm
        for gx = gxStart, gxEnd, gStep do
            local sx = select(1, worldToScreen(gx, loc.Y))
            if sx > x0 + innerPad and sx < x0 + sz - innerPad then
                drawRect(canvas, sx, y0 + innerPad, 1, innerSize, 0.77, 0.62, 0.36, 0.22)
            end
        end
        local gyStart = math.ceil((loc.Y - radiusCm) / gStep) * gStep
        local gyEnd   = loc.Y + radiusCm
        for gy = gyStart, gyEnd, gStep do
            local sy = select(2, worldToScreen(loc.X, gy))
            if sy > y0 + innerPad and sy < y0 + sz - innerPad then
                drawRect(canvas, x0 + innerPad, sy, innerSize, 1, 0.77, 0.62, 0.36, 0.22)
            end
        end
    end

    local maxR = innerHalf - 8
    local function insideBounds(sx, sy)
        if mode == 1 then
            return sx >= (x0 + innerPad + 6) and sx <= (x0 + sz - innerPad - 6)
               and sy >= (y0 + innerPad + 6) and sy <= (y0 + sz - innerPad - 6)
        else
            local dx, dy = sx - cx, sy - cy
            return (dx * dx + dy * dy) <= (maxR * maxR)
        end
    end

    -- Caves (Tier 1-3 high-contrast medallions)
    if showCaves and currentTerrain then
        local caveKey = TERRAIN_TO_CAVE_KEY[currentTerrain]
        local list = caveKey and cavesByMap[caveKey]
        if list then
            for _, c in ipairs(list) do
                local tier = c[3]
                if config.caveTiers[tier] then
                    local sx, sy = worldToScreen(c[1], c[2])
                    if insideBounds(sx, sy) then
                        local tex = getPng(pc, "cave_" .. tostring(tier))
                        drawTexCentered(canvas, tex, sx, sy, 20, 20, 0, 1, 1, 1, 1.0)
                    end
                end
            end
        end
    end

    -- Teammate arrows (real in-game player icon tinted cyan)
    local gameArrow = getGamePlayerArrow()
    local mateTex = gameArrow or getPng(pc, "mate_arrow")
    for _, m in ipairs(teammates) do
        local sx, sy = worldToScreen(m.X, m.Y)
        if insideBounds(sx, sy) then
            local mAngle = (m.Yaw or 0.0) + 90.0 + mapRotDeg
            if gameArrow then
                drawTexCentered(canvas, mateTex, sx, sy, 18, 18, mAngle, 0.25, 0.88, 1.0, 1)
            else
                drawTexCentered(canvas, mateTex, sx, sy, 16, 16, mAngle, 1, 1, 1, 1)
            end
        end
    end

    -- Synced real-map icons (beacons, drop pods, per-ore deep mines, camps)
    for _, ic in ipairs(mapIcons) do
        local sx, sy = worldToScreen(ic.X, ic.Y)
        if insideBounds(sx, sy) then
            if ic.kind == "waypoint" then
                drawTexCentered(canvas, getPng(pc, "waypoint_pin"), sx, sy - 5, 14, 14, 0, 1, 1, 1, 1)
            elseif ic.kind == "beacon" then
                drawTexCentered(canvas, getPng(pc, "beacon_pin"), sx, sy - 5, 14, 14, 0, 1, 1, 1, 1)
            elseif ic.kind == "droppod" then
                drawTexCentered(canvas, getPng(pc, "droppod_pin"), sx, sy, 15, 15, 0, 1, 1, 1, 1)
            elseif ic.kind == "ore" then
                local oTex = ic.oreIcon and getPng(pc, "ore_" .. ic.oreIcon) or getPng(pc, "ore_pin")
                drawTexCentered(canvas, oTex, sx, sy, 20, 20, 0, 1, 1, 1, 1)
            elseif ic.kind == "camp" then
                drawRect(canvas, sx - 3.5, sy - 3.5, 7, 7, 1.0, 0.58, 0.16, 0.95)
            end
        end
    end

    -- Globally replicated map pings (clamped to edge when far)
    if #waypoints > 0 then
        local pinTex = getPng(pc, "waypoint_pin")
        for _, wp in ipairs(waypoints) do
            local sx, sy = worldToScreen(wp.X, wp.Y)
            if insideBounds(sx, sy) then
                drawTexCentered(canvas, pinTex, sx, sy - 6, 16, 16, 0, 1, 1, 1, 1)
            else
                local dx, dy = sx - cx, sy - cy
                local dist = math.sqrt(dx * dx + dy * dy)
                if dist > 0.01 then
                    local edgeR = innerHalf - 9
                    local ex = cx + (dx / dist) * edgeR
                    local ey = cy + (dy / dist) * edgeR
                    if mode == 1 then
                        local scale = math.min(1, edgeR / math.max(math.abs(dx), math.abs(dy)))
                        ex = math.max(x0 + innerPad + 8, math.min(x0 + sz - innerPad - 8, cx + dx * scale))
                        ey = math.max(y0 + innerPad + 8, math.min(y0 + sz - innerPad - 8, cy + dy * scale))
                    end
                    drawTexCentered(canvas, pinTex, ex, ey, 14, 14, 0, 1, 1, 1, 0.9)
                end
            end
        end
    end

    -- Local player arrow
    local playerTex = gameArrow or getPng(pc, "player_arrow")
    local selfAngle = rotateMap and 0.0 or (yaw + 90.0)
    drawTexCentered(canvas, playerTex, cx, cy, 20, 20, selfAngle, 1, 1, 1, 1)

    -- Gold-trimmed dark charcoal frame
    local frameName = (mode == 2) and "T_MinimapRing" or "T_MinimapSquareFrame"
    drawTexCentered(canvas, getPng(pc, frameName), cx, cy, sz, sz, 0, 1, 1, 1, 1)

    -- Red circular 'N' badge
    local nRad = math.rad(-90.0 + mapRotDeg)
    local nDist = (mode == 2) and (half - 6) or (half - 5)
    drawTexCentered(canvas, getPng(pc, "north_badge"), cx + math.cos(nRad) * nDist, cy + math.sin(nRad) * nDist, 20, 20, 0, 1, 1, 1, 1)
end

local hookedPaths = {}

local function onDrawHUD(ctx)
    if mode == 0 then return end
    local now = os.clock()
    if now < drawPausedUntil then return end

    local ok, err = pcall(function()
        local h = ctx:get()
        if not valid(h) then return end
        local canvas = h.Canvas
        if not valid(canvas) then return end
        local pc = nil
        local okPO, po = pcall(function() return h.PlayerOwner end)
        if okPO and valid(po) and po:IsLocalPlayerController() then
            pc = po
        else
            pc = getLocalPC()
        end
        if not pc then return end
        local worldName = getWorldName(pc)
        if isMenuWorld(worldName) then return end
        ensureTerrain(worldName)
        if not currentTerrain or not tilePath then return end

        local okW, world = pcall(function() return pc:GetWorld() end)
        if not okW or not valid(world) then return end
        if not valid(world.GameState) then return end
        if not valid(pc.PlayerState) then return end

        local pawn = pc.AcknowledgedPawn or pc.Pawn
        if not valid(pawn) then return end

        -- Guard against double-draw if both base AHUD and BP_TreeHUD fire on the same frame
        if (now - lastDrawClock) < 0.002 then return end
        lastDrawClock = now

        if now >= nextMateAt then
            nextMateAt = now + 0.5
            pcall(refreshTeammates, pc)
        end
        if now >= nextWpAt then
            nextWpAt = now + 2.5
            pcall(refreshWaypoints)
        end
        if now >= nextIconAt then
            nextIconAt = now + 5.0
            pcall(refreshWorldIcons)
        end

        drawMinimap(canvas, pc, pawn)
    end)

    if not ok then
        drawErrors = drawErrors + 1
        if drawErrors <= 3 then
            print("[ServerMinimapClient] Draw error: " .. tostring(err))
        end
        if drawErrors >= 20 then
            drawErrors = 0
            drawPausedUntil = now + 5.0
            print("[ServerMinimapClient] Paused minimap for 5s after repeated errors.")
        end
    end
end

local function hookPath(path)
    if hookedPaths[path] then return end
    if pcall(RegisterHook, path, onDrawHUD) then
        hookedPaths[path] = true
        print("[ServerMinimapClient] Hooked: " .. path)
    end
end

local function bpHooked()
    for path in pairs(hookedPaths) do
        if path:sub(1, 6) == "/Game/" then return true end
    end
    return false
end

local function tryHookHUD()
    local hud = FindFirstOf("HUD")
    if valid(hud) then
        local okF, full = pcall(function() return hud:GetClass():GetFullName() end)
        if okF and type(full) == "string" then
            local path = full:match("^%S+%s+(.+)$")
            if path and path:sub(1, 6) == "/Game/" then
                hookPath(path .. ":ReceiveDrawHUD")
            end
        end
    end
    hookPath("/Script/Engine.HUD:ReceiveDrawHUD")
end

-- Install HUD hook with ExecuteWithDelay (stops completely once BP HUD is hooked; no permanent background thread)
local function hookLoop()
    if bpHooked() then return end
    ExecuteInGameThread(function() pcall(tryHookHUD) end)
    ExecuteWithDelay(3000, hookLoop)
end
ExecuteWithDelay(3000, hookLoop)

-- Safety hooks for level transitions (pcall-guarded for slow-loading systems)
pcall(RegisterHook, "/Script/Engine.PlayerController:ClientRestart", function()
    resetCaches()
end)

pcall(RegisterInitGameStatePostHook, function()
    resetCaches()
end)

-- Hotkeys (pcall-guarded)
local function bindKey(k, fn)
    if k then pcall(RegisterKeyBind, k, fn) end
end

bindKey(config.cycleShapeKey, function()
    if mode == 1 then mode = 2
    elseif mode == 2 then mode = 0
    else mode = 1 end
end)

bindKey(config.toggleRotKey, function()
    rotateMap = not rotateMap
end)

bindKey(config.zoomInKey, function()
    radiusCm = math.max(config.minRadiusCm, radiusCm * config.zoomStep)
end)

bindKey(config.zoomOutKey, function()
    radiusCm = math.min(config.maxRadiusCm, radiusCm / config.zoomStep)
end)

bindKey(config.zoomInAltKey, function()
    radiusCm = math.max(config.minRadiusCm, radiusCm * config.zoomStep)
end)

bindKey(config.zoomOutAltKey, function()
    radiusCm = math.min(config.maxRadiusCm, radiusCm / config.zoomStep)
end)

bindKey(config.toggleCaves, function()
    showCaves = not showCaves
end)

print("[ServerMinimapClient] Loaded v1.2.3 (crash-safe on-thread HUD).")
