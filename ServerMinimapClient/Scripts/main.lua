-- ServerMinimapClient/Scripts/main.lua
-- RE-UE4SS v4.0.0 native UCanvas minimap HUD for Icarus (UE 4.27).
-- Uses Icarus's built-in 8x8 VisualMapTex_* terrain tiles (D_WorldData bounds),
-- loose PNG icons via KismetRenderingLibrary:ImportFileAsTexture2D, crisp
-- gold-trimmed charcoal square/round frames, red 'N' badge, white player arrow,
-- 707 caves (caves_data.lua), and live teammates (GameState + BP_MinimapStateActor).

local UEHelpers = require("UEHelpers")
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
local mode = config.initialMode or 1 -- 1 = square, 2 = round, 0 = off
local rotateMap = config.rotateMap and true or false
local radiusCm = config.radiusCm or 50400
local showCaves = config.showCaves ~= false

local currentTerrain = nil
local tilePath = nil
local tileCache = {}
local pngCache = {}
local pngRetry = {}
local whiteTex = nil
local gamePlayerArrowTex = nil
local stateActor = nil
local drawHooked = false
local waypoints = {} -- cached { { X, Y }, ... } updated every 1000ms
local mapIcons = {}  -- cached real-map IcarusMapIconComponent items updated every 1000ms
local loggedRows = {}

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
    gamePlayerArrowTex = nil
    stateActor = nil
    waypoints = {}
    mapIcons = {}
    loggedRows = {}
end

local function getLocalPC()
    local engine = UEHelpers.GetEngine()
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
        if t and TERRAIN_TILES[t] then
            local prefix = TERRAIN_TILES[t]
            tilePath = string.format("/Game/PROC/MapTextures/%s/%s_x%%d_y%%d.%s_x%%d_y%%d", t, prefix, prefix)
            print("[ServerMinimapClient] Active terrain: " .. t .. " (" .. prefix .. ")")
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
    whiteTex = loadGameTexture(WHITE_PATH)
    return whiteTex
end

local function getGamePlayerArrow()
    if valid(gamePlayerArrowTex) then return gamePlayerArrowTex end
    gamePlayerArrowTex = loadGameTexture(PLAYER_ARROW_PATH)
    return gamePlayerArrowTex
end

local function getPng(pc, name)
    local cached = pngCache[name]
    if valid(cached) then return cached end
    local now = os.clock()
    if pngRetry[name] and (now - pngRetry[name]) < 1.0 then return nil end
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

local function parsePlayersPayload(payload)
    local out = {}
    if type(payload) ~= "string" or payload == "" then return out end
    for entry in string.gmatch(payload, "([^;]+)") do
        local name, xs, ys, yaws = entry:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
        local x, y, yaw = tonumber(xs), tonumber(ys), tonumber(yaws)
        if name and x and y then
            table.insert(out, { name = name, X = x, Y = y, Yaw = yaw or 0.0 })
        end
    end
    return out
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

local function collectTeammates(pc, localName)
    local list = {}
    local seen = {}

    if not valid(stateActor) then
        local found = FindFirstOf("BP_MinimapStateActor_C")
        if valid(found) then stateActor = found end
    end
    if valid(stateActor) then
        local okP, payload = pcall(function() return stateActor.PlayersJson end)
        if okP and payload then
            local raw = type(payload) == "string" and payload or (payload.ToString and payload:ToString() or "")
            for _, p in ipairs(parsePlayersPayload(raw)) do
                if p.name ~= localName then
                    table.insert(list, p)
                    seen[p.name] = true
                end
            end
        end
    end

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
                if name ~= localName and not seen[name] then
                    local pawn = ps.PawnPrivate
                    if valid(pawn) then
                        local okL, loc = pcall(function() return pawn:K2_GetActorLocation() end)
                        if okL and loc then
                            local okR, rot = pcall(function() return pawn:K2_GetActorRotation() end)
                            table.insert(list, { name = name, X = loc.X, Y = loc.Y, Yaw = (okR and rot and rot.Yaw) or 0.0 })
                            seen[name] = true
                        end
                    end
                end
            end
        end
    end

    return list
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

    -- Heading rotation in radians (0 = North-up; camera-aligned rotates map so facing = UP)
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

    -- Soft dark backing inside viewport
    if mode == 1 then
        drawRect(canvas, x0 + innerPad, y0 + innerPad, innerSize, innerSize, 0.05, 0.06, 0.07, 0.94)
    else
        -- Circular backing using rounded frame or dark disc strips
        local strips = 18
        for s = -strips, strips do
            local fy = (s / strips) * innerHalf
            local hw = math.sqrt(math.max(0, innerHalf * innerHalf - fy * fy))
            drawRect(canvas, cx - hw, cy + fy - (innerHalf / strips), hw * 2, (innerHalf / strips) * 2.2, 0.05, 0.06, 0.07, 0.92)
        end
    end

    -- Draw real built-in Icarus 8x8 terrain tiles (rotated 90 deg CW per tile texture)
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
                        -- Texture is stored rotated 90 deg CCW -> UV map (u = y, v = 1 - x), draw rotated +90 deg CW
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
                        -- True circular clip: draw thin horizontal strips clipped to circle chord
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
                                    local sh = (sNext - sy) + 0.6 -- tiny overlap hides seams
                                    local scx = (sx0 + sx1) * 0.5
                                    local scy = sMid
                                    canvas:K2_DrawTexture(
                                        tex,
                                        { X = scx - sh * 0.5, Y = scy - sw * 0.5 },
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

    -- Helper clip check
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

    -- Caves (Tier 1-3)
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
                        drawTexCentered(canvas, tex, sx, sy, 14, 14, 0, 1, 1, 1, 0.95)
                    end
                end
            end
        end
    end

    -- Teammate arrows (real in-game player icon tinted cyan, fallback mate_arrow.png)
    local localName = getPlayerName(pc.PlayerState)
    local mates = collectTeammates(pc, localName)
    local gameArrow = getGamePlayerArrow()
    local mateTex = gameArrow or getPng(pc, "mate_arrow")
    for _, m in ipairs(mates) do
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

    -- Sync ALL real-map IcarusMapIconComponent highlights (beacons, drop pods, ore veins, objectives, etc.)
    if #mapIcons > 0 then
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
                else
                    drawRect(canvas, sx - 3, sy - 3, 6, 6, 0.96, 0.85, 0.45, 0.9)
                end
            end
        end
    end

    -- In-game map pings / waypoints (globally replicated IcarusWaypointActor)
    if #waypoints > 0 then
        local pinTex = getPng(pc, "waypoint_pin")
        for _, wp in ipairs(waypoints) do
            local sx, sy = worldToScreen(wp.X, wp.Y)
            if insideBounds(sx, sy) then
                drawTexCentered(canvas, pinTex, sx, sy - 6, 16, 16, 0, 1, 1, 1, 1)
            else
                -- Clamp far ping neatly to edge so you still see direction
                local dx, dy = sx - cx, sy - cy
                local dist = math.sqrt(dx * dx + dy * dy)
                if dist > 0.01 then
                    local edgeR = innerHalf - 9
                    local ex = cx + (dx / dist) * edgeR
                    local ey = cy + (dy / dist) * edgeR
                    if mode == 1 then
                        ex = math.max(x0 + innerPad + 8, math.min(x0 + sz - innerPad - 8, cx + dx * math.min(1, edgeR / math.max(math.abs(dx), math.abs(dy)))))
                        ey = math.max(y0 + innerPad + 8, math.min(y0 + sz - innerPad - 8, cy + dy * math.min(1, edgeR / math.max(math.abs(dx), math.abs(dy)))))
                    end
                    drawTexCentered(canvas, pinTex, ex, ey, 14, 14, 0, 1, 1, 1, 0.9)
                end
            end
        end
    end

    -- Local player arrow (real in-game player icon from Icarus, fallback player_arrow.png)
    local playerTex = gameArrow or getPng(pc, "player_arrow")
    local selfAngle = rotateMap and 0.0 or (yaw + 90.0)
    drawTexCentered(canvas, playerTex, cx, cy, 20, 20, selfAngle, 1, 1, 1, 1)

    -- Gold-trimmed dark charcoal frame (square or round)
    local frameName = (mode == 2) and "T_MinimapRing" or "T_MinimapSquareFrame"
    local frameTex = getPng(pc, frameName)
    drawTexCentered(canvas, frameTex, cx, cy, sz, sz, 0, 1, 1, 1, 1)

    -- Red circular 'N' badge on outer ring (rotates when camera-aligned!)
    local nBadge = getPng(pc, "north_badge")
    local nRad = math.rad(-90.0 + mapRotDeg)
    local nDist = (mode == 2) and (half - 6) or (half - 5)
    local nx = cx + math.cos(nRad) * nDist
    local ny = cy + math.sin(nRad) * nDist
    drawTexCentered(canvas, nBadge, nx, ny, 20, 20, 0, 1, 1, 1, 1)
end

local hookedPaths = {}
local lastDiagWorld = ""
local lastDiagReason = ""

local function onDrawHUD(ctx)
    if mode == 0 then return end
    local ok, err = pcall(function()
        local h = ctx:get()
        if not valid(h) then return end
        local canvas = h.Canvas
        if not valid(canvas) then return end
        local pc = getLocalPC()
        if not pc then return end
        local worldName = getWorldName(pc)
        if worldName ~= lastDiagWorld then
            lastDiagWorld = worldName
            print("[ServerMinimapClient] [DIAG] World: " .. tostring(worldName))
        end
        if isMenuWorld(worldName) then return end
        ensureTerrain(worldName)
        if not currentTerrain or not tilePath then
            if lastDiagReason ~= "no_terrain" then
                lastDiagReason = "no_terrain"
                print("[ServerMinimapClient] [DIAG] Waiting for terrain match on: " .. tostring(worldName))
            end
            return
        end

        local okW, world = pcall(function() return pc:GetWorld() end)
        if not okW or not valid(world) then return end
        local gs = world.GameState
        if not valid(gs) then
            if lastDiagReason ~= "no_gs" then
                lastDiagReason = "no_gs"
                print("[ServerMinimapClient] [DIAG] Waiting for GameState...")
            end
            return
        end
        if not valid(pc.PlayerState) then
            if lastDiagReason ~= "no_ps" then
                lastDiagReason = "no_ps"
                print("[ServerMinimapClient] [DIAG] Waiting for PlayerState...")
            end
            return
        end

        local pawn = pc.AcknowledgedPawn or pc.Pawn
        if not valid(pawn) then
            if lastDiagReason ~= "no_pawn" then
                lastDiagReason = "no_pawn"
                print("[ServerMinimapClient] [DIAG] Waiting for Pawn...")
            end
            return
        end
        if lastDiagReason ~= "drawing" then
            lastDiagReason = "drawing"
            print("[ServerMinimapClient] Drawing minimap on " .. tostring(currentTerrain))
        end
        drawMinimap(canvas, pc, pawn)
    end)
    if not ok then
        print("[ServerMinimapClient] Draw error: " .. tostring(err))
    end
end

local function hookPath(path)
    if hookedPaths[path] then return end
    local ok = pcall(RegisterHook, path, onDrawHUD)
    if ok then
        hookedPaths[path] = true
        print("[ServerMinimapClient] Hooked: " .. path)
    end
end

-- Hook both base AHUD and any Blueprint HUD subclass (MainMenu vs In-Game differ!)
local function tryHookHUD(hud)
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

-- Safety hooks for level transitions
RegisterHook("/Script/Engine.PlayerController:ClientRestart", function()
    resetCaches()
end)

RegisterInitGameStatePostHook(function()
    resetCaches()
end)

-- Hotkeys (MaximumMiniMaps layout)
RegisterKeyBind(config.cycleShapeKey, function()
    if mode == 1 then mode = 2
    elseif mode == 2 then mode = 0
    else mode = 1 end
end)

RegisterKeyBind(config.toggleRotKey, function()
    rotateMap = not rotateMap
end)

RegisterKeyBind(config.zoomInKey, function()
    radiusCm = math.max(config.minRadiusCm, radiusCm * config.zoomStep)
end)

RegisterKeyBind(config.zoomOutKey, function()
    radiusCm = math.min(config.maxRadiusCm, radiusCm / config.zoomStep)
end)

if config.zoomInAltKey then
    RegisterKeyBind(config.zoomInAltKey, function()
        radiusCm = math.max(config.minRadiusCm, radiusCm * config.zoomStep)
    end)
end

if config.zoomOutAltKey then
    RegisterKeyBind(config.zoomOutAltKey, function()
        radiusCm = math.min(config.maxRadiusCm, radiusCm / config.zoomStep)
    end)
end

RegisterKeyBind(config.toggleCaves, function()
    showCaves = not showCaves
end)

local function classifyIconRow(rowName)
    local r = string.lower(rowName or "")
    if r == "" or r == "none" then return "skip" end
    if r == "waypoint" or r:find("ping") then return "waypoint" end
    if r == "portable_beacon" or r:find("beacon") then return "beacon" end
    if r == "dropship" or r:find("pod") then return "droppod" end
    if r == "deepveinoredeposit" or r:find("drill") then return "ore" end
    if r:find("bed") or r:find("campfire") or r:find("respawn") then return "camp" end
    -- Skip noisy/hidden world actors: Grid, Creature, Mount, OilGeyser, Metaresource_New, WorldBoss_*, Player, None
    return "skip"
end

-- Keep scanning HUD classes across map changes & sync real-map pings + icons every 1s
LoopAsync(1000, function()
    ExecuteInGameThread(function()
        local hud = FindFirstOf("HUD")
        if valid(hud) then
            tryHookHUD(hud)
        end

        local list = {}
        local okWps, wps = pcall(FindAllOf, "IcarusWaypointActor")
        if okWps and wps then
            for _, wp in ipairs(wps) do
                if valid(wp) then
                    local okL, loc = pcall(function() return wp:K2_GetActorLocation() end)
                    if okL and loc then
                        table.insert(list, { X = loc.X, Y = loc.Y })
                    end
                end
            end
        end
        waypoints = list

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
                        -- Respect hidden/undiscovered map icons if property is exposed
                        local visible = true
                        local okV, bv = pcall(function() return comp.bIsVisible end)
                        if okV and bv == false then visible = false end
                        local okS, bs = pcall(function() return comp.bShowOnMap end)
                        if okS and bs == false then visible = false end
                        local okH, bh = pcall(function() return comp.bHidden end)
                        if okH and bh == true then visible = false end
                        if not visible then
                            -- Skip undiscovered/hidden icon
                        else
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
                            if row ~= "" and not loggedRows[row] then
                                loggedRows[row] = true
                                print("[ServerMinimapClient] MapIcon RowName: " .. row .. " -> " .. kind)
                            end
                            -- Skip duplicates within 250cm of an existing IcarusWaypointActor
                            local dup = false
                            if kind == "waypoint" then
                                for _, wp in ipairs(list) do
                                    local dx, dy = loc.X - wp.X, loc.Y - wp.Y
                                    if (dx * dx + dy * dy) < (250 * 250) then dup = true; break end
                                end
                            end
                            local oreIcon = nil
                            if kind == "ore" and okOwner and valid(owner) then
                                local okT, tn = pcall(function() return owner.Type.RowName:ToString() end)
                                if okT and type(tn) == "string" and tn ~= "" and tn ~= "None" then
                                    local key = string.lower(tn)
                                    oreIcon = ORE_ALIAS[key]
                                    if not loggedRows["ore:" .. tn] then
                                        loggedRows["ore:" .. tn] = true
                                        print("[ServerMinimapClient] DeepMine ore: " .. tn .. " -> " .. tostring(oreIcon or "fallback"))
                                    end
                                end
                            end
                            if not dup then
                                table.insert(icons, { X = loc.X, Y = loc.Y, kind = kind, row = row, oreIcon = oreIcon })
                            end
                        end
                        end
                    end
                end
            end
        end
        mapIcons = icons
    end)
    return false
end)

print("[ServerMinimapClient] Loaded (MaximumMiniMaps-style HUD + built-in 8x8 tiles + 707 caves).")
