-- ==========================================================================
--  SELECT OPTIONS
--
--  One flat main-menu entry (SELECT OPTIONS, no submenu) that opens a
--  settings panel drawn on top of the LIVE character select screen.
--
--  The panel has three levels: the Category (Characters / Stages), the select
--  style -- the one the game uses, the one whose settings are edited and the one
--  drawn behind the panel -- and a category inside it.
--  Characters -- Carousel: Player 1 / Player 2 / Cursor / Slide / Spacing /
--  Basic; Sliding and Native (the engine's own grid): Players / Basic.
--  Stages -- Carousel, Sliding and Native, all three owned by
--  Carousel_Stage_Select.lua (the stage cursor is shared, so the stage side has
--  a single grid instead of one per player): Carousel is the wrapping grid
--  (Basic), Sliding is the dense list with a walking window (Grid / Basic) and
--  Native is the engine's own stage screen ([Native stage] numbers).
--  The rows below edit that category's values in system.def while the select
--  screen keeps drawing behind it, so the change is visible as it is made:
--  those rows write the def file, and the values the style already parsed are
--  patched in place, which is what makes them show up without a reload.  The
--  stage rows also ask Carousel_Stage_Select.lua to re-read the file, so its
--  grid picks the new numbers up the next time the stage select opens.
--
--  It also owns the two select-screen modules that used to fight over the same
--  engine functions and the same global names (both redefine start.f_updateDrawList
--  / start.f_cellMovement at load, and the carousel one writes a global "carousel"
--  table that the stage module also uses), so whichever module the engine
--  happened to load last won.  They now stay inert while autoloading and this
--  file loads each of them into an environment of its own and keeps its functions
--  in a record.  That is what makes the "Select screen style:" row able to switch
--  the layout live, with the background of the panel changing with it.
--
--  Config: system.def, next to this file.  It is shared with the two style
--  modules and with Carousel_Stage_Select.lua, so every save re-reads the file
--  and rewrites only the pending lines: a change made by the other menu is
--  never overwritten with a stale copy.
-- ==========================================================================

-- ==========================================================================
-- SAVE TARGET
--   true  : runtime edits are persisted into the module's own config file
--           (system.def next to this module). Use this while you are still
--           hand-tuning the default values in this .lua file.
--   false : runtime edits are persisted only into the JSON file
--           (save/selectoptions_config.json); system.def and this .lua file
--           are never touched by the running module.
-- ==========================================================================
-- State table to keep the top-level local count under Lua 5.1's 200-limit.
-- All module-level data lives here; functions stay as locals for upvalue speed.
local S = {}
local stageMotifOriginal = nil
-- Fixed reference localcoord for module-authored select UI/slots so positions
-- stay consistent regardless of screenpack/motif localcoord (e.g. 320x240).
-- Applied to cell/portrait/bg items (not cursor anim draws) like TournamentMode.
S.selectRefLC = {1280, 720}
-- The style modules are separate chunks (own environment, fallback to _G) and
-- cannot see the host local S: publish the reference localcoord for them.
rawset(_G, "selectConfigRefLC", S.selectRefLC)
-- Factor that converts a position in the pack's localcoord into the 1280x720
-- reference space the module draws in: 320 -> 1280 = x4.
rawset(_G, "selectConfigResNorm", function()
    local info = type(motif) == "table" and motif.info or nil
    local lc = type(info) == "table" and info.localcoord or nil
    local w = type(lc) == "table" and (tonumber(lc[1]) or 0) or 0
    if w <= 0 then return 1 end
    return 1280 / w
end)
-- ==========================================================================
-- PORTRAIT DRIFT FIX (tall select sprites, e.g. Dan / Sagat)
--
-- Why it happens: with Cell Projection ON the Carousel/Sliding add a hinge
-- xshear ("bend") to every item.  The engine (Anim.Draw) shears a sprite
-- around its AXIS Y (spr.Offset[2] in Lua): a point v px below the sprite's
-- top edge moves sideways by  -xshear * scale * (v - axisY).  For a normal
-- 25x25 portrait that is a few pixels; for a sprite that is much taller than
-- wide, with the axis at 0, the same shear drifts it by hundreds of pixels.
-- Native has no bend, so it never drifts there.
--
-- The fix reads the real size/axis of the sprite the grid draws with
--   animGetSpriteInfo(anim, group, number)
--   -> { Group, Number, Size = {width, height}, Offset = {axisX, axisY} }
-- (Lua tables are 1-based: Size[1] = width, Size[2] = height,
--  Offset[1] = axis X, Offset[2] = axis Y), and moves the item back by the
-- drift of the sprite's centre, measured against a normal square portrait.
-- The anim is the character's own preloaded one (its SFF only holds the
-- sprites the motif preloads, which includes the select portrait).
-- ==========================================================================
S.portraitInfoCache = setmetatable({}, {__mode = "k"})
S.portraitDriftSign = 1     -- flip to -1 if Dan/Sagat move the wrong way
S.portraitDriftGain = 2     -- magnitude tuning: 1 = raw formula, 2 = twice
S.portraitTallRatio = 2     -- only sprites at least this many times taller than wide
rawset(_G, "selectConfigTallFix", function(anim, item)
    if anim == nil or type(item) ~= "table" or type(animGetSpriteInfo) ~= "function" then return end
    local bend = tonumber(item.bend) or 0
    if bend == 0 then return end
    local info = S.portraitInfoCache[anim]
    if info == nil then
        -- the sprite the select grid draws: the motif's portrait.spr, 9000,0 by default
        local group, number = 9000, 0
        local motifTable = rawget(_G, "motif")
        local selectInfo = type(motifTable) == "table" and motifTable.select_info or nil
        local portraitCfg = type(selectInfo) == "table" and selectInfo.portrait or nil
        local spr = type(portraitCfg) == "table" and portraitCfg.spr or nil
        if type(spr) == "table" then
            group = tonumber(spr[1]) or group
            number = tonumber(spr[2]) or number
        end
        S.portraitInfoMisses = S.portraitInfoMisses or setmetatable({}, {__mode = "k"})
        local misses = S.portraitInfoMisses[anim] or 0
        if misses >= 5 then return end  -- sprite never became available: stop asking
        local ok, got = pcall(animGetSpriteInfo, anim, group, number)
        if not (ok and type(got) == "table") then
            -- fall back to the anim's current sprite
            ok, got = pcall(animGetSpriteInfo, anim)
        end
        if not (ok and type(got) == "table" and type(got.Size) == "table"
                and type(got.Offset) == "table") then
            S.portraitInfoMisses[anim] = misses + 1
            return  -- not preloaded yet: nothing cached, retry a few times
        end
        info = {
            group  = tonumber(got.Group) or group,
            number = tonumber(got.Number) or number,
            width  = tonumber(got.Size[1]) or 0,
            height = tonumber(got.Size[2]) or 0,
            axisX  = tonumber(got.Offset[1]) or 0,
            axisY  = tonumber(got.Offset[2]) or 0,
        }
        S.portraitInfoCache[anim] = info
    end
    if info.width <= 0 or info.height < info.width * S.portraitTallRatio then return end
    local scaleY = 1
    if type(item.scale) == "table" then
        scaleY = tonumber(item.scale[2]) or tonumber(item.scale[1]) or 1
    else
        scaleY = tonumber(item.scale) or 1
    end
    -- drift of the sprite centre minus the drift of a normal square portrait
    local lever = (info.height / 2 - info.axisY) - info.width / 2
    local shiftX = (S.portraitDriftGain or 1) * S.portraitDriftSign * bend * scaleY * lever
    if type(selectBootLog) == "function" and not info.logged then
        info.logged = true
        selectBootLog(string.format(
            "DRIFT spr=%s,%s size=%sx%s axis=%s,%s scaleY=%.3f bend=%.3f lever=%.1f shiftX=%.1f",
            tostring(info.group), tostring(info.number), tostring(info.width), tostring(info.height),
            tostring(info.axisX), tostring(info.axisY), scaleY, bend, lever, shiftX))
    end
    item.x = (tonumber(item.x) or 0) + shiftX
end)
local function f_applySelectRefLC(anim)
	if anim == nil or type(animSetLocalcoord) ~= "function" then return end
	-- With Cell Projection ON keep the 1280x720 reference (tall-sprite / bend
	-- fix).  With Projection OFF use the screenpack's own localcoord so
	-- localScaleX/localScaleY stay equal to 1: forcing 1280x720 on a 640x480
	-- (or any non-16:9) pack made portraits need scaleY~=2 to look square.
	local w, h = 1280, 720
	local projOn = not (type(cfg) == "table" and cfg.cellProjection == false)
	if not projOn and type(motif) == "table" and type(motif.info) == "table"
	   and type(motif.info.localcoord) == "table" then
		w = tonumber(motif.info.localcoord[1]) or w
		h = tonumber(motif.info.localcoord[2]) or h
	else
		local lc = S.selectRefLC
		if type(lc) == "table" then
			w = tonumber(lc[1]) or 1280
			h = tonumber(lc[2]) or 720
		end
	end
	-- Do NOT cache this per anim handle.  The engine re-applies the motif's
	-- localcoord to the shared cell/portrait anims every time it rebuilds the
	-- select draw list (main.f_materializeCharCell calls
	-- animSetLocalcoord(a, motif.info.localcoord[1], motif.info.localcoord[2])),
	-- and anim.go interprets position and scale in the anim's OWN localcoord
	-- (Anim.SetPos: x = x/localScale + offsetX, SetScale: xscl = xscl/localScale).
	-- A tag cache therefore kept saying "already 1280x720" while the anim was
	-- back on the pack's localcoord: on a 384x224 pack every row then drew 3.2x
	-- further apart and 3.2x taller, so the fan opened at the top and the lower
	-- rows collapsed into each other, while a 1280x720 pack looked fine (the
	-- value is the same there, so the call is a no-op).
	pcall(animSetLocalcoord, anim, w, h)
end
-- The carousel and sliding modules are separate chunks (compiled from their
-- embedded MODULE blocks), so they cannot see this file's locals: a bare
-- f_applySelectRefLC(...) inside them looked up a global that did not exist and
-- raised "attempt to call a non-function object" the first time a cell was drawn.
-- The module environments fall back to _G, so publishing it there is enough.
rawset(_G, "f_applySelectRefLC", f_applySelectRefLC)
-- Diagnostics: no log file is written.  Both names stay as no-op functions so
-- the older call sites remain harmless.
local function f_logWrite(msg) end
local dbg = f_logWrite
local plog = f_logWrite

-- Native preview cache / localcoord normalisation state (part of the fixes).
S.nativeNormalizeLC = true
S.inPreview = false
S.lcDone = {}
S.readOnlyPanel = false
-- Diagnostics removed: no log file is created.  Keep both the local helper and
-- the global as no-ops so the remaining debug call sites stay harmless without
-- touching the disk.
local function f_bootLog(msg) end
rawset(_G, "selectBootLog", function(msg) end)
-- Universal factory values: baseline for every preset, used by Restore Defaults.
-- Kept in Lua so presets never inherit whatever was last written to system.def.
S.DEFAULT_CFG = {
    ["Select|category#1"] = "chars",
    ["Select|style#1"] = "sliding",
    ["Select|customize.section#1"] = "players",
    ["Select|stage.style#1"] = "classic",
    ["Select|stage.customize.section#1"] = "st_native",
    ["Select|debug#1"] = "0",
    ["Select|cellProjection#1"] = "1",
    -- Cell Projection is per style; the line above stays as the legacy fallback.
    ["Select|cellprojection.carousel#1"] = "1",
    ["Select|cellprojection.sliding#1"] = "1",
    ["Select|cellprojection.classic#1"] = "1",
    ["Select|customize#1"] = "classic",
    ["Select menu|itemname#1"] = "SELECT OPTIONS",
    ["Select menu|position#1"] = "MAIN",
    ["Select menu|category.label#1"] = "Category:",
    ["Select menu|style.label#1"] = "Select screen style:",
    ["Select menu|section.label#1"] = "Section:",
    ["Select labels|cat.p1#1"] = "Player 1",
    ["Select labels|cat.p2#1"] = "Player 2",
    ["Select labels|cat.players#1"] = "Players",
    ["Select labels|cat.cursor#1"] = "Cursor",
    ["Select labels|cat.slide#1"] = "Slide",
    ["Select labels|cat.spacing#1"] = "Spacing",
    ["Select labels|cat.general#1"] = "Basic",
    ["Select labels|cat.st_basic#1"] = "Basic",
    ["Select labels|cat.st_sliding#1"] = "Grid",
    ["Select labels|cat.st_sliding_basic#1"] = "Basic",
    ["Select labels|cat.st_native#1"] = "Basic",
    ["p1|main.pos#1|1"] = "425",
    ["p1|main.pos#1|2"] = "330",
    ["p1|main.left#1"] = "3",
    ["p1|main.right#1"] = "3",
    ["p1|main.projcol#1"] = "1",
    ["p1|main.center#1"] = "0",
    ["p1|down.rows#1"] = "4",
    ["p1|down.left#1|1"] = "3",
    ["p1|down.left#1|2"] = "3",
    ["p1|down.left#1|3"] = "3",
    ["p1|down.left#1|4"] = "3",
    ["p1|down.left#1|5"] = "3",
    ["p1|down.left#1|6"] = "3",
    ["p1|down.left#1|7"] = "3",
    ["p1|down.left#1|8"] = "3",
    ["p1|down.left#1|9"] = "3",
    ["p1|down.left#1|10"] = "3",
    ["p1|down.right#1|1"] = "3",
    ["p1|down.right#1|2"] = "3",
    ["p1|down.right#1|3"] = "3",
    ["p1|down.right#1|4"] = "3",
    ["p1|down.right#1|5"] = "3",
    ["p1|down.right#1|6"] = "3",
    ["p1|down.right#1|7"] = "3",
    ["p1|down.right#1|8"] = "3",
    ["p1|down.right#1|9"] = "3",
    ["p1|down.right#1|10"] = "3",
    ["p1|up.rows#1"] = "5",
    ["p1|up.left#1|1"] = "3",
    ["p1|up.left#1|2"] = "3",
    ["p1|up.left#1|3"] = "3",
    ["p1|up.left#1|4"] = "3",
    ["p1|up.left#1|5"] = "3",
    ["p1|up.left#1|6"] = "3",
    ["p1|up.left#1|7"] = "3",
    ["p1|up.left#1|8"] = "3",
    ["p1|up.left#1|9"] = "3",
    ["p1|up.left#1|10"] = "3",
    ["p1|up.right#1|1"] = "3",
    ["p1|up.right#1|2"] = "3",
    ["p1|up.right#1|3"] = "3",
    ["p1|up.right#1|4"] = "3",
    ["p1|up.right#1|5"] = "3",
    ["p1|up.right#1|6"] = "3",
    ["p1|up.right#1|7"] = "3",
    ["p1|up.right#1|8"] = "3",
    ["p1|up.right#1|9"] = "3",
    ["p1|up.right#1|10"] = "3",
    ["p1|name.scale#1|1"] = "1",
    ["p1|name.scale#1|2"] = "1",
    ["p1|cursor.pos.x#1"] = "2",
    ["p2|main.pos#1|1"] = "800",
    ["p2|main.pos#1|2"] = "330",
    ["p2|main.left#1"] = "3",
    ["p2|main.right#1"] = "3",
    ["p2|main.projcol#1"] = "1",
    ["p2|main.center#1"] = "0",
    ["p2|down.rows#1"] = "4",
    ["p2|down.left#1|1"] = "3",
    ["p2|down.left#1|2"] = "3",
    ["p2|down.left#1|3"] = "3",
    ["p2|down.left#1|4"] = "3",
    ["p2|down.left#1|5"] = "3",
    ["p2|down.left#1|6"] = "3",
    ["p2|down.left#1|7"] = "3",
    ["p2|down.left#1|8"] = "3",
    ["p2|down.left#1|9"] = "3",
    ["p2|down.left#1|10"] = "3",
    ["p2|down.right#1|1"] = "3",
    ["p2|down.right#1|2"] = "3",
    ["p2|down.right#1|3"] = "3",
    ["p2|down.right#1|4"] = "3",
    ["p2|down.right#1|5"] = "3",
    ["p2|down.right#1|6"] = "3",
    ["p2|down.right#1|7"] = "3",
    ["p2|down.right#1|8"] = "3",
    ["p2|down.right#1|9"] = "3",
    ["p2|down.right#1|10"] = "3",
    ["p2|up.rows#1"] = "5",
    ["p2|up.left#1|1"] = "3",
    ["p2|up.left#1|2"] = "3",
    ["p2|up.left#1|3"] = "3",
    ["p2|up.left#1|4"] = "3",
    ["p2|up.left#1|5"] = "3",
    ["p2|up.left#1|6"] = "3",
    ["p2|up.left#1|7"] = "3",
    ["p2|up.left#1|8"] = "3",
    ["p2|up.left#1|9"] = "3",
    ["p2|up.left#1|10"] = "3",
    ["p2|up.right#1|1"] = "3",
    ["p2|up.right#1|2"] = "3",
    ["p2|up.right#1|3"] = "3",
    ["p2|up.right#1|4"] = "3",
    ["p2|up.right#1|5"] = "3",
    ["p2|up.right#1|6"] = "3",
    ["p2|up.right#1|7"] = "3",
    ["p2|up.right#1|8"] = "3",
    ["p2|up.right#1|9"] = "3",
    ["p2|up.right#1|10"] = "3",
    ["p2|cursor.pos.x#1"] = "-1",
    ["cursor|visible#1"] = "1",
    ["cursor|slide#1"] = "0",
    ["slide|time#1"] = "12",
    ["slide|allcells#1"] = "0",
    ["spacing|up#1|1"] = "0",
    ["spacing|up#1|2"] = "0",
    ["spacing|down#1|1"] = "0",
    ["spacing|down#1|2"] = "0",
    ["spacing|left#1|1"] = "0",
    ["spacing|left#1|2"] = "0",
    ["spacing|right#1|1"] = "0",
    ["spacing|right#1|2"] = "0",
    ["General|portrait.scale#1"] = "1",
    ["General|random.scale#1"] = "1",
    ["General|random.pos#1|1"] = "0",
    ["General|random.pos#1|2"] = "0",
    ["General|random.pos#1|3"] = "0",
    ["General|random.pos#1|4"] = "0",
    ["General|bg.scale#1"] = "1",
    ["General|portrait.pos#1|1"] = "0",
    ["General|portrait.pos#1|2"] = "0",
    ["General|bend#1"] = "1",
    ["General|cell.size#1|1"] = "24",
    ["General|cell.size#1|2"] = "24",
    ["General|spacing#1"] = "0",
    ["General|cursor.scale#1"] = "1",
    -- Carousel only: fill a line that holds fewer characters than its column
    -- count by repeating its own characters (0 = leave the extra slots empty)
    ["General|fillline#1"] = "0",
    ["General off|fillline#1"] = "0",
    ["p1 off|main.pos#1|1"] = "485",
    ["p1 off|main.pos#1|2"] = "370",
    ["p1 off|main.left#1"] = "3",
    ["p1 off|main.right#1"] = "3",
    ["p1 off|down.rows#1"] = "4",
    ["p1 off|down.left#1|1"] = "3",
    ["p1 off|down.left#1|2"] = "3",
    ["p1 off|down.left#1|3"] = "3",
    ["p1 off|down.left#1|4"] = "3",
    ["p1 off|down.left#1|5"] = "3",
    ["p1 off|down.left#1|6"] = "3",
    ["p1 off|down.left#1|7"] = "3",
    ["p1 off|down.left#1|8"] = "3",
    ["p1 off|down.left#1|9"] = "3",
    ["p1 off|down.left#1|10"] = "3",
    ["p1 off|down.right#1|1"] = "3",
    ["p1 off|down.right#1|2"] = "3",
    ["p1 off|down.right#1|3"] = "3",
    ["p1 off|down.right#1|4"] = "3",
    ["p1 off|down.right#1|5"] = "3",
    ["p1 off|down.right#1|6"] = "3",
    ["p1 off|down.right#1|7"] = "3",
    ["p1 off|down.right#1|8"] = "3",
    ["p1 off|down.right#1|9"] = "3",
    ["p1 off|down.right#1|10"] = "3",
    ["p1 off|up.rows#1"] = "5",
    ["p1 off|up.left#1|1"] = "3",
    ["p1 off|up.left#1|2"] = "3",
    ["p1 off|up.left#1|3"] = "3",
    ["p1 off|up.left#1|4"] = "3",
    ["p1 off|up.left#1|5"] = "3",
    ["p1 off|up.left#1|6"] = "3",
    ["p1 off|up.left#1|7"] = "3",
    ["p1 off|up.left#1|8"] = "3",
    ["p1 off|up.left#1|9"] = "3",
    ["p1 off|up.left#1|10"] = "3",
    ["p1 off|up.right#1|1"] = "3",
    ["p1 off|up.right#1|2"] = "3",
    ["p1 off|up.right#1|3"] = "3",
    ["p1 off|up.right#1|4"] = "3",
    ["p1 off|up.right#1|5"] = "3",
    ["p1 off|up.right#1|6"] = "3",
    ["p1 off|up.right#1|7"] = "3",
    ["p1 off|up.right#1|8"] = "3",
    ["p1 off|up.right#1|9"] = "3",
    ["p1 off|up.right#1|10"] = "3",
    ["p1 off|cursor.pos.x#1"] = "0",
    ["p2 off|main.pos#1|1"] = "785",
    ["p2 off|main.pos#1|2"] = "370",
    ["p2 off|main.left#1"] = "3",
    ["p2 off|main.right#1"] = "3",
    ["p2 off|down.rows#1"] = "5",
    ["p2 off|down.left#1|1"] = "3",
    ["p2 off|down.left#1|2"] = "3",
    ["p2 off|down.left#1|3"] = "3",
    ["p2 off|down.left#1|4"] = "3",
    ["p2 off|down.left#1|5"] = "3",
    ["p2 off|down.left#1|6"] = "3",
    ["p2 off|down.left#1|7"] = "3",
    ["p2 off|down.left#1|8"] = "3",
    ["p2 off|down.left#1|9"] = "3",
    ["p2 off|down.left#1|10"] = "3",
    ["p2 off|down.right#1|1"] = "3",
    ["p2 off|down.right#1|2"] = "3",
    ["p2 off|down.right#1|3"] = "3",
    ["p2 off|down.right#1|4"] = "3",
    ["p2 off|down.right#1|5"] = "3",
    ["p2 off|down.right#1|6"] = "3",
    ["p2 off|down.right#1|7"] = "3",
    ["p2 off|down.right#1|8"] = "3",
    ["p2 off|down.right#1|9"] = "3",
    ["p2 off|down.right#1|10"] = "3",
    ["p2 off|up.rows#1"] = "5",
    ["p2 off|up.left#1|1"] = "3",
    ["p2 off|up.left#1|2"] = "3",
    ["p2 off|up.left#1|3"] = "3",
    ["p2 off|up.left#1|4"] = "3",
    ["p2 off|up.left#1|5"] = "3",
    ["p2 off|up.left#1|6"] = "3",
    ["p2 off|up.left#1|7"] = "3",
    ["p2 off|up.left#1|8"] = "3",
    ["p2 off|up.left#1|9"] = "3",
    ["p2 off|up.left#1|10"] = "3",
    ["p2 off|up.right#1|1"] = "3",
    ["p2 off|up.right#1|2"] = "3",
    ["p2 off|up.right#1|3"] = "3",
    ["p2 off|up.right#1|4"] = "3",
    ["p2 off|up.right#1|5"] = "3",
    ["p2 off|up.right#1|6"] = "3",
    ["p2 off|up.right#1|7"] = "3",
    ["p2 off|up.right#1|8"] = "3",
    ["p2 off|up.right#1|9"] = "3",
    ["p2 off|up.right#1|10"] = "3",
    ["p2 off|main.projcol#1"] = "0",
    ["p2 off|cursor.pos.x#1"] = "0",
    ["cursor off|visible#1"] = "1",
    ["cursor off|slide#1"] = "0",
    ["slide off|time#1"] = "12",
    ["slide off|allcells#1"] = "1",
    ["spacing off|up#1|1"] = "0",
    ["spacing off|up#1|2"] = "0",
    ["spacing off|down#1|1"] = "0",
    ["spacing off|down#1|2"] = "0",
    ["spacing off|right#1|1"] = "0",
    ["spacing off|right#1|2"] = "0",
    ["spacing off|left#1|1"] = "0",
    ["spacing off|left#1|2"] = "0",
    ["Cell Projection|cell.*-0.xangle#1"] = "10",
    ["Cell Projection|cell.*-0.projection#1"] = "perspective",
    ["Cell Projection|cell.*-0.focallength#1"] = "50",
    ["Cell Projection|cell.*-0.spacing#1|1"] = "7.5",
    ["Cell Projection|cell.*-0.spacing#1|2"] = "0",
    ["Cell Projection|cell.*-0.scale#1|1"] = "0.3",
    ["Cell Projection|cell.*-0.scale#1|2"] = "0.3",
    ["Cell Projection|cell.*-0.offset#1|1"] = "-11",
    ["Cell Projection|cell.*-0.offset#1|2"] = "-46",
    ["Cell Projection|cell.*-1.xangle#1"] = "10",
    ["Cell Projection|cell.*-1.projection#1"] = "perspective",
    ["Cell Projection|cell.*-1.focallength#1"] = "50",
    ["Cell Projection|cell.*-1.spacing#1|1"] = "8.75",
    ["Cell Projection|cell.*-1.spacing#1|2"] = "-46",
    ["Cell Projection|cell.*-1.scale#1|1"] = "0.315",
    ["Cell Projection|cell.*-1.scale#1|2"] = "0.315",
    ["Cell Projection|cell.*-1.offset#1|1"] = "-16",
    ["Cell Projection|cell.*-1.offset#1|2"] = "0",
    ["Cell Projection|cell.*-2.xangle#1"] = "10",
    ["Cell Projection|cell.*-2.projection#1"] = "perspective",
    ["Cell Projection|cell.*-2.focallength#1"] = "50",
    ["Cell Projection|cell.*-2.spacing#1|1"] = "10",
    ["Cell Projection|cell.*-2.spacing#1|2"] = "-22",
    ["Cell Projection|cell.*-2.scale#1|1"] = "0.325",
    ["Cell Projection|cell.*-2.scale#1|2"] = "0.325",
    ["Cell Projection|cell.*-2.offset#1|1"] = "-21",
    ["Cell Projection|cell.*-2.offset#1|2"] = "0",
    ["Cell Projection|cell.*-3.xangle#1"] = "10",
    ["Cell Projection|cell.*-3.projection#1"] = "perspective",
    ["Cell Projection|cell.*-3.focallength#1"] = "50",
    ["Cell Projection|cell.*-3.spacing#1|1"] = "11.5",
    ["Cell Projection|cell.*-3.spacing#1|2"] = "-13.5",
    ["Cell Projection|cell.*-3.scale#1|1"] = "0.34",
    ["Cell Projection|cell.*-3.scale#1|2"] = "0.34",
    ["Cell Projection|cell.*-3.offset#1|1"] = "-27",
    ["Cell Projection|cell.*-3.offset#1|2"] = "0",
    ["Cell Projection|cell.*-4.xangle#1"] = "10",
    ["Cell Projection|cell.*-4.projection#1"] = "perspective",
    ["Cell Projection|cell.*-4.focallength#1"] = "50",
    ["Cell Projection|cell.*-4.spacing#1|1"] = "13",
    ["Cell Projection|cell.*-4.spacing#1|2"] = "-8.5",
    ["Cell Projection|cell.*-4.scale#1|1"] = "0.355",
    ["Cell Projection|cell.*-4.scale#1|2"] = "0.355",
    ["Cell Projection|cell.*-4.offset#1|1"] = "-33",
    ["Cell Projection|cell.*-4.offset#1|2"] = "0",
    ["Cell Projection|cell.*-5.xangle#1"] = "10",
    ["Cell Projection|cell.*-5.projection#1"] = "perspective",
    ["Cell Projection|cell.*-5.focallength#1"] = "50",
    ["Cell Projection|cell.*-5.spacing#1|1"] = "14.5",
    ["Cell Projection|cell.*-5.spacing#1|2"] = "-5",
    ["Cell Projection|cell.*-5.scale#1|1"] = "0.37",
    ["Cell Projection|cell.*-5.scale#1|2"] = "0.37",
    ["Cell Projection|cell.*-5.offset#1|1"] = "-39",
    ["Cell Projection|cell.*-5.offset#1|2"] = "0",
    ["Cell Projection|cell.*-6.xangle#1"] = "10",
    ["Cell Projection|cell.*-6.projection#1"] = "perspective",
    ["Cell Projection|cell.*-6.focallength#1"] = "50",
    ["Cell Projection|cell.*-6.spacing#1|1"] = "16.25",
    ["Cell Projection|cell.*-6.spacing#1|2"] = "-2.2",
    ["Cell Projection|cell.*-6.scale#1|1"] = "0.39",
    ["Cell Projection|cell.*-6.scale#1|2"] = "0.39",
    ["Cell Projection|cell.*-6.offset#1|1"] = "-46",
    ["Cell Projection|cell.*-6.offset#1|2"] = "0",
    ["Cell Projection|cell.*-7.xangle#1"] = "10",
    ["Cell Projection|cell.*-7.projection#1"] = "perspective",
    ["Cell Projection|cell.*-7.focallength#1"] = "50",
    ["Cell Projection|cell.*-7.spacing#1|1"] = "18.375",
    ["Cell Projection|cell.*-7.spacing#1|2"] = "0.3",
    ["Cell Projection|cell.*-7.scale#1|1"] = "0.405",
    ["Cell Projection|cell.*-7.scale#1|2"] = "0.405",
    ["Cell Projection|cell.*-7.offset#1|1"] = "-54",
    ["Cell Projection|cell.*-7.offset#1|2"] = "0",
    ["Cell Projection|cell.*-8.xangle#1"] = "10",
    ["Cell Projection|cell.*-8.projection#1"] = "perspective",
    ["Cell Projection|cell.*-8.focallength#1"] = "50",
    ["Cell Projection|cell.*-8.spacing#1|1"] = "20.7",
    ["Cell Projection|cell.*-8.spacing#1|2"] = "2.7",
    ["Cell Projection|cell.*-8.scale#1|1"] = "0.422",
    ["Cell Projection|cell.*-8.scale#1|2"] = "0.422",
    ["Cell Projection|cell.*-8.offset#1|1"] = "-63",
    ["Cell Projection|cell.*-8.offset#1|2"] = "0",
    ["Cell Projection|cell.*-9.xangle#1"] = "10",
    ["Cell Projection|cell.*-9.projection#1"] = "perspective",
    ["Cell Projection|cell.*-9.focallength#1"] = "50",
    ["Cell Projection|cell.*-9.spacing#1|1"] = "23",
    ["Cell Projection|cell.*-9.spacing#1|2"] = "5",
    ["Cell Projection|cell.*-9.scale#1|1"] = "0.46",
    ["Cell Projection|cell.*-9.scale#1|2"] = "0.46",
    ["Cell Projection|cell.*-9.offset#1|1"] = "-73",
    ["Cell Projection|cell.*-9.offset#1|2"] = "0",
    ["Cell Projection|left#1|1"] = "-32",
    ["Cell Projection|left#1|2"] = "0",
    ["Cell Projection|right#1|1"] = "32",
    ["Cell Projection|right#1|2"] = "0",
    ["General off|portrait.scale#1"] = "0.25",
    ["General off|portrait.scale#2"] = "0.25",
    ["General off|random.scale#1"] = "1",
    ["General off|random.scale#2"] = "1",
    ["General off|random.pos#1|1"] = "0",
    ["General off|random.pos#1|2"] = "0",
    ["General off|random.pos#1|3"] = "0",
    ["General off|random.pos#1|4"] = "0",
    ["General off|bg.scale#1"] = "0.25",
    ["General off|portrait.pos#1|1"] = "0",
    ["General off|portrait.pos#1|2"] = "0",
    ["General off|bend#1"] = "1",
    ["General off|cell.size#1|1"] = "24",
    ["General off|cell.size#1|2"] = "24",
    ["General off|spacing#1"] = "4",
    ["General off|cursor.scale#1|1"] = "0.25",
    ["General off|cursor.scale#1|2"] = "0.25",
    ["stage|main.left#1"] = "3",
    ["stage|main.right#1"] = "3",
    ["stage|down.rows#1"] = "3",
    ["stage|down.left#1"] = "3",
    ["stage|down.right#1"] = "3",
    ["stage|up.rows#1"] = "3",
    ["stage|up.left#1"] = "3",
    ["stage|up.right#1"] = "3",
    ["stage|spacing.up#1|1"] = "0",
    ["stage|spacing.up#1|2"] = "-250",
    ["stage|spacing.down#1|1"] = "0",
    ["stage|spacing.down#1|2"] = "250",
    ["stage|spacing.left#1|1"] = "-500",
    ["stage|spacing.left#1|2"] = "0",
    ["stage|spacing.right#1|1"] = "500",
    ["stage|spacing.right#1|2"] = "0",
    ["stage|slide.time#1"] = "12",
    ["Sliding p1|main.pos#1|1"] = "325",
    ["Sliding p1|main.pos#1|2"] = "235",
    ["Sliding p1|main.left#1"] = "3",
    ["Sliding p1|main.projcol#1"] = "3",
    ["Sliding p1|main.right#1"] = "3",
    ["Sliding p1|main.center#1"] = "1",
    ["Sliding p1|down.rows#1"] = "9",
    ["Sliding p1|cursor.pos.x#1"] = "2",
    ["Sliding p2|main.pos#1|1"] = "684",
    ["Sliding p2|main.pos#1|2"] = "235",
    ["Sliding p2|main.left#1"] = "3",
    ["Sliding p2|main.projcol#1"] = "3",
    ["Sliding p2|main.right#1"] = "3",
    ["Sliding p2|main.center#1"] = "1",
    ["Sliding p2|down.rows#1"] = "9",
    ["Sliding p2|cursor.pos.x#1"] = "-1",
    ["Sliding general|portrait.scale#1"] = "1",
    ["Sliding general|random.scale#1"] = "1",
    ["Sliding general|random.pos#1|1"] = "0",
    ["Sliding general|random.pos#1|2"] = "0",
    ["Sliding general|random.pos#1|3"] = "0",
    ["Sliding general|random.pos#1|4"] = "0",
    ["Sliding general|bg.scale#1"] = "1",
    ["Sliding general|portrait.pos#1|1"] = "0",
    ["Sliding general|portrait.pos#1|2"] = "0",
    ["Sliding general|direction#1"] = "Down",
    ["Sliding general|chars.order#1"] = "Left > Right",
    ["Sliding general|projection.bend#1"] = "1",
    ["Sliding general|showemptyboxes#1"] = "1",
    ["Sliding general|moveoveremptyboxes#1"] = "1",
    ["Sliding general off|showemptyboxes#1"] = "1",
    ["Sliding general off|moveoveremptyboxes#1"] = "1",
    ["Sliding general|cell.size#1|1"] = "24",
    ["Sliding general|cell.size#1|2"] = "24",
    ["Sliding general|spacing#1"] = "0",
    ["Sliding general|cursor.scale#1|1"] = "1",
    ["Sliding general|cursor.scale#1|2"] = "1",
    ["Sliding p1 off|main.right#1"] = "6",
    ["Sliding p1 off|down.rows#1"] = "12",
    ["Sliding p1 off|main.pos#1|1"] = "385",
    ["Sliding p1 off|main.pos#1|2"] = "185",
    ["Sliding p1 off|main.projcol#1"] = "0",
    ["Sliding p2 off|main.right#1"] = "6",
    ["Sliding p2 off|down.rows#1"] = "12",
    ["Sliding p2 off|main.pos#1|1"] = "690",
    ["Sliding p2 off|main.pos#1|2"] = "185",
    ["Sliding p2 off|main.projcol#1"] = "0",
    ["Sliding general off|chars.order#1"] = "Left > Right",
    ["Sliding general off|direction#1"] = "Down",
    ["Sliding general off|cell.size#1|1"] = "24",
    ["Sliding general off|cell.size#1|2"] = "24",
    ["Sliding general off|spacing#1"] = "2",
    ["Sliding general off|bg.scale#1"] = "0.25",
    ["Sliding general off|portrait.pos#1|1"] = "0",
    ["Sliding general off|portrait.pos#1|2"] = "0",
    ["Sliding general off|cursor.scale#1"] = "0.25",
    ["Sliding general off|portrait.scale#1"] = "0.25",
    ["Sliding general off|portrait.scale#2"] = "0.25",
    ["Sliding general off|random.scale#1"] = "1",
    ["Sliding general off|random.scale#2"] = "1",
    ["Sliding general off|random.pos#1|1"] = "0",
    ["Sliding general off|random.pos#1|2"] = "0",
    ["Sliding general off|random.pos#1|3"] = "0",
    ["Sliding general off|random.pos#1|4"] = "0",
    ["Native players|main.right#1"] = "7",
    ["Native players|down.rows#1"] = "9",
    ["Native players|main.left#1"] = "7",
    ["Native players|main.center#1"] = "1",
    ["Native players|main.pos#1|1"] = "505",
    ["Native players|main.pos#1|2"] = "240",
    ["Native players|main.projcol#1"] = "7",
    ["Native players off|main.pos#1|1"] = "578",
    ["Native players off|main.pos#1|2"] = "210",
    ["Native players off|down.rows#1"] = "9",
    ["Native players off|main.right#1"] = "8",
    ["Native players off|main.center#1"] = "0",
    ["Native players off|main.left#1"] = "8",
    ["Native general|spacing#1"] = "0",
    ["Native general|showemptyboxes#1"] = "1",
    ["Native general|moveoveremptyboxes#1"] = "1",
    ["Native general off|showemptyboxes#1"] = "1",
    ["Native general off|moveoveremptyboxes#1"] = "1",
    ["Native general|portrait.scale#1|1"] = "1",
    ["Native general|portrait.scale#1|2"] = "1",
    ["Native general|random.scale#1|1"] = "1",
    ["Native general|random.scale#1|2"] = "1",
    ["Native general|random.pos#1|1"] = "0",
    ["Native general|random.pos#1|2"] = "0",
    ["Native general|random.pos#1|3"] = "0",
    ["Native general|random.pos#1|4"] = "0",
    ["Native general|bg.scale#1"] = "1",
    ["Native general|portrait.pos#1|1"] = "0",
    ["Native general|portrait.pos#1|2"] = "0",
    ["Native general|allow.empty.spaces#1"] = "1",
    ["Native general|cell.size#1|1"] = "24",
    ["Native general|cell.size#1|2"] = "24",
    ["Native general|cursor.scale#1|1"] = "1",
    ["Native general|cursor.scale#1|2"] = "1",
    ["Native general off|spacing#1"] = "4",
    ["Native general off|portrait.scale#1"] = "0.25",
    ["Native general off|portrait.scale#2"] = "0.25",
    ["Native general off|random.scale#1"] = "0.25",
    ["Native general off|random.scale#2"] = "0.25",
    ["Native general off|random.pos#1|1"] = "0",
    ["Native general off|random.pos#1|2"] = "0",
    ["Native general off|random.pos#1|3"] = "0",
    ["Native general off|random.pos#1|4"] = "0",
    ["Native general off|bg.scale#1"] = "0.25",
    ["Native general off|portrait.pos#1|1"] = "0",
    ["Native general off|portrait.pos#1|2"] = "0",
    ["Native general off|cell.size#1|1"] = "24",
    ["Native general off|cell.size#1|2"] = "24",
    ["Native general off|cursor.scale#1"] = "0.25",
    ["Native stage|stage.native.pos#1|1"] = "640",
    ["Native stage|stage.native.pos#1|2"] = "712",
    ["Native stage|stage.native.portrait.scale#1|1"] = "0.25",
    ["Native stage|stage.native.portrait.scale#1|2"] = "0.25",
    ["Native stage|stage.native.portrait.slot.offset#1|1"] = "-27",
    ["Native stage|stage.native.portrait.slot.offset#1|2"] = "-197",
    ["Native stage|stage.native.portrait.slot.angle#1"] = "0",
    ["Native stage|stage.native.portrait.slot.scale#1|1"] = "0.11",
    ["Native stage|stage.native.portrait.slot.scale#1|2"] = "0.11",
    ["Native stage|stage.native.font.scale#1"] = "1",
    ["Native stage|stage.native.font.pos#1|1"] = "0",
    ["Native stage|stage.native.font.pos#1|2"] = "0",
    ["Stage Sliding|stage.sliding.pos#1|1"] = "285",
    ["Stage Sliding|stage.sliding.pos#1|2"] = "200",
    ["Stage Sliding|stage.sliding.right#1"] = "2",
    ["Stage Sliding|stage.sliding.down#1"] = "2",
    ["Stage Sliding|stage.sliding.spacing.x#1"] = "240",
    ["Stage Sliding|stage.sliding.spacing.y#1"] = "100",
    ["Stage Sliding|stage.sliding.portrait.scale#1"] = "1",
    ["Stage Sliding|stage.sliding.portrait.pos#1|1"] = "0",
    ["Stage Sliding|stage.sliding.portrait.pos#1|2"] = "0",
    ["Stage Sliding|stage.sliding.slot.offset#1|1"] = "-27",
    ["Stage Sliding|stage.sliding.slot.offset#1|2"] = "-197",
    ["Stage Sliding|stage.sliding.slot.angle#1"] = "0",
    ["Stage Sliding|stage.sliding.slot.scale#1|1"] = "0.11",
    ["Stage Sliding|stage.sliding.slot.scale#1|2"] = "0.11",
    ["Stage Sliding|stage.sliding.cursor.scale#1"] = "1",
    ["Stage Sliding|stage.sliding.cursor.pos#1|1"] = "-42",
    ["Stage Sliding|stage.sliding.cursor.pos#1|2"] = "-2",
    ["Stage Sliding|stage.sliding.cursor.time#1"] = "8",
    ["Stage Sliding|stage.sliding.random.pos#1|1"] = "0",
    ["Stage Sliding|stage.sliding.random.pos#1|2"] = "0",
    ["Stage Sliding|stage.sliding.bg.scale#1"] = "1",
    ["Stage Sliding|stage.sliding.time#1"] = "12",
    ["Stage Sliding|stage.sliding.direction#1"] = "Down",
    ["Stage Sliding|stage.sliding.order#1"] = "Up > Down",
    ["Stage portraits|stage.portrait.scale#1|1"] = "0.25",
    ["Stage portraits|stage.portrait.scale#1|2"] = "0.25",
    ["Carousel|STAGE_ROWS_UP#1"] = "4",
    ["Carousel|STAGE_ROWS_DOWN#1"] = "4",
    ["Carousel|STAGE_COLS_LEFT#1"] = "3",
    ["Carousel|STAGE_CELL_SPACING_Y#1"] = "100",
    ["Carousel|STAGE_EXTRA_OFFSET_Y#1"] = "0",
    ["Carousel|STAGE_RANDOM_SCALE#1"] = "0.25",
    ["Carousel|STAGE_TEXT_POS_X#1"] = "0",
    ["Carousel|STAGE_RANDOM_OFFSET_Y#1"] = "0",
    ["Carousel|STAGE_RANDOM_OFFSET_X#1"] = "0",
    ["Carousel|STAGE_CELL_SPACING_X#1"] = "240",
    ["Carousel|STAGE_COLS_RIGHT#1"] = "3",
    ["Carousel|STAGE_SLOT_OFFSET_X#1"] = "-27",
    ["Carousel|STAGE_SLOT_OFFSET_Y#1"] = "-197",
    ["Carousel|STAGE_SLOT_ANGLE#1"] = "0",
    ["Carousel|STAGE_SLOT_SCALE_X#1"] = "0.11",
    ["Carousel|STAGE_SLOT_SCALE_Y#1"] = "0.11",
    ["Stage select|stage.pos#1|1"] = "640",
    ["Stage select|stage.pos#1|2"] = "454",
}


S.saveToModule = false
S.cfgName = "system.def"
S.nativeDefPath = "data/ikemen1/system.def"
S.styleList = {"carousel", "sliding", "classic"}
S.panelConfig = {
    fontPath = "Open_Sans.def",
    textScale = 0.25,
    labelX = 170,
    valueX = 175,
    baseY = 35,
    rowSpacing = 14,          -- row pitch in px; also the highlight's step per row
    visibleItems = 13,        -- rows on screen before scrolling; the panel's own window, not the motif's
    labelAlign = -1,
    valueAlign = 1,
    labelColor = {255, 255, 255},
    valueColor = {200, 220, 255},
    readonlyColor = {120, 120, 120},
    menuX = 0,
    layer = 2,
    highlight = {
        enabled = true,
        x = 30,
        yOffset = -7,
        width = 220,
        height = 8,
        color = {255, 255, 255},
        alpha = 50,
    },
}

-- The directory this file was loaded from.  Used to anchor config I/O to the
-- module's own system.def so saves survive working-directory changes (the menu
-- toggle can run with a different CWD than the boot that first read the def).
-- The style modules find this file by themselves and stay inert while the engine
-- autoloads them, so deleting it leaves a working (if unconfigured) select
-- screen; nothing here has to tell them that the host is running.
local modDir = nil
do
    local okI, info = pcall(function() return debug.getinfo(1, "S") end)
    local src = (okI and type(info) == "table" and info.source) or ""
    src = tostring(src):gsub("[\\/]", "/")
    if src:sub(1, 1) == "@" then src = src:sub(2) end
    if src ~= "" then
        local dir = src:match("^(.*/)[^/]*$")
        if dir then modDir = dir end
    end
end

local STAGE_STYLE_LIST = {"classic", "carousel", "sliding"}

local function f_stageApi()
    local api = rawget(_G, "stageCarouselConfig")
    if type(api) == "table" then return api end
    return nil
end

local function f_stageReload()
    local api = f_stageApi()
    if api == nil or type(api.reload) ~= "function" then return false end
    local ok, err = pcall(api.reload)
    if not ok then dbg("stage reload failed: " .. tostring(err)) end
    return ok
end

-- Fonte usada pelo panel: Open Sans (garante suporte a cor e align).
-- Carregada com fallback silencioso caso fontNew nÃ£o exista ou o arquivo
-- nÃ£o seja encontrado.
local panelFont = nil
if type(fontNew) == "function" then
    local okF, f = pcall(fontNew, S.panelConfig.fontPath, -1)
    if okF and f ~= nil then panelFont = f end
end

-- ------------------------------------------------------------------- config --
local cfgPath = nil
local cfgLines = {}
local cfgLine = {}   -- "select.style" -> line index
local cfgDirty = {}  -- fullKey -> value waiting for the next save
local cfg = {
    category = "chars",    -- chars | stages (what the selector rows edit)
    style = "carousel",      -- the one shown by the panel and used by the game
    customSection = nil,   -- category inside that style (nil = first one)
    stageStyle = "carousel",       -- style the stage select uses
    stageCustomSection = nil,      -- category inside that stage style
    debug = false,
    files = {carousel = nil, sliding = nil, stageSliding = nil},
    menu = {
        itemname = "SELECT OPTIONS",
        position = "MAIN",
        categoryLabel = "Category:",
        styleLabel = "Select screen style:",
        sectionLabel = "Section:",
    },
    labels = {cat = {}, row = {}},
    cellProjection = true,
    -- Per-character portrait X correction (pixels), applied only while the fan
    -- bend is active.  Keys are lowercase character names, e.g. dan, sagat.
    charXFix = {},
    -- per-screenpack settings.  Keys are the normalised path of the loaded
    -- system.def; each entry holds the pack name and its saved row values.
    packs = {},
    packPath = nil,       -- pack currently shown/edited in the panel
    preset = 1,           -- preset shown/edited for that pack (1..5)
    -- row values edited while S.saveToModule is off (JSON backend): keyed by
    -- the def target they replace, so system.def stays the baseline
    overrides = {},
    -- Cell Projection is per select-screen style.  cfg.cellProjection below is
    -- only the effective value for the style currently shown/loaded; these are
    -- the three values the panel actually edits and persists.
    cellProj = {carousel = true, sliding = true, classic = true},
}

-- Resolve the projection switch for one style.  Old installs only carry the
-- single Select|cellProjection line, so it stays as the fallback for all three.
local function f_cellProjFor(style)
    if type(cfg.cellProj) ~= "table" then return cfg.cellProjection ~= false end
    local v = cfg.cellProj[tostring(style or "")]
    if v == nil then v = cfg.cellProjection end
    return v ~= false
end

-- Keep the single value the engine and the style modules read in sync with the
-- style the panel is showing.  Called after any style/preset/pack/toggle change.
local function f_syncCellProj()
    cfg.cellProjection = f_cellProjFor(cfg.style)
end

-- Category only changes what the panel edits and previews; the game itself is
-- unaffected.  It is read by the preview below, so it is defined up here.
local function f_isStages()
    return cfg.category == "stages"
end

local function f_cfgDefaults()
    cfg.category = "chars"
    cfg.style = "carousel"
    cfg.customSection = nil
    cfg.stageStyle = "carousel"
    cfg.stageCustomSection = nil
    cfg.debug = false
    cfg.files.carousel = nil
    cfg.files.sliding = nil
    cfg.files.stageSliding = nil
    cfg.menu.itemname = "SELECT OPTIONS"
    cfg.menu.position = "MAIN"
    cfg.menu.categoryLabel = "Category:"
    cfg.menu.styleLabel = "Select screen style:"
    cfg.menu.sectionLabel = "Section:"
    cfg.labels.cat = {}
    cfg.labels.row = {}
    cfg.cellProjection = true
    cfg.cellProj = {carousel = true, sliding = true, classic = true}
    f_syncCellProj()
    cfg.overrides = {}
end

-- Mark every config key dirty so f_saveCfg() rewrites them with the current
-- (factory) values.  Used by Restore Defaults.
local function f_markAllDirty()
    cfgDirty = cfgDirty or {}
    cfgDirty["select.category"] = tostring(cfg.category or "")
    cfgDirty["select.style"] = tostring(cfg.style or "")
    -- the section keys keep the "customize." prefix they were written with:
    -- existing configs and def files already hold them
    cfgDirty["select.customize.section"] = tostring(cfg.customSection or "")
    cfgDirty["select.stage.style"] = tostring(cfg.stageStyle or "")
    cfgDirty["select.stage.customize.section"] = tostring(cfg.stageCustomSection or "")
    cfgDirty["select.debug"] = (cfg.debug and "1" or "0")
    cfgDirty["select.cellprojection"] = (cfg.cellProjection and "1" or "0")
    -- Per-style values: each toggle only changes the style it was made on.
    for _, st in ipairs({"carousel", "sliding", "classic"}) do
        cfgDirty["select.cellprojection." .. st] =
            (f_cellProjFor(st) and "1" or "0")
    end
    cfgDirty["select.file.carousel"] = tostring(cfg.files.carousel or "")
    cfgDirty["select.file.sliding"] = tostring(cfg.files.sliding or "")
    cfgDirty["select.file.stage.sliding"] = tostring(cfg.files.stageSliding or "")
    cfgDirty["select menu.itemname"] = tostring(cfg.menu.itemname or "")
    cfgDirty["select menu.position"] = tostring(cfg.menu.position or "")
    cfgDirty["select menu.category.label"] = tostring(cfg.menu.categoryLabel or "")
    cfgDirty["select menu.style.label"] = tostring(cfg.menu.styleLabel or "")
    cfgDirty["select menu.section.label"] = tostring(cfg.menu.sectionLabel or "")
end

-- The JSON backend persists into the game's save folder, like the engine's
-- own data, never inside the mod (which is installed read-only in some setups).
local CFG_JSON_PATH = "save/selectoptions_config.json"

local function f_cfgJsonLegacyPath()
    if type(modDir) == "string" and modDir ~= "" then return modDir .. "selectoptions_config.json" end
    return "external/mods/SelectOptions/selectoptions_config.json"
end

local function f_cfgJsonPath()
    return CFG_JSON_PATH
end

local cfgJsonSavePending = false

local function f_saveCfgJsonNow()
    -- In def-write mode the JSON must not even be created.
    if S.saveToModule then return false end
    local path = f_cfgJsonPath()
    local ok = pcall(jsonEncode, cfg, path)
    if ok == true then cfgJsonSavePending = false end
    return ok == true
end

local function f_flushCfgJson(force)
    if cfgJsonSavePending and force then
        return f_saveCfgJsonNow()
    end
    return true
end

local function f_saveCfgJson()
    if S.saveToModule then return true end
    cfgJsonSavePending = true
    return true
end

local function f_loadCfgJson()
    local ok, data = pcall(jsonDecode, f_cfgJsonPath())
    if not (ok and type(data) == "table") then
        -- older builds wrote it beside the module; read that once so the
        -- existing values are not lost on the first run after the move
        local legacy = f_cfgJsonLegacyPath()
        if legacy ~= f_cfgJsonPath() then
            ok, data = pcall(jsonDecode, legacy)
        end
    end
    if not (ok and type(data) == "table") then return false end
    for k, v in pairs(data) do
        if type(v) == "table" then
            if cfg[k] == nil or type(cfg[k]) ~= "table" then cfg[k] = {} end
            for kk, vv in pairs(v) do cfg[k][kk] = vv end
        else
            cfg[k] = v
        end
    end
    return true
end

-- --------------------------------------------------------------- screenpacks --
-- A pack is identified by the path of its system.def (not by its display name,
-- since two packs can share a name).  The panel shows the name from [Info].
local function f_activePackPath()
    local files = type(motif) == "table" and motif.files or nil
    local p = type(files) == "table" and (files.system or files.systemdef) or nil
    if type(p) == "string" and p ~= "" then
        p = p:gsub("\\", "/"):lower()
        if p:sub(1, 2) == "./" then p = p:sub(3) end
        return p
    end
    local ok, text = pcall(function()
        local f = io.open("save/config.ini", "r")
        if f == nil then return nil end
        local raw = f:read("*a")
        f:close()
        return raw
    end)
    if ok and type(text) == "string" then
        local v = text:match("\n%s*Motif%s*=%s*([^\r\n;]+)")
        if v ~= nil then
            v = (v:match("^%s*(.-)%s*$") or v):gsub("\\", "/"):lower()
            if v ~= "" then return v end
        end
    end
    return nil
end

-- The screenpack's ORIGINAL [Select Info] pos, read from its system.def.
-- At boot the live motif.select_info.pos may already have been set to the
-- native rect, so comparing it with itself would disable vertical comp.
local function f_packSelectPosY()
    local path = f_activePackPath()
    if path == nil then return nil end
    local raw = nil
    if type(main) == "table" and type(main.f_fileRead) == "function" then
        local ok, data = pcall(function() return main.f_fileRead(path, "r", true) end)
        if ok then raw = data end
    end
    if type(raw) ~= "string" then return nil end
    local inSection = false
    for line in (raw .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local s = line:match("^%s*%[%s*([^%]]+)%s*%]")
        if s ~= nil then
            inSection = (s:lower():match("^%s*select%s+info%s*$") ~= nil)
        elseif inSection then
            local v = line:match("^%s*pos%s*=%s*([^\r\n;]+)")
            if v ~= nil then
                local y = v:match(",%s*([%-%d%.]+)")
                if y ~= nil then return tonumber(y) end
            end
        end
    end
    return nil
end

local function f_packName(path)
    local info = type(motif) == "table" and motif.info or nil
    if type(info) == "table" and type(info.name) == "string" and info.name ~= "" then
        return info.name
    end
    if path ~= nil and type(main) == "table" and type(main.f_fileRead) == "function" then
        local ok, text = pcall(function() return main.f_fileRead(path, "r", true) end)
        if ok and type(text) == "string" then
            local n = text:match("%[Info%].-\n%s*name%s*=%s*\"?([^\r\n;\"]+)")
            if n ~= nil then return (n:match("^%s*(.-)%s*$") or n) end
        end
    end
    return path or "UNKNOWN"
end

local function f_loadPacksJson()
    local ok, data = pcall(jsonDecode, CFG_JSON_PATH)
    if ok and type(data) == "table" then
        if type(data.packs) == "table" then cfg.packs = data.packs end
        if type(data.packPath) == "string" then cfg.packPath = data.packPath end
        if tonumber(data.preset) ~= nil then cfg.preset = math.floor(tonumber(data.preset)) end
    end
end

local function f_savePacksJson()
    if S.saveToModule then return end
    pcall(f_saveCfgJsonNow)
end

-- Seed new presets from the CURRENT system.def, not from the embedded
-- DEFAULT_CFG: values edited while saveToModule was ON live in the def and
-- would otherwise be lost when switching to the JSON mode.
local function f_defSnapshot()
    local out = {}
    local raw = nil
    if type(cfgPath) == "string" and cfgPath ~= "" then
        if type(main) == "table" and type(main.f_fileRead) == "function" then
            local ok, data = pcall(function()
                return main.f_fileRead(cfgPath, "r", true)
            end)
            if ok then raw = data end
        end
        if type(raw) ~= "string" then
            local fh = io.open(cfgPath, "r")
            if fh ~= nil then raw = fh:read("*a"); fh:close() end
        end
    end
    if type(raw) ~= "string" then return out end
    local sec = ""
    for line in (raw .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local s = line:match("^%s*%[%s*([^%]]+)%s*%]")
        if s ~= nil then
            sec = (s:match("^%s*(.-)%s*$") or s)
        elseif sec ~= "" and line:match("^%s*;") == nil then
            local k, v = line:match("^%s*([^=]+)%s*=%s*(.-)%s*$")
            if k ~= nil then
                k = (k:match("^%s*(.-)%s*$") or k)
                v = (v:gsub(";.*$", ""):match("^%s*(.-)%s*$") or "")
                if k ~= "" and v ~= "" then
                    local base = sec .. "|" .. k .. "#1"
                    local parts = {}
                    for p in (v .. ","):gmatch("(.-),") do
                        parts[#parts + 1] = (p:match("^%s*(.-)%s*$") or "")
                    end
                    if #parts > 1 then
                        for i, p in ipairs(parts) do out[base .. "|" .. i] = p end
                    else
                        out[base] = v
                    end
                end
            end
        end
    end
    return out
end

S.packActivePath = nil
local function f_registerActivePack()
    local path = f_activePackPath()
    if path == nil then return end
    S.packActivePath = path
    if type(cfg.packs) ~= "table" then cfg.packs = {} end
    local entry = cfg.packs[path]
    if type(entry) ~= "table" then
        entry = {name = f_packName(path), presets = {}}
        cfg.packs[path] = entry
    else
        entry.name = f_packName(path)
        if type(entry.values) == "table" then
            if type(entry.presets) ~= "table" then entry.presets = {} end
            if type(entry.presets["1"]) ~= "table" then
                entry.presets["1"] = entry.values
            end
            entry.values = nil
        end
        if type(entry.presets) ~= "table" then entry.presets = {} end
    end
    -- Every preset carries a COMPLETE copy of the factory values.  An empty
    -- preset can then never inherit what another one has edited, no matter
    -- the order in which the presets are visited.  Do this for all registered
    -- packs, not just the one currently loaded.
    local seed = f_defSnapshot()
    -- Kept on S so Restore Defaults (and any other late caller) can refill a
    -- preset from the SAME baseline the presets were seeded with, instead of
    -- the embedded DEFAULT_CFG table, whose numbers are not the def's.
    S.defSnapshot = seed
    for _, e in pairs(cfg.packs) do
        if type(e) == "table" then
            if type(e.values) == "table" then
                if type(e.presets) ~= "table" then e.presets = {} end
                if type(e.presets["1"]) ~= "table" then e.presets["1"] = e.values end
                e.values = nil
            end
            if type(e.presets) ~= "table" then e.presets = {} end
            -- Preset 1 is the baseline.  Its own copy is completed from the def
            -- snapshot, and presets 2..5 are then copied FROM PRESET 1 only: a
            -- brand-new JSON must open with five identical presets, never with
            -- preset 1 holding the pack's values and 2..5 holding another seed.
            if type(e.presets["1"]) ~= "table" then e.presets["1"] = {} end
            local base = e.presets["1"]
            for key, value in pairs(seed) do
                if base[key] == nil then base[key] = value end
            end
            for n = 2, 5 do
                local k = tostring(n)
                local vals = e.presets[k]
                if type(vals) ~= "table" then
                    vals = {}
                    for key, value in pairs(base) do vals[key] = value end
                    e.presets[k] = vals
                else
                    -- older files: keep what the preset already holds and only
                    -- fill the keys it is missing from preset 1
                    for key, value in pairs(base) do
                        if vals[key] == nil then vals[key] = value end
                    end
                end
            end
        end
    end
    cfg.packPath = path
    f_savePacksJson()
end

local function f_packList()
    local out = {}
    if type(cfg.packs) ~= "table" then return out end
    for path, e in pairs(cfg.packs) do
        if type(e) == "table" then out[#out + 1] = path end
    end
    table.sort(out, function(a, b)
        local ea, eb = cfg.packs[a], cfg.packs[b]
        return tostring(ea and ea.name or a) < tostring(eb and eb.name or b)
    end)
    return out
end

local function f_packSelected()
    if type(cfg.packs) ~= "table" then return nil end
    local e = cfg.packs[cfg.packPath or ""]
    if type(e) ~= "table" then return nil end
    return e
end

local function f_packReadOnly()
    return cfg.packPath ~= nil and S.packActivePath ~= nil
        and cfg.packPath ~= S.packActivePath
end

local function f_presetValues(pack, n)
    if type(pack) ~= "table" or type(pack.presets) ~= "table" then return nil end
    local e = pack.presets[tostring(n or cfg.preset or 1)]
    if type(e) ~= "table" then return nil end
    return e
end

-- A key written by the panel carries its component (section|key#1|1), while
-- a line seeded from the def may be stored without it (section|key#1).
-- Accept both so a preset created from system.def matches what the rows ask.
local function f_presetGet(vals, key)
    if type(vals) ~= "table" then return nil end
    if vals[key] ~= nil then return vals[key] end
    local base, comp = tostring(key):match("^(.-)|(%d+)$")
    if base ~= nil then
        local v = vals[base]
        if type(v) == "string" then
            local parts = {}
            for p in (v .. ","):gmatch("(.-),") do
                parts[#parts + 1] = (p:match("^%s*(.-)%s*$") or "")
            end
            local wanted = tonumber(comp)
            -- A single-value line (Common scale = 1) feeds every X/Y row:
            -- without this, component 2 came back nil and displayed as "?".
            if #parts == 1 then return parts[1] end
            return parts[wanted]
        end
    end
    for k, v in pairs(vals) do
        if tostring(k):lower() == tostring(key):lower() then return v end
    end
    return nil
end

local function f_presetStore(pack, n, key, text)
    if type(pack) ~= "table" then return end
    if type(pack.presets) ~= "table" then pack.presets = {} end
    local k = tostring(n or cfg.preset or 1)
    if type(pack.presets[k]) ~= "table" then pack.presets[k] = {} end
    pack.presets[k][key] = tostring(text)
    f_savePacksJson()
end

local function f_trim(s)
    return (tostring(s or ""):match("^%s*(.-)%s*$") or "")
end

local function f_boolVal(text, default)
    local t = f_trim(tostring(text or "")):lower()
    if t == "" then return default end
    return (t == "1" or t == "on" or t == "true" or t == "yes")
end

-- Blank-line hygiene and a write that cannot overflow.
-- system.def is rewritten on every change now, by several independent editors
-- that each keep their own copy of the lines.  Blank lines are meaningless to
-- every reader, yet they piled up (thousands of them), and table.concat over a
-- table that long overflows the engine's Lua registry ("registry overflow"),
-- which killed the game at the very first save.  Collapse runs of blank lines
-- to one, drop the ones at both ends, and write line by line.
local function f_compactBlankLines(lines)
    local out, lastBlank = {}, true
    for i = 1, #lines do
        local line = lines[i]
        if tostring(line):match("^%s*$") ~= nil then
            if not lastBlank then out[#out + 1] = "" end
            lastBlank = true
        else
            out[#out + 1] = line
            lastBlank = false
        end
    end
    if #out > 0 and out[#out] == "" then out[#out] = nil end
    return out
end

-- Never concat the whole table in one call: join slices, then the slices.
local function f_joinLines(lines)
    local parts, step = {}, 1000
    for i = 1, #lines, step do
        local last = i + step - 1
        if last > #lines then last = #lines end
        parts[#parts + 1] = table.concat(lines, "\n", i, last)
    end
    return table.concat(parts, "\n") .. "\n"
end

local function f_writeLines(handle, lines)
    for i = 1, #lines do handle:write(tostring(lines[i]), "\n") end
end

local function f_splitLines(raw)
    local lines = {}
    for line in (raw .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
    -- "a\n" is one line, not two: without this the writer would grow the file
    -- by a blank line at EOF on every save.
    if #lines > 0 and lines[#lines] == "" then table.remove(lines) end
    return f_compactBlankLines(lines)
end

-- One pass over the file: "section.key" -> line number, and (optionally) every
-- value handed to onEntry.  Section names are lowercased, keys keep their dots
-- because "customize.section" and "style.label" are single keys.
local function f_scanLines(lines, onEntry)
    local index, sec = {}, "main"
    for idx, line in ipairs(lines) do
        local secName = line:match("^%s*%[%s*([^%]]+)%s*%]")
        if secName ~= nil then
            sec = f_trim(secName):lower()
        elseif line:match("^%s*;") == nil then
            local rawKey, rawVal = line:match("^([^=]+)=(.*)$")
            if rawKey ~= nil then
                local key = f_trim(rawKey):lower()
                if key ~= "" then
                    local full = sec .. "." .. key
                    index[full] = idx
                    if onEntry ~= nil then
                        local val = f_trim((rawVal or ""):gsub(";.*$", ""))
                        onEntry(sec, key, val)
                    end
                end
            end
        end
    end
    return index
end

local function f_readCfg()
    local dirs = {}
    if type(modDir) == "string" and modDir ~= "" then dirs[#dirs + 1] = modDir end
    if type(modDir) ~= "string" then
        dirs[#dirs + 1] = "external/mods/SelectOptions/"
        dirs[#dirs + 1] = "external/mods/"
    end

    cfgPath = nil
    for _, d in ipairs(dirs) do
        local p = d .. S.cfgName
        local f = io.open(p, "r")
        if f ~= nil then
            f:close()
            cfgPath = p
            break
        end
    end
    if cfgPath == nil then
        dbg("no " .. S.cfgName .. ", using the defaults")
        return false
    end

    local raw = nil
    if type(main.f_fileRead) == "function" then
        local okR, data = pcall(function() return main.f_fileRead(cfgPath, "r", true) end)
        if okR then raw = data end
    end
    if type(raw) ~= "string" then
        dbg("could not read " .. tostring(cfgPath))
        return false
    end

    cfgLines = f_splitLines(raw)
    f_cfgDefaults()
    -- If the module knows its own directory, use that as the single source of
    -- truth for config I/O so saves and reloads always target the same file even
    -- when the working directory changes between the menu toggle and the next boot.
    if type(modDir) == "string" and modDir ~= "" then
        cfgPath = modDir .. S.cfgName
    end
    -- Re-read cellprojection straight from the bytes on disk so the in-memory state
    -- matches what a later boot will read (the scan above used the lines we just
    -- read, which is fine for every key except the one we are about to let the
    -- user toggle, which is also the one another menu can rewrite).
    if type(main.f_fileRead) == "function" then
        local okR, data = pcall(function() return main.f_fileRead(cfgPath, "r", true) end)
        if okR and type(data) == "string" and data ~= "" then
            local fresh = f_splitLines(data)
            local freshProj = {}
            f_scanLines(fresh, function(sec, key, val)
                if sec == "select" then
                    if key == "cellprojection" or key == "cell.projection" then
                        freshProj.legacy = f_boolVal(val, true)
                    end
                    local st = key:match("^cellprojection%.(.+)$")
                    if st ~= nil then freshProj[st:lower()] = f_boolVal(val, true) end
                end
                return false, nil
            end)
            if freshProj.legacy ~= nil then cfg.cellProjection = freshProj.legacy end
            for st, v in pairs(freshProj) do
                if st ~= "legacy" then cfg.cellProj[st] = v end
            end
        end
    end
    cfgLine = f_scanLines(cfgLines, function(sec, key, val)
        if sec == "select" then
            if key == "category" then
                cfg.category = (val:lower() == "stages") and "stages" or "chars"
            elseif key == "style" then
                if val ~= "" then cfg.style = val:lower() end
            elseif key == "customize.section" then
                cfg.customSection = (val ~= "") and val:lower() or nil
            elseif key == "stage.style" then
                if val ~= "" then cfg.stageStyle = val:lower() end
            elseif key == "stage.customize.section" then
                cfg.stageCustomSection = (val ~= "") and val:lower() or nil
            elseif key == "debug" then
                cfg.debug = f_boolVal(val, false)
            elseif key == "cellprojection" or key == "cell.projection" then
                cfg.cellProjection = f_boolVal(val, true)
            elseif key:match("^cellprojection%.") ~= nil then
                local st = key:match("^cellprojection%.(.+)$")
                if st ~= nil then cfg.cellProj[st:lower()] = f_boolVal(val, true) end
            elseif key == "file.carousel" then
                cfg.files.carousel = (val ~= "") and val or nil
            elseif key == "file.sliding" then
                cfg.files.sliding = (val ~= "") and val or nil
            elseif key == "file.stage.sliding" then
                cfg.files.stageSliding = (val ~= "") and val or nil
            end
        elseif sec == "select menu" then
            if key == "itemname" then
                cfg.menu.itemname = val
            elseif key == "position" then
                cfg.menu.position = val
            elseif key == "category.label" then
                cfg.menu.categoryLabel = val
            elseif key == "style.label" then
                cfg.menu.styleLabel = val
            elseif key == "section.label" then
                cfg.menu.sectionLabel = val
            end
        elseif sec == "select labels" then
            -- an empty value means "keep the name written in the code"
            local catKey = key:match("^cat%.(.+)$")
            if catKey ~= nil and val ~= "" then cfg.labels.cat[catKey] = val end
            local rowKey = key:match("^row%.(.+)$")
            if rowKey ~= nil and val ~= "" then cfg.labels.row[rowKey] = val end
        end
    end)
    f_syncCellProj()
    selCfgDebug = cfg.debug
    dbg("read " .. tostring(cfgPath))
    return true
end

-- Rewrite one line, keeping its indent, its key text and its trailing comment.
local function f_patchLine(line, value)
    line = line or ""
    local indent = line:match("^[ \t]*") or ""
    local comment = ""
    local eq = line:find("=")
    if eq ~= nil then
        local semi = line:find(";", eq + 1)
        if semi ~= nil then comment = "  " .. f_trim(line:sub(semi)) end
    end
    -- keep the key exactly as written (it can contain a dot, like
    -- customize.section), so only the value ever changes
    local keyName = line:match("^[ \t]*([^=]-)%s*=") or "?"
    return indent .. keyName .. " = " .. tostring(value) .. comment
end

local CFG_SECTION_NAMES = {
    select = "Select",
    ["select menu"] = "Select menu",
    ["select labels"] = "Select labels",
}

local function f_sectionEnd(lines, secKey)
    local cur, endAt = nil, nil
    for i, line in ipairs(lines) do
        local secName = line:match("^%s*%[%s*([^%]]+)%s*%]")
        if secName ~= nil then
            if cur == secKey then
                endAt = i - 1
                break
            end
            cur = f_trim(secName):lower()
        end
    end
    if endAt == nil and cur == secKey then endAt = #lines end
    return endAt
end

-- Only reached when the key is missing from the file: write it at the bottom of
-- its own section, or append that section when it is missing too.
local function f_appendKey(lines, fullKey, value)
    local secKey, keyName = fullKey:match("^([^%.]+)%.(.+)$")
    if secKey == nil then return end
    local newLine = keyName .. " = " .. tostring(value)
    local at = f_sectionEnd(lines, secKey)
    if at ~= nil then
        table.insert(lines, at + 1, newLine)
        return
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "[" .. (CFG_SECTION_NAMES[secKey] or secKey) .. "]"
    lines[#lines + 1] = newLine
end

local function f_setCfg(fullKey, value)
    cfgDirty[fullKey] = tostring(value)
    local idx = cfgLine[fullKey]
    if idx == nil then return false end
    cfgLines[idx] = f_patchLine(cfgLines[idx], value)
    return true
end

local function f_saveCfg()
    if not S.saveToModule then
        -- JSON backend: never touch system.def.
        pcall(f_saveCfgJson)
        return true
    end
    if cfgPath == nil and type(modDir) ~= "string" then return false end
    -- Re-read the file from its current location so the stage carousel menu (and
    -- any other editor of this system.def) can never be overwritten with a stale
    -- copy of the lines we cached at startup.  Only the pending keys are touched.
    -- Anchor on the module's own file location so a save target the same place
    -- f_readCfg first read from.  Keep the host reader as a fallback for setups
    -- that sandbox raw io.open.
    local raw = nil
    local readPath = cfgPath
    if type(modDir) == "string" and modDir ~= "" then
        readPath = modDir .. S.cfgName
    end
    local h = io.open(readPath, "r")
    if h ~= nil then
        raw = h:read("*a")
        h:close()
    end
    if type(raw) ~= "string" then
        if type(main.f_fileRead) == "function" then
            local okR, data = pcall(function() return main.f_fileRead(cfgPath, "r", true) end)
            if okR then raw = data end
        end
    end
    if type(raw) ~= "string" then
        dbg("could not read " .. tostring(cfgPath) .. " before saving")
        return false
    end
    -- Start from the bytes on disk, not the boot-time copy: the style modules
    -- and the layout rows also write this file (f_carDefSave), so the stale
    -- cfgLines table would drop every line they added since boot -- including
    -- the Native cell.size rows.  The pending cfgDirty keys are applied on top.
    local lines = nil
    local index = nil
    if type(raw) == "string" and raw ~= "" then
        lines = f_splitLines(raw)
        index = f_scanLines(lines)
    else
        lines = cfgLines
        index = cfgLine
    end
    if lines == nil or index == nil then
        return false
    end
    for fullKey, value in pairs(cfgDirty) do
        local idx = index[fullKey]
        if idx ~= nil then
            lines[idx] = f_patchLine(lines[idx], value)
        else
            f_appendKey(lines, fullKey, value)
            -- keep the index current so subsequent saves see the new key too
            local fresh = f_scanLines(lines)
            for k, v in pairs(fresh) do index[k] = v end
        end
    end
    local writePath = cfgPath
    if type(modDir) == "string" and modDir ~= "" then
        writePath = modDir .. S.cfgName
    end
    lines = f_compactBlankLines(lines)
    local written = false
    local saveErr = nil
    local ok, err = pcall(function()
        local f = io.open(writePath, "w")
        if f == nil then error("cannot open for writing") end
        f_writeLines(f, lines)
        f:close()
    end)
    if ok then
        written = true
    else
        saveErr = err
        if type(main.f_fileWrite) == "function" then
            -- the text is built inside the pcall: an error while joining must
            -- not escape and take the game down
            local ok2 = pcall(function() main.f_fileWrite(writePath, f_joinLines(lines), "w") end)
            if ok2 then written = true end
        end
    end
    if written then
        for k in pairs(cfgDirty) do cfgDirty[k] = nil end
        cfgLines = lines
        cfgLine = f_scanLines(lines)
    else
        dbg("SAVE FAILED: " .. tostring(saveErr))
    end
    return written
end

-- ------------------------------------------------------------ the styles ----
-- The engine functions a select style is allowed to replace.
local STYLE_FNS = {
    -- Nightly renamed updateDrawList to f_updateDrawList: capture both names
    -- so the native style always has the engine's real cell builder.
    "updateDrawList", "f_updateDrawList", "newUpdateDrawList",
    "f_cellMovement", "f_drawCursor",
    "f_drawNewCursor", "f_slotSelected", "f_stageMenu", "f_setStage",
    -- sliding compacts the roster and maps list positions back to engine
    -- cells through this one, so it has to be swapped with the style too;
    -- f_selectReset is wrapped as well because it mirrors slot resets through
    -- engine row/column coordinates, which no longer match a dense grid
    "f_selGrid", "f_selectReset",
}

local engine = nil     -- what start.* held before any style module ran
local styles = {}
local activeStyle = nil
-- Other mods (trials.lua does it) reload the motif table after the style was
-- applied, which throws away every patch written into it (pos/rows/columns,
-- hidden stage handles).  The style is applied again whenever the table
-- identity changes, otherwise the select falls back to the screenpack's own
-- values until the next restart.
local appliedMotif = nil
local f_reapplyOnNewMotif = nil
-- The stage module is loaded after the styles, so the style records hold the
-- engine's f_stageMenu/f_selectReset, not the ones it installs.  Applying a
-- style would hand both back to the engine and the stage carousel would vanish
-- until the next restart; what the module installed is kept here and put back
-- after every apply.  Filled in by the stage load block.
local stageFns = nil

-- Namespace tables.  Declared together and up front because gopher-lua caps a
-- function at 200 registers and every top-level local is one of them: a group
-- of helpers costs the main chunk a single register instead of one per member.
-- They also have to be visible to each other (Xf reads Ntv.CD for the module's
-- own def), so none of them can sit at its own group's first line.
local Env = {}
local Xf = {}
local Ntv = {}
local Menu = {}

Env.f_snapshot = function()
    local snap = {fns = {}}
    if type(start) == "table" then
        for _, k in ipairs(STYLE_FNS) do snap.fns[k] = start[k] end
        snap.grid = start.t_grid
    end
    if type(motif) == "table" and type(motif.select_info) == "table" then
        local cols = tonumber(motif.select_info.columns)
        if cols ~= nil then snap.selectCols = cols end
        local rows = tonumber(motif.select_info.rows)
        if rows ~= nil then snap.selectRows = rows end
        if type(motif.select_info.pos) == "table" then
            snap.selectPos = {motif.select_info.pos[1], motif.select_info.pos[2]}
        end
    end
    return snap
end

Env.f_applySelectPos = function(snap)
    if snap == nil or snap.selectPos == nil then return end
    if type(motif) ~= "table" or type(motif.select_info) ~= "table" then return end
    motif.select_info.pos = {snap.selectPos[1], snap.selectPos[2]}
end

-- sliding rebuilds the grid wider than the motif's own column count (the
-- engine derives the flat cell index from it), so the value has to be swapped
-- with the style just like the grid and the draw functions
Env.f_applySelectCols = function(snap)
    if snap == nil or snap.selectCols == nil then return end
    if type(motif) ~= "table" or type(motif.select_info) ~= "table" then return end
    motif.select_info.columns = snap.selectCols
end

-- the native style sizes its own grid (rows come from [Native players]); the
-- other styles keep the screenpack's count
Env.f_applySelectRows = function(snap)
    if snap == nil or snap.selectRows == nil then return end
    if type(motif) ~= "table" or type(motif.select_info) ~= "table" then return end
    motif.select_info.rows = snap.selectRows
end

Env.f_restore = function(snap)
    if snap == nil then return end
    if type(start) == "table" then
        for _, k in ipairs(STYLE_FNS) do start[k] = snap.fns[k] end
        if snap.grid ~= nil then start.t_grid = snap.grid end
    end
    Env.f_applySelectPos(snap)
    Env.f_applySelectCols(snap)
    Env.f_applySelectRows(snap)
end

-- Each style chunk runs against its own empty environment that falls back to the
-- real globals.  Everything it declares (its config tables, its helpers, its
-- state) stays inside that table, so the two modules cannot overwrite each
-- other's globals and neither of them can step on the globals the stage
-- carousel or the other mods own.
-- Which API gives us that depends on the Lua flavour, so every candidate is
-- probed once with a chunk that writes a marker, and only one that really kept
-- that marker out of _G is used.
Env.envCompile = nil
Env.PROBE_SRC = "return function() __selcfg_probe = 1 end"
Env.f_envCandidates = function()
    local list = {}
    if type(setfenv) == "function" and type(loadstring) == "function" then
        list[#list + 1] = function(src, name, env)
            local fn, err = loadstring(src, name)
            if fn == nil then return nil, err end
            local okS, bound = pcall(setfenv, fn, env)
            if not okS or type(bound) ~= "function" then return fn end
            return bound, true
        end
    end
    -- load(chunk, name, mode, env): Lua 5.2+, and the only one gopher-lua
    -- rejects (its 5.1 load wants a function), so both get probed.
    if type(load) == "function" then
        list[#list + 1] = function(src, name, env)
            local fn, err = load(src, name, "t", env)
            if fn == nil then return nil, err end
            return fn, true
        end
    end
    if type(loadstring) == "function" then
        list[#list + 1] = function(src, name, env)
            local fn, err = loadstring(src, name, "t", env)
            if fn == nil then return nil, err end
            return fn, true
        end
    end
    return list
end

Ntv.f_drawNativeSelectionPreview = function()
    local info = type(motif) == "table" and motif.select_info or nil
    if type(info) ~= "table" or type(start) ~= "table" then return end

    local function validRef(ref)
        ref = tonumber(ref)
        if ref == nil or type(main.t_selChars) ~= "table" then return nil end
        local data = main.t_selChars[ref + 1]
        if type(data) ~= "table" or data.char == nil or data.char == "randomselect"
           or data.hidden == 2 or data.hidden == 3 then
            return nil
        end
        return ref
    end

    local grid = type(start.t_grid) == "table" and start.t_grid or {}

    local function drawPortraits(side, ref)
        local player = info["p" .. side]
        local state = type(start.p) == "table" and start.p[side] or nil
        if ref == nil or type(player) ~= "table" or type(state) ~= "table"
           or type(start.f_drawPortraits) ~= "function" then return end
        if type(state.t_selTemp) ~= "table" then state.t_selTemp = {} end
        if type(state.t_selected) ~= "table" then state.t_selected = {} end
        local oldTemp, oldSelected = state.t_selTemp[1], state.t_selected[1]
        local faceNum, face2Num = player.face.num, player.face2.num
        local preview = {
            ref = ref,
            pal = 1,
            face_anim = player.face.anim,
            face2_anim = player.face2.anim,
            slotConfirmed = true,
        }
        state.t_selTemp[1] = preview
        state.t_selected[1] = {ref = ref, pal = 1}
        player.face.num = math.max(1, tonumber(faceNum) or 0)
        player.face2.num = math.max(1, tonumber(face2Num) or 0)
        local ok = pcall(start.f_drawPortraits, {preview}, side, info, "face", true)
        player.face.num, player.face2.num = faceNum, face2Num
        state.t_selTemp[1], state.t_selected[1] = oldTemp, oldSelected
        if not ok then dbg("native portrait preview failed for P" .. side) end
    end

    local function drawText(node, x, y, text)
        local sprite = type(node) == "table" and node.TextSpriteData or nil
        if sprite == nil then return end
        local position = type(node.pos) == "table" and node.pos or node.offset
        pcall(textImgReset, sprite)
        pcall(textImgSetPos, sprite, x + ((position and tonumber(position[1])) or 0),
            y + ((position and tonumber(position[2])) or 0))
        if type(node.scale) == "table" then
            pcall(textImgSetScale, sprite, tonumber(node.scale[1]) or 1, tonumber(node.scale[2]) or 1)
        end
        if node.layerno ~= nil then pcall(textImgSetLayerno, sprite, node.layerno) end
        if text ~= nil then pcall(textImgSetText, sprite, tostring(text)) end
        pcall(textImgDraw, sprite)
    end

    local function drawAnim(node, x, y, dx, dy)
        local anim = type(node) == "table" and node.AnimData or nil
        if anim == nil then return end
        local offset = type(node.offset) == "table" and node.offset or {}
        pcall(animSetPos, anim, x + (tonumber(offset[1]) or 0) + (dx or 0),
            y + (tonumber(offset[2]) or 0) + (dy or 0))
        if type(node.scale) == "table" then
            pcall(animSetScale, anim, tonumber(node.scale[1]) or 1, tonumber(node.scale[2]) or 1)
        end
        if node.facing ~= nil then pcall(animSetFacing, anim, node.facing) end
        if node.layerno ~= nil then pcall(animSetLayerno, anim, node.layerno) end
        if node.yangle ~= nil then pcall(animSetYAngle, anim, node.yangle) end
        if node.projection ~= nil then pcall(animSetProjection, anim, node.projection) end
        if node.focallength ~= nil then pcall(animSetFocalLength, anim, node.focallength) end
        pcall(animUpdate, anim)
        pcall(animDraw, anim)
    end

    local function drawTeamMenu(side)
        local player = info["p" .. side]
        local team = type(player) == "table" and player.teammenu or nil
        if type(team) ~= "table" then return end
        local pos = type(team.pos) == "table" and team.pos or {0, 0}
        local x, y = tonumber(pos[1]) or 0, tonumber(pos[2]) or 0
        drawAnim(team.bg and team.bg.default, x, y)
        drawAnim(team.selftitle, x, y)
        drawText(team.selftitle, x, y, team.selftitle and team.selftitle.text)

        local allModes = info.teammenu or {}
        local names = type(allModes.itemname) == "table" and allModes.itemname.default or nil
        local order = type(allModes.itemname_order) == "table" and allModes.itemname_order.default or nil
        if type(names) ~= "table" then names = {single = "Single", simul = "Simul", turns = "Turns", tag = "Tag"} end
        if type(order) ~= "table" or #order == 0 then order = {"single", "simul", "turns", "tag"} end
        local item = team.item or {}
        local active = type(item.active) == "table" and item.active or {}
        local cursor = item.cursor or {}
        local spacing = type(item.spacing) == "table" and item.spacing or {0, 0}
        local itemOffset = type(item.offset) == "table" and item.offset or {0, 0}
        drawAnim(cursor, x + (tonumber(itemOffset[1]) or 0), y + (tonumber(itemOffset[2]) or 0))

        local limits = {simul = main.numSimul and main.numSimul[2] or 2,
            turns = main.numTurns and main.numTurns[2] or 4,
            tag = main.numTag and main.numTag[2] or 4}
        for index, mode in ipairs(order) do
            local label = names[mode]
            if label ~= nil then
                local dx = (tonumber(itemOffset[1]) or 0) + (index - 1) * (tonumber(spacing[1]) or 0)
                local dy = (tonumber(itemOffset[2]) or 0) + (index - 1) * (tonumber(spacing[2]) or 0)
                local activeRow = index == 1
                local map = activeRow and (team.active and team.active.bg) or team.bg
                local bg = type(map) == "table" and (map[mode] or map.default) or nil
                drawAnim(bg, x, y, dx, dy)
                local node = activeRow and active or item
                local upper = type(main.f_itemnameUpper) == "function" and main.f_itemnameUpper or string.upper
                drawText(node, x + dx, y + dy, upper(label, item.uppercase))

                local limit = limits[mode]
                if limit ~= nil then
                    limit = math.min(8, math.max(0, tonumber(limit) or 0))
                    local value = type(team.value) == "table" and team.value or {}
                    local count = mode == "simul" and (start.p[side].numSimul or main.numSimul[1])
                        or mode == "turns" and (start.p[side].numTurns or main.numTurns[1])
                        or mode == "tag" and (start.p[side].numTag or main.numTag[1]) or 1
                    local valueSpacing = type(value.spacing) == "table" and value.spacing or {0, 0}
                    for slot = 1, limit do
                        local icon = slot <= (tonumber(count) or 1) and value.icon
                            or (value.empty and value.empty.icon)
                        drawAnim(icon, x + dx, y + dy,
                            (tonumber(valueSpacing[1]) or 0) * (slot - 1),
                            (tonumber(valueSpacing[2]) or 0) * (slot - 1))
                    end
                end
            end
        end
    end

    local function drawPaletteMenu(side)
        local player = info["p" .. side]
        local palette = type(player) == "table" and player.palmenu or nil
        if type(palette) ~= "table" then return end
        local pos = type(palette.pos) == "table" and palette.pos or {0, 0}
        local x, y = tonumber(pos[1]) or 0, tonumber(pos[2]) or 0
        drawAnim(palette.bg, x, y)
        drawText(palette.text, x, y, palette.text and palette.text.text or "Color")
        drawText(palette.number, x, y, "1")
    end

    local refs = {}
    local used = {}
    local function addRef(ref)
        ref = validRef(ref)
        if ref ~= nil and not used[ref] then
            refs[#refs + 1] = ref
            used[ref] = true
        end
    end
    for side = 1, 2 do
        local cursor = type(start.c) == "table" and start.c[side] or nil
        local row = type(cursor) == "table" and type(cursor.selY) == "number"
            and grid[cursor.selY + 1] or nil
        local cell = type(row) == "table" and type(cursor.selX) == "number"
            and row[cursor.selX + 1] or nil
        if type(cell) == "table" then addRef(cell.char_ref) end
    end
    for _, row in ipairs(grid) do
        if type(row) == "table" then
            for _, cell in ipairs(row) do
                if type(cell) == "table" then addRef(cell.char_ref) end
            end
        end
    end

    for side = 1, 2 do
        local ref = refs[side] or refs[1]
        local player = info["p" .. side]
        if ref ~= nil and type(player) == "table" then
            drawPortraits(side, ref)

            local name = type(start.f_getName) == "function" and start.f_getName(ref, side) or ""
            if type(player.name) == "table" then
                drawText(player.name, 0, 0, name)
            end
        end
    end

    -- Character select cursor (active) on slot (1,1) so Cursor Scale is visible
    -- in the panel preview.  Drawn here with animPosDraw because the engine's
    -- batch list never includes the cursor icon (real select uses f_drawCursor).
    -- Only when the panel is previewing the native/classic grid (this function
    -- also runs for carousel/sliding portrait HUD and must not paint an extra
    -- cursor on top of those styles).
    do
        local shown = tostring(cfg and cfg.style or activeStyle or "")
        if shown ~= "classic" and shown ~= "native" then
            -- skip cursor for non-native previews
        else
        local g = (type(Ntv.f_nativeGeneral) == "function" and Ntv.f_nativeGeneral()) or {}
        local csx, csy = 1, 1
        do
            local csv = g.cursor and g.cursor.scale
            if type(csv) == "table" then
                csx = tonumber(csv[1]) or 1
                csy = tonumber(csv[2]) or tonumber(csv[1]) or 1
            else
                csx = tonumber(csv) or 1
                csy = csx
            end
            if csx <= 0 then csx = 1 end
            if csy <= 0 then csy = 1 end
            -- same localcoord conversion as the portraits
            local cn = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
            if cn > 0 and cn ~= 1 then
                csx, csy = csx * cn, csy * cn
            end
        end
        -- Grid anchor (lent during preview) + first cell coordinates.
        local anchorX, anchorY = 0, 0
        if type(info.pos) == "table" then
            anchorX = tonumber(info.pos[1]) or 0
            anchorY = tonumber(info.pos[2]) or 0
        else
            local players = (type(Ntv.f_nativePlayers) == "function" and Ntv.f_nativePlayers()) or nil
            local pos = type(players) == "table" and players.main and players.main.pos or nil
            if type(pos) == "table" then
                anchorX = tonumber(pos[1]) or 0
                anchorY = tonumber(pos[2]) or 0
            end
        end
        local cellX, cellY, found = 0, 0, false
        local cellCol, cellRow = 0, 0
        if type(grid) == "table" then
            for r = 1, #grid do
                local row = grid[r]
                if type(row) == "table" then
                    for c = 1, #row do
                        local cell = row[c]
                        if type(cell) == "table" then
                            local cx = tonumber(cell.x)
                            local cy = tonumber(cell.y)
                            if cx ~= nil and cy ~= nil then
                                cellX, cellY, found = cx, cy, true
                                cellCol, cellRow = c - 1, r - 1
                                break
                            end
                        end
                    end
                end
                if found then break end
            end
        end
        local baseX = anchorX + (found and cellX or 0)
        local baseY = anchorY + (found and cellY or 0)
        local projected = (cfg and cfg.cellProjection ~= false)
        for side = 1, 2 do
            local anim = nil
            local params = nil
            local player = info["p" .. side]
            local cur = type(player) == "table" and player.cursor or nil
            local active = type(cur) == "table" and cur.active or nil
            if type(active) == "table" then
                if type(active.default) == "table" and active.default.AnimData ~= nil then
                    anim = active.default.AnimData
                    params = active.default
                elseif active.AnimData ~= nil then
                    anim = active.AnimData
                    params = active
                end
            end
            if anim == nil then
                local d = info["p" .. side .. "_cursor_active_data"]
                if type(d) == "table" then
                    params = d.default or d
                    anim = (type(params) == "table" and params.AnimData) or d.AnimData
                    if anim == nil and type(d.default) == "table" then
                        anim = d.default.AnimData
                    end
                end
            end
            if anim == nil and type(player) == "table" then
                -- some packs keep the materialized anim on the flat key
                local flat = info["p" .. side .. "_cursor_active"]
                if type(flat) == "table" then
                    anim = flat.AnimData or (type(flat.default) == "table" and flat.default.AnimData) or flat
                    if params == nil then params = flat.default or flat end
                end
            end
            if anim == nil and type(start) == "table" and type(start.f_getCursorData) == "function" then
                local okCd, pData = pcall(start.f_getCursorData, side)
                if okCd and type(pData) == "table" and type(pData.cursor) == "table" then
                    local st = pData.cursor.active
                    if type(st) == "table" then
                        params = st.default or st
                        if type(params) == "table" then
                            anim = params.AnimData
                        end
                    end
                end
            end
            if anim == nil and type(start) == "table" and type(start.f_getCursor) == "function" then
                local okGc, got = pcall(start.f_getCursor, side, "active")
                if okGc and type(got) == "table" then
                    params = got.default or got
                    if type(params) == "table" then anim = params.AnimData or anim end
                elseif okGc and got ~= nil then
                    anim = got
                end
            end
            if anim ~= nil then
                -- base cursor scale from motif/params, multiplied by menu Cursor Scale
                local bsx, bsy = 1, 1
                if type(params) == "table" and type(params.scale) == "table" then
                    bsx = tonumber(params.scale[1]) or 1
                    bsy = tonumber(params.scale[2]) or tonumber(params.scale[1]) or 1
                elseif type(params) == "table" and params.scale ~= nil then
                    bsx = tonumber(params.scale) or 1
                    bsy = bsx
                end
                local offx, offy = 0, 0
                if type(params) == "table" then
                    local off = params.offset or params.pos
                    if type(off) == "table" then
                        offx = tonumber(off[1]) or 0
                        offy = tonumber(off[2]) or 0
                    end
                end
                local drawX, drawY = baseX + offx, baseY + offy

                local sx, sy
                if cfg and cfg.cellProjection == false then
                    -- OFF: the pack's cursor pair is not read; the panel's
                    -- Cursor scale is the whole base, both axes.
                    sx, sy = csx, csy
                else
                    sx, sy = bsx * csx, bsy * csy
                end
                local xshear, angle, xangle, yangle, proj, focal = 0, 0, 0, 0, 0, 0
                if projected and type(Xf) == "table" and type(Xf.getCellTransform) == "function" then
                    local tc, tr = cellCol, cellRow
                    local function nval(v, d) v = tonumber(v); if v == nil then return d or 0 end; return v end
                    xshear = nval(Xf.getCellTransform(tc, tr, "xshear", type(params)=="table" and params.xshear or 0), 0)
                    angle  = nval(Xf.getCellTransform(tc, tr, "angle",  type(params)=="table" and params.angle or 0), 0)
                    xangle = nval(Xf.getCellTransform(tc, tr, "xangle", type(params)=="table" and params.xangle or 0), 0)
                    yangle = nval(Xf.getCellTransform(tc, tr, "yangle", type(params)=="table" and params.yangle or 0), 0)
                    proj   = nval(Xf.getCellTransform(tc, tr, "projection", type(params)=="table" and params.projection or 0), 0)
                    focal  = nval(Xf.getCellTransform(tc, tr, "focallength", type(params)=="table" and params.focallength or 0), 0)
                    local cscale = Xf.getCellTransform(tc, tr, "scale", nil)
                    if type(cscale) == "table" then
                        -- getCellTransform REPLACES the base scale when the
                        -- pack defines cell.*-N.scale (the real select cursor
                        -- does exactly that).  Multiplying kept the motif's
                        -- 0.25 base as well, leaving the panel cursor 4x too
                        -- small.  Only the menu Cursor Scale is extra here.
                        sx = (tonumber(cscale[1]) or 1) * csx
                        sy = (tonumber(cscale[2]) or tonumber(cscale[1]) or 1) * csy
                    elseif cscale ~= nil then
                        local s1 = tonumber(cscale) or 1
                        sx, sy = s1 * csx, s1 * csy
                    end
                elseif type(params) == "table" then
                    xshear = tonumber(params.xshear) or 0
                    angle  = tonumber(params.angle) or 0
                    xangle = tonumber(params.xangle) or 0
                    yangle = tonumber(params.yangle) or 0
                    proj   = tonumber(params.projection) or 0
                    focal  = tonumber(params.focallength) or 0
                end

                -- the real select cursor gets this same compensation through
                -- the getCellTransform wrapper; the panel draws it directly,
                -- so apply it here as well or the box height will not match
                if cfg.cellProjection ~= false and type(S.nativeVComp) == "function" then
                    local fake = {scale = {sx, sy}, projection = proj,
                        xangle = xangle, focallength = focal, y = drawY}
                    pcall(S.nativeVComp, fake)
                    if type(fake.scale) == "table" then sx, sy = fake.scale[1], fake.scale[2] end
                end

                pcall(animSetScale, anim, sx, sy)
                if type(animSetXShear) == "function" then pcall(animSetXShear, anim, xshear) end
                if type(animSetAngle) == "function" then pcall(animSetAngle, anim, angle) end
                if type(animSetXAngle) == "function" then pcall(animSetXAngle, anim, xangle) end
                if type(animSetYAngle) == "function" then pcall(animSetYAngle, anim, yangle) end
                if type(animSetProjection) == "function" then pcall(animSetProjection, anim, proj) end
                if type(animSetFocalLength) == "function" then pcall(animSetFocalLength, anim, focal) end
                pcall(animUpdate, anim)
                if type(main) == "table" and type(main.f_animPosDraw) == "function" then
                    pcall(main.f_animPosDraw, anim, drawX, drawY, 1)
                else
                    pcall(animSetPos, anim, drawX, drawY)
                    pcall(animDraw, anim)
                end
            end
        end
        end -- classic/native only
    end
end
Env.f_probeEnv = function()
    if Env.envCompile ~= nil then return Env.envCompile ~= false end
    Env.envCompile = false
    for _, cand in ipairs(Env.f_envCandidates()) do
        local env = {}
        local okC, fn = pcall(cand, Env.PROBE_SRC, "@selcfg_probe", env)
        if okC and type(fn) == "function" then
            local okR, inner = pcall(fn)
            if okR and type(inner) == "function" then pcall(inner) end
            local leaked = rawget(_G, "__selcfg_probe")
            _G["__selcfg_probe"] = nil
            if leaked == nil and rawget(env, "__selcfg_probe") == 1 then
                Env.envCompile = cand
                break
            end
        end
    end
    dbg("per-style environment: " .. (Env.envCompile ~= false and "isolated" or "shared"))
    return Env.envCompile ~= false
end

-- Returns the chunk plus true when it is isolated; the second value carries the
-- compile error otherwise.  When this Lua build cannot isolate a chunk the chunk
-- still compiles and f_restore keeps start.* clean, so switching works, only the
-- globals are shared like in a plain module.
Env.f_compileChunk = function(src, path, env)
    -- path may be nil when the style is loaded purely from the embedded
    -- MODULE block (unified package, no standalone file on disk).
    local name = "@" .. tostring(path ~= nil and path ~= "" and path or "embedded")
    if Env.f_probeEnv() then return Env.envCompile(src, name, env) end
    if type(loadstring) == "function" then return loadstring(src, name) end
    if type(load) == "function" then return load(src) end
    return nil, "no loadstring/load available"
end

Env.f_initOf = function(env)
    if type(env.charSelectInitalize) ~= "function" then return nil end
    local fn = env.charSelectInitalize
    -- without an isolated environment the initialiser has to leave the shared
    -- namespace, or the next style loaded inherits it and re-hides the grid
    if env == _G then env.charSelectInitalize = nil end
    return fn
end

-- Run one style module and keep everything it installs in its own record, so
-- that start.* goes back to the engine's functions the moment it is done.
Env.f_extractModuleSrc = function(section)
    -- Prefer the directory this file was loaded from (modDir), then the path
    -- debug.getinfo reports.  loadstring chunks often have a non-file source
    -- name ("stage", "=..."), so io.open on that alone fails and the embedded
    -- stage/character modules never load.
    local candidates = {}
    local function add(p)
        if type(p) ~= "string" or p == "" then return end
        p = p:gsub("[\\/]", "/")
        if p:sub(1, 1) == "@" then p = p:sub(2) end
        candidates[#candidates + 1] = p
    end
    -- Always try the exact path this chunk was loaded from first (works even
    -- when the file was renamed to SelectOptions-5.lua etc.).
    do
        local okI, info = pcall(function() return debug.getinfo(1, "S") end)
        local srcPath = (okI and type(info) == "table" and info.source) or ""
        add(srcPath)
        -- Also walk a few callers: f_extractModuleSrc is nested, so level 1
        -- may be this function while the real file is higher up the stack.
        for level = 2, 6 do
            local okL, infL = pcall(function() return debug.getinfo(level, "S") end)
            if okL and type(infL) == "table" and type(infL.source) == "string" then
                add(infL.source)
            end
        end
    end
    if type(modDir) == "string" and modDir ~= "" then
        add(modDir .. "SelectOptions.lua")
        add(modDir .. "SelectOptions-2.lua")
        add(modDir .. "SelectOptions-3.lua")
        add(modDir .. "SelectOptions-4.lua")
        add(modDir .. "SelectOptions-5.lua")
        add(modDir .. "selectoptions.lua")
    end
    add("external/mods/SelectOptions/SelectOptions.lua")
    add("external/mods/SelectOptions/SelectOptions-2.lua")
    add("external/mods/SelectOptions/SelectOptions-3.lua")
    add("external/mods/SelectOptions/SelectOptions-4.lua")
    add("external/mods/SelectOptions/SelectOptions-5.lua")
    -- Misinstall: the three files dropped loose in external/mods
    add("external/mods/SelectOptions.lua")

    local marker = "-- >>> MODULE: " .. section .. " <<<"
    local endMarker = "-- >>> END MODULE: " .. section .. " <<<"
    local seen = {}
    for _, path in ipairs(candidates) do
        if not seen[path] then
            seen[path] = true
            local f = io.open(path, "r")
            if f ~= nil then
                local content = f:read("*a")
                f:close()
                if type(content) == "string" and content ~= "" then
                    local s = content:find(marker, 1, true)
                    if s ~= nil then
                        s = content:find("\n", s, true)
                        if s ~= nil then
                            s = s + 1
                            local e = content:find(endMarker, s, true)
                            if e ~= nil then
                                dbg("extract '" .. section .. "' from " .. path)
                                plog("extract '" .. section .. "' from " .. path)
                                return content:sub(s, e - 1)
                            end
                        end
                    end
                end
            end
        end
    end
    dbg("extract '" .. section .. "' failed: markers not found in any candidate")
    plog("extract '" .. section .. "' FAILED candidates=" .. table.concat(candidates, " | "))
    return nil
end

-- The style modules run in their own environment and cannot read this file's
-- locals.  They get the Cell Projection switch through this closure (reading
-- the host table from inside a module crashed gopher-lua inside equals).
local function f_cellProjectionFlag(style)
    -- Each style module asks for its own switch: toggling Carousel must not
    -- change the flat/projected layout the Sliding or Native module draws.
    return f_cellProjFor(style or cfg.style)
end

-- One cell.*-N override, read the way the engine reads it: the def's dotted
-- keys land in the motif as cell["col-row"] = {xangle = .., spacing = {x, y}},
-- so an exact slot loses to a column wildcard, then a row wildcard, then "*-*".
-- The module's own [Cell Projection] section wins over the screenpack's, which
-- is what lets a plain pack be laid out from this file alone.
Xf.f_pickCell = function(cells, col, row)
    if type(cells) ~= "table" then return nil end
    local cs, rs = tostring(col), tostring(row)
    local o = cells[cs .. "-" .. rs]
    if o == nil then o = cells[cs .. "-*"] end
    if o == nil then o = cells["*-" .. rs] end
    if o == nil then o = cells["*-*"] end
    if type(o) ~= "table" then return nil end
    return o
end

-- Every drawn cell asks for its override table about ten times -- once per key
-- the transform, spacing, offset, skip and facing lookups need -- and each
-- attempt rebuilt four dotted key strings to try them against the wildcards.
-- With Cell Projection ON that resolution, not the maths, was what cost frames.
-- Cache the winning table per slot and drop the whole cache when either the
-- module's [Cell Projection] generation or the screenpack's cell table changes;
-- the def module bumps its counter on load and on every panel edit, and nothing
-- in this file writes into motif.select_info.cell.
Xf.cellCache = {gen = nil, src = nil, map = {}}

-- The projected styles keep their own memo of these numbers, so they need the
-- same signal to know when it stops being true.  They cannot read Ntv.CD
-- themselves -- Ntv is a local of this chunk and a module compiles in an env of
-- its own, where the name is nil -- so the counter reaches them the way every
-- other resolver does, as an injected function.
Xf.getCellProjGen = function()
    local cd = (Ntv ~= nil and Ntv.CD ~= nil) and Ntv.CD.carDef or nil
    return (cd ~= nil and tonumber(cd.gen)) or 0
end

Xf.f_cellKey = function(col, row, key)
    local info = (type(motif) == "table") and motif.select_info or nil
    local cc = Xf.cellCache
    local gen = Xf.getCellProjGen()
    local src = (type(info) == "table") and info.cell or nil
    if cc.gen ~= gen or cc.src ~= src then
        cc.gen = gen
        cc.src = src
        cc.map = {}
    end
    local k = row * 100000 + col
    local o = cc.map[k]
    if o == nil then
        o = Xf.f_pickCell(Ntv.CD and Ntv.CD.f_carCellProj and Ntv.CD.f_carCellProj() or nil, col, row)
        if o == nil then o = Xf.f_pickCell(src, col, row) end
        o = o or false
        cc.map[k] = o
    end
    if o == false then return nil end
    if type(selectBootLog) == "function" and (S.spacingLogCount or 0) < 20
       and key == "spacing" then
        S.spacingLogCount = (S.spacingLogCount or 0) + 1
        selectBootLog(string.format("CELLSP col=%s row=%s spacing=%s fromMod=%s lc=%s",
            tostring(col), tostring(row), tostring(o[key]),
            tostring(Xf.f_pickCell(Ntv.CD and Ntv.CD.f_carCellProj and Ntv.CD.f_carCellProj() or nil,
                col, row) ~= nil),
            tostring(type(motif) == "table" and motif.info and motif.info.localcoord and motif.info.localcoord[1] or 0)))
    end
    if type(selectBootLog) == "function" and (S.keyLogCount or 0) < 12
       and (key == "xangle" or key == "projection" or key == "focallength") then
        S.keyLogCount = (S.keyLogCount or 0) + 1
        selectBootLog(string.format("KEY col=%s row=%s key=%s value=%s modCells=%s motifCells=%s",
            tostring(col), tostring(row), tostring(key), tostring(o[key]),
            tostring(type(Ntv.CD and Ntv.CD.f_carCellProj and Ntv.CD.f_carCellProj()) == "table"),
            tostring(type(src) == "table")))
    end
    local v = o[key]
    -- The screenpack writes "perspective", the panel and the modules read 0/1.
    if key == "projection" and type(v) == "string" then
        return (v == "perspective" or v == "true") and 1 or 0
    end
    return v
end

local nativeCellFlat = 0

-- getCellTransform(col, row, key, default) -- xangle, projection, focallength,
-- scale, xshear, angle, yangle from cell.*-N.*.  Returns default when missing.
Xf.getCellTransform = function(col, row, key, default)
    if nativeCellFlat > 0 and cfg.cellProjection == false then
        return default
    end
    local v = Xf.f_cellKey(col, row, key)
    if v == nil then return default end
    return v
end

-- getCellSpacing(col, row) -- {x, y} from cell.*-N.spacing
-- Engine rule: a trailing 0 on the Y component is not "zero gap", it means
-- "same as X" (spacing = 7.5, 0 -> 7.5, 7.5).  Without this the native /
-- sliding pitch collapses to sizeY alone on rows whose pack line ends in , 0
-- and portraits sit on top of each other under Cell Projection ON.
Xf.getCellSpacing = function(col, row)
    if nativeCellFlat > 0 and cfg.cellProjection == false then
        return nil
    end
    local v = Xf.f_cellKey(col, row, "spacing")
    if type(v) ~= "table" then return nil end
    local sx = tonumber(v[1])
    local sy = tonumber(v[2])
    if sx == nil and sy == nil then return v end
    if sx == nil then sx = 0 end
    if sy == nil or sy == 0 then sy = sx end
    return {sx, sy}
end

-- getCellOffset(col, row) -- {x, y} from cell.*-N.offset
Xf.getCellOffset = function(col, row)
    if nativeCellFlat > 0 and cfg.cellProjection == false then
        return nil
    end
    local v = Xf.f_cellKey(col, row, "offset")
    if type(v) ~= "table" then return nil end
    return v
end

-- getCellSkip(col, row) -- 1/0 from cell.*-N.skip
Xf.getCellSkip = function(col, row)
    if nativeCellFlat > 0 and cfg.cellProjection == false then
        return nil
    end
    local v = Xf.f_cellKey(col, row, "skip")
    if v == nil then return nil end
    return v
end

-- getCellFacing(facing, col, row) -- facing from cell.*-N.facing, else the base
Xf.getCellFacing = function(facing, col, row)
    if nativeCellFlat > 0 and cfg.cellProjection == false then
        return facing
    end
    local v = Xf.f_cellKey(col, row, "facing")
    if v == nil then return facing end
    return v
end

-- One line per style load in select_slide_debug.log, whatever PANEL_LOG says:
-- it runs only when a style is (re)loaded, never per frame, and it is the only
-- way to see why the panel stopped offering a style (a style that fails to
-- load is silently dropped from the list and the game falls back to classic).
local function f_logStyleLoad(name, state, detail) end

local function f_loadStyle(name, path, section)
    local rec = {name = name, label = string.upper(name), path = path, ok = false}
    -- Unified package: always prefer the embedded MODULE block when a section
    -- name is given.  system.def may still point at the old standalone files
    -- that were deleted after the merge; those paths must not win over the
    -- source shipped inside this file.
    local extracted = nil
    if type(section) == "string" and section ~= "" then
        extracted = Env.f_extractModuleSrc(section)
    end
    local before = Env.f_snapshot()
    local src = extracted
    if (type(src) ~= "string" or src == "") and type(path) == "string" and path ~= "" then
        if type(main.f_fileRead) == "function" then
            local okR, data = pcall(function() return main.f_fileRead(path, "r", true) end)
            if okR then src = data end
        end
    end
    if type(src) ~= "string" or src == "" then
        rec.err = "unreadable: " .. tostring(path or section or name)
        f_logStyleLoad(name, "FAILED", rec.err)
        styles[name] = rec
        return rec
    end

    local env = setmetatable({}, {__index = _G})
    -- Always compile embedded modules under an "@embedded/..." name: an old
    -- path like external/mods/SelectOptions/sliding.lua makes the nightly build
    -- report errors in a file that no longer exists.
    local chunkName = "@embedded/" .. tostring(name)
    local chunk, isolated = Env.f_compileChunk(src, chunkName, env)
    if chunk == nil then
        rec.err = "compile: " .. tostring(isolated)
        f_logStyleLoad(name, "FAILED", rec.err)
        styles[name] = rec
        return rec
    end
    if isolated ~= true then env = _G end

    -- the carousel module builds its own stage carousel too; that area belongs
    -- to Carousel_Stage_Select.lua, and its arcade-flow overrides would break
    -- the select screen for every style.
    enableCharacterSelect = true
    enableStageSelect = false
    selectConfigLoaderActive = true
    -- every chunk must run against the engine's own functions: loading one
    -- while another style is installed would let it capture that style's
    -- wrappers (sliding wraps f_selGrid, for instance) and chain them
    if engine ~= nil then
        -- functions and grid only: the select position belongs to whatever the
        -- screenpack/motif says right now, and a style may have parked it
        for _, k in ipairs(STYLE_FNS) do start[k] = engine.fns[k] end
        if engine.grid ~= nil then start.t_grid = engine.grid end
        -- the sliding module captures the motif's own column count at load and
        -- widens it afterwards; a reload happens with the widened value in
        -- place, so put the original back before the chunk reads it
        Env.f_applySelectCols(engine)
        -- styles ask for these when they need the untouched resolvers: a
        -- reload happens while a style is installed, and its wrappers must not
        -- become the base of the next load
        env.selectConfigEngine = engine.fns
    end
    -- Bind the module's switch to the style THIS module draws, not to the
    -- engine's active style: the panel paints a style that can differ from the
    -- one applied on the real select screen.
    env.selectConfigCellProjection = function()
        return f_cellProjectionFlag(name)
    end
    env.getCellTransform = Xf.getCellTransform
    env.getCellSpacing = Xf.getCellSpacing
    env.getCellOffset = Xf.getCellOffset
    env.getCellSkip = Xf.getCellSkip
    env.getCellFacing = Xf.getCellFacing
    env.getCellProjGen = Xf.getCellProjGen
    -- The engine reports a Go-side panic as the bare string "runtime error:
    -- invalid memory address or nil pointer dereference", which names no call.
    -- A traceback handler turns it into the statement that actually raised it,
    -- and this path runs once per style load, not per frame.
    local okRun, runErr = xpcall(chunk, function(e)
        if type(debug) == "table" and type(debug.traceback) == "function" then
            return tostring(e) .. " ||TB|| " .. tostring(debug.traceback("", 2))
        end
        return tostring(e)
    end)
    selectConfigLoaderActive = nil
    if not okRun then
        rec.err = "error: " .. tostring(runErr)
        f_logStyleLoad(name, "FAILED", rec.err)
        Env.f_restore(before)
        styles[name] = rec
        return rec
    end

    rec.snap = Env.f_snapshot()
    -- the chunk's own initialiser, applied every time this style is switched on
    rec.initFn = Env.f_initOf(env)
    Env.f_restore(before)
    rec.env = env
    rec.isolated = (env ~= _G)
    rec.ok = true
    f_logStyleLoad(name, "ok", "src=" .. tostring(#src) .. " bytes")
    styles[name] = rec
    dbg("loaded style '" .. name .. "' from " .. tostring(path or ("embedded:" .. name)))
    return rec
end

local function f_styleAvailable(name)
    local rec = styles[name]
    return rec ~= nil and rec.ok == true
end

-- Names the panel can offer: a style is listed only when it really loaded.
local function f_styleOptions()
    local t = {}
    for _, name in ipairs(S.styleList) do
        if f_styleAvailable(name) then t[#t + 1] = name end
    end
    return t
end

-- The style the panel shows, edits and draws behind itself: the same one the
-- game uses, recorded by the "Select screen style" row.  It still falls back to
-- a style that really loaded, because a broken name would leave the preview
-- with nothing to draw.
local function f_customStyle()
    if cfg.style ~= nil and f_styleAvailable(cfg.style) then return cfg.style end
    local opts = f_styleOptions()
    return opts[1] or "classic"
end

-- ------------------------------------------------------- cursor projection --
-- The cursor icon (active and done) is drawn by start.f_drawCursor, which hands
-- the selected cell's transform -- scale, xangle, projection, focallength -- to
-- the cursor anim through getCellTransform.  With Cell Projection ON that is
-- wanted: the icon follows the cells and bends with them.  With it OFF the mode
-- is flat, so while a cursor is being drawn the wrapper installed here returns
-- each call's base value and the icon stays clean.  The grid cells keep their
-- transforms either way.  nativeCellFlat does the same for the native grid's
-- list build with Cell Projection OFF so no cell.*-N parameter (transform,
-- spacing, offset, scale, facing, skip) leaks into the flat layout.
local cursorFlat = 0
nativeCellFlat = 0
do
    -- Always route through Xf so the module's own system.def [Cell Projection]
    -- is preferred over the screenpack's motif cell data (Xf falls back to it).
    rawset(_G, "getCellTransform", function(col, row, paramName, default)
        if (cursorFlat > 0 or nativeCellFlat > 0) and cfg.cellProjection == false then return default end
        local v = Xf.getCellTransform(col, row, paramName, default)
        -- The engine draws the real native cursor outside the batch list and
        -- asks this function for its scale.  Apply the panel's Cursor Scale
        -- there too (the old fake cursor in the list did it, the real one didn't).
        if activeStyle == "classic" and (S.cursorEngineDraw or 0) > 0
           and paramName == "scale" then
            local g = (type(Ntv.f_nativeGeneral) == "function" and Ntv.f_nativeGeneral()) or nil
            local cs = g and g.cursor and g.cursor.scale
            local cx, cy = 1, 1
            if type(cs) == "table" then
                cx = tonumber(cs[1]) or 1
                cy = tonumber(cs[2]) or cx
            else
                cx = tonumber(cs) or 1
                cy = cx
            end
            if cx <= 0 then cx = 1 end
            if cy <= 0 then cy = 1 end
            local sx, sy
            if type(v) == "table" then
                sx, sy = (tonumber(v[1]) or 1) * cx, (tonumber(v[2]) or v[1] or 1) * cy
            else
                sx, sy = (tonumber(v) or 1) * cx, (tonumber(v) or 1) * cy
            end
            -- the cells and portraits are stretched by the native vertical
            -- perspective compensation; the engine's cursor is not, so apply
            -- the very same factor here or its box sits off the cell border
            if cfg.cellProjection ~= false and type(S.nativeVComp) == "function"
               and type(S.nativeVCompY) == "function" then
                local fake = {
                    scale = {sx, sy},
                    projection = Xf.getCellTransform(col, row, "projection", 0),
                    xangle = Xf.getCellTransform(col, row, "xangle", 0),
                    focallength = Xf.getCellTransform(col, row, "focallength", 0),
                    y = S.nativeVCompY(col, row),
                }
                pcall(S.nativeVComp, fake)
                if type(fake.scale) == "table" then sx, sy = fake.scale[1], fake.scale[2] end
            end
            return {sx, sy}
        end
        return v
    end)
end

-- The engine's own list builder resolves per-cell spacing / offset / skip / facing
-- through these globals, not through the copies handed to the style modules, so
-- while the native grid is built or drawn with Cell Projection OFF they have to
-- answer "nothing" as well, or the cell.*-N pitch comes back in through them.
-- Route to Xf.* so the module's own system.def [Cell Projection] takes
-- precedence over the screenpack's motif cells (Xf falls back to motif when
-- the module has no override for a slot/param).
do
    local realSpacing = rawget(_G, "getCellSpacing")
    rawset(_G, "getCellSpacing", function(col, row)
        if nativeCellFlat > 0 and cfg.cellProjection == false then return nil end
        return Xf.getCellSpacing(col, row)
    end)
    local realOffset = rawget(_G, "getCellOffset")
    rawset(_G, "getCellOffset", function(col, row)
        if nativeCellFlat > 0 and cfg.cellProjection == false then return nil end
        return Xf.getCellOffset(col, row)
    end)
    local realSkip = rawget(_G, "getCellSkip")
    rawset(_G, "getCellSkip", function(col, row)
        if nativeCellFlat > 0 and cfg.cellProjection == false then return nil end
        return Xf.getCellSkip(col, row)
    end)
    local realFacing = rawget(_G, "getCellFacing")
    rawset(_G, "getCellFacing", function(facing, col, row)
        if nativeCellFlat > 0 and cfg.cellProjection == false then return facing end
        return Xf.getCellFacing(facing, col, row)
    end)
    -- keep references (unused) so engines that rely on original presence are unaffected
    local _ = realSpacing or realOffset or realSkip or realFacing
end

local cursorWrapOf = {}   -- a style's own cursor draw -> its flat wrapper
local cursorIsWrapper = {}
local cursorFailLogged = false
-- Assigned once the native grid helpers exist (see f_flatGridCopy): lends the
-- cursor the grid its portraits are drawn from.
local cursorLendGrid = nil

local function f_flattenCursor(name)
    if type(start) ~= "table" then return end
    local fn = start[name]
    if type(fn) ~= "function" or cursorIsWrapper[fn] then return end
    local wrapped = cursorWrapOf[fn]
    if wrapped == nil then
        wrapped = function(...)
            -- Native needs the engine cursor: f_nativeDrawList no longer puts a
            -- fake one in the batch on the real screen (only in the panel
            -- preview).  Suppressing it here left the select screen with no
            -- P1/P2 cursor at all.
            cursorFlat = cursorFlat + 1
            S.cursorEngineDraw = (S.cursorEngineDraw or 0) + 1
            local keepGrid = nil
            if cursorLendGrid ~= nil then keepGrid = cursorLendGrid() end
            local ok, err = pcall(fn, ...)
            if keepGrid ~= nil then start.t_grid = keepGrid end
            S.cursorEngineDraw = S.cursorEngineDraw - 1
            cursorFlat = cursorFlat - 1
            -- Soft-fail: a bad motif.cursor.scale (e.g. a plain number instead
            -- of {x,y}) used to kill the whole select screen from here.  Log
            -- once and keep the screen alive.
            if not ok then
                if not cursorFailLogged then
                    cursorFailLogged = true
                    dbg("f_drawCursor failed: " .. tostring(err))
                    plog("f_drawCursor failed: " .. tostring(err))
                end
            end
        end
        cursorWrapOf[fn] = wrapped
        cursorIsWrapper[wrapped] = true
    end
    start[name] = wrapped
end

-- both entry points exist per style: the engine one and the sliding/carousel one
local function f_flattenCursors()
    f_flattenCursor("f_drawCursor")
    f_flattenCursor("f_drawNewCursor")
end

local function f_applyStyle(name)
    local rec = styles[name]
    if rec == nil or rec.ok ~= true then
        return false, (rec ~= nil and rec.err) or "style '" .. tostring(name) .. "' is not loaded"
    end
    if type(start) ~= "table" then return false, "no start table" end

    plog("apply " .. tostring(name) .. " from " .. tostring(activeStyle))
    S.warmForcedFor = nil
    selectScreenStyle = name
    activeStyle = name

    -- every style sizes its grid from the motif's own column count: sliding
    -- then writes back the widened one, and the other styles keep it as is
    Env.f_applySelectCols(engine)
    Env.f_applySelectRows(engine)

    -- Drop any native (or sliding) f_selGrid wrapper BEFORE a style rebuilds its
    -- roster.  Native's cellMap maps display slots -> characters and hides
    -- select.def `newline` separators; building the carousel/sliding grid
    -- through that resolver packs every character onto a single row.  The
    -- engine snapshot is the pristine reader of main.t_selGrid.
    if type(engine) == "table" and type(engine.fns) == "table" then
        if type(engine.fns.f_selGrid) == "function" then
            start.f_selGrid = engine.fns.f_selGrid
        end
        if type(engine.fns.f_slotSelected) == "function" then
            start.f_slotSelected = engine.fns.f_slotSelected
        end
    end

    -- the grid is rebuilt from the current roster, so a screenpack switch or a
    -- select.def edit is picked up the next time the style is applied.  The
    -- style's own grid goes back into start.t_grid FIRST: its initialiser must
    -- not find another style's grid there (the native one has its own size and
    -- layout), and only a module that really replaces it (sliding compacts the
    -- roster) is recorded as rebuilt.
    local grid = rec.grid or rec.snap.grid
    if grid ~= nil then start.t_grid = grid end
    local rebuiltGrid = nil
    if rec.initFn ~= nil then
        local okInit, initErr = pcall(rec.initFn)
        if not okInit then
            dbg("init of '" .. name .. "' failed: " .. tostring(initErr))
        elseif start.t_grid ~= grid then
            rebuiltGrid = start.t_grid
        end
    end

    for _, k in ipairs(STYLE_FNS) do
        start[k] = rec.snap.fns[k]
    end
    -- the stage module owns the stage screen; the style records never saw it
    -- (it loads after them), so its two functions are put back on top
    if stageFns ~= nil then
        for k, v in pairs(stageFns) do start[k] = v end
    end
    -- a style that decorates the engine's own list (native) installs it here
    if rec.drawFn ~= nil then start.f_updateDrawList = rec.drawFn end
    if name == "classic" and Ntv.f_nativeInstallResolvers ~= nil then
        Ntv.f_nativeInstallResolvers()
    end
    -- a style whose initialiser rebuilds its grid (sliding compacts the roster)
    -- must keep that grid: the one captured at load time is stale as soon as
    -- the roster or the screenpack changes
    if rebuiltGrid ~= nil then rec.grid = rebuiltGrid end
    grid = rec.grid or rec.snap.grid
    if grid ~= nil then start.t_grid = grid end
    -- native owns its rect (position and grid size come from its own config)
    if rec.applyRect ~= nil then
        rec.applyRect(grid)
    else
        Env.f_applySelectPos(rec.snap)
    end
    -- the style just installed its own cursor draw: keep the icon flat
    f_flattenCursors()
    appliedMotif = motif

    dbg("style -> " .. name)
    return true
end

-- The style modules only ever install themselves once, at load.  Anything that
-- replaces start.f_updateDrawList afterwards (another module, a screenpack
-- switch, a reload of the scripts) is undone here, on the first frame of every
-- real select screen.
if type(hook) == "table" and type(hook.add) == "function" then
    pcall(hook.add, "start.f_selectScreen", "selectConfigStyle", function()
        if f_reapplyOnNewMotif ~= nil then f_reapplyOnNewMotif() end
        S.bootFrames = (S.bootFrames or 0) + 1
        if S.bootFrames <= 3 and type(selectBootLog) == "function" then
            local info = type(motif) == "table" and motif.select_info or nil
            local g = type(start) == "table" and start.t_grid or nil
            selectBootLog(string.format("FRAME %d style=%s proj=%s pos=%s,%s rows=%s cols=%s grid=%s,%s roster=%s",
                S.bootFrames, tostring(activeStyle), tostring(cfg.cellProjection),
                tostring(info and info.pos and info.pos[1]), tostring(info and info.pos and info.pos[2]),
                tostring(info and info.rows), tostring(info and info.columns),
                tostring(type(g) == "table" and #g or 0),
                tostring(type(g) == "table" and type(g[1]) == "table" and #g[1] or 0),
                tostring(type(main) == "table" and type(main.t_selGrid) == "table" and #main.t_selGrid or 0)))
        end
        local rec = styles[activeStyle]
        if rec == nil or rec.snap == nil then return end
        local wantDraw = rec.drawFn or rec.snap.fns.f_updateDrawList
            or rec.snap.fns.updateDrawList
        local wantMove = rec.snap.fns.f_cellMovement
        local drawOk = (start.f_updateDrawList == wantDraw)
        local moveOk = (wantMove == nil) or (start.f_cellMovement == wantMove)
        -- Sliding draws through newUpdateDrawList from its own hook; its
        -- updateDrawList is intentionally a no-op.  Only re-apply when the
        -- movement function was stolen -- and even then, reinstall the
        -- functions WITHOUT calling initFn (a full re-init every frame was
        -- the Cell Projection lag regression).
        if not drawOk or not moveOk then
            plog("watcher soft-reinstall style=" .. tostring(activeStyle))
            for _, k in ipairs(STYLE_FNS) do
                if rec.snap.fns[k] ~= nil then start[k] = rec.snap.fns[k] end
            end
            if stageFns ~= nil then
                for k, v in pairs(stageFns) do start[k] = v end
            end
            if rec.drawFn ~= nil then start.f_updateDrawList = rec.drawFn end
            f_flattenCursors()
        else
            f_flattenCursors()
        end
        -- Opening the select screen can restore motif.select_info from the
        -- screenpack (pos/rows/columns), throwing away the native rect set at
        -- module load.  Editing a panel value implicitly reapplied it, which
        -- is why any edit "fixed" the screen.  Reapply once on mismatch.
        if activeStyle == "classic" and type(motif) == "table"
           and type(motif.select_info) == "table" then
            local info = motif.select_info
            local p = (type(Ntv.f_nativePlayers) == "function" and Ntv.f_nativePlayers()) or nil
            local pos = p and p.main and p.main.pos
            local rows, cols = Ntv.f_nativeShape()
            local mismatch = (tonumber(info.rows) ~= rows) or (tonumber(info.columns) ~= cols)
            -- On a fresh boot with no JSON the native grid can be built before
            -- the roster exists and stay empty; rebuild it once cells appear.
            local g = type(start) == "table" and start.t_grid or nil
            if type(g) ~= "table" or type(g[1]) ~= "table" or #g[1] < cols then
                mismatch = true
            end
            if type(pos) == "table" and type(info.pos) == "table" then
                if tonumber(info.pos[1]) ~= tonumber(pos[1])
                   or tonumber(info.pos[2]) ~= tonumber(pos[2]) then
                    mismatch = true
                end
            end
            if mismatch then Ntv.f_nativeActivate() end
        end
        if activeStyle == "classic" and Ntv.f_nativeInstallResolvers ~= nil then
            Ntv.f_nativeInstallResolvers()
        end
    end)
end

-- ------------------------------------------------------------------ preview --
local function f_selectBgDef()
    if type(motif) ~= "table" then return nil end
    local def = motif.selectbgdef
    -- BGDef comes straight from the engine's motif loader, so it can be a table
    -- or an opaque handle; only a missing one means "no select background here".
    if type(def) ~= "table" or def.BGDef == nil then return nil end
    return def
end

-- The engine creates the per-side select tables in start.f_selectReset, which
-- only runs when the real select screen is opened.  The carousel (and the
-- sliding module) index them on the very first frame, so on a freshly booted
-- game every preview draw aborted at start.p[side].t_selected.  Nothing here
-- carries state the engine needs: the reset replaces all of it on entry.
local function f_seedSelectState()
    if type(start) ~= "table" then return end
    if type(start.p) ~= "table" then start.p = {{}, {}} end
    for side = 1, 2 do
        local p = start.p[side]
        if type(p) ~= "table" then
            p = {}
            start.p[side] = p
        end
        if type(p.t_selected) ~= "table" then p.t_selected = {} end
        if type(p.t_cursor) ~= "table" then p.t_cursor = {} end
        if type(p.t_selCmd) ~= "table" then p.t_selCmd = {} end
        if type(p.t_selTemp) ~= "table" then p.t_selTemp = {} end
    end
end

-- The engine flushes Lua draws in three buckets (0, 1, 2) and every Draw only
-- paints when the object's own layerno equals the bucket it was queued into:
-- the layer argument of textImgDraw/animDraw/rectDraw is a filter, not an
-- override, so a sprite left on layerno 0 queued for layer 2 draws nothing.
-- The select background's front layers sit on bucket 1, hence the menu has to
-- actually move to bucket 2.  Each motif node keeps the configured layer in its
-- own `layerno` field, so that doubles as the base to restore on the way out.
local function f_walkLayerno(node, to, seen)
    local base = tonumber(node.layerno)
    if base ~= nil then
        local layer = to(base)
        if node.TextSpriteData ~= nil then pcall(textImgSetLayerno, node.TextSpriteData, layer) end
        if node.AnimData ~= nil then pcall(animSetLayerno, node.AnimData, layer) end
        if node.RectData ~= nil then pcall(rectSetLayerno, node.RectData, layer) end
    end
    for _, v in pairs(node) do
        if type(v) == "table" and not seen[v] then
            seen[v] = true
            f_walkLayerno(v, to, seen)
        end
    end
end

local function f_liftMenu(sec, restore)
    if type(sec) ~= "table" then return end
    local seen = {[sec] = true}
    local to = function(base) return restore and base or S.panelConfig.layer end
    f_walkLayerno(sec, to, seen)
    -- the credits line is drawn by the engine menu from outside the section
    if type(motif) == "table" and type(motif.attract_mode) == "table"
       and type(motif.attract_mode.credits) == "table" then
        f_walkLayerno(motif.attract_mode.credits, to, seen)
    end
end

-- Every style only draws a side that is still choosing, and the panel is not a
-- real match, so the flags are pushed aside for the call and put back right
-- after it.  The results are returned because the sliding style builds a draw
-- list instead of painting straight to the screen.
local function f_withBothSides(fn)
    if type(start) ~= "table" or type(start.p) ~= "table" then return false, nil end
    if type(fn) ~= "function" then fn = start.f_updateDrawList end
    local keep = {{}, {}}
    for side = 1, 2 do
        local p = start.p[side]
        if type(p) == "table" then
            keep[side].teamEnd = p.teamEnd
            keep[side].selEnd = p.selEnd
            keep[side].has = true
            p.teamEnd = true
            p.selEnd = false
        end
    end
    local keepCpu2, hadCpu = nil, false
    if type(main.cpuSide) == "table" then
        keepCpu2 = main.cpuSide[2]
        hadCpu = true
        main.cpuSide[2] = false
    end

    local ok, a = pcall(fn)

    if hadCpu then main.cpuSide[2] = keepCpu2 end
    for side = 1, 2 do
        if keep[side].has then
            start.p[side].teamEnd = keep[side].teamEnd
            start.p[side].selEnd = keep[side].selEnd
        end
    end
    return ok, a
end

local function f_drawListPreview(list)
    if type(list) ~= "table" then return end
    for _, item in ipairs(list) do
        if item ~= nil and item.anim ~= nil then
            animUpdate(item.anim)
        end
    end
    if type(batchDraw) == "function" then
        pcall(batchDraw, list)
    end
end

-- The engine's stage screen has no list: it paints the portrait box, one stage
-- portrait and the stage name, all placed by [Select Info] stage.*.  start.lua
-- keeps the stage cursor in locals, so the preview shows the first stage of the
-- list (the cell a player reaches first) and falls back to the RANDOM box when
-- the roster has no stages.
local function f_drawNativeStage()
    local info = type(motif) == "table" and motif.select_info or nil
    local stage = type(info) == "table" and info.stage or nil
    if type(stage) ~= "table" then return end
    local art = type(stage.portrait) == "table" and stage.portrait or nil

    -- the box and the RANDOM picture are positioned by the motif loader, so the
    -- engine draws them without coordinates and the preview does the same
    if art ~= nil and type(art.bg) == "table" and art.bg.AnimData ~= nil then
        pcall(main.f_animPosDraw, art.bg.AnimData)
    end

    local list = type(main.t_selectableStages) == "table" and main.t_selectableStages or {}
    local ref = tonumber(list[1])
    local st = nil
    if ref ~= nil and type(main.t_selStages) == "table" then st = main.t_selStages[ref] end

    local anim, isStage = nil, false
    if st ~= nil then
        if st.anim_data == nil and not st.anim_data_ready then
            -- portraits are decoded in the background: asking once per frame
            -- costs nothing after they are ready and makes the preview fill in
            pcall(main.f_preloadBoostStage, ref)
            pcall(main.f_materializeStagePortrait, ref)
        end
        anim, isStage = st.anim_data, st.anim_data ~= nil
        if anim == nil and art ~= nil and type(art.loading) == "table" then
            anim = art.loading.AnimData
        end
    end
    if anim == nil and art ~= nil and type(art.random) == "table" then
        local originalRandom = stageMotifOriginal and stageMotifOriginal.portrait
            and stageMotifOriginal.portrait.random or nil
        anim = art.random.AnimData
            or (type(originalRandom) == "table" and originalRandom.AnimData)
    end

    if anim ~= nil then
        if isStage then
            local pos = type(stage.pos) == "table" and stage.pos or {}
            local off = type(art.offset) == "table" and art.offset or {}
            local x = (tonumber(pos[1]) or 0) + (tonumber(off[1]) or 0)
            local y = (tonumber(pos[2]) or 0) + (tonumber(off[2]) or 0)
            pcall(main.f_animPosDraw, anim, x, y)
        else
            pcall(main.f_animPosDraw, anim)
        end
    end

    -- In the live game the marker requires a multi-stage slot. In the options
    -- preview, also show it on the displayed slot so its placement can be tuned.
    do
        local slotCfg = type(art) == "table" and art.slot or nil
        local slots = type(main.t_selectableStageSlots) == "table"
            and main.t_selectableStageSlots or nil
        local firstGroup = type(slots) == "table" and slots[1] or nil
        local preview = rawget(_G, "selectConfigPanelOpen") == true
        if preview or (type(firstGroup) == "table"
           and type(firstGroup.available) == "table"
           and #firstGroup.available > 1) then
            local api = f_stageApi()
            if api ~= nil and type(api.previewNativeSlot) == "function" then
                local okS, errS = pcall(api.previewNativeSlot)
            elseif type(slotCfg) == "table" and slotCfg.AnimData ~= nil then
                pcall(main.f_animPosDraw, slotCfg.AnimData)
            end
        end
    end

    -- the name the engine would show for that cell.  TextSpriteData is a
    -- userdata handle, not a table, so the check is only "did the motif build
    -- the sprite".
    local label = type(stage.active) == "table" and stage.active.TextSpriteData or nil
    if label ~= nil and type(textImgDraw) == "function" then
        local text = nil
        if st ~= nil and type(stage.text) == "string"
           and type(main.f_formatBySpec) == "function" then
            text = main.f_formatBySpec(stage.text, {i = 1, s = st.name})
        elseif st ~= nil then
            text = st.name
        elseif st == nil and type(stage.random) == "table" then
            text = stage.random.text
        end
        if text ~= nil and type(textImgSetText) == "function" then
            if type(textImgReset) == "function" then pcall(textImgReset, label) end
            pcall(textImgSetText, label, text)
            pcall(textImgDraw, label)
        end
    end
end

-- Category = Stages swaps the character grid for the stage screen, and the
-- style that owns the backdrop is the one recorded in "Select screen style"
-- (the same rule as the character side).  The
-- carousel module owns its drawing and its own init, so the panel only asks
-- previewDraw; native is reproduced here because the engine draws it inline in
-- start.f_selectScreen.  f_stageStyleShown is defined with the stage helpers.
local f_stageStyleShown
-- Host-side fallback when the stage module's previewDraw returns nothing.
-- Reads the same [Stage Sliding] numbers the panel edits so pos / spacing /
-- scale / slot icon all match the rows.
local function f_hostCfgNum(api, key, def)
    if api ~= nil and type(api.setting) == "function" then
        local v = api.setting(key)
        if v ~= nil and tostring(v) ~= "" then
            local n = tonumber(v)
            if n ~= nil then return n end
            -- "a,b" pair: return first number
            local a = tostring(v):match("([%-%d%.]+)")
            if a ~= nil then return tonumber(a) or def end
        end
    end
    return def
end

local function f_hostCfgPair(api, key, defX, defY)
    local dx, dy = defX, defY
    if api ~= nil and type(api.setting) == "function" then
        local v = api.setting(key)
        if v ~= nil and tostring(v) ~= "" then
            local a, b = tostring(v):match("([%-%d%.]+)%s*,%s*([%-%d%.]+)")
            if a ~= nil then dx = tonumber(a) or dx end
            if b ~= nil then dy = tonumber(b) or dy end
        end
    end
    return dx, dy
end

-- Cached sliding cursor for the host fallback (SelectOptions.sff group 0).
S._hostStageCursorSff = S._hostStageCursorSff or nil
S._hostStageCursorAnim = S._hostStageCursorAnim or nil
S._hostStageCursorTried = S._hostStageCursorTried or false

local function f_hostDrawStageSlidingCursor(x, y, api)
    if type(x) ~= "number" or type(y) ~= "number" then return end
    if type(main) ~= "table" or type(main.f_animPosDraw) ~= "function" then return end
    local anim = S._hostStageCursorAnim
    if anim == nil and not S._hostStageCursorTried then
        S._hostStageCursorTried = true
        if type(sffNew) == "function" and type(animNew) == "function" then
            local path = "external/mods/SelectOptions.sff"
            -- try next to this module first
            local modDir = rawget(_G, "__selectOptionsModDir")
            if type(modDir) == "string" and modDir ~= "" then
                path = modDir .. "SelectOptions.sff"
            end
            local ok, sff = pcall(sffNew, path)
            if not ok or sff == nil then
                ok, sff = pcall(sffNew, "external/mods/SelectOptions/SelectOptions.sff")
            end
            if ok and sff ~= nil then
                local ticks = math.max(1, math.floor(f_hostCfgNum(api, "stage.sliding.cursor.time", 8)))
                local air = "Loopstart\n0,0, 0,0, " .. ticks
                    .. "\n0,1, 0,0, " .. ticks
                    .. "\n0,2, 0,0, " .. ticks
                local ok2, a = pcall(animNew, sff, air)
                if ok2 and a ~= nil then
                    S._hostStageCursorSff = sff
                    S._hostStageCursorAnim = a
                    anim = a
                end
            end
        end
    end
    if anim == nil then return end
    -- draw above stage portraits (pack uses layerno 2)
    if type(animSetLayerno) == "function" then
        local art = motif and motif.select_info and motif.select_info.stage
                and motif.select_info.stage.portrait
        pcall(animSetLayerno, anim, tonumber(art and art.layerno) or 2)
    end
    if type(animSetLocalcoord) == "function" then
        pcall(animSetLocalcoord, anim, 1280, 720)
    end
    local k = f_hostCfgNum(api, "stage.sliding.cursor.scale", 1)
    if type(animSetScale) == "function" then pcall(animSetScale, anim, k, k) end
    local cx, cy = f_hostCfgPair(api, "stage.sliding.cursor.pos", -42, -2)
    if type(animUpdate) == "function" then pcall(animUpdate, anim) end
    pcall(main.f_animPosDraw, anim, x + cx, y + cy)
end

local function f_hostDrawStageGridPreview(shown)
    if type(main) ~= "table" or type(main.f_animPosDraw) ~= "function" then return false end
    local api = f_stageApi()
    -- Prefer live cfg: ask the module to re-read so panel edits apply this frame
    if api ~= nil and type(api.reload) == "function" then
        pcall(api.reload)
    end

    local list = type(main.t_selectableStages) == "table" and main.t_selectableStages or {}
    if #list == 0 and type(main.t_selStages) == "table" then
        for i, st in pairs(main.t_selStages) do
            local n = tonumber(i)
            if n ~= nil and type(st) == "table" then list[#list + 1] = n end
        end
        table.sort(list)
        if #list > 0 then main.t_selectableStages = list end
    end
    -- Build one cell per select.def SLOT (not per stage).  A multi-stage
    -- slot { a, b, c } contributes a single cell showing available[slot].
    local RANDOM = -1
    local roster = {RANDOM}
    local slots = type(main.t_selectableStageSlots) == "table" and main.t_selectableStageSlots or nil
    if type(slots) == "table" and #slots > 0 then
        for _, group in ipairs(slots) do
            if type(group) == "table" and type(group.available) == "table" and #group.available > 0 then
                local si = tonumber(group.slot) or 1
                local ref = group.available[si] or group.available[1]
                if ref ~= nil then roster[#roster + 1] = ref end
            end
        end
    end
    -- Fallback only when the engine has never built slots (panel opened before
    -- stage select): one cell per flat stage entry.
    if #roster <= 1 then
        for _, ref in ipairs(list) do roster[#roster + 1] = ref end
    end
    if #roster <= 1 then return false end

    local info = type(motif) == "table" and motif.select_info or nil
    local stg = type(info) == "table" and info.stage or nil
    local art = type(stg) == "table" and stg.portrait or nil

    local posX, posY = f_hostCfgPair(api, "stage.sliding.pos", 285, 200)
    local right = math.max(0, math.floor(f_hostCfgNum(api, "stage.sliding.right", 2)))
    local down  = math.max(0, math.floor(f_hostCfgNum(api, "stage.sliding.down", 2)))
    local pitchX = f_hostCfgNum(api, "stage.sliding.spacing.x", 240)
    local pitchY = f_hostCfgNum(api, "stage.sliding.spacing.y", 100)
    local scale  = f_hostCfgNum(api, "stage.sliding.portrait.scale", 1)
    if scale <= 0 then scale = 1 end
    local offX, offY = f_hostCfgPair(api, "stage.sliding.portrait.pos", 0, 0)

    -- direction: "right" grows columns (window height fixed); "down" grows rows
    local dirRaw = ""
    if api ~= nil and type(api.setting) == "function" then
        dirRaw = string.lower(tostring(api.setting("stage.sliding.direction") or ""))
    end
    local dirRight = (dirRaw:find("right", 1, true) or dirRaw:find("horizontal", 1, true)
        or dirRaw:find("columns", 1, true)) and true or false

    -- order: "up" fills a column first; otherwise fills a row first (left)
    local ordRaw = ""
    if api ~= nil and type(api.setting) == "function" then
        ordRaw = string.lower(tostring(api.setting("stage.sliding.order") or ""))
    end
    local orderUp = (ordRaw:find("up", 1, true) or ordRaw:find("vertical", 1, true)
        or ordRaw:find("column", 1, true)) and true or false

    local winW = right + 1
    local winH = down + 1
    local n = #roster
    local totalCols, totalRows
    if dirRight then
        totalRows = winH
        totalCols = math.max(1, math.ceil(n / winH))
    else
        totalCols = winW
        totalRows = math.max(1, math.ceil(n / winW))
    end
    -- preview shows the walking window from the origin (cursor on first cell)
    local viewCols = winW
    local viewRows = winH

    local lc = type(motif) == "table" and motif.info and motif.info.localcoord
    local lw = (type(lc) == "table" and tonumber(lc[1])) or 1280
    local lh = (type(lc) == "table" and tonumber(lc[2])) or 720

    local function indexAt(cx, cy)
        if cx < 0 or cy < 0 or cx >= totalCols or cy >= totalRows then return nil end
        local i
        if orderUp then
            i = cx * totalRows + cy + 1
        else
            i = cy * totalCols + cx + 1
        end
        if i < 1 or i > n then return nil end
        return i
    end

    local drawn = 0
    local firstX, firstY = nil, nil

    for cy = 0, viewRows - 1 do
        for cx = 0, viewCols - 1 do
            local i = indexAt(cx, cy)
            if i ~= nil then
                local ref = roster[i]
                local x = posX + cx * pitchX + offX
                local y = posY + cy * pitchY + offY
                if firstX == nil then firstX, firstY = x, y end

                local anim = nil
                local st = nil
                if ref == RANDOM then
                    -- screenpack random cell (spr 111,0 on ikemen1)
                    local rnd = type(art) == "table" and art.random or nil
                    local originalRandom = stageMotifOriginal
                        and stageMotifOriginal.portrait
                        and stageMotifOriginal.portrait.random or nil
                    anim = (type(rnd) == "table" and rnd.AnimData)
                        or (type(originalRandom) == "table" and originalRandom.AnimData)
                    if anim == nil and type(stg) == "table" and type(stg.random) == "table" then
                        anim = stg.random.AnimData
                    end
                    -- carousel hide-path nils AnimData; rebuild from spr
                    if anim == nil and type(rnd) == "table" and type(animNew) == "function" then
                        local spr = motif and motif.files and motif.files.spr_data or nil
                        local sg, sn = 111, 0
                        if type(rnd.spr) == "table" then
                            sg = tonumber(rnd.spr[1]) or sg
                            sn = tonumber(rnd.spr[2]) or sn
                        end
                        if spr ~= nil then
                            local okA, a = pcall(animNew, spr, string.format("%d,%d, 0,0, -1", sg, sn))
                            if okA and a ~= nil then
                                anim = a
                                rnd.AnimData = a
                                local originalBox = stageMotifOriginal
                                    and stageMotifOriginal.portrait
                                    and stageMotifOriginal.portrait.random or rnd
                                if type(animSetPos) == "function" then
                                    local offset = originalBox and originalBox.offset
                                    pcall(animSetPos, a,
                                        tonumber(offset and offset[1]) or 0,
                                        tonumber(offset and offset[2]) or 0)
                                end
                            end
                        end
                    end
                    if anim ~= nil and type(animSetScale) == "function" then
                        local bx, by = 1, 1
                        local randomBox = type(rnd) == "table" and rnd or originalRandom
                        if type(randomBox) == "table" and type(randomBox.scale) == "table" then
                            bx = tonumber(randomBox.scale[1]) or 1
                            by = tonumber(randomBox.scale[2]) or bx
                        end
                        pcall(animSetScale, anim, bx * scale, by * scale)
                    end
                else
                    st = type(main.t_selStages) == "table" and main.t_selStages[ref] or nil
                    if type(st) == "table" then
                        if (st.anim_data == nil or not st.anim_data_ready)
                           and type(main.f_materializeStagePortrait) == "function" then
                            pcall(main.f_materializeStagePortrait, ref)
                        end
                        if type(main.f_preloadBoostStage) == "function" then
                            pcall(main.f_preloadBoostStage, ref)
                        end
                        anim = st.anim_data
                        if anim == nil and type(art) == "table" and type(art.loading) == "table" then
                            anim = art.loading.AnimData
                        end
                        if anim ~= nil and type(animSetScale) == "function" then
                            local bx, by = f_hostCfgPair(api, "stage.portrait.scale", 0.25, 0.25)
                            if type(art) == "table" and type(art.scale) == "table" then
                                bx = tonumber(art.scale[1]) or bx
                                by = tonumber(art.scale[2]) or bx
                            end
                            local motLC = lw
                            local stageLC = tonumber(st.localcoord) or motLC
                            if stageLC <= 0 then stageLC = motLC end
                            local mul = (tonumber(st.portraitscale) or 1) * motLC / stageLC
                            pcall(animSetScale, anim, bx * mul * scale, by * mul * scale)
                        end
                    end
                end

                if anim ~= nil then
                    if type(animSetWindow) == "function" then
                        pcall(animSetWindow, anim, 0, 0, lw, lh)
                    end
                    if ref == RANDOM then
                        local originalRandom = stageMotifOriginal
                            and stageMotifOriginal.portrait
                            and stageMotifOriginal.portrait.random or nil
                        local randomBox = type(art) == "table" and art.random or originalRandom
                        local randomOffset = type(randomBox) == "table"
                            and randomBox.offset or nil
                        local portraitOffset = type(art) == "table" and art.offset or nil
                        local randomX, randomY = f_hostCfgPair(api, "stage.sliding.random.pos", 0, 0)
                        if type(animSetPos) == "function" then
                            pcall(animSetPos, anim,
                                x + offX + randomX
                                    + (tonumber(randomOffset and randomOffset[1]) or 0)
                                    - (tonumber(portraitOffset and portraitOffset[1]) or 0),
                                y + offY + randomY
                                    + (tonumber(randomOffset and randomOffset[2]) or 0)
                                    - (tonumber(portraitOffset and portraitOffset[2]) or 0))
                        end
                        pcall(main.f_animPosDraw, anim)
                    else
                        pcall(main.f_animPosDraw, anim, x, y)
                    end
                    drawn = drawn + 1
                end
            end
        end
    end

    -- cursor on first cell (RANDOM)
    if firstX ~= nil then
        pcall(f_hostDrawStageSlidingCursor, firstX, firstY, api)
    end
    return drawn > 0
end

local function f_drawStagePreview()
    local api = f_stageApi()
    local shown = f_stageStyleShown()
    -- Seed selectable stages when the panel opens before the engine has built
    -- the stage list (character select only materialises it on the stage
    -- screen).  Without this previewDraw returns false every frame.
    if type(main) == "table"
       and (type(main.t_selectableStages) ~= "table" or #main.t_selectableStages == 0)
       and type(main.t_selStages) == "table" then
        local built = {}
        for i, st in pairs(main.t_selStages) do
            local n = tonumber(i)
            if n ~= nil and type(st) == "table" then built[#built + 1] = n end
        end
        table.sort(built)
        if #built > 0 then
            main.t_selectableStages = built
            plog("seeded t_selectableStages count=" .. tostring(#built))
        end
    end
    -- Sliding/carousel stage grids are built from t_selectableStageSlots (one
    -- menu position per select.def slot).  The character-select path never
    -- builds that table, so the panel preview would draw nothing until the
    -- player had opened the real stage screen once.  Synthesize a 1:1 slot
    -- list from t_selectableStages when the engine has not done it yet.
    if type(main) == "table"
       and (type(main.t_selectableStageSlots) ~= "table" or #main.t_selectableStageSlots == 0) then
        -- Prefer the engine's own builder so multi-stage slot { } groups from
        -- select.def are preserved; 1:1 seeding is only the last resort.
        if type(main.f_updateSelectableStages) == "function" then
            pcall(main.f_updateSelectableStages)
        elseif type(start) == "table" and type(start.f_updateSelectableStages) == "function" then
            pcall(start.f_updateSelectableStages)
        end
        if (type(main.t_selectableStageSlots) ~= "table" or #main.t_selectableStageSlots == 0)
           and type(main.t_selectableStages) == "table" and #main.t_selectableStages > 0 then
            local slots = {}
            for _, ref in ipairs(main.t_selectableStages) do
                slots[#slots + 1] = {available = {ref}, slot = 1}
            end
            main.t_selectableStageSlots = slots
            plog("seeded t_selectableStageSlots 1:1 count=" .. tostring(#slots))
        end
    end
    if shown == "carousel" or shown == "sliding" then
        local drew = false
        if api ~= nil and type(api.previewDraw) == "function" then
            local ok, drawn = pcall(api.previewDraw, shown)
            if ok and drawn then drew = true end
            if not ok then
                dbg("stage " .. tostring(shown) .. " preview failed: " .. tostring(drawn))
                plog("stage previewDraw error: " .. tostring(drawn))
            elseif not drawn then
                dbg("stage " .. tostring(shown) .. " previewDraw returned false")
                plog("stage previewDraw=false stages="
                    .. tostring(type(main) == "table" and type(main.t_selectableStages) == "table"
                        and #main.t_selectableStages or 0))
            end
        else
            dbg("stage preview: api missing for style=" .. tostring(shown))
            plog("stage preview: api=nil style=" .. tostring(shown))
        end
        -- Host fallback: the isolated stage module can init/draw on the real
        -- stage screen but still return false here (panel is on char select).
        -- Paint a simple grid so the user can at least see and tune stages.
        if not drew then
            local okH, didH = pcall(f_hostDrawStageGridPreview, shown)
            if okH and didH then
                drew = true
                plog("stage host fallback grid drew style=" .. tostring(shown))
            elseif not okH then
                plog("stage host fallback error: " .. tostring(didH))
            end
        end
        if shown == "sliding" and api ~= nil
           and type(api.previewSlidingSlot) == "function" then
            local okSlot, slotErr = pcall(api.previewSlidingSlot)
            if not okSlot then plog("stage sliding slot preview error: " .. tostring(slotErr)) end
        end
        return true
    end
    -- Native / classic stage block
    local drawFn = f_drawNativeStage
    local ok, err
    if api ~= nil and type(api.previewNative) == "function" then
        ok, err = pcall(api.previewNative, drawFn, shown)
    else
        ok, err = pcall(drawFn)
    end
    if not ok then dbg("native stage preview failed: " .. tostring(err)) end
    return ok
end

-- The panel background is the style named by "Select screen style", so the rows
-- being edited are always the ones on screen and switching the style repaints
-- the backdrop.  The engine only switches over when the panel closes
-- (panel.f_commitStyle), so until then the shared state belongs to the style
-- that is really active: the grid it iterates (start.t_grid), the position the
-- native grid draws at (motif.select_info.pos) and the grid size
-- (columns/rows).  The preview lends the style it paints its own values for the
-- draw and puts everything back afterwards (errors included); otherwise the
-- grid of one style would be drawn with another style's layout, or parked far
-- away where this one paints nothing.
-- Building the native batch costs ~20ms (hundreds of engine transform lookups
-- plus 296 draw items).  The real select only does it when needUpdateDrawList
-- is raised, but the panel preview called it every frame.  Cache the preview
-- list and rebuild only when one of the values that feeds it actually changes.
local function f_nativePreviewSig()
    local parts = {}
    local function add(v)
        if type(v) == "table" then
            for i = 1, #v do parts[#parts + 1] = tostring(v[i]) end
        else
            parts[#parts + 1] = tostring(v)
        end
    end
    local p = Ntv.f_nativePlayers and Ntv.f_nativePlayers() or nil
    p = type(p) == "table" and p or {}
    add(p.main and p.main.pos)
    add(p.main and p.main.left)
    add(p.main and p.main.right)
    add(p.main and p.main.center)
    add(p.main and p.main.projcol)
    add(p.down and p.down.rows)
    local g = Ntv.f_nativeGeneral and Ntv.f_nativeGeneral() or nil
    g = type(g) == "table" and g or {}
    add(g.spacing)
    add(g.portrait and g.portrait.scale)
    add(g.portrait and g.portrait.pos)
    add(g.bg and g.bg.scale)
    add(g.cursor and g.cursor.scale)
    parts[#parts + 1] = tostring(cfg.cellProjection)
    if type(Ntv.f_nativeEmptyBoxes) == "function" then
        local se, mv = Ntv.f_nativeEmptyBoxes()
        parts[#parts + 1] = tostring(se) .. tostring(mv)
    end
    local info = type(motif) == "table" and motif.select_info or nil
    add(info and info.pos)
    add(info and info.rows)
    add(info and info.columns)
    return table.concat(parts, "|")
end

local function f_drawPreview()
    if type(start) ~= "table" then return end
    if f_reapplyOnNewMotif ~= nil then f_reapplyOnNewMotif() end
    f_seedSelectState()
    if f_isStages() then return f_drawStagePreview() end
    local name = f_customStyle()
    local rec = styles[name]
    if rec == nil or rec.ok ~= true then return end

    local keepGrid = start.t_grid
    local keepPos = nil
    local keepCols = nil
    local keepRows = nil
    if type(motif) == "table" and type(motif.select_info) == "table" then
        if type(motif.select_info.pos) == "table" then
            keepPos = {motif.select_info.pos[1], motif.select_info.pos[2]}
        end
        keepCols = motif.select_info.columns
        keepRows = motif.select_info.rows
    end

    -- Sliding: check rebuild against the grid THIS style will paint (rec.grid),
    -- not whatever start.t_grid the active style left behind.  Otherwise
    -- chars.order / direction changes either look already satisfied (when
    -- start.t_grid was just rebuilt by ApplyT) or never fire, and the next line
    -- would put the stale rec.grid back on screen.
    if name == "sliding" and type(rec.env) == "table"
       and type(rec.env.slideNeedsRebuild) == "function" then
        local prevGrid = start.t_grid
        if type(rec.grid) == "table" then start.t_grid = rec.grid end
        local okN, need = pcall(rec.env.slideNeedsRebuild)
        if okN and need == true and rec.initFn ~= nil then
            if pcall(rec.initFn) then
                rec.grid = start.t_grid
            end
        else
            start.t_grid = prevGrid
        end
    end

    local grid = rec.grid or rec.snap.grid
    if grid ~= nil then start.t_grid = grid end
    -- sliding sizes its panes from the column count: lend it the width of the
    -- grid being drawn, not whatever the active style left behind
    if grid ~= nil and type(grid[1]) == "table" and #grid[1] > 0 then
        Env.f_applySelectCols({selectCols = #grid[1]})
    elseif keepCols ~= nil then
        Env.f_applySelectCols(rec.snap)
    end

    -- native draws from its own rect, so the preview has to move the shared
    -- state to the position/size of the style it paints instead of the active
    -- style's snap.
    -- The visible shape is lent, not #grid: the native grid is padded with rows
    -- the engine never draws (see f_nativeGrid).
    local lendPos = nil
    if rec.applyRect ~= nil then
        local rows = rec.shape ~= nil and rec.shape[1] or (grid ~= nil and #grid) or nil
        local cols = rec.shape ~= nil and rec.shape[2] or nil
        if rows ~= nil then Env.f_applySelectRows({selectRows = rows}) end
        if cols ~= nil then Env.f_applySelectCols({selectCols = cols}) end
        if rec.lendPos ~= nil then lendPos = rec.lendPos() end
        if lendPos ~= nil then motif.select_info.pos = {lendPos[1], lendPos[2]} end
    else
        Env.f_applySelectPos(rec.snap)
    end

    -- Carousel and sliding both build a batch list from updateDrawList /
    -- newUpdateDrawList; the real select screen has the engine call batchDraw,
    -- but the panel background must do it itself.  Treating carousel as a
    -- special case that only called the function (and never painted the list)
    -- is why the carousel fan disappeared behind SELECT OPTIONS.
    -- While native is the active style it leaves a display->raw f_selGrid
    -- resolver on start.  Any other style previewed in the panel must not see
    -- it: the carousel builds its newline-separated roster through f_selGrid,
    -- and with the native resolver every cell maps to a character, collapsing
    -- all groups onto one row.  Lend the preview the engine's raw resolver for
    -- the whole draw (not just the warm-up), then put the native one back.
    local keepSel, keepSlot = nil, nil
    if activeStyle == "classic" and name ~= "classic" and type(rec.snap) == "table"
       and type(rec.snap.fns) == "table" then
        keepSel, keepSlot = start.f_selGrid, start.f_slotSelected
        if type(rec.snap.fns.f_selGrid) == "function" then
            start.f_selGrid = rec.snap.fns.f_selGrid
        end
        if type(rec.snap.fns.f_slotSelected) == "function" then
            start.f_slotSelected = rec.snap.fns.f_slotSelected
        end
    end

    local ok, err
    do
        local fn = rec.drawFn or rec.snap.fns.newUpdateDrawList or rec.snap.fns.updateDrawList
        if type(fn) == "function" then
            -- Make sure the carousel has a non-empty grid before the first
            -- preview frame (charSelectInitalize may have run before the roster
            -- existed).
            if name == "carousel" then pcall(f_warmStyle, "carousel") end
            -- The fake cursor at slot (1,1) is only for this panel preview; on
            -- the real select screen the engine must draw the P1/P2 cursor at
            -- the cell it is actually on.
            S.inPreview = true
            local drew, list
            if name == "classic" then
                local sig = f_nativePreviewSig()
                if S.previewNativeList ~= nil and S.previewNativeSig == sig
                   and S.previewNativeGrid == start.t_grid then
                    drew, list = true, S.previewNativeList
                else
                    drew, list = f_withBothSides(fn)
                    if drew then
                        S.previewNativeList = list
                        S.previewNativeSig = sig
                        S.previewNativeGrid = start.t_grid
                    end
                end
            else
                drew, list = f_withBothSides(fn)
            end
            if drew then
                ok, err = pcall(f_drawListPreview, list)
            else
                ok, err = false, list
            end
            S.inPreview = false
        end
    end
    if keepSel ~= nil then start.f_selGrid, start.f_slotSelected = keepSel, keepSlot end

    if (name == "classic" or name == "carousel" or name == "sliding")
        and type(Ntv.f_drawNativeSelectionPreview) == "function" then
        local okHud, hudErr = pcall(Ntv.f_drawNativeSelectionPreview)
        if not okHud then dbg("native selection preview failed: " .. tostring(hudErr)) end
    end

    start.t_grid = keepGrid
    if type(motif) == "table" and type(motif.select_info) == "table" then
        if keepPos ~= nil then motif.select_info.pos = keepPos end
        if keepCols ~= nil then motif.select_info.columns = keepCols end
        if keepRows ~= nil then motif.select_info.rows = keepRows end
    end
    return ok, err
end

-- The carousel derives its grid in charSelectInitalize, which reads
-- main.t_selGrid at load time.  If that happened before the roster was there,
-- the grid stays empty until the real select screen re-runs the initialiser.
local function f_warmStyle(name)
    local rec = styles[name or f_customStyle()]
    if rec == nil or rec.ok ~= true or rec.initFn == nil then return end
    local env = rec.env
    if type(env) ~= "table" then return end
    local rows = tonumber(env.numberOfRows)
    -- If this style is being previewed while native is (or was) the active
    -- style, its grid may have been built through the native cellMap resolver
    -- that hides select.def newlines — every group then sits on one row.
    -- Always force a rebuild with the engine's raw f_selGrid in that case.
    local force = (activeStyle == "classic" and name ~= "classic")
    -- A carousel built once before the roster/newline table was ready keeps a
    -- single-row grid forever, and the early return below would never fix it.
    -- A select.def with newline groups always has more than one row, so that
    -- state must force a rebuild.
    if name == "carousel" and (rows == nil or rows <= 1) then force = true end
    if rows ~= nil and rows > 0 and not force then return end
    if type(main.t_selGrid) ~= "table" or #main.t_selGrid == 0 then return end
    local keepSel, keepSlot = start.f_selGrid, start.f_slotSelected
    -- Prefer the pristine engine snapshot over the style's own snap: the
    -- style may have captured a dense/sliding wrapper at load time.
    local rawSel = rawget(_G, "selectConfigRawSelGrid")
    if type(rawSel) == "function" then
        start.f_selGrid = rawSel
    elseif type(engine) == "table" and type(engine.fns) == "table"
           and type(engine.fns.f_selGrid) == "function" then
        start.f_selGrid = engine.fns.f_selGrid
    elseif type(rec.snap) == "table" and type(rec.snap.fns) == "table"
           and type(rec.snap.fns.f_selGrid) == "function" then
        start.f_selGrid = rec.snap.fns.f_selGrid
    end
    if type(engine) == "table" and type(engine.fns) == "table"
       and type(engine.fns.f_slotSelected) == "function" then
        start.f_slotSelected = engine.fns.f_slotSelected
    elseif type(rec.snap) == "table" and type(rec.snap.fns) == "table"
           and type(rec.snap.fns.f_slotSelected) == "function" then
        start.f_slotSelected = rec.snap.fns.f_slotSelected
    end
    pcall(rec.initFn)
    start.f_selGrid, start.f_slotSelected = keepSel, keepSlot
end

-- ------------------------------------------------------ style box rows ----
-- The style modules parse their own sections of system.def into a global table
-- (carousel / sliding) and read that table back on every draw, so writing a
-- value into it shows up the next frame -- no reload, no restart.  Each row
-- below writes both the live table and the matching line of the def, so the
-- change is immediate on screen and still there after a restart.
-- ====================================================================
-- Carousel def module wrapper (keeps top-level local count under 200)
-- ====================================================================
local function f_carouselDefModule()
local CAROUSEL_DEF_NAME = "system.def"
local carDef = {path = nil, lines = {}, index = {}, gen = 0}
-- The native fallback reads the system.def of whatever screenpack is loaded,
-- not a hardcoded ikemen1 path.
local nativeDef = {path = f_activePackPath() or S.nativeDefPath,
    lines = {}, index = {}, loaded = false}

-- Bumped whenever the parsed [Cell Projection] table goes stale.  The cell
-- getters keep their own resolution cache and drop it by comparing this number,
-- so a panel edit is visible on the next frame without anyone having to reach
-- into the cache from here.
local function f_carCellsInvalidate()
    carDef.cells = nil
    carDef.gen = carDef.gen + 1
end

local function f_numText(n)
    n = tonumber(n)
    if n == nil then return "0" end
    local s = string.format("%.4f", n):gsub("0+$", ""):gsub("%.$", "")
    if s == "-0" or s == "" then s = "0" end
    return s
end

local function f_carDefPath()
    local lp = nil
    if type(cfg) == "table" and type(cfg.files) == "table" then
        lp = cfg.files.carousel or cfg.files.sliding
    end
    if type(lp) == "string" and lp ~= "" then
        local dir = lp:gsub("[\\/]", "/"):match("^(.*/)[^/]*$")
        if dir ~= nil then return dir .. CAROUSEL_DEF_NAME end
    end
    -- The unified package no longer sets file.carousel / file.sliding: the
    -- embedded styles read this same system.def, so that is the file the panel
    -- has to write back to.  Without this fallback carDef.path stayed nil and
    -- every save silently did nothing.
    if type(cfgPath) == "string" and cfgPath ~= "" then return cfgPath end
    if type(modDir) == "string" and modDir ~= "" then return modDir .. S.cfgName end
    return nil
end

-- section|key#occurrence -> line number, so a def that repeats a key in several
-- sections ([p1] and [p2] both have main.pos) can still be edited key by key.
local function f_carDefIndex(lines)
    local idx, counts, sec = {}, {}, nil
    for i, line in ipairs(lines) do
        local sn = line:match("^%s*%[%s*([^%]]+)%s*%]")
        if sn ~= nil then
            sec = f_trim(sn)
        elseif sec ~= nil and line:match("^%s*;") == nil then
            local rk = line:match("^([^=]+)=")
            if rk ~= nil then
                local key = f_trim(rk)
                local k = sec .. "|" .. key
                counts[k] = (counts[k] or 0) + 1
                idx[k .. "#" .. counts[k]] = i
            end
        end
    end
    return idx
end

local function f_carDefLoad(force)
    local path = f_carDefPath()
    if not force and carDef.path == path and type(carDef.lines) == "table" and #carDef.lines > 0 then
        return true
    end
    carDef.path = path
    carDef.lines = {}
    carDef.index = {}
    f_carCellsInvalidate()
    if carDef.path == nil or type(main.f_fileRead) ~= "function" then return false end
    local ok, raw = pcall(function() return main.f_fileRead(carDef.path, "r", true) end)
    if not ok or type(raw) ~= "string" then
        dbg("carousel def unreadable: " .. tostring(carDef.path))
        return false
    end
    local lines = {}
    for line in (raw .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
    if #lines > 0 and lines[#lines] == "" then table.remove(lines) end
    -- Drop stray lines that are neither blank, nor a section header, nor a
    -- comment, nor a "key = value" pair (e.g. bare numbers such as "4"/"54"
    -- that have been observed accumulating at EOF).  Otherwise they are kept by
    -- f_compactBlankLines and re-written on every save, piling up and breaking
    -- the parameter lines that follow.
    local cleaned = {}
    for _, ln in ipairs(lines) do
        local t = f_trim(ln)
        local keep = (t == "") or (t:sub(1, 1) == ";") or (t:match("^%[") ~= nil)
        if not keep and t:find("=", 1, true) ~= nil then
            local key = f_trim(t:match("^([^=]*)") or "")
            -- drop keys that are empty or start with a separator (garbage like
            -- ".pos = ..."), keeping only well-formed "name = value" pairs
            if key ~= "" and not key:match("^[%.%s]") then keep = true end
        end
        if keep then cleaned[#cleaned + 1] = ln end
    end
    lines = f_compactBlankLines(cleaned)
    carDef.lines = lines
    carDef.index = f_carDefIndex(lines)
    return true
end

local function f_nativeDefLoad(force)
    if nativeDef.loaded and not force then return true end
    nativeDef.path = f_activePackPath() or S.nativeDefPath
    nativeDef.lines = {}
    nativeDef.index = {}
    local raw = nil
    if type(main.f_fileRead) == "function" then
        local ok, data = pcall(function() return main.f_fileRead(nativeDef.path, "r", true) end)
        if ok then raw = data end
    end
    if type(raw) ~= "string" then
        local fh = io.open(nativeDef.path, "r")
        if fh ~= nil then raw = fh:read("*a"); fh:close() end
    end
    if type(raw) ~= "string" then
        nativeDef.loaded = false
        dbg("native system.def unreadable: " .. tostring(nativeDef.path))
        return false
    end
    local lines = {}
    for line in (raw .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
    if #lines > 0 and lines[#lines] == "" then table.remove(lines) end
    nativeDef.lines = lines
    nativeDef.index = f_carDefIndex(lines)
    nativeDef.loaded = true
    return true
end

-- A def value is one number, one word or a comma list: the same shape the motif
-- gives the screenpack keys, so a list becomes {x, y} and a lone value stays a
-- scalar.  Everything after ';' is a comment.
local function f_carDefValue(text)
    local rest = (text or ""):gsub(";.*$", "")
    local parts = {}
    for piece in (rest .. ","):gmatch("([^,]*),") do
        local s = f_trim(piece)
        if s ~= "" then parts[#parts + 1] = tonumber(s) or s end
    end
    if #parts == 0 then return nil end
    if #parts == 1 then return parts[1] end
    return parts
end

-- [Cell Projection] holds the native-shaped per-cell overrides the projected
-- styles draw with: cell.<col>-<row>.<param>, where col and row may be '*'.
-- Parsed into the motif's own layout (cells["*-0"] = {xangle = .., spacing =
-- {x, y}}) and cached until the def is re-read or edited.
local function f_carCellProj()
    if carDef.cells ~= nil then return carDef.cells end
    local cells = {}
    local inSec = false
    for _, line in ipairs(carDef.lines) do
        local sn = line:match("^%s*%[%s*([^%]]+)%s*%]")
        if sn ~= nil then
            inSec = (f_trim(sn) == "Cell Projection")
        elseif inSec and line:match("^%s*;") == nil then
            local rk, rv = line:match("^([^=]+)=(.*)$")
            if rk ~= nil then
                local slot, part = f_trim(rk):match("^cell%.(.+)%.(%w+)$")
                if slot ~= nil then
                    local o = cells[slot]
                    if o == nil then o = {} cells[slot] = o end
                    o[part] = f_carDefValue(rv)
                end
            end
        end
    end
    carDef.cells = cells
    return cells
end

local function f_carDefRead(tg)
    local doc = tg.native and nativeDef or carDef
    if tg.native and not f_nativeDefLoad() then return nil end
    local k = tg.section .. "|" .. tg.key .. "#" .. (tg.occ or 1)
    local ln = doc.index[k]
    if ln == nil then return nil end
    local rest = (doc.lines[ln] or ""):match("=(.*)$") or ""
    rest = rest:gsub(";.*$", "")
    if tg.comp == nil then return f_trim(rest) end
    local parts = {}
    for p in (rest .. ","):gmatch("(.-),") do parts[#parts + 1] = f_trim(p) end
    return parts[tg.comp]
end

-- Rewrite one value (or one comma component of it), keeping the indent and any
-- trailing comment of that line.  A key the file does not have yet is appended
-- to its section (creating the section at the end of the file when needed), so
-- rows backed by an empty section -- the Native ones -- start persisting on the
-- first edit instead of silently doing nothing.
local function f_carDefAppend(tg, text, doc)
    if type(tg) ~= "table" or type(tg.section) ~= "string" or tg.section == ""
       or type(tg.key) ~= "string" or tg.key == "" then
        return false
    end
    local secLine = nil
    for i, line in ipairs(doc.lines) do
        local sn = line:match("^%s*%[%s*([^%]]+)%s*%]")
        if sn ~= nil and f_trim(sn) == tg.section then secLine = i end
    end
    if secLine == nil then
        if #doc.lines > 0 and f_trim(doc.lines[#doc.lines]) ~= "" then
            doc.lines[#doc.lines + 1] = ""
        end
        doc.lines[#doc.lines + 1] = "[" .. tg.section .. "]"
        secLine = #doc.lines
    else
        -- Last real line of the section, skipping the comment block that closes
        -- it: those comments describe the next block ("Cell Projection = 0 uses
        -- these instead..."), so a new key written after them looks like it
        -- belongs to the following section while it is still read from this one.
        local at = secLine
        for i = secLine + 1, #doc.lines do
            if doc.lines[i]:match("^%s*%[") ~= nil then break end
            local t = f_trim(doc.lines[i])
            if t ~= "" and t:sub(1, 1) ~= ";" then at = i end
        end
        secLine = at
    end
    table.insert(doc.lines, secLine + 1, tg.key .. " = " .. text)
    doc.index = f_carDefIndex(doc.lines)
    if doc == carDef then f_carCellsInvalidate() end
    return true
end

local function f_carDefWrite(tg, valText, fillText)
    if type(tg) ~= "table" or type(tg.section) ~= "string" or tg.section == ""
       or type(tg.key) ~= "string" or tg.key == "" then
        return false
    end
    local doc = tg.native and nativeDef or carDef
    if tg.native and not f_nativeDefLoad() then return false end
    local k = tg.section .. "|" .. tg.key .. "#" .. (tg.occ or 1)
    local ln = doc.index[k]
    if ln == nil then
        if tg.occ ~= nil and tg.occ > 1 then return false end
        local fill = fillText or valText
        if tg.native and tg.comp ~= nil and fillText == nil then
            local current = type(motif) == "table" and motif.select_info or nil
            for part in tostring(tg.key or ""):gmatch("[^%.]+") do
                if type(current) ~= "table" then current = nil break end
                current = current[part]
            end
            local parts = {}
            local count = math.max(2, tonumber(tg.comp) or 1,
                type(current) == "table" and #current or 0)
            for i = 1, count do
                local value = (i == tg.comp) and tonumber(valText)
                    or (type(current) == "table" and tonumber(current[i]))
                parts[i] = f_numText(value or 0)
            end
            fill = table.concat(parts, ", ")
        end
        -- The fill text is the pair as it was BEFORE this edit (or the
        -- screenpack fallback).  When the row edits one component, put the new
        -- value at that position so the line created on the first edit does not
        -- keep the old number.
        if fillText ~= nil and tg.comp ~= nil then
            local parts = {}
            -- Keep the call out of the concatenation: gopher-lua's compiler
            -- returns no register for a call used as a concat operand inside a
            -- generic-for initializer, which crashed the engine at this line
            -- (Gap Left Y with Cell Projection OFF, [spacing off] has no key).
            local fillSrc = tostring(fill)
            for p in (fillSrc .. ","):gmatch("(.-),") do
                parts[#parts + 1] = f_trim(p)
            end
            local n = #parts
            if tg.comp > n then
                for i = n + 1, tg.comp - 1 do parts[i] = "0" end
            end
            parts[tg.comp] = valText
            fill = table.concat(parts, ", ")
        end
        return f_carDefAppend(tg, fill, doc)
    end
    local line = doc.lines[ln]
    local head = line:match("^(.-=)")
    if head == nil then return false end
    local rest = line:match("=(.*)$") or ""
    local comment = ""
    local semi = rest:find(";", 1, true)
    if semi ~= nil then
        comment = "  " .. f_trim(rest:sub(semi))
        rest = rest:sub(1, semi - 1)
    end
    local newRest = valText
    if tg.comp ~= nil then
        local parts = {}
        for p in (rest .. ","):gmatch("(.-),") do parts[#parts + 1] = f_trim(p) end
        -- A hand-trimmed line may hold fewer components than the row being
        -- edited; fill the gap so the list stays contiguous for concat.
        local n = #parts
        if tg.comp > n then
            for i = n + 1, tg.comp - 1 do parts[i] = "0" end
        end
        parts[tg.comp] = valText
        newRest = table.concat(parts, ", ")
    end
    doc.lines[ln] = f_trim(head) .. " " .. newRest .. comment
    if doc == carDef then f_carCellsInvalidate() end
    return true
end

local function f_carDefWriteNow(native)
    local doc = native and nativeDef or carDef
    if doc.path == nil or #doc.lines == 0 then return false end
    -- only our own system.def is tidied; the screenpack's native def keeps its
    -- layout and is just written without the table.concat that can overflow
    if not native then
        local cleaned = {}
        for _, ln in ipairs(doc.lines) do
            local t = f_trim(ln)
            local keep = (t == "") or (t:sub(1, 1) == ";") or (t:match("^%[") ~= nil)
            if not keep and t:find("=", 1, true) ~= nil then
                local key = f_trim(t:match("^([^=]*)") or "")
                if key ~= "" and not key:match("^[%.%s]") then keep = true end
            end
            if keep then cleaned[#cleaned + 1] = ln end
        end
        doc.lines = f_compactBlankLines(cleaned)
        doc.index = f_carDefIndex(doc.lines)
    end
    local ok = pcall(function()
        local fh = io.open(doc.path, "w")
        if fh == nil then error("cannot write " .. tostring(doc.path)) end
        f_writeLines(fh, doc.lines)
        fh:close()
    end)
    if not ok then dbg("system.def save failed: " .. tostring(doc.path)) end
    if not native then
        carDef.savePending = false
        carDef.lastChange = nil
    end
    return ok
end

local function f_carDefFlush(force)
    if carDef.savePending and force then
        return f_carDefWriteNow(false)
    end
    return true
end

local function f_carDefSave(native)
    if native then
        return f_carDefWriteNow(true)
    end
    if carDef.path == nil or #carDef.lines == 0 then return false end
    carDef.savePending = true
    carDef.lastChange = os.clock()
    return true
end

    return {
        f_numText = f_numText,
        f_carDefRead = f_carDefRead,
        carDef = carDef,
        f_carCellProj = f_carCellProj,
        f_carDefWrite = f_carDefWrite,
        f_carDefSave = f_carDefSave,
        f_carDefFlush = f_carDefFlush,
        f_carDefLoad = f_carDefLoad,
        f_nativeDefLoad = f_nativeDefLoad,
        f_carDefPath = f_carDefPath,
    }
end

Ntv.CD = f_carouselDefModule()

-- The carousel module keeps its own snapshot of system.def; the panel writes
-- into this host copy immediately.  Publish a reader so the cursor draw uses
-- the value the user just edited instead of the module's stale snapshot.
rawset(_G, "selectConfigCarCursorNudge", function(side)
    local v = Ntv.CD.f_carDefRead({section = "p" .. tostring(side or 1),
        key = "cursor.pos.x"})
    return tonumber(v) or 0
end)
rawset(_G, "selectConfigSlCursorNudge", function(side)
    local v = Ntv.CD.f_carDefRead({section = "Sliding p" .. tostring(side or 1),
        key = "cursor.pos.x"})
    return tonumber(v) or 0
end)

Ntv.f_applyNativeValue = function(tg, raw)
    local info = type(motif) == "table" and motif.select_info or nil
    if type(info) ~= "table" then return end
    local path = {}
    for part in tostring(tg.key or ""):gmatch("[^%.]+") do path[#path + 1] = part end
    if #path == 0 then return end

    local value = tonumber(raw) or raw
    local key = tostring(tg.key or "")
    if key:match("%.window$") then
        local bounds = {}
        -- Same gopher-lua hazard as f_carDefWrite: hoist the call out of the
        -- concatenation used as the generic-for initializer.
        local rawSrc = tostring(raw or "")
        for part in (rawSrc .. ","):gmatch("(.-),") do
            bounds[#bounds + 1] = tonumber(f_trim(part)) or 0
        end
        value = #bounds == 4 and bounds or {0, 0, 0, 0}
    elseif key:match("%.applypal$") or key == "teammenu.move.wrapping" then
        value = raw == true or raw == "1" or raw == "true" or raw == "yes" or raw == "on"
    end

    local parent = info
    for i = 1, #path - 1 do
        if type(parent[path[i]]) ~= "table" then return end
        parent = parent[path[i]]
    end
    if tg.comp ~= nil then
        if type(parent) ~= "table" then return end
        local component = parent[path[#path]]
        if type(component) ~= "table" then
            component = {}
            parent[path[#path]] = component
        end
        component[tg.comp] = value
    else
        parent[path[#path]] = value
    end

    local side = path[1] == "p1" and 1 or path[1] == "p2" and 2 or nil
    if side ~= nil and (path[2] == "face" or path[2] == "face2") and path[3] == "scale" then
        local state = type(start.p) == "table" and start.p[side] or nil
        local dataKey = path[2] == "face" and "face_data" or "face2_data"
        if type(state) == "table" and type(state.t_selTemp) == "table" then
            for _, selected in ipairs(state.t_selTemp) do
                if type(selected) == "table" then selected[dataKey] = nil end
            end
        end
    elseif side ~= nil and path[2] == "name"
        and (path[3] == "offset" or path[3] == "scale") then
        local player = info[path[1]]
        local name = type(player) == "table" and player.name or nil
        local sprite = type(name) == "table" and name.TextSpriteData or nil
        if sprite ~= nil then
            local pos = type(name.offset) == "table" and name.offset or {}
            local scale = type(name.scale) == "table" and name.scale or {}
            pcall(textImgSetPos, sprite, tonumber(pos[1]) or 0, tonumber(pos[2]) or 0)
            pcall(textImgSetScale, sprite, tonumber(scale[1]) or 1, tonumber(scale[2]) or 1)
        end
    end
end

-- --------------------------------------------------------------- native ----
-- "Native" is the engine's own grid: the panel does not draw it, it rewrites
-- the values the engine reads (position, grid size) and decorates the list the
-- engine builds (scale/offset).  Its numbers live in [Native players] and
-- [Native general] and replace the screenpack's [Select Info], so a plain pack
-- can be laid out from the panel too.  While a key is still missing from the
-- def the screenpack's own value is used, which keeps a fresh install looking
-- exactly like the pack it is running until something is edited.
--
-- The five "Basic" numbers (portrait scale, bg scale, portrait position X/Y and
-- spacing) and the four "Players" numbers (anchor X/Y, down rows, right columns)
-- exist twice because the two Cell Projection states need different values:
-- while the projection is kept the motif's per-cell scale and offsets are part
-- of the draw, and while it is stripped they are not.  "general"/"players" feed
-- projection YES ([Native general] / [Native players]), "generalOff"/
-- "playersOff" feed projection NO ([Native general off] / [Native players off]).
-- Same key names on both sides. allowEmptySpaces is Native-only and independent
-- of the projection state.
Ntv.native = {
    players = {main = {pos = {100, 200}, left = 0, right = 4, center = false, projcol = 0}, down = {rows = 5}},
    playersOff = {main = {pos = {100, 200}, left = 0, right = 4, center = false, projcol = 0}, down = {rows = 5}},
    general = {portrait = {scale = {1, 1}, pos = {0, 0}}, random = {scale = {1, 1}}, bg = {scale = {1, 1}}, cursor = {scale = {1, 1}}, spacing = 0, cellSize = {}},
    generalOff = {portrait = {scale = {1, 1}, pos = {0, 0}}, random = {scale = {1, 1}}, bg = {scale = {1, 1}}, cursor = {scale = {1, 1}}, spacing = 0, cellSize = {}},
    allowEmptySpaces = false,
}

-- The set the next draw / grid rebuild has to read.
Ntv.f_nativeSet = function(keyYes, keyOff)
    if type(Ntv.native) ~= "table" then return nil end
    if cfg.cellProjection == false and type(Ntv.native[keyOff]) == "table" then
        return Ntv.native[keyOff]
    end
    return Ntv.native[keyYes]
end

Ntv.f_nativeGeneral = function() return Ntv.f_nativeSet("general", "generalOff") end
Ntv.f_nativePlayers = function() return Ntv.f_nativeSet("players", "playersOff") end

Ntv.f_nativeSeed = function()
    local n = Ntv.native
    local function num(section, key, comp, default)
        local v = tonumber(Ntv.CD.f_carDefRead({section = section, key = key, comp = comp}))
        if v == nil then return default end
        return v
    end
    local function numPair(section, key, defX, defY)
        local x = tonumber(Ntv.CD.f_carDefRead({section = section, key = key, comp = 1}))
        local y = tonumber(Ntv.CD.f_carDefRead({section = section, key = key, comp = 2}))
        if x == nil and y == nil then
            local whole = tonumber(Ntv.CD.f_carDefRead({section = section, key = key}))
            if whole ~= nil then x, y = whole, whole end
        end
        if x == nil then x = defX end
        if y == nil then y = (x ~= nil and x or defY) end
        if y == nil then y = defY end
        return {x, y}
    end
    -- the defaults are the screenpack's own numbers as they were at load.  The
    -- live motif is not used: a reload can happen while another style has it
    -- parked off screen or widened, and those values must not become the seed.
    local base = engine or {}
    local pos = type(base.selectPos) == "table" and base.selectPos or {}
    local rows = tonumber(base.selectRows) or 6
    local cols = tonumber(base.selectCols) or 5
    n.players.main.pos = {
        num("Native players", "main.pos", 1, tonumber(pos[1]) or 100),
        num("Native players", "main.pos", 2, tonumber(pos[2]) or 200),
    }
    -- the panel counts the cells beyond the main one, like the sliding rows do
    -- (0 leaves a single row / column); the screenpack's own count is the seed.
    -- main.left adds columns to the LEFT of the anchor cell: they take negative
    -- x offsets, so the anchor cell keeps its place on screen and the grid grows
    -- to the left (the roster is repacked from the new leftmost column)
    n.players.main.left = math.max(0, num("Native players", "main.left", nil, 0))
    n.players.down.rows = math.max(0, num("Native players", "down.rows", nil, rows - 1))
    n.players.main.right = math.max(0, num("Native players", "main.right", nil, cols - 1))
    local center = Ntv.CD.f_carDefRead({section = "Native players", key = "main.center"})
    n.players.main.center = (center == "1" or center == "on"
        or center == "true" or center == "yes")
    local projcol = tonumber(Ntv.CD.f_carDefRead({section = "Native players", key = "main.projcol"}))
    if projcol == nil then projcol = n.players.main.left end
    n.players.main.projcol = projcol
    -- the OFF set starts from the YES numbers when its section is missing, so a
    -- plain toggle moves nothing until one of its rows is edited
    local po = n.playersOff
    po.main.pos = {
        num("Native players off", "main.pos", 1, n.players.main.pos[1]),
        num("Native players off", "main.pos", 2, n.players.main.pos[2]),
    }
    po.main.left = math.max(0, num("Native players off", "main.left", nil, n.players.main.left))
    po.down.rows = math.max(0, num("Native players off", "down.rows", nil, n.players.down.rows))
    po.main.right = math.max(0, num("Native players off", "main.right", nil, n.players.main.right))
    local centerOff = Ntv.CD.f_carDefRead({section = "Native players off", key = "main.center"})
    if centerOff == nil then
        po.main.center = n.players.main.center
    else
        po.main.center = (centerOff == "1" or centerOff == "on"
            or centerOff == "true" or centerOff == "yes")
    end
    local projcolOff = tonumber(Ntv.CD.f_carDefRead({section = "Native players off", key = "main.projcol"}))
    if projcolOff == nil then projcolOff = n.players.main.projcol end
    po.main.projcol = projcolOff
    -- Cell Size: the panel writes cell.size into this module's system.def.
    -- Seed both projection sets from that line; the OFF one inherits the ON
    -- pair when its own section does not carry one.  The screenpack's cell.size
    -- is the fallback, so an empty section still draws exactly like before.
    local motifCell = nil
    if type(motif) == "table" and type(motif.select_info) == "table" then
        motifCell = motif.select_info.cell
    end
    local motifSize = nil
    if type(motifCell) == "table" and type(motifCell.size) == "table" then
        motifSize = motifCell.size
    end
    local baseSizeX = 40
    local baseSizeY = 40
    if type(motifSize) == "table" then
        baseSizeX = tonumber(motifSize[1]) or baseSizeX
        baseSizeY = tonumber(motifSize[2]) or baseSizeY
    end
    local g = n.general
    g.cursor = g.cursor or {}
    g.portrait.scale = numPair("Native general", "portrait.scale", 1, 1)
    g.random.scale = numPair("Native general", "random.scale", 1, 1)
    g.random.pos = {
        num("Native general", "random.pos", 1, 0),
        num("Native general", "random.pos", 2, 0),
    }
    g.bg.scale = numPair("Native general", "bg.scale", 1, 1)
    g.cursor.scale = numPair("Native general", "cursor.scale", 1, 1)
    g.portrait.pos = {
        num("Native general", "portrait.pos", 1, 0),
        num("Native general", "portrait.pos", 2, 0),
    }
    g.spacing = num("Native general", "spacing", nil, 0)
    g.cellSize = {
        num("Native general", "cell.size", 1, baseSizeX),
        num("Native general", "cell.size", 2, baseSizeY),
    }
    local go = n.generalOff
    go.cursor = go.cursor or {}
    local pdef = (type(g.portrait.scale) == "table") and g.portrait.scale or {1,1}
    local bdef = (type(g.bg.scale) == "table") and g.bg.scale or {1,1}
    local cdef = (type(g.cursor.scale) == "table") and g.cursor.scale or {1,1}
    go.portrait.scale = numPair("Native general off", "portrait.scale", pdef[1] or 1, pdef[2] or pdef[1] or 1)
    -- The RANDOM cell defaults to the same 1:1 base as the portraits when the
    -- key is missing.
    go.random.scale = numPair("Native general off", "random.scale", 0.25, 0.25)
    go.random.pos = {
        num("Native general off", "random.pos", 1, 0),
        num("Native general off", "random.pos", 2, 0),
    }
    go.bg.scale = numPair("Native general off", "bg.scale", bdef[1] or 1, bdef[2] or bdef[1] or 1)
    go.cursor.scale = numPair("Native general off", "cursor.scale", cdef[1] or 1, cdef[2] or cdef[1] or 1)
    go.portrait.pos = {
        num("Native general off", "portrait.pos", 1, g.portrait.pos[1]),
        num("Native general off", "portrait.pos", 2, g.portrait.pos[2]),
    }
    go.spacing = num("Native general off", "spacing", nil, g.spacing)
    go.cellSize = {
        num("Native general off", "cell.size", 1, g.cellSize[1]),
        num("Native general off", "cell.size", 2, g.cellSize[2]),
    }
    local emptySpaces = Ntv.CD.f_carDefRead({
        section = "Native general", key = "allow.empty.spaces"})
    n.allowEmptySpaces = emptySpaces == "1" or emptySpaces == "true"
        or emptySpaces == "on" or emptySpaces == "yes"
end

Ntv.f_nativeShape = function()
    local p = Ntv.f_nativePlayers() or Ntv.native.players
    local rows = math.floor(tonumber(p.down.rows) or 0) + 1
    local cols = math.floor(tonumber(p.main.left) or 0)
        + 1 + math.floor(tonumber(p.main.right) or 0)
    if rows < 1 then rows = 1 end
    if cols < 1 then cols = 1 end
    return rows, cols
end

Ntv.f_nativeRowBreaks = function()
    -- Returns two tables (or `false` on any failure):
    --   breaks[i]  = true  -> raw t_selGrid[i] is a `newline` separator
    --   empties[i] = true  -> raw t_selGrid[i] holds no drawable character:
    --                         an `empty` keyword, an uninstalled char, or
    --                         any path the engine could not load.  Those
    --                         cells are marked `hidden == 2` by Ikemen, the
    --                         same test the carousel uses everywhere to tell
    --                         a real char from a blank.
    -- On any doubt about the line-to-cell alignment (exclude=1, slot blocks
    -- that shift the count, newlines landing on real chars) it returns
    -- `false` so the caller falls back to the raw grid -- characters never
    -- end up drawn in the wrong slot.
    local function reject(reason)
        if type(Ntv.nativeFailLogged) ~= "table" then Ntv.nativeFailLogged = {} end
        if not Ntv.nativeFailLogged["rowbreak:" .. reason] then
            Ntv.nativeFailLogged["rowbreak:" .. reason] = true
            plog("native roster scan skipped: " .. reason)
        end
        return false
    end
    if type(main) ~= "table" or type(main.t_selGrid) ~= "table"
       or type(main.f_fileRead) ~= "function" then return reject("no grid") end

    local path = "data/select.def"
    if type(motif) == "table" and type(motif.files) == "table"
       and type(motif.files.select) == "string" then
        path = motif.files.select
    end
    local ok, text = pcall(function() return main.f_fileRead(path, "r", true) end)
    if not ok or type(text) ~= "string" then
        ok, text = pcall(function() return main.f_fileRead(path) end)
    end
    if not ok or type(text) ~= "string" then return reject("select.def could not be read") end

    text = text:gsub('([^\r\n;]*)%s*;[^\r\n]*', '%1')
    text = text:gsub('\n%s*\n', '\n')

    local breaks, empties = {}, {}
    local count, section, slot = 0, false, false
    -- engineSel is the pristine `start.f_selGrid` snapshot (never wrapped by a
    -- style).  A grid cell is "empty" when it returns no char, or when the
    -- char it points to is flagged hidden == 2 -- exactly the same check the
    -- carousel uses to skip broken entries when computing row widths.
    local engineSel = (engine ~= nil and engine.fns and engine.fns.f_selGrid) or nil

    for line in text:gmatch('[^\r\n]+') do
        local lc = line:lower()
        if lc:match('^%s*%[%s*characters%s*%]') then
            section = true
        elseif lc:match('^%s*%[') then
            section = false
        elseif section then
            if lc:match('^%s*exclude%s*=%s*1') or lc:match(',%s*exclude%s*=%s*1') then
                return reject("select.def uses exclude=1 entries")
            elseif lc:match('^%s*slot%s*=*%s*{%s*$') then
                slot = true
            elseif slot and lc:match('^%s*}%s*$') then
                slot = false
            elseif not slot then
                count = count + 1
                if lc:match('^%s*newline%s*$') then
                    breaks[count] = true
                elseif count <= #main.t_selGrid then
                    local data = engineSel and engineSel(count) or nil
                    if data == nil or data.char == nil or data.hidden == 2 then
                        empties[count] = true
                    end
                end
            end
        end
    end

    if count == 0 then return reject("no character entries were parsed") end
    if count > #main.t_selGrid then
        return reject("select.def entries exceed the loaded roster")
    end

    -- Alignment sanity check (unchanged): a `newline` must not land on a
    -- cell holding a real character.  If it does, our line-to-cell map is off
    -- and empties[] cannot be trusted either.
    for i = 1, count do
        if breaks[i] == true then
            local entry = main.t_selGrid[i]
            local ch = nil
            if entry ~= nil and type(entry.chars) == "table"
               and #entry.chars > 0 then
                ch = main.t_selChars[entry.chars[entry.slot or 1]]
            end
            if ch ~= nil and ch.char ~= nil then
                return reject("newline positions do not match the loaded roster")
            end
        end
    end
    return breaks, empties
end

-- Rebuild the engine grid for the native layout.  Same rule as the block in
-- start.lua (cell size + the motif's own gap + the extra gap from the active
-- [Native general] set), only the row/column counts and the anchor come from
-- the panel.
-- start.f_selectReset maps the whole roster (main.t_selGrid) onto the grid with
-- the motif column count, and the roster can be longer than the visible grid
-- once it is shrunk in the panel: the rows are padded so those lookups stay in
-- range.  The draw and the cursor only walk the visible rows.
-- The grid builder borrows two pieces of shared state: the flat-cell counter
-- (Cell Projection OFF) and motif.select_info.columns.  Both were handed back
-- only on the last line, so an error anywhere inside (the boot path now runs
-- this under pcall) left the counter raised for good and the motif widened.
-- The wrapper puts them back on every exit and re-raises the error.
Ntv.f_nativeGrid = function(rows, cols)
    local motifInfo = (type(motif) == "table") and motif.select_info or nil
    local columnsBefore = (type(motifInfo) == "table") and motifInfo.columns or nil
    local flatCounterBefore = nativeCellFlat
    local gridOk, gridResult = pcall(Ntv.f_nativeGridRaw, rows, cols)
    nativeCellFlat = flatCounterBefore
    if type(motifInfo) == "table" and columnsBefore ~= nil then motifInfo.columns = columnsBefore end
    if not gridOk then error(gridResult, 0) end
    return gridResult
end

Ntv.f_nativeGridRaw = function(rows, cols)
    -- With Cell Projection OFF the native/classic grid must not read any
    -- cell.*-N parameters (offset/spacing/scale/transform/facing/skip).
    local flatCellOff = (cfg ~= nil and cfg.cellProjection == false)
    if flatCellOff then nativeCellFlat = nativeCellFlat + 1 end
    local info = (type(motif) == "table") and motif.select_info or nil
    -- Cell Size from the style's own general table (editable in the panel)
    -- takes precedence over the motif's cell.size; the motif is the fallback.
    -- Uses the ON set when Cell Projection is ON, the OFF set when OFF.
    local gen = Ntv.f_nativeGeneral()
    -- Guard every index: gopher-lua aborts on some non-table indexes, and a
    -- motif cell.* value can arrive as a scalar while the panel table is empty.
    local cellSize = nil
    if type(gen) == "table" and type(gen.cellSize) == "table" then
        cellSize = gen.cellSize
    end
    local size = nil
    if type(info) == "table" and type(info.cell) == "table" then
        size = info.cell.size
    end
    local sizeX = nil
    local sizeY = nil
    if type(cellSize) == "table" then
        sizeX = tonumber(cellSize[1])
        sizeY = tonumber(cellSize[2])
    end
    if sizeX == nil and type(size) == "table" then sizeX = tonumber(size[1]) end
    if sizeY == nil and type(size) == "table" then sizeY = tonumber(size[2]) end
    if sizeX == nil then sizeX = 40 end
    if sizeY == nil then sizeY = 40 end
    -- Projection OFF reads only Cell Size X/Y and the panel's Spacing: the
    -- motif's own cell.spacing belongs to the screenpack's projected fan.
    local baseSpacing = nil
    if not flatCellOff and type(info) == "table" and type(info.cell) == "table" then
        baseSpacing = info.cell.spacing
    end
    local baseSpacingX = 0
    local baseSpacingY = 0
    if type(baseSpacing) == "table" then
        baseSpacingX = tonumber(baseSpacing[1]) or 0
        baseSpacingY = tonumber(baseSpacing[2]) or baseSpacingX
    end
    local extra = 0
    if type(gen) == "table" then extra = tonumber(gen.spacing) or 0 end
    local function cellSpacing(col, row)
        local spacing = Xf.getCellSpacing and Xf.getCellSpacing(col, row) or nil
        if type(spacing) == "table" then
            -- getCellSpacing already applies the engine rule (sy==0 -> sy=sx).
            local sx = tonumber(spacing[1])
            local sy = tonumber(spacing[2])
            if sx == nil and sy == nil then
                return baseSpacingX, baseSpacingY, false
            end
            if sx == nil then sx = 0 end
            if sy == nil then sy = sx end
            return sx, sy, true
        end
        return baseSpacingX, baseSpacingY, false
    end
    local players = Ntv.f_nativePlayers() or Ntv.native.players
    local leftCount = math.floor(tonumber(players.main.left) or 0)
    local projcol = tonumber(players.main and players.main.projcol)
    if projcol == nil then projcol = leftCount end
    local left = projcol
    -- The pack's per-row cell.*-N numbers make every row pass through the same
    -- x: off_r = C - pivot * stride_r.  That column is the only one with no
    -- projection skew.  Solving it on the first two rows tells where it is, so
    -- "left/right around the flat column" can keep it fixed while the counts
    -- change (otherwise it slides with the anchor and only lands in the middle
    -- of the grid by coincidence).
    local pivot = 0
    if players.main.center == true then
        local function rowGeo(r)
            local spacingX, _, hasOverride = cellSpacing(0, r)
            local off = Xf.getCellOffset and Xf.getCellOffset(0, r) or nil
            off = type(off) == "table" and off or {}
            local extraHere = hasOverride and 0 or extra
            return sizeX + spacingX + extraHere,
                tonumber(off[1]) or 0
        end
        local s0, o0 = rowGeo(0)
        local s1, o1 = rowGeo(1)
        if math.abs(s0 - s1) > 0.001 then
            pivot = (o1 - o0) / (s0 - s1)
            if pivot < 0 then pivot = 0 end
        end
        left = left - pivot
    end
    local sel = (engine ~= nil and engine.fns.f_selGrid) or nil
    if sel == nil and type(start) == "table" then sel = start.f_selGrid end
    local keepCols = info ~= nil and info.columns or nil
    if info ~= nil then info.columns = cols end

local total = rows
local cellMap = nil
local rawToCell = nil
if type(main) == "table" and type(main.t_selGrid) == "table" then
    local need = math.ceil(#main.t_selGrid / cols)
    if need > total then total = need end
    -- Empty-spaces toggle, inverted from what it used to be:
    --   allow.empty.spaces = OFF (false) -> hide newline cells entirely so
    --     the characters pack together with no gaps.  A display->raw map is
    --     built that skips every newline cell; the next real character
    --     slides into the gap and only wraps when `cols` are full.
    --   allow.empty.spaces = ON (true) -> leave cellMap nil so the raw grid
    --     is used and each newline cell keeps its slot as a blank (the
    --     pre-toggle engine look).
    -- If the parser cannot tell newlines from broken chars, fall back to the
    -- raw grid (cellMap stays nil) so characters never end up shifted.
if Ntv.native.allowEmptySpaces ~= true then
    local breaks, empties = Ntv.f_nativeRowBreaks()
    if breaks ~= false then
        if type(empties) ~= "table" then empties = {} end
        cellMap = {}
        rawToCell = {}
        local mapRow, mapCol, lastCell = 0, 0, 0
        for source = 1, #main.t_selGrid do
            -- Skip both kinds of "not a real char here":
            --   newline separators and empty cells / uninstalled chars.
            -- They collapse cleanly, so the next real char slides into the
            -- gap and only wraps once `cols` characters have filled the row.
            if breaks[source] ~= true and empties[source] ~= true then
                if mapCol >= cols then mapRow, mapCol = mapRow + 1, 0 end
                local displayCell = mapRow * cols + mapCol + 1
                cellMap[displayCell] = source
                rawToCell[source] = displayCell
                lastCell = displayCell
                mapCol = mapCol + 1
            end
        end
        Ntv.native.rawToCell = rawToCell
        local mappedRows = math.ceil(math.max(1, lastCell) / cols)
        if mappedRows > total then total = mappedRows end
    end
end
end
Ntv.native.cellMap = cellMap
Ntv.native.rawToCell = rawToCell

    -- Y position per row uses the same index*step+offset form as Sliding/Carousel
    -- (slot * (cell.size + cell.*-slot.spacing + general.spacing) + offset).
    local function rowY(r)
        local _, sy = cellSpacing(0, r)
        return r * (sizeY + sy + extra)
    end

    local grid = {[1] = {}}
    local cnt = cols + 1
    local row = 1
    local col = 0
    for i = 1, total * cols do
        if i == cnt then
            row = row + 1
            cnt = cnt + cols
            grid[row] = {}
        end
        col = #grid[row] + 1
        local spacingX, spacingY, hasOverride = cellSpacing(col - 1, row - 1)
        local off = Xf.getCellOffset and Xf.getCellOffset(col - 1, row - 1) or nil
        off = type(off) == "table" and off or {}
        local pitchX = sizeX + spacingX + extra
        if pitchX < sizeX * 0.5 then pitchX = sizeX * 0.5 end
        -- main.left columns hang to the left of the anchor: the anchor cell is
        -- the (left + 1)th, so it keeps the offset the screenpack gave column 1
        -- and the extra columns walk the same per-row step into negative x
        local shift = left * pitchX
        grid[row][col] = {
            x = (col - 1) * pitchX + (tonumber(off[1]) or 0) - shift,
            y = rowY(row - 1) + (tonumber(off[2]) or 0),
        }
        local source = cellMap ~= nil and cellMap[i] or (cellMap == nil and i or nil)
        local data = sel ~= nil and source ~= nil and sel(source) or nil
        if data ~= nil and data.char ~= nil then
            grid[row][col].char = data.char
            grid[row][col].char_ref = data.char_ref
            grid[row][col].hidden = data.hidden
            local entry = source ~= nil and type(main) == "table"
                and type(main.t_selGrid) == "table" and main.t_selGrid[source] or nil
            if entry ~= nil and type(entry.chars) == "table" and sel ~= nil then
                for j = 1, #entry.chars do
                    local slot = sel(source, j)
                    if type(slot) == "table" then
                        slot.row = row
                        slot.col = col
                    end
                end
            end
        end
        local skipCfg = Xf.getCellSkip and Xf.getCellSkip(col - 1, row - 1)
        if (data ~= nil and data.skip == 1) or skipCfg then
            grid[row][col].skip = 1
        end
    end
    if info ~= nil and keepCols ~= nil then info.columns = keepCols end
    if flatCellOff then nativeCellFlat = nativeCellFlat - 1 end
    return grid
end

Ntv.f_nativeInstallResolvers = function()
    -- the panel edits these two while the engine is not looking; the watcher
    -- calls this every frame of the select screen, so the motif always carries
    -- the current values for the list builder and for cell movement
    Ntv.f_nativeApplyEmptyBoxes()
    if type(start) ~= "table" then return end
    if Ntv.native.selGridResolver == nil then
        local base = engine and engine.fns.f_selGrid
        if type(base) ~= "function" then base = start.f_selGrid end
        Ntv.native.selGridResolver = function(cell, slot)
            if type(cell) ~= "number" then return base(cell, slot) end
            local raw = cell
            if type(Ntv.native.cellMap) == "table" then
                raw = Ntv.native.cellMap[cell]
                if raw == nil then return {} end
            end
            return base(raw, slot)
        end
        local slotBase = engine and engine.fns.f_slotSelected
        if type(slotBase) ~= "function" then slotBase = start.f_slotSelected end
        if type(slotBase) == "function" then
            Ntv.native.slotResolver = function(cell, ...)
                if type(cell) ~= "number" then return slotBase(cell, ...) end
                local raw = cell
                if type(Ntv.native.cellMap) == "table" then
                    raw = Ntv.native.cellMap[cell]
                    if raw == nil then return false, false end
                end
                -- With allow.empty.spaces there is no cellMap and the displayed
                -- index can point past the raw roster (empty/newline cells), so
                -- the engine would index nil.chars and crash.
                if type(main) ~= "table" or type(main.t_selGrid) ~= "table"
                   or type(main.t_selGrid[raw]) ~= "table"
                   or type(main.t_selGrid[raw].chars) ~= "table" then
                    return false, false
                end
                return slotBase(raw, ...)
            end
        end
    end
    start.f_selGrid = Ntv.native.selGridResolver
    if Ntv.native.slotResolver ~= nil then start.f_slotSelected = Ntv.native.slotResolver end
end

Ntv.f_nativeWithResolvers = function(fn)
    if type(start) ~= "table" then return fn() end
    local oldSelGrid, oldSlotSelected = start.f_selGrid, start.f_slotSelected
    Ntv.f_nativeInstallResolvers()
    local ok, result = pcall(fn)
    start.f_selGrid, start.f_slotSelected = oldSelGrid, oldSlotSelected
    if not ok then error(result, 0) end
    return result
end

Ntv.f_nativeRebuild = function()
    local rows, cols = Ntv.f_nativeShape()
    local grid = Ntv.f_nativeGrid(rows, cols)
    local rec = styles.classic
    if rec ~= nil then
        rec.grid = grid
        -- the visible shape, which is what the motif is set to (the grid can be
        -- taller to cover the roster)
        rec.shape = {rows, cols}
    end
    return grid
end

-- the grid got smaller: keep both cursors inside it (start.c[].cell is the flat
-- engine index the select screen reads back)
Ntv.f_nativeClampCursor = function(cols, rows)
    if type(start) ~= "table" or type(start.c) ~= "table" then return end
    for side = 1, 2 do
        local c = start.c[side]
        if type(c) == "table" then
            local x = math.floor(tonumber(c.selX) or 0)
            local y = math.floor(tonumber(c.selY) or 0)
            if x < 0 then x = 0 elseif x >= cols then x = cols - 1 end
            if y < 0 then y = 0 elseif y >= rows then y = rows - 1 end
            c.selX, c.selY = x, y
            c.cell = x + cols * y
        end
    end
end

-- Applies the native rows to the engine: active style and every edit while it
-- is the one on screen go through here.
Ntv.f_nativeActivate = function()
    Ntv.f_nativeApplyEmptyBoxes()
    local rows, cols = Ntv.f_nativeShape()
    local p = Ntv.f_nativePlayers() or Ntv.native.players
    local pos = p.main.pos
    if type(motif) == "table" and type(motif.select_info) == "table" then
        motif.select_info.pos = {pos[1], pos[2]}
        motif.select_info.rows = rows
        motif.select_info.columns = cols
    end
    start.t_grid = Ntv.f_nativeRebuild()
    Ntv.f_nativeClampCursor(cols, rows)
    start.needUpdateDrawList = true
end

Ntv.f_nativeSync = function()
    if activeStyle == "classic" then
        local selected = {}
        local oldMap = Ntv.native.cellMap
        local oldCols = type(motif) == "table" and type(motif.select_info) == "table"
            and tonumber(motif.select_info.columns) or nil
        if type(start) == "table" and type(start.c) == "table" then
            for side = 1, 2 do
                local cursor = start.c[side]
                if type(cursor) == "table" then
                    local cell = tonumber(cursor.cell)
                    if cell == nil and oldCols ~= nil and oldCols > 0 then
                        cell = (tonumber(cursor.selY) or 0) * oldCols + (tonumber(cursor.selX) or 0)
                    end
                    if cell ~= nil then
                        local displayCell = cell + 1
                        if type(oldMap) == "table" then
                            selected[side] = oldMap[displayCell]
                        else
                            selected[side] = displayCell
                        end
                    end
                end
            end
        end
        Ntv.f_nativeActivate()
        local rows, cols = Ntv.f_nativeShape()
        for side, rawCell in pairs(selected) do
            local displayCell = rawCell
            if type(Ntv.native.rawToCell) == "table" then
                displayCell = Ntv.native.rawToCell[rawCell]
            end
            if displayCell ~= nil then
                local cursor = start.c[side]
                local cell = displayCell - 1
                local x, y = cell % cols, math.floor(cell / cols)
                if y >= rows then y = rows - 1 end
                cursor.selX, cursor.selY, cursor.cell = x, y, x + cols * y
            end
        end
        Ntv.f_nativeInstallResolvers()
    else
        Ntv.f_nativeRebuild()
    end
end

Ntv.f_nativeLendPos = function()
    local p = Ntv.f_nativePlayers() or Ntv.native.players
    local pos = p.main.pos
    return {pos[1], pos[2]}
end

-- Multipliers are applied on copies: the motif's own tables are what the other
-- styles (and the next preview) read, so they are never written here.
Ntv.f_nativeScaleItem = function(item, factorX, factorY)
    if item == nil or item.scale == nil then return end
    local fx = tonumber(factorX) or 1
    local fy = tonumber(factorY) or fx
    if fx == 1 and fy == 1 then return end
    local s = item.scale
    if type(s) == "table" then
        local sx = tonumber(s[1]) or 1
        local sy = tonumber(s[2]) or sx
        item.scale = {sx * fx, sy * fy}
    else
        local sx = tonumber(s) or 1
        item.scale = {sx * fx, sx * fy}
    end
end

Ntv.nativeFailLogged = {}   -- each distinct failure is written to the log once

-- Safe field read from motif tables.  gopher-lua crashes inside equals() when
-- a missing motif field is compared with nil/true/false via `t.k == nil` or
-- `t.k == true`.  Always go through rawget (or a pcall) for those checks.
Ntv.f_motifGet = function(t, key)
    if type(t) ~= "table" then return nil end
    local ok, v = pcall(rawget, t, key)
    if ok then return v end
    ok, v = pcall(function() return t[key] end)
    if ok then return v end
    return nil
end

Ntv.f_motifValue = function(tg)
    local info = type(motif) == "table" and motif.select_info or nil
    if type(info) ~= "table" or type(tg) ~= "table" then return nil end
    local value = info
    for part in tostring(tg.key or ""):gmatch("[^%.]+") do
        value = Ntv.f_motifGet(value, part)
        if value == nil then return nil end
    end
    if tg.comp ~= nil then value = Ntv.f_motifGet(value, tg.comp) end
    return value
end

-- Build a flat copy of start.t_grid: same cells, but x/y from the BASE
-- cell.size + cell.spacing only (no cell.*-N offsets).  Used while Cell
-- Projection is OFF so the upper rows match the flat lower ones.  Never
-- touches motif.select_info.cell — that path was what crashed gopher-lua.
Ntv.f_flatGridCopy = function(srcGrid, info)
    if type(srcGrid) ~= "table" then return nil end
    -- rows and cols were read below without ever being defined, so the loop
    -- raised an error, the draw fell back to the real (projected) grid and
    -- Projection OFF came out with the Projection ON spacing and offsets
    local rows = #srcGrid
    local cols = 0
    for rowIndex = 1, rows do
        local rowToCount = srcGrid[rowIndex]
        if type(rowToCount) == "table" and #rowToCount > cols then cols = #rowToCount end
    end
    if rows < 1 or cols < 1 then return nil end
    local cell = type(info) == "table" and Ntv.f_motifGet(info, "cell") or nil
    local size = type(cell) == "table" and Ntv.f_motifGet(cell, "size") or nil
    local spacing = type(cell) == "table" and Ntv.f_motifGet(cell, "spacing") or nil
    local sx = 40
    local sy = 40
    local cell = type(info) == "table" and Ntv.f_motifGet(info, "cell") or nil
    local spacing = type(cell) == "table" and Ntv.f_motifGet(cell, "spacing") or nil
    local gen = Ntv.f_nativeGeneral()
    local cellSize = nil
    if type(gen) == "table" and type(gen.cellSize) == "table" then cellSize = gen.cellSize end
    local motifSize = nil
    if type(cell) == "table" and type(cell.size) == "table" then motifSize = cell.size end
    local sx = 40
    local sy = 40
    local gapX, gapY = 0, 0
    if type(cellSize) == "table" then
        sx = tonumber(cellSize[1]) or sx
        sy = tonumber(cellSize[2]) or sy
    end
    if sx == 40 and type(motifSize) == "table" then sx = tonumber(motifSize[1]) or sx end
    if sy == 40 and type(motifSize) == "table" then sy = tonumber(motifSize[2]) or sy end
    -- prefer explicit panel cell size over motif when present
    if type(cellSize) == "table" then
        if tonumber(cellSize[1]) ~= nil then sx = tonumber(cellSize[1]) end
        if tonumber(cellSize[2]) ~= nil then sy = tonumber(cellSize[2]) end
    end
    -- only Cell Size X/Y and the panel's Spacing set the pitch here; neither the
    -- motif's cell.spacing nor any cell.*-N number is read
    local extra = 0
    if gen ~= nil then extra = tonumber(gen.spacing) or 0 end
    gapX = gapX + extra
    gapY = gapY + extra
    local pitchX = sx + gapX
    if pitchX < sx * 0.5 then pitchX = sx * 0.5 end
    local pitchY = sy + gapY
    -- Same origin Ntv.f_nativeGrid gives a flat grid: main.left columns hang to
    -- the left of the anchor, counted from the no-skew column (projcol).  It is
    -- not taken from the real grid's first cell, which may still carry the
    -- Projection ON offset if that grid was built before the switch.
    local playersSet = Ntv.f_nativePlayers() or Ntv.native.players
    local leftColumns = 0
    if type(playersSet) == "table" and type(playersSet.main) == "table" then
        leftColumns = tonumber(playersSet.main.projcol)
        if leftColumns == nil then leftColumns = tonumber(playersSet.main.left) or 0 end
    end
    local baseX = -leftColumns * pitchX
    local baseY = 0

    -- the panel preview asks for this list every frame while the real screen
    -- only rebuilds it when the grid changes: reuse the copy until a new grid
    -- table shows up or the pitch it is built from moves
    if Ntv.native.flatSrc == srcGrid and Ntv.native.flatGrid ~= nil
       and Ntv.native.flatRows == rows and Ntv.native.flatCols == cols
       and Ntv.native.flatSX == sx and Ntv.native.flatSY == sy
       and Ntv.native.flatGX == gapX and Ntv.native.flatGY == gapY
       and Ntv.native.flatBX == baseX then
        return Ntv.native.flatGrid
    end

    local out = {}
    for r = 1, rows do
        out[r] = {}
        local srcRow = srcGrid[r]
        for c = 1, cols do
            local src = type(srcRow) == "table" and srcRow[c] or nil
            local cellOut = {}
            if type(src) == "table" then
                -- shallow copy of plain fields; skip nested tables we don't own
                for k, v in pairs(src) do
                    if type(v) ~= "table" then cellOut[k] = v end
                end
                -- keep references the engine needs for char lookup
                if src.char ~= nil then cellOut.char = src.char end
                if src.char_ref ~= nil then cellOut.char_ref = src.char_ref end
                if src.hidden ~= nil then cellOut.hidden = src.hidden end
                if src.skip ~= nil then cellOut.skip = src.skip end
                if src.raw ~= nil then cellOut.raw = src.raw end
            end
            cellOut.x = (c - 1) * pitchX + baseX
            cellOut.y = (r - 1) * pitchY + baseY
            out[r][c] = cellOut
        end
    end
    Ntv.native.flatSrc, Ntv.native.flatGrid = srcGrid, out
    Ntv.native.flatRows, Ntv.native.flatCols = rows, cols
    Ntv.native.flatSX, Ntv.native.flatSY = sx, sy
    Ntv.native.flatGX, Ntv.native.flatGY = gapX, gapY
    Ntv.native.flatBX = baseX
    return out
end

-- The cursor's position is motif.select_info.pos + start.t_grid[y][x].x/y, so
-- it lands on the projected cells (cell.*-N.offset/spacing) while the flat draw
-- list puts the portraits on the base grid.  Lend it the same flat copy the
-- list builder gets; the caller restores the real grid afterwards.  The copy
-- itself is cached by f_flatGridCopy (one per grid table).
cursorLendGrid = function()
    if cfg.cellProjection ~= false or activeStyle ~= "classic"
       or type(start) ~= "table" or type(start.t_grid) ~= "table" then
        return nil
    end
    local info = (type(motif) == "table") and motif.select_info or nil
    local src = start.t_grid
    local flat = Ntv.f_flatGridCopy(src, info)
    if flat == nil then return nil end
    start.t_grid = flat
    return src
end

-- The native style draws through the engine's own list builder; this wrapper
-- only scales the boxes / portraits it asked for and nudges the portraits.
--
-- Cell Projection OFF:
--   * temporarily lends a FLAT start.t_grid (uniform spacing) to the engine
--     list builder, then always restores the real grid
--   * raises the same flag the cursor uses, so getCellTransform hands the
--     builder each cell's BASE scale/angle/projection: the list comes out as
--     the engine would have built it on a flat pack, at the motif's own scale
-- motif.select_info.cell is never written (that caused the gopher-lua crash).
Ntv.f_nativeDrawList = function()
    -- the engine builder reads the empty-box flags from the motif, and the panel
    -- preview calls this straight from the menu loop, so refresh them here
    Ntv.f_nativeApplyEmptyBoxes()
    -- Use the engine builder that pads missing cells (safeUpdateDrawList).
    -- The pristine snapshot returns an empty list on the select screen when
    -- the JSON boot path is used, leaving no slots at all.
    local baseFn = type(engine) == "table" and type(engine.fns) == "table"
        and engine.fns.updateDrawList or nil
    if type(baseFn) ~= "function" then baseFn = S.pristineUpdateDrawList end
    if type(baseFn) ~= "function" or baseFn == Ntv.f_nativeDrawList then baseFn = nil end
    local list = {}
    local info = (type(motif) == "table") and motif.select_info or nil
    local savedGrid = nil
    local stripProj = (cfg.cellProjection == false)


    -- Cursor scale from menu is applied at draw time (batch items / preview paths)
    -- to avoid overwriting motif cursor base scale and causing double-application
    -- when switching styles/categories.
    local ntvCursorScaleX, ntvCursorScaleY = 1, 1
    do
        local gg = (type(Ntv.f_nativeGeneral) == "function" and Ntv.f_nativeGeneral()) or {}
        local csv = gg.cursor and gg.cursor.scale
        if type(csv) == "table" then
            ntvCursorScaleX = tonumber(csv[1]) or 1
            ntvCursorScaleY = tonumber(csv[2]) or tonumber(csv[1]) or 1
        else
            ntvCursorScaleX = tonumber(csv) or 1
            ntvCursorScaleY = ntvCursorScaleX
        end
        if ntvCursorScaleX <= 0 then ntvCursorScaleX = 1 end
        if ntvCursorScaleY <= 0 then ntvCursorScaleY = 1 end
    end

    local function restoreGrid()
        if savedGrid ~= nil and type(start) == "table" then
            start.t_grid = savedGrid
            savedGrid = nil
        end
    end

    local okBuild, buildErr = pcall(function()
        if stripProj and type(start) == "table"
           and type(start.t_grid) == "table" then
            local flat = Ntv.f_flatGridCopy(start.t_grid, info)
            if flat ~= nil then
                savedGrid = start.t_grid
                start.t_grid = flat
            end
        end
        if type(baseFn) == "function" then
            if stripProj then cursorFlat = cursorFlat + 1; nativeCellFlat = nativeCellFlat + 1 end
            local okL, result = pcall(Ntv.f_nativeWithResolvers, baseFn)
            if stripProj then nativeCellFlat = nativeCellFlat - 1; cursorFlat = cursorFlat - 1 end
            if okL and type(result) == "table" then
                list = result
            elseif not okL then
                dbg("native baseFn failed: " .. tostring(result))
                if not Ntv.nativeFailLogged["base:" .. tostring(result)] then
                    Ntv.nativeFailLogged["base:" .. tostring(result)] = true
                    plog("native baseFn failed (cellProjection=" .. tostring(cfg.cellProjection)
                        .. "): " .. tostring(result))
                end
            end
        end
    end)
    restoreGrid()


    if not okBuild then
        dbg("native draw setup failed: " .. tostring(buildErr))
        if not Ntv.nativeFailLogged["build:" .. tostring(buildErr)] then
            Ntv.nativeFailLogged["build:" .. tostring(buildErr)] = true
            plog("native draw setup failed (cellProjection=" .. tostring(cfg.cellProjection)
                .. "): " .. tostring(buildErr))
        end
        -- last resort: plain engine list with the real grid already restored
        if type(baseFn) == "function" then
            if stripProj then cursorFlat = cursorFlat + 1; nativeCellFlat = nativeCellFlat + 1 end
            local okPlain, plain = pcall(Ntv.f_nativeWithResolvers, baseFn)
            if stripProj then nativeCellFlat = nativeCellFlat - 1; cursorFlat = cursorFlat - 1 end
            if okPlain and type(plain) == "table" then list = plain end
        end
    end

    if info == nil then return list end

    -- projection YES and NO each keep their own five Basic numbers: the set
    -- picked here is the one that matches the list being built below
    local g = Ntv.f_nativeGeneral()
    local psx, psy, rsx, rsy, bsx, bsy, px, py = 1, 1, 1, 1, 1, 1, 0, 0
    local function pairXY(v, dx, dy)
        if type(v) == "table" then
            local x = tonumber(v[1]) or tonumber(v.x) or dx
            local y = tonumber(v[2]) or tonumber(v.y) or x or dy
            if y == nil then y = dy end
            return x, y
        end
        local n = tonumber(v)
        if n ~= nil then return n, n end
        return dx, dy
    end
    if type(g) == "table" then
        local portrait = Ntv.f_motifGet(g, "portrait")
        local bg = Ntv.f_motifGet(g, "bg")
        if type(portrait) == "table" then
            psx, psy = pairXY(Ntv.f_motifGet(portrait, "scale"), 1, 1)
            local ppos = Ntv.f_motifGet(portrait, "pos")
            if type(ppos) == "table" then
                px = tonumber(ppos[1]) or 0
                py = tonumber(ppos[2]) or 0
            end
        end
        if type(bg) == "table" then
            bsx, bsy = pairXY(Ntv.f_motifGet(bg, "scale"), 1, 1)
        end
        local randomCfg = Ntv.f_motifGet(g, "random")
        if type(randomCfg) == "table" then
            rsx, rsy = pairXY(Ntv.f_motifGet(randomCfg, "scale"), 1, 1)
        end
    end
    -- The module's portrait numbers are calibrated in the 1280x720 reference
    -- (they were copied from a 1280x720 screenpack).  The engine reads every
    -- scale in the anim's OWN localcoord: Anim.SetLocalcoord makes
    -- localScale = localcoord[1]/320 and SetScale divides by it, so the same
    -- number means 1280/localcoord times less on a pack with a smaller
    -- localcoord (384x224 -> 3.33x).  Converting once here makes "Portrait
    -- scale 1" mean the same thing on every screenpack (1280 packs -> x1).
    local portraitNorm = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
    if portraitNorm > 0 and portraitNorm ~= 1 then
        psx, psy = psx * portraitNorm, psy * portraitNorm
        -- Cursor and background take the same conversion: their panel numbers
        -- are the whole base too, so they need the localcoord factor as well.
        bsx, bsy = bsx * portraitNorm, bsy * portraitNorm
        rsx, rsy = rsx * portraitNorm, rsy * portraitNorm
        ntvCursorScaleX = ntvCursorScaleX * portraitNorm
        ntvCursorScaleY = ntvCursorScaleY * portraitNorm
    end

    local cell = Ntv.f_motifGet(info, "cell")
    local cellBg = type(cell) == "table" and Ntv.f_motifGet(cell, "bg") or nil
    local cellSlot = type(cell) == "table" and Ntv.f_motifGet(cell, "slot") or nil
    local cellRandom = type(cell) == "table" and Ntv.f_motifGet(cell, "random") or nil
    local cellBgAnim = type(cellBg) == "table" and Ntv.f_motifGet(cellBg, "AnimData") or nil
    local cellSlotAnim = type(cellSlot) == "table" and Ntv.f_motifGet(cellSlot, "AnimData") or nil
    local cellRandomAnim = type(cellRandom) == "table" and Ntv.f_motifGet(cellRandom, "AnimData") or nil
    local portrait = Ntv.f_motifGet(info, "portrait")
    local loading = type(portrait) == "table" and Ntv.f_motifGet(portrait, "loading") or nil
    local loadingAnim = type(loading) == "table" and Ntv.f_motifGet(loading, "AnimData") or nil

    -- Vertical perspective compensation (same maths the Carousel and Sliding
    -- styles already apply).  With Cell Projection ON a perspective cell is
    -- stretched in proportion to how far below the screen's horizontal midline
    -- it sits, and the pack's cell.*-N row pitch was tuned for the pack's own
    -- select position.  Native draws the grid at its own main.pos, so the lower
    -- rows grow taller than the pitch leaves room for and overlap the row above.
    -- Each item's height is multiplied by  (1 + T*refY) / (1 + T*currentY)  where
    -- T = tan(xangle) / (focallength * ref / 320), refY is where the pack's own
    -- grid would have put that row and currentY is where it is drawn.
    -- [Native general] vcomp = 0 turns it off (default 1).
    local verticalCompEnabled = (cfg.cellProjection ~= false)
        and type(g) == "table" and (tonumber(g.vcomp) or 1) ~= 0
    local localcoordHeight = 0
    local perspectiveReference = 1
    local packRowShift = 0
    -- Fallback reference offset of the vertical comp, in the 1280x720 space:
    -- how far above where Native draws the grid the pack's own grid sat.  The
    -- real value is measured every rebuild as  pack select pos - Native anchor
    -- (see below), because the cell.*-N fan was tuned with the grid drawn at
    -- the pack's [Select Info] pos: each row's height is compensated against
    -- that position or the pitch no longer matches the cells.  It used to be
    -- the fixed -45 (Ikemen1: pack 195 against the old Native anchor 240), so
    -- moving the Native anchor up left the compensation 50px off and every row
    -- came out ~5% short -- the rows opened gaps that Sliding (which measures
    -- this per row) never showed.  -45 stays only as the pack-less fallback.
    local vcompRefShift = -45
    local gridSpacingExtra = (type(g) == "table") and (tonumber(g.spacing) or 0) or 0
    local nativeAnchorY = 0
    if verticalCompEnabled then
        local motifInfo = Ntv.f_motifGet(motif, "info")
        local localcoord = type(motifInfo) == "table" and Ntv.f_motifGet(motifInfo, "localcoord") or nil
        local localcoordWidth = type(localcoord) == "table" and (tonumber(localcoord[1]) or 0) or 0
        localcoordHeight = type(localcoord) == "table" and (tonumber(localcoord[2]) or 0) or 0
        local packPosition = (engine ~= nil) and engine.selectPos or nil
        local nativePosition = Ntv.f_nativeLendPos()
        local packY = f_packSelectPosY()
        if packY == nil and type(packPosition) == "table" then
            packY = tonumber(packPosition[2])
        end
        nativeAnchorY = type(nativePosition) == "table" and tonumber(nativePosition[2]) or 0
        -- Geometry is in the 1280x720 reference space; the pack's pos is in
        -- its own localcoord and must be converted before comparison.
        if packY ~= nil then
            local norm = type(selectConfigResNorm) == "function" and selectConfigResNorm() or 1
            if norm > 0 then packY = packY * norm end  -- 320 -> 1280 = x4
        end
        if localcoordWidth > 0 and localcoordHeight > 0 then
            -- Perspective reference stays in the 1280 reference space (same as
            -- the cell.*-N geometry).
            local refLC = type(selectConfigRefLC) == "table" and selectConfigRefLC or {1280, 720}
            local refW = tonumber(refLC[1]) or 1280
            local refH = tonumber(refLC[2]) or 720
            perspectiveReference = refW
            if refW * 3 > refH * 4 then perspectiveReference = refH * 4 / 3 end
            -- Follow both ends: the pack's own select pos (where the fan was
            -- tuned) minus the Y the panel currently draws the grid at.  On
            -- Ikemen1 with the anchor at 240 this is exactly the old -45; with
            -- the anchor raised to 190 it becomes +5, so no artificial shrink
            -- is applied and the rows keep the pitch they were designed for.
            if packY ~= nil then
                packRowShift = packY - nativeAnchorY
            else
                packRowShift = vcompRefShift
            end
        else
            verticalCompEnabled = false
        end
        if packRowShift == 0 and gridSpacingExtra == 0 then verticalCompEnabled = false end
    end
    local verticalCompTangent = {}

    -- Row (0-based) of the native grid whose first column is closest to y.
    -- Precompute the row Ys once per list build: scanning every row for every
    -- draw item was ~400 x 40 lookups per rebuild and is the projection-ON
    -- hitch.  Rows are sorted, so the search stops once it passes the target.
    local compRows = {}
    if verticalCompEnabled and type(start) == "table" and type(start.t_grid) == "table" then
        local grid = start.t_grid
        for rowIndex = 1, #grid do
            local row = grid[rowIndex]
            local firstCell = type(row) == "table" and row[1] or nil
            local cellY = type(firstCell) == "table" and tonumber(firstCell.y) or nil
            if cellY ~= nil then
                compRows[#compRows + 1] = {cellY, rowIndex - 1}
            end
        end
        table.sort(compRows, function(a, b) return a[1] < b[1] end)
    end
    if type(selectBootLog) == "function" and (S.geoLogCount or 0) < 6 then
        S.geoLogCount = (S.geoLogCount or 0) + 1
        local lc = type(motif) == "table" and motif.info and motif.info.localcoord or nil
        local y1 = compRows[1] and compRows[1][1] or 0
        local y2 = compRows[2] and compRows[2][1] or 0
        selectBootLog(string.format("GEO lc=%s,%s packY=%s anchorY=%s shift=%s ref=%s spacing=%s gridY=%s,%s norm=%s",
            tostring(lc and lc[1]), tostring(lc and lc[2]),
            tostring(packY), tostring(nativeAnchorY), tostring(packRowShift),
            tostring(perspectiveReference), tostring(gridSpacingExtra),
            tostring(y1), tostring(y2), tostring(type(selectConfigResNorm) == "function" and selectConfigResNorm() or 1)))
    end
    local function f_nativeRowOfY(itemY)
        local target = itemY - nativeAnchorY
        local bestRow, bestDistance = 0, nil
        for i = 1, #compRows do
            local y = compRows[i][1]
            local distance = math.abs(target - y)
            if bestDistance == nil or distance < bestDistance then
                bestRow, bestDistance = compRows[i][2], distance
            elseif y > target then
                break
            end
        end
        return bestRow
    end

    local function f_nativeVerticalComp(item)
        if not verticalCompEnabled or item.scale == nil then return end
        local projection = item.projection
        if type(projection) == "string" then
            local word = projection:lower()
            projection = (word == "perspective" or word == "true" or word == "yes" or word == "on") and 1 or 0
        else
            projection = tonumber(projection) or 0
        end
        local xangle = tonumber(item.xangle) or 0
        local focallength = tonumber(item.focallength) or 0
        if projection ~= 1 or xangle == 0 or focallength <= 0 then return end
        local itemY = tonumber(item.y) or 0
        local refDeltaY = packRowShift
        if gridSpacingExtra ~= 0 then
            refDeltaY = refDeltaY - gridSpacingExtra * f_nativeRowOfY(itemY)
        end
        local tangent = verticalCompTangent[xangle]
        if tangent == nil then
            tangent = math.tan(xangle * math.pi / 180)
            verticalCompTangent[xangle] = tangent
        end
        local perspectiveFactor = tangent / (focallength * (perspectiveReference / 320))
        local refLC = type(selectConfigRefLC) == "table" and selectConfigRefLC or {1280, 720}
        local currentY = itemY - (tonumber(refLC[2]) or 720) / 2
        local denominator = 1 + perspectiveFactor * currentY
        local numerator = 1 + perspectiveFactor * (currentY + refDeltaY)
        if denominator <= 0.05 or numerator <= 0.05 then return end
        local heightFactor = numerator / denominator
        if heightFactor < 0.5 then heightFactor = 0.5 elseif heightFactor > 2 then heightFactor = 2 end
        local scale = item.scale
        if type(scale) == "table" then
            local scaleX = tonumber(scale[1]) or 1
            item.scale = {scaleX, (tonumber(scale[2]) or scaleX) * heightFactor}
        else
            local scaleX = tonumber(scale) or 1
            item.scale = {scaleX, scaleX * heightFactor}
        end
    end
    -- The engine draws the real cursor outside this list; give it the same
    -- compensation so its box matches the cells/portraits it sits on.
    S.nativeVComp = f_nativeVerticalComp
    S.nativeVCompY = function(col, row)
        local info = type(motif) == "table" and motif.select_info or nil
        local grid = type(start) == "table" and start.t_grid or nil
        local cell = type(grid) == "table" and grid[row + 1] and grid[row + 1][col + 1] or nil
        local py = (type(info) == "table" and type(info.pos) == "table")
            and (tonumber(info.pos[2]) or 0) or 0
        return py + (type(cell) == "table" and (tonumber(cell.y) or 0) or 0)
    end

    -- Collect cursor anim handles so cursor items are not treated as portraits
    -- (and can receive cursor scale if needed).
    local cursorAnims = {}
    -- The engine bakes the screenpack's own cursor scale into each cursor item.
    -- It is recorded here so it can be divided back out: the module's Cursor
    -- scale must be the whole base, on both axes, like the portraits.
    local cursorPackScale = {}
    local function cursorScaleOf(params)
        if type(params) ~= "table" then return nil end
        local ok, sc = pcall(rawget, params, "scale")
        if not ok then return nil end
        local x, y
        if type(sc) == "table" then
            x = tonumber(sc[1])
            y = tonumber(sc[2]) or x
        else
            x = tonumber(sc)
            y = x
        end
        if x == nil or y == nil or x == 0 or y == 0 then return nil end
        return x, y
    end
    local function markCursorAnim(a, params)
        if a ~= nil then cursorAnims[a] = true end
        if a == nil then return end
        local x, y = cursorScaleOf(params)
        if x ~= nil then cursorPackScale[a] = {x, y} end
    end
    local function markCursorState(st)
        if type(st) ~= "table" then return end
        markCursorAnim(st.AnimData, st)
        if type(st.default) == "table" then markCursorAnim(st.default.AnimData, st.default) end
        if type(st.anim) == "table" then markCursorAnim(st.anim.AnimData, st.anim) end
    end
    local csx, csy = 1, 1
    if type(g) == "table" and type(g.cursor) == "table" then
        local csv = g.cursor.scale
        if type(csv) == "table" then
            csx = tonumber(csv[1]) or 1
            csy = tonumber(csv[2]) or tonumber(csv[1]) or 1
        else
            csx = tonumber(csv) or 1
            csy = csx
        end
    end
    if csx <= 0 then csx = 1 end
    if csy <= 0 then csy = 1 end
    if type(motif) == "table" and type(motif.select_info) == "table" then
        local si = motif.select_info
        for side = 1, 2 do
            local p = si['p' .. side]
            local cur = type(p) == "table" and p.cursor or nil
            if type(cur) == "table" then
                markCursorState(cur.active)
                markCursorState(cur.done)
            end
            for _, key in ipairs({
                'p' .. side .. '_cursor_active_data',
                'p' .. side .. '_cursor_done_data',
            }) do
                local d = si[key]
                if type(d) == "table" then
                    markCursorAnim(d.AnimData, d)
                    if type(d.default) == "table" then markCursorAnim(d.default.AnimData, d.default) end
                end
            end
        end
    end

    if type(selectBootLog) == "function" and (S.nativeItemLogCount or 0) < 8 then
        local g0 = type(start) == "table" and start.t_grid or nil
        local r0 = type(g0) == "table" and g0[1] or nil
        local c0 = type(r0) == "table" and r0[1] or nil
        local r1 = type(g0) == "table" and g0[2] or nil
        local c1 = type(r1) == "table" and r1[1] or nil
        S.nativeItemLogCount = (S.nativeItemLogCount or 0) + 1
        selectBootLog(string.format("NITEM n=%s gridX=%s,%s gridY=%s,%s scale=%s,%s lc=%s pos=%s,%s",
            tostring(#list), tostring(c0 and c0.x), tostring(c1 and c1.x),
            tostring(c0 and c0.y), tostring(c1 and c1.y),
            tostring(type(list[1]) == "table" and type(list[1].scale) == "table" and list[1].scale[1]),
            tostring(type(list[1]) == "table" and type(list[1].scale) == "table" and list[1].scale[2]),
            tostring(type(motif) == "table" and motif.info and motif.info.localcoord and motif.info.localcoord[1] or 0),
            tostring(type(info) == "table" and info.pos and info.pos[1]),
            tostring(type(info) == "table" and info.pos and info.pos[2])))
    end
    -- Flat (Cell Projection OFF) portraits: the module's own portrait.scale is
    -- the whole base -- the screenpack's [Select Info] portrait.scale pair is
    -- never read.  The engine bakes that pair into cell_data, so a portrait
    -- item's scale is divided by it first; the character's resolution factor
    -- (portraitscale * motif.localcoord[1] / char.localcoord) is kept.
    local flatNative = (cfg.cellProjection == false)
    local packPX, packPY = nil, nil
    if flatNative and type(portrait) == "table" then
        local ps = Ntv.f_motifGet(portrait, "scale")
        if type(ps) == "table" then
            packPX, packPY = tonumber(ps[1]), tonumber(ps[2]) or tonumber(ps[1])
        else
            packPX = tonumber(ps)
            packPY = packPX
        end
        if packPX == nil or packPY == nil or packPX == 0 or packPY == 0 then
            packPX, packPY = nil, nil
        end
    end
    local portraitAnims = nil
    if packPX ~= nil and type(main) == "table" and type(main.t_selChars) == "table" then
        portraitAnims = {}
        for _, ch in ipairs(main.t_selChars) do
            if type(ch) == "table" and ch.cell_data ~= nil then
                portraitAnims[ch.cell_data] = true
            end
        end
    end
    -- Background: the engine bakes the pack's [Select Info] cell.bg.scale into
    -- the cell item, so that pair is recorded to be divided out below.  The
    -- module's Background scale is then the whole base, on both axes.
    local packBgSX, packBgSY = nil, nil
    if type(cellBg) == "table" then
        local bsc = Ntv.f_motifGet(cellBg, "scale")
        if type(bsc) == "table" then
            packBgSX = tonumber(bsc[1])
            packBgSY = tonumber(bsc[2]) or packBgSX
        else
            packBgSX = tonumber(bsc)
            packBgSY = packBgSX
        end
        if packBgSX == nil or packBgSX == 0 then packBgSX = nil end
        if packBgSY == nil or packBgSY == 0 then packBgSY = nil end
    end
    -- RANDOM cell: the engine bakes the pack's cell.random.scale into the cell
    -- item too, so it is recorded to be divided back out below.  Without this
    -- the panel's Random scale multiplied the pack's pair instead of replacing
    -- it (and the item was treated as a portrait, so the row did nothing).
    local packRSX, packRSY = nil, nil
    if type(cellRandom) == "table" then
        local rsc = Ntv.f_motifGet(cellRandom, "scale")
        if type(rsc) == "table" then
            packRSX = tonumber(rsc[1])
            packRSY = tonumber(rsc[2]) or packRSX
        else
            packRSX = tonumber(rsc)
            packRSY = packRSX
        end
        if packRSX == nil or packRSX == 0 then packRSX = nil end
        if packRSY == nil or packRSY == 0 then packRSY = nil end
    end
    -- Replace an item's baked pair with the module's own (per axis).
    local function f_flatScale(item, baseX, baseY, modX, modY)
        if type(item) ~= "table" then return end
        local sc = item.scale
        if type(sc) == "table" then
            local sx = tonumber(sc[1]) or 0
            local sy = tonumber(sc[2]) or sx
            if baseX ~= nil then sx = sx / baseX end
            if baseY ~= nil then sy = sy / baseY end
            item.scale = {sx * modX, sy * modY}
        else
            local sx = tonumber(sc)
            if sx == nil then
                item.scale = {modX, modY}
                return
            end
            if baseX ~= nil then sx = sx / baseX end
            local sy = sx
            if baseY ~= nil and baseX ~= nil and baseX ~= 0 then
                -- a single pack number for both axes: keep their ratio
                sy = (tonumber(sc) or 0) / baseY
            end
            item.scale = {sx * modX, sy * modY}
        end
    end
    for _, item in ipairs(list) do
        if type(item) == "table" then
            f_nativeVerticalComp(item)
            local a = item.anim
            local isBg = (a ~= nil and cellBgAnim ~= nil and a == cellBgAnim)
            local isRandom = (a ~= nil and cellRandomAnim ~= nil and a == cellRandomAnim)
            local isSlot = (a ~= nil and cellSlotAnim ~= nil and a == cellSlotAnim)
            local isLoading = (a ~= nil and loadingAnim ~= nil and a == loadingAnim)
            local isCursor = (a ~= nil and cursorAnims[a] == true)
            if isBg then
                if flatNative then
                    -- OFF: the pack's cell.bg.scale is dropped; Background
                    -- scale alone is the base, on both axes.
                    f_flatScale(item, packBgSX, packBgSY, bsx, bsy)
                else
                    Ntv.f_nativeScaleItem(item, bsx, bsy)
                end
            elseif isCursor then
                -- Keep cursor on top (default order) and apply cursor scale.
                local pcs = cursorPackScale[a]
                if flatNative and pcs ~= nil then
                    -- OFF: the pack's cursor pair is dropped; Cursor scale
                    -- alone is the base, on both axes.
                    f_flatScale(item, pcs[1], pcs[2], ntvCursorScaleX, ntvCursorScaleY)
                else
                    Ntv.f_nativeScaleItem(item, ntvCursorScaleX, ntvCursorScaleY)
                end
            elseif isRandom then
                -- RANDOM cell: its own pair, never the portrait one.
                local rndCfg = (type(g) == "table") and Ntv.f_motifGet(g, "random") or nil
                local rpos = (type(rndCfg) == "table") and Ntv.f_motifGet(rndCfg, "pos") or nil
                local rposX = (type(rpos) == "table" and tonumber(rpos[1])) or 0
                local rposY = (type(rpos) == "table" and tonumber(rpos[2])) or 0
                item.x = (item.x or 0) + px + rposX
                item.y = (item.y or 0) + py + rposY
                if flatNative then
                    f_flatScale(item, packRSX, packRSY, rsx, rsy)
                else
                    Ntv.f_nativeScaleItem(item, rsx, rsy)
                end
            elseif not isSlot and not isLoading then
                item.x = (item.x or 0) + px
                item.y = (item.y or 0) + py
                if portraitAnims ~= nil and portraitAnims[a] and type(item.scale) == "table" then
                    -- keep resFix, drop the pack's pair, then apply the module's
                    local resFixX = (tonumber(item.scale[1]) or 0) / packPX
                    local resFixY = (tonumber(item.scale[2]) or 0) / packPY
                    item.scale = {resFixX * psx, resFixY * psy}
                else
                    Ntv.f_nativeScaleItem(item, psx, psy)
                end
            end
        end
    end

    -- Engine updateDrawList does not put the cursor in the batch (the real
    -- select draws it via f_drawCursor).  The panel preview only batchDraws
    -- this list, so without an explicit cursor item the icon never shows
    -- behind the settings.  Place P1/P2 active cursors on slot (1,1) of the
    -- native grid (first column, first row) so Cursor Scale is visible for
    -- both Cell Projection ON and OFF.
    -- Scale is applied here (not via the isCursor loop above) so we do not
    -- double-multiply when the same AnimData is already in cursorAnims.
    -- Panel preview only: on the real screen the engine's f_drawCursor handles
    -- the cursor (it knows the selected cell), and a fake one here would draw
    -- on top of slot (1,1) instead.
    if S.inPreview then
    do
        local grid = (type(start) == "table" and type(start.t_grid) == "table") and start.t_grid or nil
        local cell11 = nil
        if type(grid) == "table" then
            for r = 1, #grid do
                local row = grid[r]
                if type(row) == "table" then
                    for c = 1, #row do
                        local cell = row[c]
                        if type(cell) == "table" and (cell.x ~= nil or cell.y ~= nil) then
                            cell11 = cell
                            break
                        end
                    end
                end
                if cell11 ~= nil then break end
            end
            if cell11 == nil and type(grid[1]) == "table" then cell11 = grid[1][1] end
        end
        local baseX = (type(cell11) == "table" and tonumber(cell11.x)) or 0
        local baseY = (type(cell11) == "table" and tonumber(cell11.y)) or 0
        -- Prefer the style's main.pos when the grid has no coordinates yet
        if baseX == 0 and baseY == 0 then
            local players = (type(Ntv.f_nativePlayers) == "function" and Ntv.f_nativePlayers()) or nil
            local pos = type(players) == "table" and players.main and players.main.pos or nil
            if type(pos) == "table" then
                baseX = tonumber(pos[1]) or 0
                baseY = tonumber(pos[2]) or 0
            end
        end
        local si = (type(motif) == "table") and motif.select_info or nil
        if type(si) == "table" then
            for side = 1, 2 do
                local anim, params = nil, nil
                local p = si['p' .. side]
                local cur = type(p) == "table" and p.cursor or nil
                local active = type(cur) == "table" and cur.active or nil
                if type(active) == "table" then
                    params = active.default or active
                    anim = type(params) == "table" and params.AnimData or nil
                    if anim == nil then anim = active.AnimData end
                end
                if anim == nil then
                    local d = si['p' .. side .. '_cursor_active_data']
                    if type(d) == "table" then
                        anim = d.AnimData
                        params = d.default or d
                        if anim == nil and type(d.default) == "table" then
                            anim = d.default.AnimData
                        end
                    end
                end
                if anim ~= nil then
                    f_applySelectRefLC(anim)
                    local bsx, bsy = 1, 1
                    local baseScale = type(params) == "table" and params.scale or nil
                    if type(baseScale) == "table" then
                        bsx = tonumber(baseScale[1]) or 1
                        bsy = tonumber(baseScale[2]) or tonumber(baseScale[1]) or 1
                    else
                        bsx = tonumber(baseScale) or 1
                        bsy = bsx
                    end
                    local ox, oy = 0, 0
                    local off = type(params) == "table" and params.offset or nil
                    if type(off) == "table" then
                        ox = tonumber(off[1]) or 0
                        oy = tonumber(off[2]) or 0
                    end
                    -- With projection ON the cell.*-N scale replaces the motif's
                    -- base cursor scale (that is what the real select does).
                    -- Keeping both made this preview cursor 4x too small.
                    local sx, sy
                    if cfg.cellProjection == false then
                        -- OFF: the pack's own cursor pair is never read; the
                        -- panel's Cursor scale is the whole base (already
                        -- localcoord converted), on both axes.
                        sx, sy = ntvCursorScaleX, ntvCursorScaleY
                    else
                        sx, sy = bsx * ntvCursorScaleX, bsy * ntvCursorScaleY
                    end
                    if cfg.cellProjection ~= false and type(Xf) == "table"
                       and type(Xf.getCellTransform) == "function" then
                        local cscale = Xf.getCellTransform(0, 0, "scale", nil)
                        if type(cscale) == "table" then
                            sx = (tonumber(cscale[1]) or 1) * ntvCursorScaleX
                            sy = (tonumber(cscale[2]) or tonumber(cscale[1]) or 1) * ntvCursorScaleY
                        elseif cscale ~= nil then
                            local s1 = tonumber(cscale) or 1
                            sx, sy = s1 * ntvCursorScaleX, s1 * ntvCursorScaleY
                        end
                    end
                    list[#list + 1] = {
                        anim = anim,
                        x = baseX + ox,
                        y = baseY + oy,
                        facing = 1,
                        scale = {sx, sy},
                        xshear = 0,
                        angle = 0,
                        xangle = 0,
                        yangle = 0,
                        projection = 0,
                        focallength = 0,
                    }
                end
            end
        end
    end
    end -- S.inPreview

    -- >>> FIX: native double-grid <<<
    -- Shared anim handles: the engine materialises them at motif localcoord,
    -- the module forces 1280x720 on the ones it draws.  Put every anim in the
    -- native batch back on the reference localcoord the grid was authored in.
    -- (Do NOT use motif localcoord here: that breaks the cursor alignment.)
    do
        local lc = S.selectRefLC
        if S.nativeNormalizeLC ~= false and type(animSetLocalcoord) == "function"
           and type(lc) == "table" then
            local w = tonumber(lc[1]) or 1280
            local h = tonumber(lc[2]) or 720
            local function normalize(a)
                if a == nil then return end
                f_applySelectRefLC(a)
            end
            for _, it in ipairs(list) do
                if type(it) == "table" then normalize(it.anim) end
            end
            for a, _ in pairs(cursorAnims) do normalize(a) end
        end
    end
    -- <<< FIX <<<
    if type(selectBootLog) == "function" then
        local n = #list
        -- Always log tiny lists (the disappearance case). Cap noisy full lists.
        local should = (S.drawLogCount or 0) < 40 and (n < 20 or (S.drawLogCount or 0) < 6)
        if should then
            S.drawLogCount = (S.drawLogCount or 0) + 1
            local first = list[1] or {}
            local g = type(start) == "table" and start.t_grid or nil
            local alive = 0
            if type(g) == "table" then
                for r = 1, math.min(#g, tonumber(info and info.rows) or #g) do
                    local row = g[r]
                    if type(row) == "table" then
                        for c = 1, #row do
                            if row[c] ~= nil and row[c].skip ~= 1 then alive = alive + 1 end
                        end
                    end
                end
            end
            selectBootLog(string.format(
                "DRAW n=%d aliveCells=%d firstX=%s firstY=%s scale=%s proj=%s preview=%s baseFn=%s",
                n, alive,
                tostring(first.x), tostring(first.y),
                tostring(type(first.scale) == "table" and first.scale[1]),
                tostring(cfg.cellProjection),
                tostring(S.inPreview == true),
                tostring(type(baseFn))))
        end
    end
    return list
end


-- The parsed table the given style's module is drawing from right now.  Every
-- module keeps its own settings table under the same name in its environment
-- (carousel / sliding), and both are read back on every draw, so a value
-- written in place shows up on the next frame.  The native style has no module;
-- its table is kept here and applied to the engine when the style is active.
local STYLE_TABLES = {carousel = "carousel", sliding = "sliding", classic = "native"}
local function f_rowTable(style)
    local name = style or "carousel"
    local rec = styles[name]
    if rec == nil or rec.ok ~= true or type(rec.env) ~= "table" then return nil end
    local T = rec.env[STYLE_TABLES[name] or name]
    if type(T) ~= "table" then return nil end
    return T
end

local function f_pathGet(tbl, path)
    local v = tbl
    for _, k in ipairs(path) do
        if type(v) ~= "table" then return nil end
        v = v[k]
    end
    return v
end

local function f_pathSet(tbl, path, val)
    local v = tbl
    for i = 1, #path - 1 do
        if type(v) ~= "table" then return end
        v = v[path[i]]
    end
    if type(v) == "table" then v[path[#path]] = val end
end

-- Every editable value, one table per category.  "live" walks the carousel
-- table (what the draw reads each frame); "def" is where the line lives in the
-- def file.  [p1] and [p2] are edited separately now, so the same key names are
-- prefixed with the side to stay unique.
local function f_numRow(k, label, live, def, lo, hi, step, style, projOnly)
    local r = {kind = "num", k = k, label = label, step = step or 1, live = live, def = def,
               lo = lo, hi = hi, style = style or "carousel"}
    if projOnly == true then r.projOnly = true end
    return r
end

-- A row that steps through a short list of words instead of a number.  The word
-- is what the def stores, so the file stays readable.
local function f_optRow(k, label, live, def, options, default, style)
    return {kind = "opt", k = k, label = label, live = live, def = def,
            options = options, default = default or options[1], style = style or "carousel"}
end

local function f_optMatch(row, raw)
    local s = f_trim(tostring(raw or "")):lower()
    for _, opt in ipairs(row.options or {}) do
        if tostring(opt):lower() == s then return opt end
    end
    return nil
end

local function f_carSideRows(side)
    local function num(k, label, tail, key, comp, lo, hi, liveOff, defOff)
        local live = {side}
        for _, p in ipairs(tail) do live[#live + 1] = p end
        local target = {section = side, key = key}
        if comp ~= nil then target.comp = comp end
        local r = f_numRow(side .. "_" .. k, label, {live}, {target}, lo, hi)
        if liveOff ~= nil then r.liveOff = liveOff end
        if defOff ~= nil then r.defOff = defOff end
        return r
    end
    local rows = {
        num("posx", "Main offset X:", {"main", "pos", 1}, "main.pos", 1),
        num("posy", "Main offset Y:", {"main", "pos", 2}, "main.pos", 2),
        -- No upper bound: the projection mapper clamps each drawn row to the
        -- available cell.*-N table rows and spaces any overflow with the last
        -- real pitch, so a fan taller than ten rows is safe.
        num("uprows", "Up rows Number:", {"up", "rows"}, "up.rows", nil, 0, nil),
        num("downrows", "Down rows Number:", {"down", "rows"}, "down.rows", nil, 0, nil),
        num("left", "Main left columns number:", {"main", "left"}, "main.left", nil, 0, 30),
        num("right", "Right columns number:", {"main", "right"}, "main.right", nil, 0, 30),
        -- Fine nudge for the cursor icon only; the grid stays where it is.
        -- Lets you line the red box up with the cell without moving the fan.
        num("cursorx", "Cursor offset X:", {"cursor", "pos", "x", 1}, "cursor.pos.x",
            nil, -500, 500),
        num("upleft", "Up line 1 left columns number:", {"up", "left", 1}, "up.left", 1, 0, 30),
        num("upright", "Up line 1 right columns number:", {"up", "right", 1}, "up.right", 1, 0, 30),
        num("downleft", "Down line 1 left columns number:", {"down", "left", 1}, "down.left", 1, 0, 30),
        num("downright", "Down line 1 right columns number:", {"down", "right", 1}, "down.right", 1, 0, 30),
    }
    -- One entry per line the grid can draw: up to 10 lines up and 10 down.
    -- The def holds the values as comma lists (up.left = 5, 5, ...).
    for n = 2, 10 do
        local tag = " " .. n .. " "
        rows[#rows + 1] = num("upleft" .. n, "Up line" .. tag .. "left columns number:",
            {"up", "left", n}, "up.left", n, 0, 30)
        rows[#rows + 1] = num("upright" .. n, "Up line" .. tag .. "right columns number:",
            {"up", "right", n}, "up.right", n, 0, 30)
        rows[#rows + 1] = num("downleft" .. n, "Down line" .. tag .. "left columns number:",
            {"down", "left", n}, "down.left", n, 0, 30)
        rows[#rows + 1] = num("downright" .. n, "Down line" .. tag .. "right columns number:",
            {"down", "right", n}, "down.right", n, 0, 30)
    end
    -- Cell Size lives in [General] (shared by both players), not per-side, so
    -- its rows are only in the "Players" category (added there via
    -- f_generalRows("carousel")), not repeated under Player 1 / Player 2.

    -- projcol and the cursor X nudge are projection-ON-only: with the flat
    -- layout the cursor already lands right, so the row is hidden and the
    -- nudge is not applied at all.
    for _, r in ipairs(rows) do
        if r.k == "p1_projcol" or r.k == "p2_projcol"
           or r.k == "p1_cursorx" or r.k == "p2_cursorx" then
            r.projOnly = true
        end
    end

    return rows
end

-- General rows exist for every style: the live paths are the same ("general"
-- inside the style's table), only the def section differs.  The sliding keys
-- carry a "sl_" prefix and the native ones an "nt_" so the flat row list and the
-- panel item names stay unique.  Every style also carries a second target pair:
-- with Cell Projection OFF the same row edits the "generalOff" set instead
-- ([General off] / [Sliding general off] / [Native general off]), so the two
-- projection states never share a number.
local function f_generalRows(style)
    local section = "General"
    local prefix = ""
    local rowStyle = style
    local offSection = "General off"
    if style == "sliding" then
        section, prefix = "Sliding general", "sl_"
        offSection = "Sliding general off"
    elseif style == "native" then
        section, prefix, rowStyle = "Native general", "nt_", "classic"
        offSection = "Native general off"
    end
    local function row(k, label, path, key, comp, lo, hi, step, projHide, projOnly)
        local target = {section = section, key = key}
        if comp ~= nil then target.comp = comp end
        local r = f_numRow(prefix .. "gen_" .. k, label, {path}, {target}, lo, hi, step, rowStyle, projOnly)
        if offSection ~= nil then
            local offPath = {"generalOff"}
            for i = 2, #path do offPath[#offPath + 1] = path[i] end
            local offTarget = {section = offSection, key = key}
            if comp ~= nil then offTarget.comp = comp end
            r.liveOff = {offPath}
            r.defOff = {offTarget}
        end
        r.projHide = projHide
        return r
    end
    local rows = {
        row("cscalex", "Cursor scale X:", {"general", "cursor", "scale", 1}, "cursor.scale",
            1, 0, 100, 0.05),
        row("cscaley", "Cursor scale Y:", {"general", "cursor", "scale", 2}, "cursor.scale",
            2, 0, 100, 0.05),
        row("pscalex", "Portrait scale X:", {"general", "portrait", "scale", 1}, "portrait.scale",
            1, 0, 100, 0.05),
        row("pscaley", "Portrait scale Y:", {"general", "portrait", "scale", 2}, "portrait.scale",
            2, 0, 100, 0.05),
        -- RANDOM cell scale: its own pair, same defaults as the portraits, so it
        -- can be tuned separately from a character's portrait.
        row("rscalex", "Random scale X:", {"general", "random", "scale", 1}, "random.scale",
            1, 0, 100, 0.05),
        row("rscaley", "Random scale Y:", {"general", "random", "scale", 2}, "random.scale",
            2, 0, 100, 0.05),

        -- RANDOM cell nudge from its slot, one pair per player: every pane draws
        -- its own RANDOM sprite, so P1 can be centred without touching P2 (the
        -- portraits keep using "Portraits position X/Y").
        row("rposx1", (style == "native") and "Random Offset X:" or "P1 random offset X:", {"general", "random", "pos", 1}, "random.pos",
            1, -1000, 1000, 1),
        row("rposy1", (style == "native") and "Random Offset Y:" or "P1 random offset Y:", {"general", "random", "pos", 2}, "random.pos",
            2, -1000, 1000, 1),
        ((style ~= "native") and row("rposx2", "P2 random offset X:", {"general", "random", "pos", 3}, "random.pos",
            3, -1000, 1000, 1) or nil),
        ((style ~= "native") and row("rposy2", "P2 random offset Y:", {"general", "random", "pos", 4}, "random.pos",
            4, -1000, 1000, 1) or nil),
        row("bgscalex", "Background scale X:", {"general", "bg", "scale", 1}, "bg.scale",
            1, 0, 100, 0.05),
        row("bgscaley", "Background scale Y:", {"general", "bg", "scale", 2}, "bg.scale",
            2, 0, 100, 0.05),
        row("px", "Portraits offset X:", {"general", "portrait", "pos", 1}, "portrait.pos",
            1, -2000, 2000, 1),
        row("py", "Portraits offset Y:", {"general", "portrait", "pos", 2}, "portrait.pos",
            2, -2000, 2000, 1),
        row("cellSizeX", "Cell Size X:", {"general", "cellSize", 1}, "cell.size", 1, -100, 100, 1),
        row("cellSizeY", "Cell Size Y:", {"general", "cellSize", 2}, "cell.size", 2, -100, 100, 1),

    }
    -- Empty-cell behaviour: four separate variables (ON/OFF per style).
    if style == "sliding" then
        rows[#rows + 1] = {
            kind = "bool", k = "sl_showempty", label = "Show empty boxes:",
            live = {{"general", "showemptyboxes"}},
            def = {{section = "Sliding general", key = "showemptyboxes"}},
            liveOff = {{"generalOff", "showemptyboxes"}},
            defOff = {{section = "Sliding general off", key = "showemptyboxes"}},
            style = "sliding", valueLabels = {"ON", "OFF"},
        }
        rows[#rows + 1] = {
            kind = "bool", k = "sl_moveempty", label = "Move over empty boxes:",
            live = {{"general", "moveoveremptyboxes"}},
            def = {{section = "Sliding general", key = "moveoveremptyboxes"}},
            liveOff = {{"generalOff", "moveoveremptyboxes"}},
            defOff = {{section = "Sliding general off", key = "moveoveremptyboxes"}},
            style = "sliding", valueLabels = {"ON", "OFF"},
        }
    end
    -- Sliding only: the fine per-player X nudge for the cursor icon.  projOnly
    -- hides it while Cell Projection is OFF (the flat cursor is already right).
    if style == "sliding" then
        table.insert(rows, 3, f_numRow("sl_p1_cursorx", "P1 cursor offset X:",
            {{"p1", "cursor", "pos", "x", 1}},
            {{section = "Sliding p1", key = "cursor.pos.x"}}, -500, 500, 1, "sliding", true))
        table.insert(rows, 4, f_numRow("sl_p2_cursorx", "P2 cursor offset X:",
            {{"p2", "cursor", "pos", "x", 1}},
            {{section = "Sliding p2", key = "cursor.pos.x"}}, -500, 500, 1, "sliding", true))
    end
    -- Fan bend factor: carousel uses [General] bend, sliding uses
    -- [Sliding general] projection.bend (same live table field).  Native has no
    -- hinge, so it has no row.
    if style == "carousel" then
        rows[#rows + 1] = row("bend", "Projection bend:", {"general", "bend"},
            "bend", nil, 0, 2, 0.1, nil, true)
    elseif style == "sliding" then
        rows[#rows + 1] = row("bend", "Projection bend:", {"general", "bend"},
            "projection.bend", nil, 0, 2, 0.1, nil, true)
    end
    rows[#rows + 1] = row("spacing", "Spacing:", {"general", "spacing"}, "spacing",
        nil, -1000, 1000, 1)
    return rows
end

-- Sliding keeps one "Players" category: each side has its own anchor, while the
-- window shape (down rows, left/right columns) belongs to both players, so a
-- shared row writes [Sliding p1] and [Sliding p2] in one step.  Like the Basic
-- rows, every row that makes sense in both projection states carries a second
-- target pair for Cell Projection OFF ("p1Off"/"p2Off" in [Sliding p1 off] /
-- [Sliding p2 off]); the two skew-related rows (main.left, main.center) are
-- projection-ON-only and have no OFF pair.
local function f_slidingPlayerRows()
    local function row(k, label, live, def, lo, hi)
        return f_numRow("sl_" .. k, label, live, def, lo, hi, 1, "sliding")
    end
    local function pos(side, comp, label)
        local r = row(side .. "_pos" .. ((comp == 1) and "x" or "y"), label,
            {{side, "main", "pos", comp}},
            {{section = "Sliding " .. side, key = "main.pos", comp = comp}},
            -2000, 2000)
        r.liveOff = {{side .. "Off", "main", "pos", comp}}
        r.defOff = {{section = "Sliding " .. side .. " off", key = "main.pos", comp = comp}}
        return r
    end
    local function shared(k, label, tail, key, lo, hi)
        local r = row(k, label,
            {{"p1", tail[1], tail[2]}, {"p2", tail[1], tail[2]}},
            {{section = "Sliding p1", key = key}, {section = "Sliding p2", key = key}},
            lo, hi)
        r.liveOff = {{"p1Off", tail[1], tail[2]}, {"p2Off", tail[1], tail[2]}}
        r.defOff = {{section = "Sliding p1 off", key = key},
                    {section = "Sliding p2 off", key = key}}
        return r
    end
    local function opt(k, label, path, key, options, default)
        local r = f_optRow("sl_" .. k, label,
            {{"general", path}},
            {{section = "Sliding general", key = key}},
            options, default, "sliding")
        r.liveOff = {{"generalOff", path}}
        r.defOff = {{section = "Sliding general off", key = key}}
        return r
    end
    -- Both new rows only mean something with Cell Projection ON: a flat pane has
    -- no skew, so there is nothing to hang on the anchor's left and no flat
    -- column to measure the counts around.  projOnly hides them otherwise, so
    -- they carry no OFF pair: [Sliding ... off] holds no key for them and the
    -- pane geometry ignores both numbers with the projection off.
    local function sharedProj(k, label, tail, key, lo, hi)
        local r = row(k, label,
            {{"p1", tail[1], tail[2]}, {"p2", tail[1], tail[2]}},
            {{section = "Sliding p1", key = key}, {section = "Sliding p2", key = key}},
            lo, hi)
        r.projOnly = true
        return r
    end
    local function sharedBool(k, label, tail, key)
        return {
            kind = "bool", k = "sl_" .. k, label = label,
            live = {{"p1", tail[1], tail[2]}, {"p2", tail[1], tail[2]}},
            def = {{section = "Sliding p1", key = key},
                   {section = "Sliding p2", key = key}},
            style = "sliding",
            projOnly = true,
        }
    end
    local rows = {
        -- Which way the list grows.  DOWN keeps the pane width and brings rows
        -- in as the cursor walks down; RIGHT keeps the pane height and brings
        -- columns in as it walks right (no hidden rows at all).
        opt("dir", "Sliding direction:", "direction", "direction",
            {"Down", "Right"}, "Down"),
        -- Which axis the roster fills first: LEFT > RIGHT packs a whole row at a
        -- time (the partial edge is the last row), UP > DOWN packs a whole
        -- column at a time (the partial edge is the last column).
        opt("order", "Chars order:", "charsorder", "chars.order",
            {"Left > Right", "Up > Down"}, "Left > Right"),
        pos("p1", 1, "P1 Main offset X:"),
        pos("p1", 2, "P1 Main offset Y:"),
        pos("p2", 1, "P2 Main offset X:"),
        pos("p2", 2, "P2 Main offset Y:"),
        shared("downrows", "Down rows Number:", {"down", "rows"}, "down.rows", 0, 30),
        -- columns added to the LEFT of main.pos: they take negative offsets, so
        -- the anchor keeps its place and the pane grows sideways
        sharedProj("left", "Left columns number:", {"main", "left"}, "main.left", 0, 30),
        shared("right", "Right columns number:", {"main", "right"}, "main.right", 0, 30),
        -- Cell Size lives in [Sliding general] (shared by both players), not per-side.
        -- Added via f_generalRows("sliding") below.
        -- Projection anchor column: per-side, ON/OFF separate.  projOnly so the
        -- row is hidden while Cell Projection is OFF -- the flat pane has no
        -- projection column to pin around.
        row("projcol", "Projection anchor column:", {{"p1", "main", "projcol"}, {"p2", "main", "projcol"}},
            {{section = "Sliding p1", key = "main.projcol"}, {section = "Sliding p2", key = "main.projcol"}}, -30, 30),
        -- ON: the two counts are measured from the pack's flat (no-skew) column
        -- instead of from main.pos, so an equal split is symmetric and the flat
        -- column never slides when the counts change
        sharedBool("center", "Left/right around flat column:", {"main", "center"}, "main.center"),
    }
    -- Cell Size rows already carry their OFF targets from f_generalRows("sliding").
    -- Do NOT index rows[#rows-N] here: that hit Left/Right columns and made
    -- "Right columns number" write into cell.size component 2 (Cell Size Y).
    -- projcol ON/OFF separate per side
    local pcX = rows[#rows - 1]
    pcX.liveOff = {{"p1Off", "main", "projcol"}, {"p2Off", "main", "projcol"}}
    pcX.defOff = {{section = "Sliding p1 off", key = "main.projcol"}, {section = "Sliding p2 off", key = "main.projcol"}}
    -- projcol is hidden when Cell Projection is OFF
    for _, r in ipairs(rows) do
        if r.k == "sl_projcol" then r.projOnly = true end
    end

    return rows
end

-- Native has a single grid shared by both players, so its Players category has
-- one anchor and one shape.  The counts use the same convention as sliding:
-- down.rows / main.right are the cells beyond the main one.  Like the Basic
-- rows, each one carries a second target pair for Cell Projection OFF
-- ("playersOff" in [Native players off]).
local function f_nativePlayerRows()
    local section = "Native players"
    local offSection = "Native players off"
    local function row(k, label, path, key, comp, lo, hi)
        local live = {"players"}
        local offLive = {"playersOff"}
        for _, p in ipairs(path) do
            live[#live + 1] = p
            offLive[#offLive + 1] = p
        end
        local target = {section = section, key = key}
        local offTarget = {section = offSection, key = key}
        if comp ~= nil then
            target.comp = comp
            offTarget.comp = comp
        end
        local r = f_numRow("nt_" .. k, label, {live}, {target}, lo, hi, 1, "classic")
        r.liveOff = {offLive}
        r.defOff = {offTarget}
        return r
    end
    return {
        row("posx", "Main offset X:", {"main", "pos", 1}, "main.pos", 1, -2000, 2000),
        row("posy", "Main offset Y:", {"main", "pos", 2}, "main.pos", 2, -2000, 2000),
        row("downrows", "Down rows Number:", {"down", "rows"}, "down.rows", nil, 0, 30),
        -- columns added to the left of the anchor cell: negative x offsets, so
        -- the anchor stays put and the grid grows leftwards
        row("left", "Left columns number:", {"main", "left"}, "main.left", nil, 0, 30),
        row("right", "Right columns number:", {"main", "right"}, "main.right", nil, 0, 30),
        -- Projection anchor column: the no-skew column the projected layout is
        -- built around.  Hidden while Cell Projection is OFF.
        (function()
            local r = f_numRow("nt_projcol", "Projection anchor column:",
                {{"players", "main", "projcol"}},
                {{section = "Native players", key = "main.projcol"}},
                -30, 30, 1, "classic", true)
            r.liveOff = {{"playersOff", "main", "projcol"}}
            r.defOff = {{section = "Native players off", key = "main.projcol"}}
            r.projOnly = true
            -- locked at 7: hidden in BOTH projection states (projHide hides it
            -- while ON, projOnly while OFF) so it can never be changed by hand
            r.projHide = true
            return r
        end)(),
        -- ON: the two counts are measured from the pack's flat (no-skew) column
        -- instead of from main.pos, so an equal split is symmetric and the flat
        -- column never slides when the counts change
        {
            kind = "bool", k = "nt_center", label = "Left/right around flat column:",
            live = {{"players", "main", "center"}},
            def = {{section = "Native players", key = "main.center"}},
            liveOff = {{"playersOff", "main", "center"}},
            defOff = {{section = "Native players off", key = "main.center"}},
            style = "classic",
            projOnly = true,
            -- locked ON: hidden in both projection states so the layout cannot
            -- be broken by an accidental edit
            projHide = true,
        },
    }
end

-- Every carousel section is stored twice by the module: the projected numbers
-- [p1] / [p2] / [cursor] / [slide] / [spacing] hold and the flat ones the same
-- sections with " off" appended, kept in the live table as the "Off" siblings of
-- those keys.  A row only names the value it edits, so the Cell Projection OFF
-- pair is derived from the ON one here -- the same row, the other set of numbers.
local carOffLive = {p1 = "p1Off", p2 = "p2Off", cursor = "cursorOff", slide = "slideOff",
                    spacing = "spacingOff", general = "generalOff"}
local carOffSection = {p1 = "p1 off", p2 = "p2 off", cursor = "cursor off",
                       slide = "slide off", spacing = "spacing off", General = "General off"}
local function f_carAttachOff(rows)
    for _, row in ipairs(rows or {}) do
        -- a projOnly row is hidden while the projection is OFF, so nothing ever
        -- edits its OFF twin: deriving a pair would put keys in [p1 off] the
        -- module does not read
        if row.projOnly ~= true
           and row.liveOff == nil and type(row.live) == "table" and type(row.def) == "table" then
            local offLive, offDef, ok = {}, {}, true
            for i, tg in ipairs(row.def) do
                local live = row.live[i]
                local newLive = (type(live) == "table") and carOffLive[live[1]] or nil
                local newSect = carOffSection[tg.section]
                if newLive == nil or newSect == nil then
                    ok = false
                else
                    local p = {newLive}
                    for j = 2, #live do p[j] = live[j] end
                    offLive[i] = p
                    offDef[i] = {section = newSect, key = tg.key,
                                 comp = tg.comp, occ = tg.occ}
                end
            end
            if ok then
                row.liveOff = offLive
                row.defOff = offDef
            end
        end
    end
end

-- Cursor, Slide and the General rows all edit the same grid, so they live in
-- one "Basic" section instead of three.
local CAR_CATS = {}
do
    local basic = {
        {kind = "bool", k = "cvis", label = "Cursor visible",
         live = {{"cursor", "visible"}}, def = {{section = "cursor", key = "visible"}}},
        {kind = "bool", k = "cslide", label = "Cursor slides",
         live = {{"cursor", "slide"}}, def = {{section = "cursor", key = "slide"}}},
        f_numRow("stime", "Slide time",
            {{"slide", "time"}}, {{section = "slide", key = "time"}}, 1, 120),
        -- "Slide whole screen" removed from menu per user request (kept in config).
    }
    for _, row in ipairs(f_generalRows("carousel")) do basic[#basic + 1] = row end
    -- Move Spacing section parameters into Players so they are always available
    -- (the old standalone "Spacing" category is removed).
    basic[#basic + 1] = f_numRow("spux", "Gap up X:", {{"spacing", "up", 1}}, {{section = "spacing", key = "up", comp = 1}})
    basic[#basic + 1] = f_numRow("spuy", "Gap up Y:", {{"spacing", "up", 2}}, {{section = "spacing", key = "up", comp = 2}})
    basic[#basic + 1] = f_numRow("spdx", "Gap down X:", {{"spacing", "down", 1}}, {{section = "spacing", key = "down", comp = 1}})
    basic[#basic + 1] = f_numRow("spdy", "Gap down Y:", {{"spacing", "down", 2}}, {{section = "spacing", key = "down", comp = 2}})
    basic[#basic + 1] = f_numRow("splx", "Gap left X:", {{"spacing", "left", 1}}, {{section = "spacing", key = "left", comp = 1}})
    basic[#basic + 1] = f_numRow("sply", "Gap left Y:", {{"spacing", "left", 2}}, {{section = "spacing", key = "left", comp = 2}})
    basic[#basic + 1] = f_numRow("sprx", "Gap right X:", {{"spacing", "right", 1}}, {{section = "spacing", key = "right", comp = 1}})
    basic[#basic + 1] = f_numRow("spry", "Gap right Y:", {{"spacing", "right", 2}}, {{section = "spacing", key = "right", comp = 2}})
    -- Shared projection controls (apply to both players).  Kept in "Players"
    -- (shared category) instead of per-player P1/P2.
    do
        local r = f_numRow("car_projcol", "Projection anchor column:",
            {{"p1", "main", "projcol"}, {"p2", "main", "projcol"}},
            {{section = "p1", key = "main.projcol"}, {section = "p2", key = "main.projcol"}},
            -30, 30, 1, "carousel", true)
        r.liveOff = {{"p1Off", "main", "projcol"}, {"p2Off", "main", "projcol"}}
        r.defOff = {{section = "p1 off", key = "main.projcol"}, {section = "p2 off", key = "main.projcol"}}
        r.projOnly = true
        basic[#basic + 1] = r
    end
    do
        local r = {
            kind = "bool", k = "car_center", label = "Left/right around flat column:",
            live = {{"p1", "main", "center"}, {"p2", "main", "center"}},
            def = {{section = "p1", key = "main.center"}, {section = "p2", key = "main.center"}},
            liveOff = {{"p1Off", "main", "center"}, {"p2Off", "main", "center"}},
            defOff = {{section = "p1 off", key = "main.center"}, {section = "p2 off", key = "main.center"}},
            style = "carousel",
            projOnly = true,
        }
        basic[#basic + 1] = r
    end
    -- Carousel only, and the two Cell Projection states keep separate values:
    -- [General] fillline / [General off] fillline.  OFF (the default) is the
    -- old behaviour -- a line with fewer chars than its column count leaves the
    -- extra slots empty; ON repeats the line's own characters to fill it.
    basic[#basic + 1] = {
        kind = "bool", k = "car_fillline", label = "Fill line with repeated chars:",
        live = {{"general", "fillline"}},
        def = {{section = "General", key = "fillline"}},
        liveOff = {{"generalOff", "fillline"}},
        defOff = {{section = "General off", key = "fillline"}},
        style = "carousel",
    }
    CAR_CATS = {
        {k = "p1", label = "Player 1", rows = f_carSideRows("p1")},
        {k = "p2", label = "Player 2", rows = f_carSideRows("p2")},
        {k = "players", label = "Players", rows = basic},
    }
end
for _, cat in ipairs(CAR_CATS) do f_carAttachOff(cat.rows) end

local slidingPlayerRows = f_slidingPlayerRows()
for _, row in ipairs(f_generalRows("sliding")) do
    slidingPlayerRows[#slidingPlayerRows + 1] = row
end
local SLIDING_CATS = {
    {k = "players", label = "Players", rows = slidingPlayerRows},
}

local nativePlayerRows = f_nativePlayerRows()
for _, row in ipairs(f_generalRows("native")) do
    nativePlayerRows[#nativePlayerRows + 1] = row
end
nativePlayerRows[#nativePlayerRows + 1] = {
    kind = "bool", k = "nt_emptyspaces", label = "Allow empty spaces:",
    live = {{"allowEmptySpaces"}},
    def = {{section = "Native general", key = "allow.empty.spaces"}},
    style = "classic",
}
-- Empty-box options for the Native grid, separate values for ON/OFF.
nativePlayerRows[#nativePlayerRows + 1] = {
    kind = "bool", k = "nt_showempty", label = "Show empty boxes:",
    live = {{"general", "showemptyboxes"}},
    def = {{section = "Native general", key = "showemptyboxes"}},
    liveOff = {{"generalOff", "showemptyboxes"}},
    defOff = {{section = "Native general off", key = "showemptyboxes"}},
    style = "classic", valueLabels = {"ON", "OFF"},
}
nativePlayerRows[#nativePlayerRows + 1] = {
    kind = "bool", k = "nt_moveempty", label = "Move over empty boxes:",
    live = {{"general", "moveoveremptyboxes"}},
    def = {{section = "Native general", key = "moveoveremptyboxes"}},
    liveOff = {{"generalOff", "moveoveremptyboxes"}},
    defOff = {{section = "Native general off", key = "moveoveremptyboxes"}},
    style = "classic", valueLabels = {"ON", "OFF"},
}
-- Native-only Cell Size / Spacing rows, with their own keys (not the
-- carousel/sliding ones).  Appended here so they always show in Players.
do
    local function nrow(k, label, path, key, comp, lo, hi, step)
        local r = f_numRow("nt_" .. k, label, {{"general", path, comp}},
            {{section = "Native general", key = key, comp = comp}},
            lo, hi, step, "classic")
        local offPath = {"generalOff", path, comp}
        r.liveOff = {offPath}
        r.defOff = {{section = "Native general off", key = key, comp = comp}}
        return r
    end
    nativePlayerRows[#nativePlayerRows + 1] = nrow("cellSizeX", "Cell Size X:",
        "cellSize", "cell.size", 1, -100, 100, 1)
    nativePlayerRows[#nativePlayerRows + 1] = nrow("cellSizeY", "Cell Size Y:",
        "cellSize", "cell.size", 2, -100, 100, 1)
    local spacingRow = f_numRow("nt_spacing", "Spacing:",
        {{"general", "spacing"}},
        {{section = "Native general", key = "spacing"}},
        -1000, 1000, 1, "classic")
    spacingRow.liveOff = {{"generalOff", "spacing"}}
    spacingRow.defOff = {{section = "Native general off", key = "spacing"}}
    nativePlayerRows[#nativePlayerRows + 1] = spacingRow
end
local NATIVE_CATS = {
    {k = "players", label = "Players", rows = nativePlayerRows},
}

Ntv.f_nativeSelectRows = function(side)
    local function target(path, key, comp)
        local tg = {native = true, section = "Select Info", key = side .. "." .. path .. "." .. key}
        if comp ~= nil then tg.comp = comp end
        return {tg}
    end
    local function num(id, label, path, key, comp, lo, hi, step)
        local row = f_numRow("nt_" .. side .. "_" .. id, side .. " " .. label,
            {}, target(path, key, comp), lo, hi, step or 1, "classic")
        row.label = row.label .. ":"
        return row
    end
    local function cycle(id, label, path, key, options, default)
        return {kind = "opt", k = "nt_" .. side .. "_" .. id,
            label = side .. " " .. label .. ":", live = {}, def = target(path, key),
            options = options, default = default, style = "classic"}
    end
    local function toggle(id, label, path, key, valueLabels)
        return {kind = "bool", k = "nt_" .. side .. "_" .. id,
            label = side .. " " .. label .. ":", valueLabels = valueLabels,
            live = {}, def = target(path, key), style = "classic"}
    end
    local rows = {
        num("face_offset_x", "face offset X", "face", "offset", 1),
        num("face_offset_y", "face offset Y", "face", "offset", 2),
        num("face_scale_x", "face scale X", "face", "scale", 1, nil, nil, 0.1),
        num("face_scale_y", "face scale Y", "face", "scale", 2, nil, nil, 0.1),
        cycle("face_facing", "face facing", "face", "facing", {"1", "-1"}, "1"),
        toggle("face_applypal", "face applypal", "face", "applypal", {"YES", "NO"}),
        cycle("face_layerno", "face layerno", "face", "layerno", {"0", "1", "2"}, "2"),
        cycle("face2_projection", "face2 projection", "face2", "projection",
            {"perspective", "orthographic"}, "perspective"),
        num("face2_yangle", "face2 yangle", "face2", "yangle", nil, nil, nil, 0.5),
        cycle("face2_layerno", "face2 layerno", "face2", "layerno", {"0", "1", "2"}, "2"),
        num("face2_focallength", "face2 focallength", "face2", "focallength"),
        num("face2_offset_x", "face2 offset X", "face2", "offset", 1),
        num("face2_offset_y", "face2 offset Y", "face2", "offset", 2),
        num("face2_scale_x", "face2 scale X", "face2", "scale", 1, nil, nil, 0.1),
        num("face2_scale_y", "face2 scale Y", "face2", "scale", 2, nil, nil, 0.1),
        cycle("face2_facing", "face2 facing", "face2", "facing", {"1", "-1"}, "1"),
        toggle("face2_applypal", "face2 applypal", "face2", "applypal", {"YES", "NO"}),
        num("name_offset_x", "name offset X", "name", "offset", 1),
        num("name_offset_y", "name offset Y", "name", "offset", 2),
        num("name_scale_x", "name scale X", "name", "scale", 1, nil, nil, 0.1),
        num("name_scale_y", "name scale Y", "name", "scale", 2, nil, nil, 0.1),
        num("name_spacing_x", "name spacing X", "name", "spacing", 1),
        num("name_spacing_y", "name spacing Y", "name", "spacing", 2),
        cycle("name_layerno", "name layerno", "name", "layerno", {"0", "1", "2"}, "2"),
        num("teammenu_pos_x", "teammenu pos X", "teammenu", "pos", 1),
        num("teammenu_pos_y", "teammenu pos Y", "teammenu", "pos", 2),
        num("teammenu_selftitle_scale_x", "teammenu selftitle scale X",
            "teammenu.selftitle", "scale", 1, nil, nil, 0.05),
        num("teammenu_selftitle_scale_y", "teammenu selftitle scale Y",
            "teammenu.selftitle", "scale", 2, nil, nil, 0.05),
        num("teammenu_selftitle_offset_x", "teammenu selftitle offset X",
            "teammenu.selftitle", "offset", 1),
        num("teammenu_selftitle_offset_y", "teammenu selftitle offset Y",
            "teammenu.selftitle", "offset", 2),
        cycle("teammenu_selftitle_layerno", "teammenu selftitle layerno",
            "teammenu.selftitle", "layerno", {"0", "1", "2"}, "2"),
        cycle("teammenu_selftitle_projection", "teammenu selftitle projection",
            "teammenu.selftitle", "projection", {"perspective", "orthographic"}, "perspective"),
        num("teammenu_selftitle_yangle", "teammenu selftitle yangle",
            "teammenu.selftitle", "yangle", nil, nil, nil, 0.5),
        num("teammenu_selftitle_focallength", "teammenu selftitle focallength",
            "teammenu.selftitle", "focallength"),
        num("teammenu_item_offset_x", "teammenu item offset X", "teammenu.item", "offset", 1),
        num("teammenu_item_offset_y", "teammenu item offset Y", "teammenu.item", "offset", 2),
        num("teammenu_item_spacing_x", "teammenu item spacing X", "teammenu.item", "spacing", 1),
        num("teammenu_item_spacing_y", "teammenu item spacing Y", "teammenu.item", "spacing", 2),
        num("teammenu_item_font", "teammenu item font index", "teammenu.item", "font", 1, 0, 9),
        num("teammenu_item_font_bank", "teammenu item font bank", "teammenu.item", "font", 2),
        num("teammenu_item_font_align", "teammenu item font align", "teammenu.item", "font", 3),
        cycle("teammenu_item_layerno", "teammenu item layerno",
            "teammenu.item", "layerno", {"0", "1", "2"}, "2"),
        cycle("teammenu_item_active_layerno", "teammenu item active layerno",
            "teammenu.item.active", "layerno", {"0", "1", "2"}, "2"),
        num("teammenu_item_cursor_offset_x", "teammenu item cursor offset X",
            "teammenu.item.cursor", "offset", 1),
        num("teammenu_item_cursor_offset_y", "teammenu item cursor offset Y",
            "teammenu.item.cursor", "offset", 2),
        num("teammenu_item_cursor_anim", "teammenu item cursor anim",
            "teammenu.item.cursor", "anim"),
        cycle("teammenu_item_cursor_layerno", "teammenu item cursor layerno",
            "teammenu.item.cursor", "layerno", {"0", "1", "2"}, "2"),
        num("teammenu_value_icon_offset_x", "teammenu value icon offset X",
            "teammenu.value.icon", "offset", 1),
        num("teammenu_value_icon_offset_y", "teammenu value icon offset Y",
            "teammenu.value.icon", "offset", 2),
        cycle("teammenu_value_icon_layerno", "teammenu value icon layerno",
            "teammenu.value.icon", "layerno", {"0", "1", "2"}, "2"),
        num("teammenu_value_empty_icon_offset_x", "teammenu value empty icon offset X",
            "teammenu.value.empty.icon", "offset", 1),
        num("teammenu_value_empty_icon_offset_y", "teammenu value empty icon offset Y",
            "teammenu.value.empty.icon", "offset", 2),
        cycle("teammenu_value_empty_icon_layerno", "teammenu value empty icon layerno",
            "teammenu.value.empty.icon", "layerno", {"0", "1", "2"}, "2"),
        num("teammenu_value_spacing_x", "teammenu value spacing X",
            "teammenu.value", "spacing", 1),
        num("teammenu_value_spacing_y", "teammenu value spacing Y",
            "teammenu.value", "spacing", 2),
        num("palmenu_pos_x", "palmenu pos X", "palmenu", "pos", 1),
        num("palmenu_pos_y", "palmenu pos Y", "palmenu", "pos", 2),
        num("palmenu_bg_anim", "palmenu bg anim", "palmenu.bg", "anim"),
        cycle("palmenu_bg_facing", "palmenu bg facing", "palmenu.bg", "facing",
            {"1", "-1"}, side == "p1" and "1" or "-1"),
        num("palmenu_bg_offset_x", "palmenu bg offset X", "palmenu.bg", "offset", 1),
        num("palmenu_bg_offset_y", "palmenu bg offset Y", "palmenu.bg", "offset", 2),
        cycle("palmenu_bg_layerno", "palmenu bg layerno", "palmenu.bg", "layerno",
            {"0", "1", "2"}, "2"),
        num("palmenu_text_offset_x", "palmenu text offset X", "palmenu.text", "offset", 1),
        num("palmenu_text_offset_y", "palmenu text offset Y", "palmenu.text", "offset", 2),
        num("palmenu_text_scale_x", "palmenu text scale X", "palmenu.text", "scale", 1, nil, nil, 0.05),
        num("palmenu_text_scale_y", "palmenu text scale Y", "palmenu.text", "scale", 2, nil, nil, 0.05),
        cycle("palmenu_text_layerno", "palmenu text layerno", "palmenu.text", "layerno",
            {"0", "1", "2"}, "2"),
        num("palmenu_number_offset_x", "palmenu number offset X", "palmenu.number", "offset", 1),
        num("palmenu_number_offset_y", "palmenu number offset Y", "palmenu.number", "offset", 2),
        num("palmenu_number_scale_x", "palmenu number scale X", "palmenu.number", "scale", 1, nil, nil, 0.05),
        num("palmenu_number_scale_y", "palmenu number scale Y", "palmenu.number", "scale", 2, nil, nil, 0.05),
        cycle("palmenu_number_layerno", "palmenu number layerno", "palmenu.number", "layerno",
            {"0", "1", "2"}, "2"),
    }
    for _, row in ipairs(rows) do
        if row.k == "nt_" .. side .. "_name_scale_x"
            or row.k == "nt_" .. side .. "_name_scale_y" then
            row.default = 1
        end
    end
    local visibleRows = {}
    for _, row in ipairs(rows) do
        local target = row.def and row.def[1] or nil
        local key = type(target) == "table" and target.key or ""
        if not key:match("^" .. side .. "%.teammenu%.")
            and not key:match("^" .. side .. "%.palmenu%.") then
            visibleRows[#visibleRows + 1] = row
        end
    end
    return visibleRows
end
local globalRows = {p1 = Ntv.f_nativeSelectRows("p1"), p2 = Ntv.f_nativeSelectRows("p2")}
NATIVE_CATS[#NATIVE_CATS + 1] = {
    k = "p1_global", label = "Player 1 (Global)", rows = globalRows.p1}
NATIVE_CATS[#NATIVE_CATS + 1] = {
    k = "p2_global", label = "Player 2 (Global)", rows = globalRows.p2}

local function f_globalRowsForStyle(side, style)
    local rows = {}
    for _, source in ipairs(globalRows[side]) do
        local row = {}
        for k, v in pairs(source) do row[k] = v end
        row.k = style .. "_global_" .. side .. "_" .. source.k
        row.style = style
        rows[#rows + 1] = row
    end
    return rows
end

CAR_CATS[#CAR_CATS + 1] = {
    k = "carousel_p1_global", label = "Player 1 (Global)",
    rows = f_globalRowsForStyle("p1", "carousel")}
CAR_CATS[#CAR_CATS + 1] = {
    k = "carousel_p2_global", label = "Player 2 (Global)",
    rows = f_globalRowsForStyle("p2", "carousel")}

SLIDING_CATS[#SLIDING_CATS + 1] = {
    k = "sliding_p1_global", label = "Player 1 (Global)",
    rows = f_globalRowsForStyle("p1", "sliding")}
SLIDING_CATS[#SLIDING_CATS + 1] = {
    k = "sliding_p2_global", label = "Player 2 (Global)",
    rows = f_globalRowsForStyle("p2", "sliding")}

-- Stage carousel (Carousel_Stage_Select.lua).  That module drives ONE grid for
-- the whole stage menu (the stage cursor is shared), so everything it owns
-- lives in a single "Basic" section: grid shape and spacing, slide time, and
-- the thumbnail/text placement.  The rows write the keys the module already
-- reads: shape and spacing from [Carousel], the anchor from [Stage select], the
-- thumbnail scale/offset from [Stage portraits].  A "pair" row writes both
-- components of a two-number line, so the uniform scale stays uniform.
local function f_stageRow(k, label, targets, lo, hi, step, default, fill)
    local row = f_numRow("st_" .. k, label, nil, targets, lo, hi, step, "stage")
    row.default = default
    row.fill = fill
    return row
end

local function f_stageNum(k, label, section, key, comp, lo, hi, step, default, fill)
    local tg = {section = section, key = key}
    if comp ~= nil then tg.comp = comp end
    return f_stageRow(k, label, {tg}, lo, hi, step, default, fill)
end

-- The screenpack's own number for a [Native stage] key the def does not have
-- yet.  Only the stage module keeps the pre-edit snapshot of the motif, so it
-- lends the value through its API; without that module the row falls back to
-- the shipped default.
local function f_nativeStageBase(key, comp)
    local api = f_stageApi()
    if api == nil or type(api.nativeBase) ~= "function" then return nil end
    local ok, v = pcall(api.nativeBase, key, comp)
    if not ok then return nil end
    return tonumber(v)
end

-- [Native stage] rows belong to the engine's own stage list (style "classic")
-- and are independent from the carousel keys above: editing them moves the
-- native block only.  A key missing from the def shows -- and keeps -- the
-- screenpack's value, so a pack looks untouched until something is edited.
local function f_nativeStageRow(k, label, key, comp, pair, lo, hi, step, default)
    local defs
    if pair then
        -- one row, both components: the picture never gets a broken aspect
        defs = {{section = "Native stage", key = key, comp = 1},
                {section = "Native stage", key = key, comp = 2}}
    else
        local tg = {section = "Native stage", key = key}
        if comp ~= nil then tg.comp = comp end
        defs = {tg}
    end
    local row = f_stageRow(k, label, defs, lo, hi, step, default)
    row.baseGet = function(t) return f_nativeStageBase(t.key, t.comp) end
    return row
end

local STAGE_CATS = {
    {k = "st_basic", label = "Basic", rows = {
        -- grid
        f_stageNum("posx", "Main offset X:", "Stage select", "stage.pos", 1,
            -2000, 2000, 1, 640, "640, 707"),
        f_stageNum("posy", "Main offset Y:", "Stage select", "stage.pos", 2,
            -2000, 2000, 1, 707, "640, 707"),
        f_stageNum("uprows", "Up rows Number:", "Carousel", "STAGE_ROWS_UP", nil, 0, 10, 1, 2),
        f_stageNum("downrows", "Down rows Number:", "Carousel", "STAGE_ROWS_DOWN", nil, 0, 10, 1, 2),
        f_stageNum("left", "Main left columns number:", "Carousel", "STAGE_COLS_LEFT", nil, 0, 10, 1, 2),
        f_stageNum("right", "Right columns number:", "Carousel", "STAGE_COLS_RIGHT", nil, 0, 10, 1, 2),
        f_stageNum("spx", "Cell spacing X:", "Carousel", "STAGE_CELL_SPACING_X", nil, 0, 5000, 1, 640),
        f_stageNum("spy", "Cell spacing Y:", "Carousel", "STAGE_CELL_SPACING_Y", nil, 0, 5000, 1, 360),
        -- slide
        f_stageNum("stime", "Slide time:", "Carousel", "STAGE_SLIDE_TIME", nil, 1, 240, 1, 30),
        -- thumbnails and stage name
        f_stageRow("pscale", "Portrait scale:", {
            {section = "Stage portraits", key = "stage.portrait.scale", comp = 1},
            {section = "Stage portraits", key = "stage.portrait.scale", comp = 2},
        }, 0, 100, 0.01, 0.25, "0.25, 0.25"),
        f_stageNum("px", "Portraits offset X:", "Carousel", "STAGE_EXTRA_OFFSET_X",
            nil, -2000, 2000, 1, 0),
        f_stageNum("py", "Portraits offset Y:", "Carousel", "STAGE_EXTRA_OFFSET_Y",
            nil, -2000, 2000, 1, 60),
        -- Sprite drawn inside a thumbnail whose slot holds several stages (the
        -- screenpack's stage.portrait.slot).  Its own numbers: the sliding and
        -- native copies live in their own sections.
        f_stageNum("slotx", "Portrait Slot Offset X:", "Carousel", "STAGE_SLOT_OFFSET_X",
            nil, -2000, 2000, 1, -27),
        f_stageNum("sloty", "Portrait Slot Offset Y:", "Carousel", "STAGE_SLOT_OFFSET_Y",
            nil, -2000, 2000, 1, -197),
        f_stageNum("slotangle", "Portrait Slot Angle:", "Carousel", "STAGE_SLOT_ANGLE",
            nil, -360, 360, 1, 0),
        f_stageNum("slotscalex", "Portrait Slot Scale X:", "Carousel", "STAGE_SLOT_SCALE_X",
            nil, 0, 100, 0.01, 0.11),
        f_stageNum("slotscaley", "Portrait Slot Scale Y:", "Carousel", "STAGE_SLOT_SCALE_Y",
            nil, 0, 100, 0.01, 0.11),
        -- random cell picture
        f_stageNum("rscale", "Random Sprite Scale", "Carousel", "STAGE_RANDOM_SCALE",
            nil, 0, 100, 0.01, 1),
        f_stageNum("rx", "Random position X", "Carousel", "STAGE_RANDOM_OFFSET_X",
            nil, -2000, 2000, 1, 0),
        f_stageNum("ry", "Random position Y", "Carousel", "STAGE_RANDOM_OFFSET_Y",
            nil, -2000, 2000, 1, 0),
        f_stageNum("tx", "Stage text offset X:", "Carousel", "STAGE_TEXT_POS_X",
            nil, -2000, 2000, 1, 0),
        f_stageNum("ty", "Stage text offset Y:", "Carousel", "STAGE_TEXT_POS_Y",
            nil, -2000, 2000, 1, 0),
        f_stageNum("tscale", "Font scale:", "Carousel", "STAGE_TEXT_FONT_SCALE",
            nil, 0.1, 100, 0.1, 1),
        -- Animated stage cursor (same sprite the sliding stage list uses).
        {
            kind = "bool", k = "st_car_cursor", label = "Show cursor:",
            live = nil, def = {{section = "Carousel", key = "STAGE_CURSOR_SHOW"}},
            style = "stage", default = true, valueLabels = {"ON", "OFF"},
        },
        f_stageNum("curx", "Cursor Offset X:", "Carousel", "STAGE_CURSOR_POS_X",
            nil, -2000, 2000, 1, 0),
        f_stageNum("cury", "Cursor Offset Y:", "Carousel", "STAGE_CURSOR_POS_Y",
            nil, -2000, 2000, 1, 0),
    }},
}

-- The engine's own stage screen (style "classic"): [Select Info] stage.pos,
-- stage.portrait.scale and the stage name font.  Its numbers live in
-- [Native stage] and none of them is shared with the carousel above.
local NATIVE_STAGE_CATS = {{k = "st_native", label = "Basic", rows = {
        f_nativeStageRow("ns_pscale", "Portrait scale:",
            "stage.native.portrait.scale", nil, true, 0, 100, 0.01, 0.25),
        -- Multi-stage icon of the engine's own stage screen: the pack's
        -- stage.portrait.slot, with its own numbers.
        f_nativeStageRow("ns_slotx", "Portrait Slot Offset X:",
            "stage.native.portrait.slot.offset", 1, false, -2000, 2000, 1, -27),
        f_nativeStageRow("ns_sloty", "Portrait Slot Offset Y:",
            "stage.native.portrait.slot.offset", 2, false, -2000, 2000, 1, -197),
        f_nativeStageRow("ns_slotangle", "Portrait Slot Angle:",
            "stage.native.portrait.slot.angle", nil, false, -360, 360, 1, 0),
        f_nativeStageRow("ns_slotscalex", "Portrait Slot Scale X:",
            "stage.native.portrait.slot.scale", 1, false, 0, 100, 0.01, 0.11),
        f_nativeStageRow("ns_slotscaley", "Portrait Slot Scale Y:",
            "stage.native.portrait.slot.scale", 2, false, 0, 100, 0.01, 0.11),
        f_nativeStageRow("ns_posx", "Offset X:", "stage.native.pos", 1,
            false, -2000, 2000, 1, 640),
        f_nativeStageRow("ns_posy", "Offset Y:", "stage.native.pos", 2,
            false, -2000, 2000, 1, 707),
        f_nativeStageRow("ns_fsize", "Font size:", "stage.native.font.scale", nil,
            false, 0.1, 100, 0.1, 1),
        f_nativeStageRow("ns_fx", "Font offset X:", "stage.native.font.pos", 1,
            false, -2000, 2000, 1, 0),
        f_nativeStageRow("ns_fy", "Font offset Y:", "stage.native.font.pos", 2,
            false, -2000, 2000, 1, 0),
    }},
}

-- Stage sliding (the same stage module, third style): one dense list, one
-- window that walks with the cursor.  The stage cursor is shared, so there is a
-- single anchor and a single window shape.  The rows write [Stage Sliding];
-- the module owns the drawing and repacks the list after every edit, which is
-- why they are "stage" rows (def only) like the carousel ones above.
local function f_slidingStageNum(k, label, key, comp, lo, hi, step, default, fill)
    local tg = {section = "Stage Sliding", key = key}
    if comp ~= nil then tg.comp = comp end
    local row = f_numRow("ssl_" .. k, label, nil, {tg}, lo, hi, step, "stage")
    row.default = default
    row.fill = fill
    return row
end

local function f_slidingStageOpt(k, label, key, options, default)
    return f_optRow("ssl_" .. k, label, nil,
        {{section = "Stage Sliding", key = key}}, options, default, "stage")
end

local STAGE_SLIDING_CATS = {
    {k = "st_sliding", label = "Grid", rows = {
        f_slidingStageNum("posx", "Main offset X:", "stage.sliding.pos", 1,
            -2000, 2000, 1, 640, "640, 450"),
        f_slidingStageNum("posy", "Main offset Y:", "stage.sliding.pos", 2,
            -2000, 2000, 1, 450, "640, 450"),
        f_slidingStageNum("downrows", "Down rows Number:", "stage.sliding.down",
            nil, 0, 10, 1, 2),
        f_slidingStageNum("right", "Right columns number:", "stage.sliding.right",
            nil, 0, 10, 1, 3),
        -- List growth: DOWN keeps the window width and brings rows in as the
        -- cursor walks down; RIGHT keeps the height and brings columns in.
        f_slidingStageOpt("dir", "Sliding direction:", "stage.sliding.direction",
            {"Down", "Right"}, "Down"),
        -- Numbering: LEFT > RIGHT fills a row at a time (partial edge = last
        -- row), UP > DOWN fills a column at a time (partial edge = last column).
        f_slidingStageOpt("order", "Stage order:", "stage.sliding.order",
            {"Left > Right", "Up > Down"}, "Left > Right"),
    }},
    {k = "st_sliding_basic", label = "Basic", rows = {
        f_slidingStageNum("spx", "Cell spacing X:", "stage.sliding.spacing.x",
            nil, 0, 5000, 1, 240),
        f_slidingStageNum("spy", "Cell spacing Y:", "stage.sliding.spacing.y",
            nil, 0, 5000, 1, 100),
        f_slidingStageNum("pscale", "Portrait scale:", "stage.sliding.portrait.scale",
            nil, 0, 100, 0.01, 1),
        f_slidingStageNum("px", "Portraits offset X:", "stage.sliding.portrait.pos", 1,
            -2000, 2000, 1, 0, "0, 0"),
        f_slidingStageNum("py", "Portraits offset Y:", "stage.sliding.portrait.pos", 2,
            -2000, 2000, 1, 0, "0, 0"),
        -- Multi-stage icon: own numbers, independent from the carousel/native
        -- ones (defaults are the screenpack's stage.portrait.slot values).
        f_slidingStageNum("slotx", "Portrait Slot Offset X:", "stage.sliding.slot.offset", 1,
            -2000, 2000, 1, -27, "-27, -197"),
        f_slidingStageNum("sloty", "Portrait Slot Offset Y:", "stage.sliding.slot.offset", 2,
            -2000, 2000, 1, -197, "-27, -197"),
        f_slidingStageNum("slotangle", "Portrait Slot Angle:", "stage.sliding.slot.angle",
            nil, -360, 360, 1, 0),
        f_slidingStageNum("slotscalex", "Portrait Slot Scale X:", "stage.sliding.slot.scale", 1,
            0, 100, 0.01, 0.11, "0.11, 0.11"),
        f_slidingStageNum("slotscaley", "Portrait Slot Scale Y:", "stage.sliding.slot.scale", 2,
            0, 100, 0.01, 0.11, "0.11, 0.11"),
        f_slidingStageNum("curx", "Cursor Offset X:", "stage.sliding.cursor.pos", 1,
            -2000, 2000, 1, 0, "0, 0"),
        f_slidingStageNum("cury", "Cursor Offset Y:", "stage.sliding.cursor.pos", 2,
            -2000, 2000, 1, 0, "0, 0"),
        -- RANDOM cell nudge; the picture comes from the screenpack
        f_slidingStageNum("rndx", "Random Sprite Offset X:", "stage.sliding.random.pos", 1,
            -2000, 2000, 1, 0, "0, 0"),
        f_slidingStageNum("rndy", "Random Sprite Offset Y:", "stage.sliding.random.pos", 2,
            -2000, 2000, 1, 0, "0, 0"),
        f_slidingStageNum("bgscale", "BG scale:", "stage.sliding.bg.scale",
            nil, 0, 100, 0.1, 1),
        f_slidingStageNum("stime", "Slide time:", "stage.sliding.time",
            nil, 1, 240, 1, 12),
    }},
}

local ALL_CATS = {}
for _, cat in ipairs(CAR_CATS) do ALL_CATS[#ALL_CATS + 1] = cat end
for _, cat in ipairs(SLIDING_CATS) do ALL_CATS[#ALL_CATS + 1] = cat end
for _, cat in ipairs(NATIVE_CATS) do ALL_CATS[#ALL_CATS + 1] = cat end
for _, cat in ipairs(STAGE_CATS) do ALL_CATS[#ALL_CATS + 1] = cat end
for _, cat in ipairs(STAGE_SLIDING_CATS) do ALL_CATS[#ALL_CATS + 1] = cat end
for _, cat in ipairs(NATIVE_STAGE_CATS) do ALL_CATS[#ALL_CATS + 1] = cat end

-- The shipped names are the fallback: [Select labels] in system.def overrides
-- them without touching this file.  "row.posx" renames both players' row,
-- "row.p1_posx" only one of them; the sliding rows lose their "sl_" prefix, the
-- native ones their "nt_" and the general rows their "gen_" one before the lookup.
for _, cat in ipairs(ALL_CATS) do
    cat.defaultLabel = cat.label
    for _, row in ipairs(cat.rows) do row.defaultLabel = row.label end
end

local function f_sharedLabelKey(k)
    local base = k
    if base:sub(1, 3) == "sl_" then
        base = base:sub(4)
        -- the sliding "Players" category lists both sides at once, so a bare
        -- "row.posx" must not collapse the two anchors into the same label
        if base:match("^p[12]_") ~= nil then return base end
    elseif base:sub(1, 3) == "nt_" then
        base = base:sub(4)
    elseif base:sub(1, 3) == "st_" then
        base = base:sub(4)
    end
    local general = base:match("^gen_(.+)$")
    if general ~= nil then return general end
    local side = base:match("^p[12]_(.+)$")
    if side ~= nil then return side end
    return base
end

local function f_applyLabels()
    if type(ALL_CATS) ~= "table" then return end
    for _, cat in ipairs(ALL_CATS) do
        cat.label = cfg.labels.cat[cat.k] or cat.defaultLabel
        for _, row in ipairs(cat.rows) do
            row.label = cfg.labels.row[row.k] or cfg.labels.row[f_sharedLabelKey(row.k)] or row.defaultLabel
        end
    end
end

-- flat view used by the console/test API (selectConfig.boxes.row)
local CAR_ROWS = {}
for _, cat in ipairs(ALL_CATS) do
    for _, row in ipairs(cat.rows) do CAR_ROWS[#CAR_ROWS + 1] = row end
end

local function f_carRowByKey(k)
    for _, r in ipairs(CAR_ROWS) do
        if r.k == k then return r end
    end
    return nil
end

local function f_carCatByKey(k)
    for _, c in ipairs(ALL_CATS) do
        if c.k == k then return c end
    end
    return nil
end

-- A row normally has one live path and one def target; the rows that mean
-- something in both projection states have a second pair for Cell Projection
-- OFF (native and sliding declare it, the carousel gets it from f_carAttachOff).
local function f_rowTargets(row)
    if row.liveOff ~= nil and cfg.cellProjection == false then
        return row.liveOff, row.defOff or row.def
    end
    return row.live, row.def
end

-- ---------------------------------------------------------------- overrides --
-- With S.saveToModule off the module's system.def is never written: each row
-- edit is kept in cfg.overrides (persisted in the JSON under save/) keyed by
-- the def target it replaces.  The file stays the baseline the modules load
-- and the Reset action reads, while the panel, the native seed and the loaded
-- style tables get the overrides on top of it.  One table keeps all of this
-- under a single chunk local (the file is at the 200-locals limit).
local ov = {}

ov.key = function(tg)
    local k = tg.section .. "|" .. tg.key .. "#" .. (tg.occ or 1)
    if tg.comp ~= nil then k = k .. "|" .. tostring(tg.comp) end
    return k
end

-- Every edit made while the active pack is selected is also stored in that
-- pack's JSON entry.  The def file keeps being written as before, so the last
-- edited pack remains the baseline; the JSON entry restores it on other packs.
local function f_packStore(tg, text)
    -- While saveToModule is ON the user is editing the universal defaults in
    -- system.def, not a preset; do not copy that into the JSON preset.
    if S.saveToModule then return end
    if S.packActivePath == nil or f_packReadOnly() then return end
    local e = type(cfg.packs) == "table" and cfg.packs[S.packActivePath] or nil
    if type(e) ~= "table" then return end
    f_presetStore(e, cfg.preset, ov.key(tg), text)
end

ov.text = function(tg)
    if type(cfg.overrides) ~= "table" then return nil end
    local v = cfg.overrides[ov.key(tg)]
    if v ~= nil then return v end
    -- A single-value def line is stored whole (no |1/|2 alias: writing those
    -- aliases would turn "xangle = 10" into "xangle = 10, 10" and break the
    -- projection).  Read the wanted component from the whole value here.
    if tg.comp ~= nil then
        local base = tg.section .. "|" .. tg.key .. "#" .. (tg.occ or 1)
        local whole = cfg.overrides[base]
        if type(whole) == "string" then
            local parts = {}
            for p in (whole .. ","):gmatch("(.-),") do
                parts[#parts + 1] = (p:match("^%s*(.-)%s*$") or "")
            end
            return parts[tg.comp]
        end
    end
    return nil
end

-- "Show empty boxes" / "Move over empty boxes" are [Select Info] keys for the
-- engine, while the panel keeps the Native values in its own [Native general]
-- block (the OFF projection set inherits the ON line when its own is missing).
-- These copy them onto the motif, which is what the engine's list builder and
-- its cell movement actually read.  Defined here because ov.text (the override
-- layer the panel writes) only exists from this point on.
Ntv.f_nativeEmptyBoxes = function()
    local function read(section, key)
        local tg = {section = section, key = key}
        local full = section .. "|" .. key .. "#1"
        local v = ov.text(tg)
        if v == nil then v = Ntv.CD.f_carDefRead(tg) end
        -- The panel always stores edits in the selected pack's preset, even in
        -- def-write mode (where cfg.overrides stays empty).  Read it there.
        if v == nil and type(f_presetValues) == "function" then
            v = f_presetGet(f_presetValues(f_packSelected(), cfg.preset), full)
        end
        if v == nil and type(S.DEFAULT_CFG) == "table" then
            v = f_presetGet(S.DEFAULT_CFG, full)
        end
        if v == nil then return nil end
        local t = tostring(v):lower():match("^%s*(.-)%s*$")
        if t == nil or t == "" then return nil end
        return t == "1" or t == "true" or t == "on" or t == "yes"
    end
    local section = (cfg ~= nil and cfg.cellProjection == false)
        and "Native general off" or "Native general"
    local se = read(section, "showemptyboxes")
    if se == nil then se = read("Native general", "showemptyboxes") end
    local mv = read(section, "moveoveremptyboxes")
    if mv == nil then mv = read("Native general", "moveoveremptyboxes") end
    -- no line at all keeps the engine's own default (both on)
    if type(selectBootLog) == "function" then
        selectBootLog(string.format("NATIVEBOX sec=%s se=%s mv=%s ovSE=%s defSE=%s proj=%s",
            tostring(section), tostring(se), tostring(mv),
            tostring(ov.text({section = section, key = "showemptyboxes"})),
            tostring(Ntv.CD.f_carDefRead({section = section, key = "showemptyboxes"})),
            tostring(cfg and cfg.cellProjection)))
    end
    return se ~= false, mv ~= false
end

Ntv.f_nativeApplyEmptyBoxes = function()
    if type(motif) ~= "table" or type(motif.select_info) ~= "table" then return end
    local info = motif.select_info
    local se, mv = Ntv.f_nativeEmptyBoxes()
    if info.showemptyboxes ~= se or info.moveoveremptyboxes ~= mv then
        info.showemptyboxes = se
        info.moveoveremptyboxes = mv
        -- both flags feed the list, so drop the built one with them
        if type(start) == "table" then start.needUpdateDrawList = true end
    end
end

-- Overlay the overrides on the lines just read from the file.  Whole-line
-- entries land first and components after them, so a line the file does not
-- carry yet is appended complete instead of one component per append.
ov.merge = function()
    if S.saveToModule or type(cfg.overrides) ~= "table" then return end
    local list = {}
    for k, text in pairs(cfg.overrides) do
        local section, key, occ, comp = k:match("^(.-)|(.-)#(%d+)|?(%d*)$")
        if section ~= nil and type(text) == "string" then
            list[#list + 1] = {
                tg = {section = section, key = key, occ = tonumber(occ),
                      comp = (comp ~= "" and tonumber(comp)) or nil},
                text = text,
            }
        end
    end
    table.sort(list, function(a, b) return (a.tg.comp or 0) < (b.tg.comp or 0) end)
    for _, e in ipairs(list) do
        local fill = nil
        if e.tg.comp ~= nil then
            local parts = {}
            for i = 1, e.tg.comp - 1 do parts[i] = "0" end
            parts[e.tg.comp] = e.text
            fill = table.concat(parts, ", ")
        end
        Ntv.CD.f_carDefWrite(e.tg, e.text, fill)
    end
end

ov.value = function(row, tg, text)
    if row.kind == "bool" then
        return text == "1" or text == "true" or text == "on" or text == "yes"
    end
    if row.kind == "opt" then return f_optMatch(row, text) or text end
    return tonumber(text)
end

-- Write the stored values back into the table a loaded style draws from (the
-- row tables are the only def-key -> live-path map).  Native rows are skipped:
-- f_nativeSeed already seeds them from the merged def.
ov.applyLive = function(style)
    if type(cfg.overrides) ~= "table" then return end
    local C = f_rowTable(style)
    if C == nil then return end
    local function lay(row, live, def)
        for i, tg in ipairs(def or {}) do
            local text = ov.text(tg)
            -- When the key is not an override, read the value from the
            -- in-memory def (which a preset switch has just rebuilt from
            -- DEFAULT_CFG).  Needed in both save modes so a preset change
            -- actually moves the live style tables.
            if text == nil then
                text = Ntv.CD.f_carDefRead(tg)
            end
            local p = live and live[i]
            if text ~= nil and p ~= nil then
                -- skip any row entry that isn't a real row table (no .kind)
                if type(row) == "table" and row.kind ~= nil then
                    local v = ov.value(row, tg, text)
                    if v ~= nil then f_pathSet(C, p, v) end
                end
            end
        end
    end
    for _, list in ipairs({CAR_CATS, SLIDING_CATS, NATIVE_CATS, STAGE_CATS,
            STAGE_SLIDING_CATS, NATIVE_STAGE_CATS}) do
        for _, cat in ipairs(list) do
            for _, row in ipairs(cat.rows or {}) do
                if row.style == style and row.style ~= "classic" and row.style ~= "stage" then
                    lay(row, f_rowTargets(row))
                    -- both projection states load together, so a toggle in the
                    -- panel never has to reload the style
                    if row.liveOff ~= nil then lay(row, row.liveOff, row.defOff or row.def) end
                end
            end
        end
    end
end

-- The stage module reads system.def by itself, so the panel hands it the same
-- overrides in memory (carouselCfg keys) instead of writing the file.
-- Apply the difference between two presets into the in-memory def, the
-- override map and only the styles that own the changed keys.  Rebuilding
-- all 277 keys (and reloading every module) on every preset switch was the
-- visible hitch; a normal switch touches a handful of rows.
-- Cell Projection is stored per style in the preset (like every other row).
-- Bring all three values back when a pack/preset is applied, then make the
-- single engine-facing value follow the style currently on screen.
local function f_cellProjFromVals(vals)
    if type(vals) ~= "table" then vals = {} end
    if type(cfg.cellProj) ~= "table" then cfg.cellProj = {} end
    -- Older presets only hold the single legacy key: it then applies to all
    -- three styles until each one gets toggled and writes its own key.
    local legacy = f_presetGet(vals, "Select|cellProjection#1")
    for _, st in ipairs({"carousel", "sliding", "classic"}) do
        local v = f_presetGet(vals, "Select|cellprojection." .. st .. "#1")
        if v == nil then v = legacy end
        if v == nil and type(S.DEFAULT_CFG) == "table" then
            v = f_presetGet(S.DEFAULT_CFG, "Select|cellprojection." .. st .. "#1")
        end
        if v == nil then v = "1" end
        cfg.cellProj[st] = f_boolVal(v, true)
    end
    f_syncCellProj()
end

-- Native's cached grid/shape used to be rebuilt while the panel was editing
-- Carousel or Sliding, i.e. with THAT style's projection state.  Switching to
-- Native then reused the wrong ON/OFF table: columns were off by one and the
-- cursors were clamped to the wrong grid.  Re-seed and re-sync Native with its
-- own switch, without leaving the panel's displayed value changed.
local function f_nativeResyncOwnProjection()
    local keep = cfg.cellProjection
    cfg.cellProjection = f_cellProjFor("classic")
    -- No f_nativeSeed() here: it would reload the def and discard live edits
    -- made in the JSON mode.  The live ON/OFF tables are already current.
    Ntv.f_nativeSync()
    cfg.cellProjection = keep
end

local function f_applyPresetValues(oldVals)
    f_bootLog("APPLY ENTER pack=" .. tostring(f_packSelected() ~= nil))
    local pack = f_packSelected()
    if pack == nil then return end
    local newVals = f_presetValues(pack, cfg.preset) or {}
    if oldVals == nil then
        -- Boot: the preset was seeded FROM system.def, so every style already
        -- reads these numbers when it loads.  Calling native/stage rebuilds
        -- here (before the engine is ready) throws a Go nil-pointer panic that
        -- pcall swallows, leaving the native draw list empty.  Just mirror the
        -- values into the override map, in pure Lua.
        local mirror = {}
        for k, v in pairs(newVals) do
            local s, key, occ, comp = k:match("^(.-)|(.-)#(%d+)|?(%d*)$")
            if s ~= nil then
                local base = s .. "|" .. key .. "#" .. (tonumber(occ) or 1)
                if comp ~= nil and comp ~= "" then
                    mirror[base .. "|" .. tonumber(comp)] = v
                elseif type(v) == "string" and v:find(",") ~= nil then
                    local parts = {}
                    for p in (v .. ","):gmatch("(.-),") do
                        parts[#parts + 1] = (p:match("^%s*(.-)%s*$") or "")
                    end
                    for i, p in ipairs(parts) do mirror[base .. "|" .. i] = p end
                else
                    -- Keep single-value lines whole.  |1/|2 aliases would be
                    -- merged back into the def as "10, 10" and break projection.
                    mirror[base] = v
                end
            end
        end
        cfg.overrides = mirror
        f_cellProjFromVals(newVals)
        f_bootLog("BOOT PRESET MIRROR only=" .. tostring(type(mirror) == "table"))
        return
    end
    -- Called with no previous preset (the boot path) there is nothing to diff
    -- against, so every one of the ~500 keys used to count as changed: all of
    -- them were rewritten and the native grid, both style modules and the
    -- stage module were seeded and rebuilt again before the style was even
    -- installed.  The JSON preset is seeded FROM system.def, so at boot the two
    -- are the same numbers and none of that was needed; compare against what
    -- the in-memory def holds now and only touch what really differs.
    local bootApply = (type(oldVals) ~= "table")
    oldVals = type(oldVals) == "table" and oldVals or {}
    local oldOverrides = type(cfg.overrides) == "table" and cfg.overrides or {}
    f_bootLog("PREP oldOverrides=" .. tostring(type(oldOverrides) == "table"))
    -- Rebuild the override map from the selected preset alone.  Otherwise a
    -- value typed in preset 2 keeps winning while presets 3..5 are shown.
    local fresh = {}
    local freshN = 0
    for k, v in pairs(newVals) do
        if freshN < 3 then f_bootLog("FRESH key=" .. tostring(k) .. " type=" .. type(k)) end
        freshN = freshN + 1
        local section, key, occ, comp = k:match("^(.-)|(.-)#(%d+)|?(%d*)$")
        if section ~= nil then
            local base = section .. "|" .. key .. "#" .. (tonumber(occ) or 1)
            if comp ~= nil and comp ~= "" then
                fresh[base .. "|" .. tonumber(comp)] = v
            else
                -- gopher-lua panics when a non-string/nil reaches .. directly;
                -- normalise first (values from JSON are strings, but be safe).
                local sv = (type(v) == "string" and v) or ""
                local parts = {}
                for p in (sv .. ","):gmatch("(.-),") do
                    parts[#parts + 1] = (p:match("^%s*(.-)%s*$") or "")
                end
                if #parts > 1 then
                    for i, p in ipairs(parts) do fresh[base .. "|" .. i] = p end
                else
                    -- Keep single-value lines whole; component aliases are
                    -- resolved by ov.text instead of written into the def.
                    fresh[base] = v
                end
            end
        else
            fresh[k] = v
        end
    end
    cfg.overrides = fresh
    f_cellProjFromVals(newVals)
    -- A preset can carry a different Native projection value: rebuild Native
    -- with its own switch before the next preview draws it.
    f_nativeResyncOwnProjection()
    f_bootLog("FRESH done")

    local changed, n = {}, 0
    for k in pairs(oldVals) do changed[k] = true end
    for k in pairs(newVals) do changed[k] = true end
    for k in pairs(oldOverrides) do changed[k] = true end
    local touchNative, touchCar, touchSl, touchStage = false, false, false, false
    for k in pairs(changed) do
        local a = nil
        if bootApply then
            local bootSection, bootKey, bootOcc, bootComp = k:match("^(.-)|(.-)#(%d+)|?(%d*)$")
            if bootSection ~= nil then
                a = Ntv.CD.f_carDefRead({section = bootSection, key = bootKey,
                    occ = tonumber(bootOcc) or 1,
                    comp = (bootComp ~= "" and tonumber(bootComp)) or nil})
            end
        else
            a = f_presetGet(oldVals, k) or oldOverrides[k]
        end
        local b = f_presetGet(newVals, k)
        if (a or "") ~= (b or "") then
            local text = b
            if text == nil and type(S.defSnapshot) == "table" then
                -- The preset no longer carries this key (Restore cleared it):
                -- put the file's own value back, never DEFAULT_CFG, which is
                -- the embedded table and does not match the def.
                text = f_presetGet(S.defSnapshot, k)
            end
            if text == nil and type(S.DEFAULT_CFG) == "table" then
                text = f_presetGet(S.DEFAULT_CFG, k)
            end
            if text ~= nil then
                if n < 3 then f_bootLog("WRITE " .. tostring(k) .. " = " .. tostring(text)) end
                local section, key, occ, comp = k:match("^(.-)|(.-)#(%d+)|?(%d*)$")
                if section ~= nil then
                    Ntv.CD.f_carDefWrite({section = section, key = key,
                        occ = tonumber(occ) or 1,
                        comp = (comp ~= "" and tonumber(comp)) or nil}, text)
                end
            end
            n = n + 1
            local s = tostring(k)
            if s:find("Native", 1, true) then touchNative = true end
            if s:find("Sliding", 1, true) then touchSl = true end
            if s:find("stage", 1, true) or s:find("Stage", 1, true) then touchStage = true end
            if s:find("p1|", 1, true) or s:find("p2|", 1, true)
               or s:find("general|", 1, true) or s:find("cursor|", 1, true)
               or s:find("slide|", 1, true) or s:find("spacing|", 1, true)
               or s:find("cell projection|", 1, true) then touchCar = true end
        end
    end
    f_bootLog(string.format("PRESET changed=%d newKeys=%d native=%s car=%s sl=%s stage=%s",
        n, (function() local c = 0 for _ in pairs(newVals) do c = c + 1 end return c end)(),
        tostring(touchNative), tostring(touchCar), tostring(touchSl), tostring(touchStage)))
    if n == 0 then return end
    if touchNative then
        f_bootLog("STEP native seed")
        Ntv.f_nativeSeed()
        f_bootLog("STEP native rebuild")
        Ntv.f_nativeRebuild()
        f_bootLog("STEP native sync")
        Ntv.f_nativeSync()
        f_bootLog("STEP native done")
    end
    if touchCar then f_bootLog("STEP car") ov.applyLive("carousel") end
    if touchSl then f_bootLog("STEP sl") ov.applyLive("sliding") end
    if touchStage then
        f_bootLog("STEP stage")
        local api = f_stageApi()
        if api ~= nil and type(api.reload) == "function" then pcall(api.reload) end
        ov.stageApply()
    end
end

ov.stageEntries = function()
    local out, seen = {}, {}
    -- Where the edit actually lives decides the source: with saveToModule=true
    -- the line was just written to (and flushed from) the def, while with the
    -- JSON backend cfg.overrides carries it and the def still holds the
    -- baseline -- reading the def there would push the old number back over
    -- the edit the stage module had just been handed.
    local overrides = nil
    if not S.saveToModule and type(cfg.overrides) == "table" then
        overrides = cfg.overrides
    end
    for _, list in ipairs({STAGE_CATS, STAGE_SLIDING_CATS, NATIVE_STAGE_CATS}) do
        for _, cat in ipairs(list) do
            for _, row in ipairs(cat.rows or {}) do
                for _, tg in ipairs(row.def or {}) do
                    local k = tg.section .. "|" .. tg.key .. "#" .. (tg.occ or 1)
                    if not seen[k] then
                        seen[k] = true
                        local base = {section = tg.section, key = tg.key, occ = tg.occ}
                        local full = nil
                        if overrides == nil then
                            full = Ntv.CD.f_carDefRead(base)
                        else
                            local whole = overrides[ov.key(base)]
                            if whole ~= nil then
                                full = tostring(whole)
                            else
                                -- a pair row is stored one component at a
                                -- time; rebuild the whole line from the def
                                -- baseline plus the components that changed
                                local parts, changed = nil, false
                                for i = 1, 8 do
                                    local v = overrides[k .. "|" .. i]
                                    if type(v) == "string" then
                                        parts = parts or {}
                                        parts[i] = v
                                        changed = true
                                    end
                                end
                                if changed then
                                    local existing = {}
                                    for p in ((Ntv.CD.f_carDefRead(base) or "") .. ","):gmatch("(.-),") do
                                        existing[#existing + 1] = p:match("^%s*(.-)%s*$") or ""
                                    end
                                    for i = 1, #parts do
                                        if parts[i] == nil then parts[i] = existing[i] or "0" end
                                    end
                                    full = table.concat(parts, ", ")
                                else
                                    full = Ntv.CD.f_carDefRead(base)
                                end
                            end
                        end
                        if full ~= nil then
                            out[#out + 1] = {key = tg.key, value = full}
                        end
                    end
                end
            end
        end
    end
    return out
end

ov.stageApply = function()
    local api = f_stageApi()
    if api == nil or type(api.applyOverrides) ~= "function" then return false end
    local ok, err = pcall(api.applyOverrides, ov.stageEntries())
    if not ok then dbg("stage overrides failed: " .. tostring(err)) end
    return ok
end

Menu.f_carNumber = function(row)
    -- Stepping must start from the value the panel is SHOWING (the preset),
    -- not from the live table after its hidden resFix was applied: otherwise
    -- a row that reads 1 jumps straight to 4 on the first arrow press.
    if not S.inPackDisplay and type(f_packRowDisplay) == "function"
       and S.packActivePath ~= nil then
        local shown = tonumber(f_packRowDisplay(row))
        if shown ~= nil then return shown end
    end
    local live, def = f_rowTargets(row)
    local C = f_rowTable(row.style)
    if C ~= nil and type(live) == "table" and type(live[1]) == "table" and #live[1] > 0 then
        local v = f_pathGet(C, live[1])
        if v ~= nil then return tonumber(v) end
    end
    local n = tonumber(Ntv.CD.f_carDefRead(def[1]))
    if n == nil and def[1] ~= nil and def[1].native then
        n = tonumber(Ntv.f_motifValue(def[1]))
    end
    -- a [Native stage] row has no module table to read; while the def has no
    -- line yet the screenpack's number is what the panel shows
    if n == nil and row.baseGet ~= nil then n = tonumber(row.baseGet(def[1])) end
    if n == nil then n = tonumber(row.default) end
    return n
end

Menu.f_carBool = function(row)
    local live, def = f_rowTargets(row)
    local C = f_rowTable(row.style)
    if C ~= nil and type(live) == "table" and type(live[1]) == "table" and #live[1] > 0 then
        local v = f_pathGet(C, live[1])
        if v ~= nil then return v == true or v == 1 or v == "1" end
    end
    local s = Ntv.CD.f_carDefRead(def[1])
    if s == nil and def[1] ~= nil and def[1].native then
        s = Ntv.f_motifValue(def[1])
    end
    return s == true or s == 1 or s == "1" or s == "true" or s == "on" or s == "yes"
end

Menu.f_carText = function(row)
    local live, def = f_rowTargets(row)
    local C = f_rowTable(row.style)
    if C ~= nil and type(live) == "table" and type(live[1]) == "table" and #live[1] > 0 then
        local hit = f_optMatch(row, f_pathGet(C, live[1]))
        if hit ~= nil then return hit end
    end
    local value = Ntv.CD.f_carDefRead(def[1])
    if value == nil and def[1] ~= nil and def[1].native then
        value = Ntv.f_motifValue(def[1])
    end
    return f_optMatch(row, value) or row.default or row.options[1]
end

Menu.f_carDisplay = function(row)
    if row.kind == "bool" then
        local labels = row.valueLabels or {"ON", "OFF"}
        return Menu.f_carBool(row) and labels[1] or labels[2]
    end
    if row.kind == "flag" then return (Menu.f_carNumber(row) or 0) ~= 0 and "ON" or "OFF" end
    if row.kind == "opt" then return tostring(Menu.f_carText(row)):upper() end
    if row.kind == "window" then
        local _, def = f_rowTargets(row)
        local value = Ntv.CD.f_carDefRead(def[1])
        return value ~= nil and f_trim(value) ~= "" and "ON" or "OFF"
    end
    local n = Menu.f_carNumber(row)
    if n == nil then return "?" end
    return Ntv.CD.f_numText(n)
end

-- Full value of a row's live array, for a def key that does not exist yet (the
-- Native sections ship empty so they inherit the screenpack until edited).
Menu.f_liveFillText = function(row)
    local C = f_rowTable(row.style)
    local live = f_rowTargets(row)
    if C == nil or type(live) ~= "table" or type(live[1]) ~= "table" then return nil end
    local p = live[1]
    local parent = {}
    for i = 1, #p - 1 do parent[i] = p[i] end
    local arr = f_pathGet(C, parent)
    if type(arr) ~= "table" or #arr == 0 then
        -- Cell Size is a pair ("cell.size = x, y").  The Native live table
        -- starts empty, so without a synthesized pair the first edit would
        -- append a one-component line and the second component would then be
        -- padded with 0.  Build the whole pair from the screenpack value.
        local comp = tonumber(p[#p])
        if comp == nil or #p < 2 or p[#p - 1] ~= "cellSize" then
            return row.fill
        end
        local width = comp
        if width < 2 then width = 2 end
        local base = nil
        local info = (type(motif) == "table") and motif.select_info or nil
        if type(info) == "table" and type(info.cell) == "table"
           and type(info.cell.size) == "table" then
            base = info.cell.size
        end
        local parts = {}
        for i = 1, width do
            local v = (type(base) == "table") and tonumber(base[i]) or nil
            if v == nil then v = 40 end
            parts[i] = Ntv.CD.f_numText(v)
        end
        return table.concat(parts, ", ")
    end
    local parts = {}
    for i, v in ipairs(arr) do parts[i] = Ntv.CD.f_numText(v) end
    return table.concat(parts, ", ")
end

-- Character carousel: up.rows + down.rows must stay <= 9 so the cross maps
-- 1:1 onto cell.*-0 .. cell.*-9.  Returns the clamped value (unchanged for
-- any other row).
local function f_clampCrossRows(row, val)
    local live = select(1, f_rowTargets(row))
    if type(live) ~= "table" or type(live[1]) ~= "table" then return val end
    local path = live[1]
    if #path < 3 then return val end
    local side, arm, key = path[1], path[2], path[3]
    if key ~= "rows" or (arm ~= "up" and arm ~= "down") then return val end
    if side ~= "p1" and side ~= "p2" then return val end
    if (row.style or "carousel") ~= "carousel" then return val end
    local C = f_rowTable(row.style)
    local otherArm = (arm == "up") and "down" or "up"
    local other = 0
    if C ~= nil then
        other = tonumber(f_pathGet(C, {side, otherArm, "rows"})) or 0
    end
    if other < 0 then other = 0 end
    local maxV = 9 - other
    if maxV < 0 then maxV = 0 end
    val = math.floor(tonumber(val) or 0)
    if val < 0 then val = 0 end
    if val > maxV then val = maxV end
    return val
end

Menu.f_carApplyN = function(row, val)
    -- 0.01 steps accumulate float noise otherwise (1.01 + 0.01 -> 1.0200000000000002)
    val = tonumber(string.format("%.4f", tonumber(val) or 0)) or 0
    val = f_clampCrossRows(row, val)
    local live, def = f_rowTargets(row)
    local C = f_rowTable(row.style)
    if C ~= nil then
        for _, p in ipairs(live) do f_pathSet(C, p, val) end
    end
    local text = Ntv.CD.f_numText(val)
    if def[1] ~= nil and def[1].native then
        Ntv.CD.f_nativeDefLoad(true)
        for _, tg in ipairs(def) do
            Ntv.CD.f_carDefWrite(tg, text)
            Ntv.f_applyNativeValue(tg, text)
        end
        Ntv.CD.f_carDefSave(true)
    elseif S.saveToModule then
        Ntv.CD.f_carDefLoad()
        local fill = Menu.f_liveFillText(row) or row.fill
        -- a pair row writes the same number to both components, so the line it
        -- creates on the first edit has to carry it twice (otherwise the
        -- component written second would be the only one that changes)
        if #def > 1 and def[1].comp ~= nil and def[1].key == def[2].key then
            fill = text .. ", " .. text
        end
        for _, tg in ipairs(def) do Ntv.CD.f_carDefWrite(tg, text, fill) end
        for _, tg in ipairs(def) do f_packStore(tg, text) end
        Ntv.CD.f_carDefSave()
        -- Persist immediately in def-write mode: savePending used to wait for a
        -- later flush, so a component like random.pos X/Y looked unsaved.
        Ntv.CD.f_carDefFlush(true)
    else
        for _, tg in ipairs(def) do cfg.overrides[ov.key(tg)] = text end
        for _, tg in ipairs(def) do f_packStore(tg, text) end
        Ntv.CD.f_carDefLoad()
        ov.merge()
        pcall(f_saveCfgJson)
    end
    if row.style == "classic" then Ntv.f_nativeSync() end
    -- carousel/sliding edits must also refresh the live motif + overrides so
    -- the preview (and the select screen) pick them up without a reload
    if row.style == "carousel" or row.style == "sliding" then
        local _cm = cfgMenu
        if type(_cm) ~= "table" then _cm = rawget(_G, "cfgMenu") end
        if type(_cm) == "table" and type(_cm.f_applyLive) == "function" then pcall(_cm.f_applyLive) end
        stageCarouselInitialized = false
        stageSlidingInitialized = false
        -- Force the sliding dense grid to rebuild on the next frame so that
        -- layout-affecting values such as "Right columns number" take effect
        -- immediately instead of waiting for a signature change that may not
        -- be detected (e.g. when the dense count is unchanged).
        if row.style == "sliding" and type(start) == "table" and type(start.t_grid) == "table" then
            start.t_grid.__slideDense = nil
        end
    end
    -- the stage module keeps its own copy of the config: re-read the file when
    -- it is the storage, hand it the JSON values otherwise
    if row.style == "stage" then
        -- Flush the def first so the stage module re-reads the just-saved
        -- value, then apply it to the live module in BOTH storage modes:
        -- applyOverrides only touches memory, never writes a file.
        if type(Ntv) == "table" and type(Ntv.CD) == "table"
           and type(Ntv.CD.f_carDefFlush) == "function" then
            pcall(Ntv.CD.f_carDefFlush, true)
        end
        carouselStageAppliedMotif = nil
        stageCarouselBasePos = nil
        stagePortraitOffset = nil
        f_stageReload()
        ov.stageApply()
        carouselStageAppliedMotif = nil
        stageCarouselBasePos = nil
        stagePortraitOffset = nil
    end
end

Menu.f_carApplyB = function(row, val)
    local live, def = f_rowTargets(row)
    if type(selectBootLog) == "function" and tostring(row.k or ""):find("empty") then
        local k1 = def and def[1] and ov.key(def[1]) or "?"
        selectBootLog(string.format("APPLYBOOL row=%s val=%s key=%s proj=%s",
            tostring(row.k), tostring(val), k1, tostring(cfg and cfg.cellProjection)))
    end
    local C = f_rowTable(row.style)
    if C ~= nil then
        for _, p in ipairs(live) do f_pathSet(C, p, val and true or false) end
    end
    local text = val and "1" or "0"
    if def[1] ~= nil and def[1].native then
        Ntv.CD.f_nativeDefLoad(true)
        for _, tg in ipairs(def) do
            Ntv.CD.f_carDefWrite(tg, text)
            Ntv.f_applyNativeValue(tg, text)
        end
        Ntv.CD.f_carDefSave(true)
    elseif S.saveToModule then
        Ntv.CD.f_carDefLoad()
        for _, tg in ipairs(def) do Ntv.CD.f_carDefWrite(tg, text) end
        for _, tg in ipairs(def) do f_packStore(tg, text) end
        Ntv.CD.f_carDefSave()
        Ntv.CD.f_carDefFlush(true)
    else
        for _, tg in ipairs(def) do cfg.overrides[ov.key(tg)] = text end
        for _, tg in ipairs(def) do f_packStore(tg, text) end
        Ntv.CD.f_carDefLoad()
        ov.merge()
        pcall(f_saveCfgJson)
    end
    if row.style == "classic" then Ntv.f_nativeSync() end
    if row.style == "stage" then
        -- Flush the def first so the stage module re-reads the just-saved
        -- value, then apply it to the live module in BOTH storage modes:
        -- applyOverrides only touches memory, never writes a file.
        if type(Ntv) == "table" and type(Ntv.CD) == "table"
           and type(Ntv.CD.f_carDefFlush) == "function" then
            pcall(Ntv.CD.f_carDefFlush, true)
        end
        carouselStageAppliedMotif = nil
        stageCarouselBasePos = nil
        stagePortraitOffset = nil
        f_stageReload()
        ov.stageApply()
        carouselStageAppliedMotif = nil
        stageCarouselBasePos = nil
        stagePortraitOffset = nil
    end
end

Menu.f_carApplyT = function(row, text)
    local hit = row.kind == "window" and tostring(text) or f_optMatch(row, text)
    if hit == nil then return false end
    local live, def = f_rowTargets(row)
    local C = f_rowTable(row.style)
    if C ~= nil then
        for _, p in ipairs(live) do f_pathSet(C, p, hit) end
    end
    if def[1] ~= nil and def[1].native then
        Ntv.CD.f_nativeDefLoad(true)
        for _, tg in ipairs(def) do
            Ntv.CD.f_carDefWrite(tg, hit)
            Ntv.f_applyNativeValue(tg, hit)
        end
        Ntv.CD.f_carDefSave(true)
    elseif S.saveToModule then
        Ntv.CD.f_carDefLoad()
        for _, tg in ipairs(def) do Ntv.CD.f_carDefWrite(tg, hit) end
        for _, tg in ipairs(def) do f_packStore(tg, hit) end
        Ntv.CD.f_carDefSave()
        Ntv.CD.f_carDefFlush(true)
    else
        for _, tg in ipairs(def) do cfg.overrides[ov.key(tg)] = hit end
        for _, tg in ipairs(def) do f_packStore(tg, hit) end
        Ntv.CD.f_carDefLoad()
        ov.merge()
        pcall(f_saveCfgJson)
    end
    if row.style == "classic" then Ntv.f_nativeSync() end
    if row.style == "stage" then
        -- Flush the def first so the stage module re-reads the just-saved
        -- value, then apply it to the live module in BOTH storage modes:
        -- applyOverrides only touches memory, never writes a file.
        if type(Ntv) == "table" and type(Ntv.CD) == "table"
           and type(Ntv.CD.f_carDefFlush) == "function" then
            pcall(Ntv.CD.f_carDefFlush, true)
        end
        carouselStageAppliedMotif = nil
        stageCarouselBasePos = nil
        stagePortraitOffset = nil
        f_stageReload()
        ov.stageApply()
        carouselStageAppliedMotif = nil
        stageCarouselBasePos = nil
        stagePortraitOffset = nil
    end
    -- Sliding: changing the axis (direction) or the packing order (chars.order)
    -- repacks the dense grid.  Must also refresh rec.grid: the panel preview
    -- paints from rec.grid, and without this it would put the OLD packing back
    -- over start.t_grid on the next frame (order looked stuck until a full
    -- reload).
    if row.style == "sliding" and (row.k == "sl_dir" or row.k == "sl_order") then
        local rec = styles["sliding"]
        if rec ~= nil and rec.ok == true and type(rec.initFn) == "function" then
            if pcall(rec.initFn) then
                rec.grid = start.t_grid
            end
        end
    end
    return true
end

-- Also force a dense-grid rebuild when a Sliding num/bool that affects packing
-- is applied (order/dir are handled above via f_carApplyT).  Position and pane
-- shape do not need a full re-init -- the draw-list signature now includes
-- them -- but chars.order / direction must always re-pack.

-- LEFT must always lower a value and RIGHT raise it.  A motif that leaves
-- menu.add/menu.subtract out of [Option Info] would otherwise make both reads
-- fall through to the "add" test and every key would step the same way, so the
-- binds are resolved here with the stock fallbacks and subtract is asked first.
Menu.f_menuKeyOf = function(node, fallback)
    local k = (type(node) == "table") and node.key or nil
    if type(k) == "table" then k = k[1] end
    if k == nil or k == "" then return fallback end
    return k
end

Menu.carBinds = {add = "R", subtract = "L"}

Menu.f_dirOf = function(sec)
    local m = (type(sec) == "table") and sec.menu or nil
    if type(m) ~= "table" then return 0 end
    local subK = Menu.f_menuKeyOf(m.subtract, "L")
    local addK = Menu.f_menuKeyOf(m.add, "R")
    Menu.carBinds.add, Menu.carBinds.subtract = addK, subK
    if getInput(-1, subK) then return -1 end
    if getInput(-1, addK) then return 1 end
    return 0
end

Menu.f_carStepOpt = function(row, dir)
    local opts = row.options or {}
    if #opts == 0 then return false end
    local cur = 1
    local txt = tostring(Menu.f_carText(row)):lower()
    for i, opt in ipairs(opts) do
        if tostring(opt):lower() == txt then cur = i break end
    end
    local nxt = ((cur - 1 + ((dir > 0) and 1 or -1)) % #opts) + 1
    return Menu.f_carApplyT(row, opts[nxt])
end

Menu.f_carStep = function(row, dir)
    if dir == 0 then return false end
    if row.kind == "bool" then
        return Menu.f_carToggle(row)
    end
    if row.kind == "flag" then
        return Menu.f_carToggle(row)
    end
    if row.kind == "window" then return Menu.f_carToggle(row) end
    if row.kind == "opt" then
        return Menu.f_carStepOpt(row, dir)
    end
    local cur = Menu.f_carNumber(row) or 0
    cur = cur + (row.step or 1) * (dir or 1)
    if row.lo ~= nil and cur < row.lo then cur = row.hi or row.lo end
    if row.hi ~= nil and cur > row.hi then cur = row.lo or row.hi end
    Menu.f_carApplyN(row, cur)
    return true
end

-- ENTER keeps flipping a two-state row instead of forcing it on, which is what
-- a directional key does.
Menu.f_carToggle = function(row)
    if row.kind == "bool" then
        Menu.f_carApplyB(row, not Menu.f_carBool(row))
        return true
    end
    if row.kind == "flag" then
        Menu.f_carApplyN(row, ((Menu.f_carNumber(row) or 0) ~= 0) and 0 or 1)
        return true
    end
    if row.kind == "window" then
        local _, def = f_rowTargets(row)
        local value = Ntv.CD.f_carDefRead(def[1])
        local enabled = value ~= nil and f_trim(value) ~= ""
        return Menu.f_carApplyT(row, enabled and "" or row.enabledValue)
    end
    if row.kind == "opt" then
        return Menu.f_carStepOpt(row, 1)
    end
    return false
end

-- ENTER on a number row opens the engine's text input so an exact value can be
-- typed instead of stepped to.
Menu.f_carType = function(row, sec, bg)
    if type(main.f_drawInput) ~= "function" then return false end
    if type(sec) ~= "table" or type(sec.textinput) ~= "table" then return false end
    local ti = sec.textinput
    local overlay = (type(ti.overlay) == "table") and ti.overlay.RectData or nil
    if type(ti.TextSpriteData) ~= "table" or overlay == nil then return false end
    local ok, txt = pcall(main.f_drawInput, ti.TextSpriteData,
        "SET " .. row.label, sec, bg, overlay, Menu.f_carDisplay(row))
    if not ok then return false end
    txt = f_trim(txt)
    if txt == "" then return false end
    if row.kind == "num" or row.kind == "flag" then
        local n = tonumber(txt)
        if n == nil then return false end
        if row.lo ~= nil and n < row.lo then n = row.lo end
        if row.hi ~= nil and n > row.hi then n = row.hi end
        Menu.f_carApplyN(row, n)
    else
        local lv = txt:lower()
        local yes = (lv == "1" or lv == "true" or lv == "on" or lv == "yes")
        local no = (lv == "0" or lv == "false" or lv == "off" or lv == "no")
        if not yes and not no then return false end
        Menu.f_carApplyB(row, yes)
    end
    return true
end

-- -------------------------------------------------------------------- panel --
local panel = {}

local function f_snd(sec, kind)
    local cursor = sec ~= nil and sec.cursor or nil
    local data = cursor ~= nil and cursor[kind] ~= nil and cursor[kind].snd or nil
    if type(data) == "table" and type(sndPlay) == "function" then
        pcall(sndPlay, motif.Snd, data[1], data[2])
    end
end

-- The engine's own grid is the "native" layout: that is the name shown for it.
local STYLE_LABELS = {carousel = "CAROUSEL", sliding = "SLIDING", classic = "NATIVE"}
local CATEGORY_LABELS = {chars = "CHARS", stages = "STAGES"}

local function f_styleDisplay(name)
    name = name or activeStyle or "classic"
    local label = STYLE_LABELS[name] or name:upper()
    if f_styleAvailable(name) then return label end
    return label .. " (!)"
end

local function f_categoryDisplay()
    return CATEGORY_LABELS[cfg.category] or "CHARS"
end

-- ------------------------------------------------------------ stage styles --
-- The stage styles are a separate list from the character ones: a stage style
-- record and a character style record with the same name are different things.
-- "classic" is the engine's own stage list; "carousel" and "sliding" are both
-- owned by Carousel_Stage_Select.lua (the package's single stage module), so
-- they are offered together, and neither is when that module did not load.
local function f_stageStyleAvailable(name)
    if name == "classic" then return true end
    if name == "carousel" or name == "sliding" then return f_stageApi() ~= nil end
    return false
end

local function f_stageStyleOptions()
    local t = {}
    for _, name in ipairs(STAGE_STYLE_LIST) do
        if f_stageStyleAvailable(name) then t[#t + 1] = name end
    end
    return t
end

-- The stage style the panel shows, edits and draws behind itself: the one
-- recorded by "Select screen style".  This is the forward-declared local from
-- the preview section.
f_stageStyleShown = function()
    if cfg.stageStyle ~= nil and f_stageStyleAvailable(cfg.stageStyle) then
        return cfg.stageStyle
    end
    local opts = f_stageStyleOptions()
    return opts[1] or "classic"
end

local function f_stageStyleDisplay(name)
    name = name or f_stageStyleShown()
    local label = STYLE_LABELS[name] or name:upper()
    if f_stageStyleAvailable(name) then return label end
    return label .. " (!)"
end

-- Applies the recorded stage style to the module.  The "Select screen style"
-- row only records cfg.stageStyle: applying it live rewrites the motif's stage
-- area (pos, scale, clip) and drops the carousel caches.  The panel paints its
-- backdrop through the previews instead, so the engine only switches over when
-- the panel closes.
local function f_applyStageStyle(name)
    name = name or cfg.stageStyle
    if not f_stageStyleAvailable(name) then return false end
    local api = f_stageApi()
    if api ~= nil and type(api.setStyle) == "function" then
        local ok, err = pcall(api.setStyle, name)
        if not ok then
            dbg("stage style failed: " .. tostring(err))
            return false
        end
    elseif name ~= "classic" then
        return false
    end
    return true
end

local function f_activeStyleDisplay()
    if f_isStages() then return f_stageStyleDisplay(cfg.stageStyle) end
    return f_styleDisplay(cfg.style)
end

-- The categories offered below the style row.  Classic has no def of its own
-- (its layout lives in system.def), so the character panel has no categories
-- for it; the stage panel does, because the engine's stage block is driven by
-- the same keys this module already writes.
local function f_catOptions()
    if f_isStages() then
        local style = f_stageStyleShown()
        if style == "carousel" and f_stageStyleAvailable("carousel") then
            return STAGE_CATS
        end
        if style == "sliding" and f_stageStyleAvailable("sliding") then
            return STAGE_SLIDING_CATS
        end
        if style == "classic" and f_stageStyleAvailable("classic") then
            return NATIVE_STAGE_CATS
        end
        return {}
    end
    local style = f_customStyle()
    if style == "carousel" and f_styleAvailable("carousel") then
        local cats = CAR_CATS
        -- With Cell Projection ON the [spacing] section has nothing to adjust:
        -- the slots already carry their own per-cell spacing from cell.*-N.
        -- Hide it from the category list entirely so it cannot be selected.
        if cfg.cellProjection ~= false then
            cats = {}
            for _, c in ipairs(CAR_CATS) do
                if c.projHide ~= true then cats[#cats + 1] = c end
            end
        end
        return cats
    end
    if style == "sliding" and f_styleAvailable("sliding") then return SLIDING_CATS end
    if style == "classic" and f_styleAvailable("classic") then return NATIVE_CATS end
    return {}
end

local function f_customCat()
    local list = f_catOptions()
    local want = f_isStages() and cfg.stageCustomSection or cfg.customSection
    for _, c in ipairs(list) do
        if c.k == want then return c end
    end
    -- "cursor" and "slide" used to be their own carousel sections
    if not f_isStages() and (want == "cursor" or want == "slide") then
        for _, c in ipairs(list) do
            if c.k == "general" then return c end
        end
    end
    if not f_isStages() and f_customStyle() == "carousel" and want == "general" then
        for _, c in ipairs(list) do
            if c.k == "players" then return c end
        end
    end
    return list[1]
end

-- "Restore Defaults" resets only the section the cursor is in.  With the JSON
-- backend the values come straight from the module's file: the section's
-- overrides are dropped and every row is read back from system.def, which is
-- never written in that mode.  The def-backed mode keeps the old behaviour of
-- writing each shipped default into the file.
local function f_restoreDefaults()
    local cat = f_customCat()
    if cat == nil then return end
    local rows = cat.rows or {}
    -- Rows the panel is actually showing: with Cell Projection ON the spacing
    -- rows are hidden, with it OFF the projection-only rows are, and each state
    -- owns its own def lines, so only the visible set is reset.
    local function shown(row)
        if row.projHide == true and cfg.cellProjection ~= false then return false end
        if row.projOnly == true and cfg.cellProjection == false then return false end
        return true
    end
    -- Restore resets ONLY this section's rows, inside the selected pack's
    -- selected preset.  Values come from the module's system.def, the exact
    -- baseline a brand new preset is seeded with (S.DEFAULT_CFG is the embedded
    -- copy in this file and does NOT match the def, so it stays last resort).
    local pack = f_packSelected()
    if pack ~= nil and type(pack.presets) == "table" then
        local base = S.defSnapshot
        if type(base) ~= "table" or next(base) == nil then base = f_defSnapshot() end
        if type(base) ~= "table" or next(base) == nil then
            base = (type(S.DEFAULT_CFG) == "table") and S.DEFAULT_CFG or {}
        end
        local pkey = tostring(cfg.preset or 1)
        if type(pack.presets[pkey]) ~= "table" then pack.presets[pkey] = {} end
        local vals = pack.presets[pkey]
        for _, row in ipairs(rows) do
            if shown(row) then
                -- f_rowTargets already picks the ON or the OFF pair that
                -- matches the Cell Projection switch in use
                local _, def = f_rowTargets(row)
                for _, tg in ipairs(def or {}) do
                    local text = f_presetGet(base, ov.key(tg))
                    if text ~= nil then vals[ov.key(tg)] = tostring(text) end
                end
            end
        end
        f_savePacksJson()
    end

    if S.saveToModule then
        -- In def-write mode the module's system.def IS the default source:
        -- re-read it from disk so Reset restores what was saved there.
        Ntv.CD.f_carDefLoad(true)
        for _, row in ipairs(rows) do
            -- Prefer the universal DEFAULT_CFG entry over the row's own
            -- default field so Restore always pulls the same factory values.
            local _, def = f_rowTargets(row)
            local tg = type(def) == "table" and def[1] or nil
            local text = nil
            if tg ~= nil then
                text = Ntv.CD.f_carDefRead(tg)
            end
            if text == nil and tg ~= nil and type(S.DEFAULT_CFG) == "table" then
                text = f_presetGet(S.DEFAULT_CFG, ov.key(tg))
            end
            local dv = (text ~= nil and ov.value(row, tg, text)) or row.default
            if dv ~= nil then
                if row.kind == "bool" then
                    local b = (dv == true or dv == 1 or dv == "1" or dv == "on"
                        or dv == "true" or dv == "yes")
                    pcall(Menu.f_carApplyB, row, b)
                elseif row.kind == "opt" then
                    pcall(Menu.f_carApplyT, row, dv)
                else
                    pcall(Menu.f_carApplyN, row, dv)
                end
            end
        end
        return
    end

    if type(cfg.overrides) ~= "table" then cfg.overrides = {} end
    local cleared = false
    local function drop(def)
        for _, tg in ipairs(def or {}) do
            local k = ov.key(tg)
            if cfg.overrides[k] ~= nil then
                cfg.overrides[k] = nil
                cleared = true
            end
        end
    end
    for _, row in ipairs(rows) do
        -- only the projection state on screen is being reset
        if shown(row) then drop(select(2, f_rowTargets(row))) end
    end
    if cleared then
        pcall(f_saveCfgJson)
        pcall(f_flushCfgJson, true)
    end
    -- re-read the file and lay the remaining sections' overrides back on it
    Ntv.CD.f_carDefLoad()
    ov.merge()

    local hasStage, hasNative = false, false
    for _, row in ipairs(rows) do
        if row.style == "stage" then
            hasStage = true
        elseif row.style == "classic" then
            hasNative = true
        else
            -- rows drawn from a loaded style table go back to what the file
            -- holds (or to having no entry at all, which is how they loaded)
            local live, def = f_rowTargets(row)
            local C = f_rowTable(row.style)
            if C ~= nil then
                for i, tg in ipairs(def or {}) do
                    local p = live and live[i]
                    if p ~= nil then
                        local text = Ntv.CD.f_carDefRead(tg)
                        local v = (text ~= nil) and ov.value(row, tg, text) or nil
                        f_pathSet(C, p, v)
                    end
                end
            end
        end
    end

    -- Re-seed every style and refresh the host override map so the preview
    -- behind the panel shows the restored values immediately, not only on the
    -- next real select screen.
    Ntv.CD.f_carDefLoad(true)
    ov.merge()
    f_applyPresetValues({})
    if hasStage then
        f_stageReload()
        ov.stageApply()
    elseif hasNative then
        Ntv.f_nativeSeed()
        Ntv.f_nativeRebuild()
        Ntv.f_nativeSync()
    end
    S.previewNativeList = nil
    S.previewNativeSig = nil
    S.previewNativeGrid = nil
end

-- The box rows only mean something while the style on screen has loaded; a
-- Lua build that could not load it keeps the selector-only panel.
local function f_addCatRows(t, cat)
    if cat == nil then return end
    -- With Cell Projection ON the slots already carry their own per-cell spacing
    -- from cell.*-N (system.def / [Cell Projection]), so the [spacing] section
    -- has nothing to adjust: hide it entirely.
    if cat.projHide == true and cfg.cellProjection ~= false then return end
    for _, row in ipairs(cat.rows) do
        -- With Cell Projection ON the slots already carry their own per-cell
        -- spacing from cell.*-N (system.def / [Cell Projection]), so the row
        -- has nothing to adjust: hide it entirely.
        if row.projHide == true and cfg.cellProjection ~= false then
            -- skip
        -- a projOnly row cancels or uses the projection skew: with it OFF the
        -- cells are drawn flat, so it has nothing to say
        elseif not (row.projOnly == true and cfg.cellProjection == false) then
            t[#t + 1] = {
                itemname = "car_" .. row.k,
                displayname = row.label,
                paramname = "car_" .. row.k,
                -- Preset values are the source of truth in both browse modes:
                -- reading the live game state here is what made an empty
                -- preset show the previous pack's/preset's numbers.
                vardisplay = f_packRowDisplay(row),
                carRow = row,
            }
        end
    end
end

function panel.f_items()
    local t = {}
    -- Every panel rebuild follows a navigation or an edit: make sure the
    -- engine-facing switch still belongs to the style being shown.
    f_syncCellProj()
    S.readOnlyPanel = f_packReadOnly()
    local pack = f_packSelected()
    t[#t + 1] = {
        itemname = "screenpack",
        displayname = "Screenpack:",
        paramname = "screenpack",
        vardisplay = pack and tostring(pack.name or cfg.packPath or "") or "NONE",
        readonly = false,
    }
    t[#t + 1] = {
        itemname = "category",
        displayname = cfg.menu.categoryLabel,
        paramname = "category",
        vardisplay = f_categoryDisplay(),
    }
    t[#t + 1] = {
        itemname = "style",
        displayname = cfg.menu.styleLabel,
        paramname = "style",
        vardisplay = f_activeStyleDisplay(),
    }
    t[#t + 1] = {
        itemname = "preset",
        displayname = "Preset:",
        paramname = "preset",
        vardisplay = tostring(cfg.preset or 1) .. " / 5",
    }
    local cat = f_customCat()
    t[#t + 1] = {
        itemname = "section",
        displayname = cfg.menu.sectionLabel,
        paramname = "section",
        vardisplay = cat ~= nil and cat.label:upper() or "NONE",
    }
    -- Blank line closes the selector block: Restore Defaults opens the values
    -- block and sits right on top of them.  Cell Projection now lives BELOW
    -- Restore Defaults (moved per user request).
    t[#t + 1] = {itemname = "spacer0", displayname = "", paramname = "default"}
    t[#t + 1] = {
        itemname = "restore",
        displayname = "Restore Defaults:",
        paramname = "restore",
        vardisplay = "PRESS ANY KEY",
    }
    local cstyle = f_customStyle()
    local catKey = tostring(cat ~= nil and cat.k or "")
    local isGlobalCat = catKey:match("p[12]_global$") ~= nil
    if not f_isStages()
            and cat ~= nil and cat.k ~= "spacing"
            and not isGlobalCat
            and (cstyle == "classic" or cstyle == "sliding" or cstyle == "carousel") then
        t[#t + 1] = {
            itemname = "cellproj",
            displayname = "Cell Projection:",
            paramname = "cellproj",
            vardisplay = f_cellProjFor(cstyle) and "YES" or "NO",
        }
    end
    if cat ~= nil then
        f_addCatRows(t, cat)
        -- No trailing spacer: the engine counts every item for the scroll
        -- arrows, so an empty row at the end would keep the down arrow on
        -- screen even when the last real row is already visible.
    end
    panel.items = t
    return t
end

function panel.f_refresh()
    if panel.items == nil then return end
    f_syncCellProj()
    S.readOnlyPanel = f_packReadOnly()
    for _, it in ipairs(panel.items) do
        if it.itemname == "screenpack" then
            local pack = f_packSelected()
            it.vardisplay = pack and tostring(pack.name or cfg.packPath or "") or "NONE"
        elseif it.itemname == "category" then
            it.vardisplay = f_categoryDisplay()
        elseif it.itemname == "style" then
            it.vardisplay = f_activeStyleDisplay()
        elseif it.itemname == "preset" then
            it.vardisplay = tostring(cfg.preset or 1) .. " / 5"
        elseif it.itemname == "section" then
            local cat = f_customCat()
            it.vardisplay = cat ~= nil and cat.label:upper() or "NONE"
        elseif it.itemname == "cellproj" then
            it.vardisplay = f_cellProjFor(f_customStyle()) and "YES" or "NO"
        elseif it.carRow ~= nil then
            it.vardisplay = f_packRowDisplay(it.carRow)
        end
    end
end

-- LEFT/RIGHT on the category row: Characters <-> Stages.  Everything below it
-- (the two selectors and the rows) follows the category.  Entering Stages does
-- not touch the stage screen: the preview paints the style recorded in "Select
-- screen style" and the engine only switches over when the panel closes.
function panel.f_stepCategory(dir)
    if dir == 0 then return false end
    cfg.category = f_isStages() and "chars" or "stages"
    f_setCfg("select.category", cfg.category)
    f_saveCfg()
    return true
end

-- LEFT/RIGHT on the style row: the previous / next style that loaded fine.  The
-- backdrop follows immediately because the preview paints the style recorded
-- here, but the choice is only recorded: the engine switches when the panel
-- closes (panel.f_commitStyle).  Applying a style live would swap the engine
-- functions and rewrite the motif's select/stage area in the middle of the
-- panel, and the previews already lend that state for the draw.
-- LEFT/RIGHT on the top Screenpack row: browse the packs already registered
-- in the JSON.  Browsing never changes the pack the game is actually running.
function panel.f_stepPack(dir)
    local list = f_packList()
    if #list == 0 then return false end
    local idx = 1
    for i, p in ipairs(list) do
        if p == cfg.packPath then idx = i break end
    end
    idx = ((idx - 1 + dir) % #list) + 1
    cfg.packPath = list[idx]
    f_savePacksJson()
    return true
end

-- Menu.f_carDisplay -> f_carNumber -> f_packRowDisplay would recurse; this
-- wrapper tells f_carNumber to read the live table for the fallback.
local function f_packFallbackDisplay(row)
    S.inPackDisplay = true
    local ok, res = pcall(Menu.f_carDisplay, row)
    S.inPackDisplay = nil
    if ok then return res end
    return nil
end

-- Value shown for a row while browsing a pack that is not the active one:
-- read it from that pack's saved JSON values, not from the live game state.
function f_packRowDisplay(row)
    -- In default-editing mode (saveToModule) the def file is the source.
    if S.saveToModule then return f_packFallbackDisplay(row) end
    local pack = f_packSelected()
    local vals = f_presetValues(pack, cfg.preset)
    if vals == nil then return f_packFallbackDisplay(row) end
    local _, def = f_rowTargets(row)
    local tg = type(def) == "table" and def[1] or nil
    if type(tg) ~= "table" then return f_packFallbackDisplay(row) end
    local key = (type(ov) == "table" and type(ov.key) == "function")
        and ov.key(tg) or (tostring(tg.section) .. "|" .. tostring(tg.key)
            .. "#" .. tostring(tg.occ or 1))
    local text = f_presetGet(vals, key)
    -- Empty preset => the def baseline (what a fresh preset is seeded from),
    -- never the live value of whichever pack happens to be running (that was
    -- the "direction-dependent" leak).  The embedded DEFAULT_CFG comes last:
    -- it is not the def, so reading it here showed numbers the game never had.
    if text == nil then text = Ntv.CD.f_carDefRead(tg) end
    if text == nil and type(S.DEFAULT_CFG) == "table" then
        text = f_presetGet(S.DEFAULT_CFG, key)
    end
    if text == nil then return f_packFallbackDisplay(row) end
    if row.kind == "bool" then
        local labels = row.valueLabels or {"ON", "OFF"}
        return f_boolVal(text, false) and labels[1] or labels[2]
    elseif row.kind == "opt" then
        return tostring(f_optMatch(row, text) or text):upper()
    end
    local n = tonumber(text)
    if n == nil then return tostring(text) end
    return Ntv.CD.f_numText(n)
end

function panel.f_stepPreset(dir)
    local pack = f_packSelected()
    local oldVals = f_presetValues(pack, cfg.preset)
    local n = tonumber(cfg.preset) or 1
    n = ((n - 1 + dir) % 5) + 1   -- presets 1..5 per screenpack
    cfg.preset = n
    f_savePacksJson()
    -- A preset only drives the game when it belongs to the pack in use.
    if not f_packReadOnly() then f_applyPresetValues(oldVals) end
    return true
end

function panel.f_stepStyle(dir)
    if f_isStages() then
        local options = f_stageStyleOptions()
        if #options == 0 then return false end
        local idx = 1
        for i, name in ipairs(options) do
            if name == cfg.stageStyle then idx = i break end
        end
        idx = ((idx - 1 + dir) % #options) + 1
        cfg.stageStyle = options[idx]
        f_setCfg("select.stage.style", cfg.stageStyle)
        -- every style has its own category list, so the stored cursor has to
        -- name a section the new style actually offers
        local cat = f_customCat()
        if cat ~= nil then
            cfg.stageCustomSection = cat.k
            f_setCfg("select.stage.customize.section", cat.k)
        end
        f_saveCfg()
        return true
    end
    local options = f_styleOptions()
    if #options == 0 then return false end
    local idx = 1
    for i, name in ipairs(options) do
        if name == (cfg.style or activeStyle) then idx = i break end
    end
    idx = ((idx - 1 + dir) % #options) + 1
    cfg.style = options[idx]
    -- the new style keeps its own projection state
    f_syncCellProj()
    -- Native's cached grid must follow NATIVE's projection, not the style we
    -- were just editing (otherwise its column count and cursor clamp leak).
    f_nativeResyncOwnProjection()
    f_setCfg("select.style", cfg.style)
    local cat = f_customCat()
    if cat ~= nil then
        cfg.customSection = cat.k
        f_setCfg("select.customize.section", cat.k)
    end
    f_saveCfg()
    return true
end

function panel.f_commitStyle()
    if type(Ntv) == "table" and type(Ntv.CD) == "table" and type(Ntv.CD.f_carDefFlush) == "function" then
        pcall(Ntv.CD.f_carDefFlush, true)
    end
    pcall(f_flushCfgJson, true)
    -- the character choice can have been made before switching the category to
    -- Stages, so it is committed on every exit
    local ok = true
    if cfg.style ~= nil and cfg.style ~= activeStyle then
        local applied, err = f_applyStyle(cfg.style)
        if not applied then
            dbg("apply on exit failed: " .. tostring(err))
            ok = false
        end
    end
    -- the stage style is recorded while the panel is open (see f_stepStyle), so
    -- it is applied here whether or not the panel ends on the Stages category.
    -- It runs even when the recorded name did not change: the panel paints its
    -- background through the style previews, which park the motif's stage area
    -- (and the bg/RANDOM box anims) in the preview's state.  Leaving that state
    -- behind makes the stage screen draw the RANDOM cell at a different height
    -- than the next boot does, since the boot only ever applies the style from
    -- the def.  setStyle() is idempotent and re-parks everything it owns.
    if cfg.stageStyle ~= nil then
        f_applyStageStyle(cfg.stageStyle)
    end
    return ok
end

-- LEFT/RIGHT on the category row: Player 1 / Player 2 / Cursor / Slide /
-- Spacing / Basic (Players / Basic under sliding and native; the stage
-- carousel keeps every row in a single Basic section).
function panel.f_stepCat(dir)
    local list = f_catOptions()
    if #list == 0 then return false end
    local cur = f_customCat()
    local idx = 1
    for i, c in ipairs(list) do
        if cur ~= nil and c.k == cur.k then idx = i break end
    end
    idx = ((idx - 1 + dir) % #list) + 1
    if f_isStages() then
        cfg.stageCustomSection = list[idx].k
        f_setCfg("select.stage.customize.section", cfg.stageCustomSection)
    else
        cfg.customSection = list[idx].k
        f_setCfg("select.customize.section", cfg.customSection)
    end
    f_saveCfg()
    return true
end

function panel.f_exitToTitle(sec, bg)
    if type(Ntv) == "table" and type(Ntv.CD) == "table" and type(Ntv.CD.f_carDefFlush) == "function" then
        pcall(Ntv.CD.f_carDefFlush, true)
    end
    pcall(f_flushCfgJson, true)
    f_liftMenu(sec, true)
    fadeOutInit(sec.fadeout.FadeData)
    if motif[main.background] ~= nil then
        bgReset(motif[main.background].BGDef)
    end
    if main.group ~= nil and motif[main.group] ~= nil then
        fadeInInit(motif[main.group].fadein.FadeData)
    end
    if type(playBgm) == "function" then
        pcall(playBgm, {source = "motif.title", interrupt = true})
    end
end

-- ------------------------------------------------------------ panel text --
-- The panel keeps the engine chrome but paints the row texts itself: names
-- and values itself, using S.panelConfig for all adjustable visual settings.

local function f_fontPart(font, i)
    if type(font) ~= "table" then return nil end
    return tonumber(font[i])
end

local function f_setAlign(spr, align)
    if type(spr) == "table" and type(textImgSetAlign) == "function" then
        pcall(textImgSetAlign, spr, align)
    end
end

local function f_setColor(spr, r, g, b)
    if type(spr) == "table" and type(textImgSetColor) == "function" then
        pcall(textImgSetColor, spr, r, g, b)
    end
end

local function f_placeText(spr, x, y)
    if type(textImgSetPos) == "function" then
        pcall(textImgSetPos, spr, x, y)
    else
        textImgAddPos(spr, x, y)
    end
end

-- Right column: menu.pos plus the value sprite's own offset (450, 0 in the
-- stock screenpack).  The values end on it, so it is also the box's right
-- inner edge.  Falls back to the stock numbers when the motif table does not
-- expose them.
-- A copy of the row list with no texts, so the engine only draws the chrome
-- (row backgrounds, cursor, arrows) and the panel owns every glyph.
local function f_shadowItems(t)
    local out = {}
    for i = 1, #t do
        local it = t[i]
        out[i] = {
            itemname = it.itemname,
            paramname = it.paramname,
            displayname = "",
            selected = it.selected,
        }
    end
    return out
end

-- Sprites de texto prÃ³prios para o panel: os sprites nativos do menu de
-- options do Ikemen GO nÃ£o aceitam mudanÃ§a de align nem de cor via
-- textImgSetAlign / textImgSetColor (retornam falha silenciosa), entÃ£o criamos
-- os nossos.
local panelSprites = {label = {}, value = {}, n = 0}

local function f_panelGetSprite(kind, i)
    local cache = (kind == "label") and panelSprites.label or panelSprites.value
    if cache[i] == nil then
        panelSprites.n = panelSprites.n + 1
        local spr = textImgNew()
        if spr ~= nil then
            if panelFont ~= nil and type(textImgSetFont) == "function" then
                pcall(textImgSetFont, spr, panelFont)
            end
        end
        cache[i] = spr
    end
    return cache[i]
end

local panelHighlightRect = nil
local function f_drawPanelHighlight(y)
    local cfg = S.panelConfig.highlight
    if not cfg.enabled or type(rectNew) ~= "function" then return end
    if panelHighlightRect == nil then
        local ok, rect = pcall(rectNew)
        if not ok or rect == nil then return end
        panelHighlightRect = rect
    end
    -- No rectSetLocalcoord here: the row sprites are plain textImgNew() (default
    -- localcoord), so declaring 1280x720 here divided every band coordinate by 4
    -- and made it travel a quarter of the rows' step.
    pcall(rectSetLayerno, panelHighlightRect, S.panelConfig.layer)
    pcall(rectSetWindow, panelHighlightRect, cfg.x, y + cfg.yOffset,
        cfg.x + cfg.width, y + cfg.yOffset + cfg.height)
    pcall(rectSetColor, panelHighlightRect, cfg.color[1], cfg.color[2], cfg.color[3])
    -- Ikemen blends with two weights: src and dst (they must add up to 255).
    -- Passing the same value twice (e.g. 255, 255) paints a solid band.
    local alpha = tonumber(cfg.alpha) or 80
    pcall(rectSetAlpha, panelHighlightRect, alpha, 255 - alpha)
    if type(rectUpdate) == "function" then pcall(rectUpdate, panelHighlightRect) end
    pcall(rectDraw, panelHighlightRect)
end

local function f_panelText(t, item, cursorPosY, moveTxt, sec)
    local m = sec.menu
    local textScale = S.panelConfig.textScale
    local visible = S.panelConfig.visibleItems or ((m.window and m.window.visibleitems) or #t)
    if not visible or visible <= 0 then visible = #t end
    local cur, tgt = moveTxt, moveTxt
    if sec.menuTweenData then
        cur = sec.menuTweenData.currentPos or sec.menuTweenData.slideOffset or cur
        tgt = sec.menuTweenData.targetPos or tgt
    end
    local tweenDone = math.abs((cur or 0) - (tgt or 0)) < 1
    -- The panel owns its window: the stock draw falls back to "all items" when
    -- menu.window.margins is set, which would make visibleItems do nothing here.
    local first = item - cursorPosY + 1
    if first < 1 then first = 1 end
    local maxFirst = #t - visible + 1
    if maxFirst < 1 then maxFirst = 1 end
    if first > maxFirst then first = maxFirst end
    local last = first + visible - 1
    if last > #t then last = #t end
    local from, to = first, last
    if not tweenDone then
        -- keep the slot that is still sliding in/out filled
        from = math.max(1, first - 1)
        to = math.min(#t, last + 1)
    end

    local function paint(i, isActive)
        local it = t[i]
        local y = S.panelConfig.baseY + (i - 1) * S.panelConfig.rowSpacing - moveTxt
        if i == item then f_drawPanelHighlight(y) end
        local name = it.displayname or ""
        if it.itemname:match("^spacer%d*$") then name = "" end
        name = string.upper(name)
        local gray = S.readOnlyPanel and it.itemname ~= "screenpack"
        local labelCol = gray and (S.panelConfig.readonlyColor or S.panelConfig.labelColor)
            or S.panelConfig.labelColor
        local valueCol = gray and (S.panelConfig.readonlyColor or S.panelConfig.valueColor)
            or S.panelConfig.valueColor
        if name ~= "" then
            local spr = f_panelGetSprite("label", i)
            if spr ~= nil then
                textImgReset(spr)
                textImgSetLayerno(spr, S.panelConfig.layer)
                textImgSetAlign(spr, S.panelConfig.labelAlign)
                textImgSetColor(spr, labelCol[1], labelCol[2], labelCol[3])
                textImgSetScale(spr, textScale, textScale)
                textImgSetPos(spr, S.panelConfig.labelX, y)
                textImgSetText(spr, name)
                textImgDraw(spr)
            end
        end
        if it.vardisplay ~= nil then
            local spr = f_panelGetSprite("value", i)
            if spr ~= nil then
                textImgReset(spr)
                textImgSetLayerno(spr, S.panelConfig.layer)
                textImgSetAlign(spr, S.panelConfig.valueAlign)
                textImgSetColor(spr, valueCol[1], valueCol[2], valueCol[3])
                textImgSetScale(spr, textScale, textScale)
                textImgSetPos(spr, S.panelConfig.valueX, y)
                textImgSetText(spr, it.vardisplay)
                textImgDraw(spr)
            end
        end
    end

    for i = from, to do
        if i ~= item then paint(i, false) end
    end
    for i = from, to do
        if i == item then paint(i, true) end
    end
end

-- The dim layer behind the rows used to cover just the option box; now it
-- covers the whole screen (default Lua space, symmetric overscan).
local panelOverlay = nil
local function f_drawOverlay(sec)
    if type(rectNew) ~= "function" then return end
    if panelOverlay == nil then
        local ok, r = pcall(rectNew)
        if not ok or r == nil then return end
        panelOverlay = r
    end
    pcall(rectSetLayerno, panelOverlay, S.panelConfig.layer)
    local col = sec.menu.boxbg and sec.menu.boxbg.col
    if type(col) == "table" then
        pcall(rectSetColor, panelOverlay, col[1] or 0, col[2] or 0, col[3] or 0)
    end
    local alpha = 128
    local ba = sec.menu.boxbg and sec.menu.boxbg.alpha
    if type(ba) == "table" then
        alpha = tonumber(ba[2]) or tonumber(ba[1]) or alpha
    elseif tonumber(ba) ~= nil then
        alpha = tonumber(ba)
    end
    -- Same two-weight blend as the highlight: src + dst must add up to 255.
    if type(rectSetAlpha) == "function" then pcall(rectSetAlpha, panelOverlay, alpha, 255 - alpha) end
    pcall(rectSetWindow, panelOverlay, -1000, -1000, 2000, 2000)
    if type(rectUpdate) == "function" then pcall(rectUpdate, panelOverlay) end
    pcall(rectDraw, panelOverlay)
end

-- The sprites are shared with the stock option menu, so put their alignment
-- and colour back the way the motif created them before leaving.
local function f_restoreRowText(sec)
    local m = sec.menu
    if type(m) ~= "table" or type(m.item) ~= "table" then return end
    local function fix(node, defAlign, defColor)
        if type(node) ~= "table" then return end
        local spr = node.TextSpriteData
        if type(spr) ~= "table" then return end
        f_setAlign(spr, f_fontPart(node.font, 3) or defAlign)
        f_setColor(spr,
            f_fontPart(node.font, 4) or defColor[1],
            f_fontPart(node.font, 5) or defColor[2],
            f_fontPart(node.font, 6) or defColor[3])
    end
    fix(m.item, 1, {191, 191, 191})
    fix(m.item.active, 1, {255, 255, 255})
    fix(m.item.selected, 1, {0, 247, 247})
    fix(m.item.selected.active, 1, {0, 247, 247})
    fix(m.item.value, -1, {191, 191, 191})
    fix(m.item.value.active, -1, {255, 255, 255})
end

function panel.f_frame(t, item, cursorPosY, moveTxt, sec, bg)
    -- The character select screen IS the panel background: its own background is
    -- drawn here and the option screen's is skipped entirely, so the boxes stay
    -- on screen while the rows below change them.  Only a screenpack that has no
    -- [SelectBgDef] at all falls back to the stock option screen.
    local sel = f_selectBgDef()
    if sel == nil then
        main.f_menuCommonDraw(f_shadowItems(t), item, cursorPosY, moveTxt, sec, bg, false)
        f_panelText(t, item, cursorPosY, moveTxt, sec)
        refresh()
        return
    end
    local cc = sel.bgclearcolor
    if type(cc) == "table" then
        clearColor(cc[1] or 0, cc[2] or 0, cc[3] or 0)
    end
    bgDraw(sel.BGDef, 0)
    f_drawPreview()
    bgDraw(sel.BGDef, 1)
    -- the menu objects were moved above the select background when the panel opened
    f_drawOverlay(sec)
    main.f_menuCommonDraw(f_shadowItems(t), item, cursorPosY, moveTxt, sec, bg, true,
        {skipBG0 = true, skipBG1 = true})
    f_panelText(t, item, cursorPosY, moveTxt, sec)
    refresh()
end

function panel.f_loop()
    local sec = motif ~= nil and motif.option_info or nil
    local bg = motif ~= nil and motif.optionbgdef or nil
    if sec == nil or bg == nil or type(sec.menu) ~= "table" or type(sec.cursor) ~= "table"
       or type(sec.title) ~= "table" or type(sec.fadein) ~= "table"
       or type(sec.fadeout) ~= "table" then
        dbg("the loaded motif has no usable [Option Info]")
        return
    end

    local menuX = type(sec.menu.pos) == "table" and tonumber(sec.menu.pos[1]) or nil
    if menuX ~= nil then sec.menu.pos[1] = S.panelConfig.menuX end
    local boxcursor = sec.menu.boxcursor
    local boxcursorVisible = type(boxcursor) == "table" and boxcursor.visible or nil
    if type(boxcursor) == "table" then boxcursor.visible = false end

    -- The stock cursor/scroll helper reads item.spacing[2] as the scroll step and
    -- window.visibleitems as the window height, while the panel lays its rows out
    -- with S.panelConfig.  Keep both in sync for this visit.
    local itemCfg = sec.menu.item
    local spacingTbl = type(itemCfg) == "table" and itemCfg.spacing or nil
    local spacingY = type(spacingTbl) == "table" and spacingTbl[2] or nil
    if spacingY ~= nil then spacingTbl[2] = S.panelConfig.rowSpacing end
    local menuWindow = sec.menu.window
    local visibleItems = type(menuWindow) == "table" and menuWindow.visibleitems or nil
    if type(menuWindow) == "table" and S.panelConfig.visibleItems ~= nil then
        menuWindow.visibleitems = S.panelConfig.visibleItems
    end

    -- lift the menu above the select background's front layers for this visit
    f_liftMenu(sec, false)
    -- the panel's own full-screen dim replaces the small box behind the rows
    local boxVisible = nil
    if type(sec.menu.boxbg) == "table" then
        boxVisible = sec.menu.boxbg.visible
        sec.menu.boxbg.visible = false
    end

    -- the panel renders the same portraits the select screen will, so make sure
    -- they are on the preload queue (a no-op when everything loaded at boot)
    if type(main.f_queueAllPreloadsLow) == "function" then
        pcall(main.f_queueAllPreloadsLow)
    end

    local t = panel.f_items()
    local item, cursorPosY, moveTxt = 1, 1, 0

    main.f_menuSnap(sec)
    main.f_menuItemBgAnimReset(sec)
    f_seedSelectState()
    f_warmStyle()

    -- Reset select screen positioning on panel entry (like a fresh native
    -- select screen), without resetting parameter values.
    pcall(function()
        if type(start) == "table" and type(start.c) == "table" then
            for side = 1, 2 do
                local c = start.c[side]
                if type(c) == "table" then
                    c.selX, c.selY = 0, 0
                    c.trueX, c.trueY = 1, 1
                    c.cell = 0
                end
            end
        end
        local shown = (type(f_styleShown) == "function" and f_styleShown())
            or cfg.style or selectScreenStyle
        if shown == "sliding" and type(charSelectInitalize) == "function" then
            -- Global charSelectInitalize is the sliding initializer here:
            -- resets view (top/left), grid, cursors and slide timers.
            charSelectInitalize()
        elseif shown == "carousel" then
            if type(start) == "table" then start.needUpdateDrawList = true end
        end
    end)

    local sel = f_selectBgDef()
    if sel ~= nil then
        pcall(bgReset, sel.BGDef)
    else
        bgReset(bg.BGDef)
    end
    fadeInInit(sec.fadein.FadeData)
    if type(playBgm) == "function" then
        pcall(playBgm, {source = "motif.option"})
    end

    S.panelOpen = true
    -- the style modules run in their own environment and cannot see the host's
    -- local S, so the flag they check lives in _G as well
    rawset(_G, "selectConfigPanelOpen", true)
    local lastItem = item
    while true do
        -- the title sprite is drawn (and the frame presented) inside f_frame, so
        -- its text has to be set before the draw, not after it like the stock
        -- menus do -- those refresh at the end of the iteration instead.
        textImgReset(sec.title.TextSpriteData)
        textImgSetText(sec.title.TextSpriteData, cfg.menu.itemname)
        panel.f_frame(t, item, cursorPosY, moveTxt, sec, bg)

        if fadeActive() then
            if esc() or getInput(-1, sec.menu.cancel.key) then fadeSkip() end
        else
            -- Browse-only mode: forcedDir=0 stops the stock menu from moving
            -- (and from playing the move sound) before it can change anything.
            cursorPosY, moveTxt, item = main.f_menuCommonCalc(t, item, cursorPosY, moveTxt,
                sec, sec.cursor, f_packReadOnly() and 0 or nil)
            -- Browsing a pack that is not loaded is read-only: keep the cursor
            -- pinned to the top Screenpack row so no value can be edited.
            if f_packReadOnly() and item ~= 1 then
                item, cursorPosY, moveTxt = 1, 0, 0
            end
            if item ~= lastItem then
                if type(Ntv) == "table" and type(Ntv.CD) == "table" and type(Ntv.CD.f_carDefFlush) == "function" then
                    pcall(Ntv.CD.f_carDefFlush, true)
                end
                pcall(f_flushCfgJson, true)
                lastItem = item
            end
            local name = t[item].itemname
            local dir = Menu.f_dirOf(sec)
            if esc() or getInput(-1, sec.menu.cancel.key) then
                panel.f_commitStyle()
                panel.f_exitToTitle(sec, bg)
                S.panelOpen = nil
                rawset(_G, "selectConfigPanelOpen", nil)
                break
            elseif getInput(-1, sec.menu.done.key) then
                if name == "screenpack" then
                    if panel.f_stepPack(1) then
                        f_snd(sec, "done")
                        S.readOnlyPanel = f_packReadOnly()
                        t = panel.f_items()
                    end
                elseif name == "category" then
                    if panel.f_stepCategory(1) then
                        f_snd(sec, "done")
                        t = panel.f_items()
                    end
                elseif name == "style" then
                    if panel.f_stepStyle(1) then
                        f_snd(sec, "done")
                        t = panel.f_items()
                        f_warmStyle()
                    end
                elseif name == "preset" then
                    if panel.f_stepPreset(1) then
                        f_snd(sec, "done")
                        t = panel.f_items()
                    end
                elseif name == "section" then
                    if panel.f_stepCat(1) then
                        f_snd(sec, "done")
                        t = panel.f_items()
                    end
                elseif name == "cellproj" then
                    local st = f_customStyle()
                    cfg.cellProj[st] = not f_cellProjFor(st)
                    f_syncCellProj()
                    local pv = cfg.cellProj[st] and "1" or "0"
                    f_setCfg("select.cellprojection." .. st, pv)
                    f_packStore({section = "Select", key = "cellprojection." .. st}, pv)
                    f_saveCfg()
                    -- the two states have their own Basic values, spacing included
                    f_nativeResyncOwnProjection()
                    f_snd(sec, "done")
                    t = panel.f_items()
                elseif name == "restore" then
                    f_restoreDefaults()
                    f_snd(sec, "done")
                    t = panel.f_items()
                else
                    local row = f_carRowByKey((name:match("^car_(.*)$")) or "")
                    if row ~= nil then
                        local done
                        if row.kind == "num" then
                            done = Menu.f_carType(row, sec, bg)
                        else
                            done = Menu.f_carToggle(row)
                        end
                        if done then f_snd(sec, "done") end
                    end
                end
                panel.f_refresh()
            elseif dir ~= 0 then
                if name == "screenpack" then
                    if panel.f_stepPack(dir) then
                        f_snd(sec, "move")
                        S.readOnlyPanel = f_packReadOnly()
                        t = panel.f_items()
                    end
                elseif name == "category" then
                    if panel.f_stepCategory(dir) then
                        f_snd(sec, "move")
                        t = panel.f_items()
                    end
                elseif name == "style" then
                    if panel.f_stepStyle(dir) then
                        f_snd(sec, "move")
                        t = panel.f_items()
                        f_warmStyle()
                    end
                elseif name == "preset" then
                    if panel.f_stepPreset(dir) then
                        f_snd(sec, "move")
                        t = panel.f_items()
                    end
                elseif name == "section" then
                    if panel.f_stepCat(dir) then
                        f_snd(sec, "move")
                        t = panel.f_items()
                    end
                elseif name == "cellproj" then
                    local st = f_customStyle()
                    cfg.cellProj[st] = not f_cellProjFor(st)
                    f_syncCellProj()
                    local pv = cfg.cellProj[st] and "1" or "0"
                    f_setCfg("select.cellprojection." .. st, pv)
                    f_packStore({section = "Select", key = "cellprojection." .. st}, pv)
                    f_saveCfg()
                    f_nativeResyncOwnProjection()
                    f_snd(sec, "move")
                    t = panel.f_items()
                else
                    local row = f_carRowByKey((name:match("^car_(.*)$")) or "")
                    if row ~= nil and Menu.f_carStep(row, dir) then f_snd(sec, "move") end
                end
                panel.f_refresh()
            end
        end
    end
    if boxVisible ~= nil then sec.menu.boxbg.visible = boxVisible end
    if menuX ~= nil then sec.menu.pos[1] = menuX end
    if spacingY ~= nil then spacingTbl[2] = spacingY end
    if type(menuWindow) == "table" and visibleItems ~= nil then
        menuWindow.visibleitems = visibleItems
    end
    if type(boxcursor) == "table" and boxcursorVisible ~= nil then
        boxcursor.visible = boxcursorVisible
    end
    f_restoreRowText(sec)
end

function panel.f_handler(t, item)
    return function() panel.f_loop() end
end

-- ---------------------------------------------------------------- injection --
-- Not "configurations": Carousel_Stage_Select.lua already uses that key for its
-- CONFIGURATIONS > CAROUSEL STAGE submenu, and the engine prefers a handler over
-- a submenu, so sharing the name would make that settings screen unreachable.
local ITEMNAME = "selectconfigurations"

-- Position syntax of the menu entry ([Select menu] position in system.def):
--   MAIN | FIRST | BEFORE:<item> | AFTER:<item>
--   IN:<submenu> | IN:<submenu> FIRST | IN:<submenu> BEFORE:<child>
--   IN:<submenu> AFTER:<child>
-- Returns the submenu group ("" = main menu), the anchors and the FIRST flag.
local function f_menuSpec(position)
    local pos = f_trim(position)
    local parent, before, after, firstFlag = "", nil, nil, false
    local kind, arg = pos:match("^(%a+):(.+)$")
    kind = (kind or pos):upper()
    arg = arg and f_trim(arg) or nil
    if arg == "" then arg = nil end
    if kind == "BEFORE" and arg ~= nil then
        before = arg:lower()
    elseif kind == "AFTER" and arg ~= nil then
        after = arg:lower()
    elseif kind == "FIRST" then
        firstFlag = true
    elseif kind == "IN" and arg ~= nil then
        local sub, extra = arg:match("^(%S+)%s+(.+)$")
        parent = (sub or arg):lower()
        local k2, a2 = tostring(extra or ""):match("^(%a+):(%S+)$")
        local e = tostring(extra or ""):upper():gsub("%s+$", "")
        if k2 == "BEFORE" then
            before = a2:lower()
        elseif k2 == "AFTER" then
            after = a2:lower()
        elseif e == "FIRST" then
            firstFlag = true
        end
    end
    return parent, before, after, firstFlag
end

-- Key the injection inserts before (the engine only inserts BEFORE an anchor;
-- nil appends at the end).  A child of a submenu is stored as "<parent>_<name>".
local function f_beforeKey(order, parent, before, after, firstFlag)
    if type(order) ~= "table" then return nil end
    parent = parent or ""
    local function childKey(name)
        name = tostring(name)
        if parent ~= "" and name:find("_", 1, true) == nil then
            return parent .. "_" .. name
        end
        return name
    end
    local function isChild(key)
        return parent ~= "" and tostring(key):find(parent .. "_", 1, true) == 1
    end
    if before ~= nil then return childKey(before) end
    if firstFlag then
        for _, key in ipairs(order) do
            if parent == "" or isChild(key) then return key end
        end
        return nil
    end
    if after ~= nil then
        local target = childKey(after)
        for i, key in ipairs(order) do
            if key == target then return order[i + 1] end
        end
        return nil
    end
    if parent ~= "" then
        -- default: right above the submenu's BACK entry, so the item never
        -- lands below it.  Without a BACK, after the submenu's last child.
        for _, key in ipairs(order) do
            if key == parent .. "_back" then return key end
        end
        for _, key in ipairs(order) do
            if not isChild(key) then return key end
        end
        return nil
    end
    for _, key in ipairs(order) do
        if key == "options" or key == "exit" then return key end
    end
    return nil
end

function f_ensureSelectMenuItemNow()
    if type(main) ~= "table" then return end
    main.t_itemname = main.t_itemname or {}
    main.t_itemname[ITEMNAME] = panel.f_handler

    local menu = motif and motif.title_info and motif.title_info.menu
    if type(menu) ~= "table" or type(menu.itemname) ~= "table"
       or type(menu.itemname_order) ~= "table" then
        return
    end
    if type(main.f_appendItemname) ~= "function" then return end

    local parent, before, after, firstFlag = f_menuSpec(cfg.menu.position)
    -- an unknown submenu group would be created empty by the engine: fall back
    -- to the main menu instead of losing the entry inside it
    if parent ~= "" and menu.itemname[parent] == nil then
        dbg("menu position '" .. tostring(cfg.menu.position) .. "': no submenu " .. parent)
        parent, before, after, firstFlag = "", nil, nil, false
    end
    local key = (parent ~= "" and (parent .. "_" .. ITEMNAME)) or ITEMNAME

    -- already there (this screenpack owns the row, or a previous pass added it):
    -- only the label and the handler need to be ours
    if menu.itemname[key] ~= nil then
        menu.itemname[key] = cfg.menu.itemname
        return
    end
    -- a reload with another `position` leaves the old entry behind, and the
    -- engine refuses a second item with the same name: drop it first
    local suffix = "_" .. ITEMNAME
    for i = #menu.itemname_order, 1, -1 do
        local k = menu.itemname_order[i]
        if k ~= key and (k == ITEMNAME or k:sub(-#suffix) == suffix) then
            menu.itemname[k] = nil
            table.remove(menu.itemname_order, i)
        end
    end
    local added = main.f_appendItemname(menu, parent, ITEMNAME, {__value = cfg.menu.itemname},
        f_beforeKey(menu.itemname_order, parent, before, after, firstFlag))
    if added then
        main.t_itemname[ITEMNAME] = panel.f_handler
        dbg("menu item -> " .. key)
    end
end

-- ------------------------------------------------------------------- startup --
f_readCfg()
if not S.saveToModule then pcall(f_loadCfgJson) end
-- In def-write mode the JSON is ignored entirely (not read, not created).
if not S.saveToModule then
    pcall(f_loadPacksJson)
    pcall(f_registerActivePack)
end
f_bootLog(string.format("BOOT mode=%s style=%s proj=%s preset=%s path=%s pack=%s",
    tostring(S.saveToModule), tostring(cfg.style), tostring(cfg.cellProjection),
    tostring(cfg.preset), tostring(cfg.packPath),
    tostring(cfg.packs and cfg.packs[cfg.packPath or ""] and "registered" or "missing")))
-- f_applyLabels walks ALL_CATS, which is built later in this chunk; defer it
-- until the category tables exist (nightly errors on ipairs(nil) here).
Ntv.CD.f_carDefLoad()
-- JSON overrides go on top of the file before anything seeds from it, so the
-- native style and the rows see the edited numbers while the file stays the
-- baseline
ov.merge()
engine = Env.f_snapshot()
-- Published for the carousel/sliding MODULE chunks (separate environments):
-- they must rebuild their grids through the engine's raw f_selGrid, never a
-- native cellMap or dense sliding wrapper that hides select.def newlines.
if type(engine) == "table" and type(engine.fns) == "table"
   and type(engine.fns.f_selGrid) == "function" then
    rawset(_G, "selectConfigRawSelGrid", engine.fns.f_selGrid)
end
-- Ikemen's built-in keys for cycling characters inside a select.def `slot`
-- are D (next) and W (previous), even when the pack never declares them.
-- Make sure every style's f_slotSelected sees those defaults.
do
    local sc = type(motif) == "table" and type(motif.select_info) == "table"
        and type(motif.select_info.cell) == "table"
        and motif.select_info.cell.slot or nil
    if type(sc) == "table" then
        if type(sc.next) ~= "table" then sc.next = {} end
        if type(sc.previous) ~= "table" then sc.previous = {} end
        local function empty(v)
            return v == nil or v == "" or (type(v) == "table" and #v == 0)
        end
        if empty(sc.next.key) then sc.next.key = {"d"} end
        if empty(sc.previous.key) then sc.previous.key = {"w"} end
    end
end

-- One implementation of the multi-char slot cycle, shared by the three styles.
-- It mirrors the engine's own f_slotSelected: select.def `select` commands
-- first, then [Select Info] cell.slot.next / cell.slot.previous (D / W by
-- default) to walk to the next visible member of the slot.  `sel` is the raw
-- roster resolver (the styles wrap start.f_selGrid).  Returns selected, changed.
function selectConfigSlotCycle(cell, side, cmd, player, sel)
    if cmd == nil or type(main) ~= "table" or type(main.t_selGrid) ~= "table" then
        return false, false
    end
    local grid = main.t_selGrid[cell]
    if type(grid) ~= "table" or type(grid.chars) ~= "table" or #grid.chars == 0 then
        return false, false
    end
    if type(sel) ~= "function" then sel = rawget(_G, "selectConfigRawSelGrid") end
    if type(sel) ~= "function" then sel = start.f_selGrid end
    local function entryOf(slot)
        if type(sel) ~= "function" then return nil end
        local ok, v = pcall(sel, cell, slot)
        if ok then return v end
        return nil
    end
    local function usable(slot)
        local e = entryOf(slot)
        if type(e) ~= "table" or e.char_ref == nil then return true end
        local cd = type(start.f_getCharData) == "function" and start.f_getCharData(e.char_ref) or nil
        if cd == nil then return true end
        return (tonumber(cd.hidden) or 0) < 2
    end
    local function slotSnd()
        local p = (type(motif) == "table" and type(motif.select_info) == "table")
            and motif.select_info["p" .. tostring(side)] or nil
        local s = (type(p) == "table" and type(p.slot) == "table" and p.slot.snd)
            or (type(p) == "table" and type(p.swap) == "table" and p.swap.snd) or nil
        if type(s) == "table" and type(sndPlay) == "function" then
            pcall(sndPlay, motif.Snd, s[1], s[2])
        end
    end
    local original = grid.slot
    local selected, pressed = false, false
    -- select.def `select` commands
    if type(grid.select) == "table" then
        for k, v in pairs(grid.select) do
            if type(v) == "table" and #v > 0 and type(commandGetState) == "function"
               and commandGetState(cmd, k) then
                grid.slot = v[math.random(#v)]
                local e = entryOf(grid.slot)
                if e ~= nil and type(start.c) == "table" and start.c[player] ~= nil then
                    start.c[player].selRef = e.char_ref
                end
                selected, pressed = true, true
                break
            end
        end
    end
    -- [Select Info] cell.slot.next / cell.slot.previous (D / W by default)
    if not pressed and #grid.chars > 1 then
        local cs = (type(motif) == "table" and type(motif.select_info) == "table"
            and type(motif.select_info.cell) == "table") and motif.select_info.cell.slot or nil
        local function keyOf(name, default)
            local c = type(cs) == "table" and cs[name] or nil
            local k = type(c) == "table" and c.key or nil
            if type(k) == "table" and #k > 0 then return k end
            return {default}
        end
        local list = {{keyOf("next", "d"), 1}, {keyOf("previous", "w"), -1}}
        for _, spec in ipairs(list) do
            if type(getInput) == "function" and getInput(cmd, spec[1]) then
                local count = #grid.chars
                local ok = false
                for step = 1, count - 1 do
                    local idx2 = (grid.slot - 1 + spec[2] * step) % count + 1
                    if usable(idx2) then
                        grid.slot = idx2
                        ok = true
                        break
                    end
                end
                if ok then slotSnd() end
                pressed = true
                break
            end
        end
    end
    if pressed then
        return selected, (grid.slot ~= original)
    end
    local pal = 0
    if type(main.f_btnPalNo) == "function" then
        local ok, v = pcall(main.f_btnPalNo, cmd)
        if ok then pal = tonumber(v) or 0 end
    end
    return pal > 0, false
end
-- Guard the engine's updateDrawList against nil cells (happens when rows/cols
-- in system.def exceed the roster size): pad missing cells with {skip=1}.
-- Keep the TRUE engine function on S.pristineUpdateDrawList so native never
-- ends up calling a wrapper chain (or itself) as its "base" builder.
local engineDrawList = nil
if type(engine) == "table" and type(engine.fns) == "table" then
    engineDrawList = engine.fns.f_updateDrawList or engine.fns.updateDrawList
end
if engineDrawList == nil and type(start) == "table" then
    engineDrawList = start.f_updateDrawList or start.updateDrawList
end
-- Nightly exposes the builder as f_updateDrawList, stable as updateDrawList.
-- The guard below used to test only start.f_updateDrawList, so on stable the
-- whole block was skipped: the native preview then used the raw engine builder
-- on a grid it does not pad, the build raised on the first missing cell and the
-- panel got an EMPTY list -- the native slots looked invisible.
if type(engineDrawList) == "function"
   and type(engine) == "table" and type(engine.fns) == "table" then
    -- Capture whichever name the engine really uses as the base builder.
    local origUpdateDrawList = engineDrawList
    S.pristineUpdateDrawList = origUpdateDrawList
    local function safeUpdateDrawList()
        local g = start.t_grid
        if type(g) == "table" then
            local info = (type(motif) == "table") and motif.select_info or nil
            local rows = (info and tonumber(info.rows)) or 0
            local cols = (info and tonumber(info.columns)) or 0
            for r = 1, rows do
                if type(g[r]) ~= "table" then g[r] = {} end
                for c = 1, cols do
                    if g[r][c] == nil then g[r][c] = {skip = 1} end
                end
            end
        end
        if type(origUpdateDrawList) == "function" then
            return origUpdateDrawList()
        end
        return {}
    end
    -- Install the wrapper only where the engine keeps a builder, so the other
    -- version's table is left exactly as it was.
    if type(start.f_updateDrawList) == "function" then
        start.f_updateDrawList = safeUpdateDrawList
    end
    if type(start.updateDrawList) == "function" then
        start.updateDrawList = safeUpdateDrawList
    end
    -- Native uses this snapshot as its base builder; keep it pointing at the
    -- padding wrapper so the rebuilt list is never empty.  Both names are set on
    -- the SNAPSHOT (not on start) because Ntv.f_nativeDrawList reads the wrapper
    -- from here whichever name the engine happens to use.
    engine.fns.updateDrawList = safeUpdateDrawList
    engine.fns.f_updateDrawList = safeUpdateDrawList
end
styles.classic = {
    name = "classic", label = "CLASSIC", ok = true, snap = engine,
    -- no module to load: the engine grid IS the style, so the panel keeps its
    -- numbers here and installs the draw wrapper that applies them
    env = {native = Ntv.native},
    applyRect = Ntv.f_nativeActivate,
    lendPos = Ntv.f_nativeLendPos,
    drawFn = Ntv.f_nativeDrawList,
}
Ntv.f_nativeSeed()
Ntv.f_nativeRebuild()

f_loadStyle("carousel", cfg.files.carousel, "carousel")
f_loadStyle("sliding", cfg.files.sliding, "sliding")
-- the modules read the file, not the merged buffer: push the JSON edits into
-- the tables they draw from
ov.applyLive("carousel")
ov.applyLive("sliding")
-- apply the saved preset for the pack the game booted into, before the style
-- is installed so every module seeds from those numbers
f_bootLog("BEFORE PRESET APPLY")
local okApply, errApply = pcall(f_applyPresetValues)
f_bootLog("AFTER PRESET APPLY ok=" .. tostring(okApply) .. " err=" .. tostring(errApply))

if not f_applyStyle(cfg.style) then
    dbg("style '" .. tostring(cfg.style) .. "' unavailable, falling back to the engine grid")
    f_applyStyle("classic")
end

-- The stage style is a separate switch, read by Carousel_Stage_Select.lua.  It
-- is applied once here so the boot state matches [Select] stage.style.
-- Load the stage module from the merged file so its stageCarouselConfig API is
-- available (it stays inert during autoload).  Uses the same isolated-chunk
-- path as the character styles: setfenv alone breaks on Lua builds without it
-- (and used to abort this whole block, leaving stageCarouselConfig nil so the
-- panel preview fell back to the native stage list).
do
    local ssrc = Env.f_extractModuleSrc("stage")
    -- The chunk below is compiled as @embedded/..., so debug.getinfo inside it
    -- resolves "embedded/" and the stage module never finds system.def: every
    -- stage edit is silently ignored and the preview stays on shipped defaults.
    -- Hand it the real mod directory through a global before it is compiled.
    rawset(_G, "__selectOptionsModDir", modDir)
    if type(ssrc) == "string" then
        local needle = 'carouselModDir = src:match("^(.*/)[^/]*$")'
        local at = ssrc:find(needle, 1, true)
        if at ~= nil then
            ssrc = ssrc:sub(1, at - 1)
                .. needle .. "\n"
                .. '    if carouselModDir == nil or carouselModDir == "" or carouselModDir:find("embedded", 1, true) ~= nil then\n'
                .. '        carouselModDir = (type(__selectOptionsModDir) == "string" and __selectOptionsModDir ~= "") and __selectOptionsModDir or "external/mods/SelectOptions/"\n'
                .. '    end'
                .. ssrc:sub(at + #needle)
        end
    end
    -- Same as the character modules: embedded source gets an embedded name so
    -- stack traces never point at a .lua file that is not on disk.
    local stageChunkName = "@embedded/Carousel_Stage_Select"
    if type(ssrc) ~= "string" or ssrc == "" then
        dbg("stage module extract returned nothing")
        plog("stage module UNAVAILABLE")
    else
        local env = setmetatable({}, {__index = _G})
        -- Compile under a path inside the package dir so the stage module's
        -- debug.getinfo(1) resolves carouselModDir next to system.def (the
        -- same file SelectOptions writes).  A bare "stage" name made
        -- every cfg lookup miss and left the preview on shipped defaults.
        local chunk, isolated = Env.f_compileChunk(ssrc, stageChunkName, env)
        if chunk == nil then
            dbg("stage module compile failed: " .. tostring(isolated))
            plog("stage compile failed: " .. tostring(isolated))
        else
            if isolated ~= true then env = _G end
            local okRun, runErr = pcall(chunk)
            if not okRun then
                dbg("stage module run failed: " .. tostring(runErr))
                plog("stage run failed: " .. tostring(runErr))
            else
                local api = nil
                if type(env) == "table" and type(env.stageCarouselConfig) == "table" then
                    api = env.stageCarouselConfig
                elseif type(rawget(_G, "stageCarouselConfig")) == "table" then
                    api = rawget(_G, "stageCarouselConfig")
                end
                if api ~= nil then
                    stageCarouselConfig = api
                    rawset(_G, "stageCarouselConfig", api)
                    -- the engine hooks this module replaced: keep them across
                    -- style switches (see stageFns above)
                    stageFns = {
                        f_stageMenu = start.f_stageMenu,
                        f_selectReset = start.f_selectReset,
                    }
                    dbg("stage module loaded (previewDraw="
                        .. tostring(type(api.previewDraw) == "function") .. ")")
                    plog("stage module OK previewDraw="
                        .. tostring(type(api.previewDraw) == "function"))
                else
                    dbg("stage module ran but stageCarouselConfig is missing")
                    plog("stage module ran but stageCarouselConfig MISSING")
                end
            end
        end
    end
end

f_applyStageStyle(cfg.stageStyle)
-- the stage module parsed the file at load; hand it the JSON edits on top
ov.stageApply()

-- Another mod can swap the whole motif table (trials.lua reloads it with
-- loadMotif()), which drops every patch the style wrote into it: pos, rows,
-- columns and the hidden stage handles.  The select then looks like the style
-- was never applied, because the transforms are only written back on a manual
-- toggle, onto the new table.  Detect the swap and put the active style on top
-- of whatever table the engine now holds.
local reapplyingMotif = false
f_reapplyOnNewMotif = function()
    if reapplyingMotif then return false end
    if activeStyle == nil or appliedMotif == nil then return false end
    if type(motif) ~= "table" or motif == appliedMotif then return false end
    reapplyingMotif = true
    -- a screenpack swap materialises new anim handles; forget the ones already
    -- put on the reference localcoord so they get normalised again
    if type(S.lcDone) == "table" then S.lcDone = {} end
    local before = appliedMotif
    -- one attempt per swap: a failure must not repeat on every frame
    appliedMotif = motif
    local ok, err = pcall(function()
        plog("motif replaced (" .. tostring(before) .. " -> " .. tostring(motif)
            .. "): reapplying " .. tostring(activeStyle))
        f_applyStyle(activeStyle)
        f_applyStageStyle(cfg.stageStyle)
        start.needUpdateDrawList = true
    end)
    reapplyingMotif = false
    appliedMotif = motif
    if not ok then plog("motif reapply failed: " .. tostring(err)) end
    return ok
end

-- The title menu is normally built after the modules load; if something already
-- built it, rebuild so the new entry shows up.
if type(main.f_start) == "function" and main.menu ~= nil then
    local prevGroup = main.group
    main.group = "title_info"
    pcall(main.f_start)
    if prevGroup ~= nil then main.group = prevGroup end
end

if type(hook) == "table" and type(hook.add) == "function" then
    pcall(hook.add, "main.menu.loop", "selectConfigMenuItem", function()
        pcall(f_ensureSelectMenuItemNow)
    end)
end

-- main.f_start() builds the menu FROM itemname_order, so re-assert the entry
-- right before it: a rebuild (new screenpack) followed by a build still shows it.
if type(main.f_start) == "function" and selectConfigFStartWrapped ~= true then
    selectConfigFStartWrapped = true
    local selectConfigOrigFStart = main.f_start
    main.f_start = function(...)
        pcall(f_ensureSelectMenuItemNow)
        return selectConfigOrigFStart(...)
    end
end

-- Reachable from the game console (and from the test harness):
--   selectConfig.status()                every style with its load state
--   selectConfig.apply('sliding')        switch now, live
--   selectConfig.reload()                re-read system.def
selectConfig = {
    cfg = cfg,
    styles = styles,
    panel = panel,
    itemname = ITEMNAME,
    active = function() return activeStyle end,
    options = f_styleOptions,
    apply = f_applyStyle,
    stageOptions = f_stageStyleOptions,
    applyStage = f_applyStageStyle,
    load = f_loadStyle,
    draw = f_drawPreview,
    save = f_saveCfg,
    boxes = {
        rows = CAR_ROWS,
        cats = CAR_CATS,
        stageCats = STAGE_CATS,
        row = f_carRowByKey,
        cat = f_carCatByKey,
        customStyle = f_customStyle,
        customCat = f_customCat,
        value = Menu.f_carDisplay,
        step = Menu.f_carStep,
        toggle = Menu.f_carToggle,
        binds = function() return Menu.carBinds.subtract, Menu.carBinds.add end,
        defPath = function() return Ntv.CD.carDef.path end,
        reload = Ntv.CD.f_carDefLoad,
    },
    path = function() return cfgPath end,
    engineSnapshot = function() return engine end,
    status = function()
        local t = {}
        for _, name in ipairs(S.styleList) do
            local rec = styles[name]
            t[#t + 1] = name .. '=' .. (rec == nil and 'missing'
                or (rec.ok == true and 'ok' or tostring(rec.err)))
        end
        return table.concat(t, '  ')
    end,
    reload = function()
        f_readCfg()
        if not S.saveToModule then pcall(f_loadCfgJson) end
        f_applyLabels()
        Ntv.CD.f_carDefLoad()
        ov.merge()
        Ntv.f_nativeSeed()
        Ntv.f_nativeRebuild()
        f_loadStyle("carousel", cfg.files.carousel)
        f_loadStyle("sliding", cfg.files.sliding)
        ov.applyLive("carousel")
        ov.applyLive("sliding")
        f_applyStageStyle(cfg.stageStyle)
        ov.stageApply()
        return f_applyStyle(cfg.style)
    end,
}


selectConfigLoaderActive = false

--[=[
-- >>> MODULE: carousel <<<
--; ============================================================================
--; SelectOptions.lua loads this layout and owns the style switch, so
--; the engine autoload is ignored while that module sits next to this file.
--; Delete it and the file installs itself again exactly like before.
--; ============================================================================
if selectConfigLoaderActive ~= true then
	local okI, info = pcall(function() return debug.getinfo(1, "S") end)
	local hostSrc = (okI and type(info) == "table" and info.source) or ""
	hostSrc = tostring(hostSrc):gsub("[\\/]", "/")
	if hostSrc:sub(1, 1) == "@" then hostSrc = hostSrc:sub(2) end
	local hostDir = hostSrc:match("^(.*/)[^/]*$") or "external/mods/SelectOptions/"
	local hostFile = io.open(hostDir .. "SelectOptions.lua", "r")
	if hostFile ~= nil then
		hostFile:close()
		return
	end
end

-- Set by the loader above; the defaults keep the old standalone behaviour.
if enableCharacterSelect == nil then enableCharacterSelect = true end
if enableStageSelect == nil then enableStageSelect = true end

--carousel = jsonDecode("data/carousel.json")
function split(inputstr)
			
	local t = {}
	for str in string.gmatch(inputstr, "([^"..";".."]+)") do
		str = str:match("^%s*(.-)%s*$")
		table.insert(t, str)
		inputstr = t[1]
	end
	sep = "="
	local t = {}
	for str in string.gmatch(inputstr, "([^"..sep.."]+)") do
		str = str:match("^%s*(.-)%s*$")
		table.insert(t, str)
		t[1] = string.lower(t[1])
	end
	return t
end
function splitComma(inputstr)
	sep = ","
	local t = {}
	for str in string.gmatch(inputstr, "([^"..sep.."]+)") do
		str = str:match("^%s*(.-)%s*$")

		table.insert(t, str)
	end
	return t
end
function splitPeriod(inputstr)
	sep = "."
	local t = {}
	for str in string.gmatch(inputstr, "([^"..sep.."]+)") do
		str = str:match("^%s*(.-)%s*$")

		table.insert(t, str)
	end
	return t
end

function setUpSeperation(line, iteration, sectionName, value)
	--There's almost certainly a better way to do this but, whatever...
	if #splitPeriod(line) == 1 then
		carousel[sectionName][splitPeriod(line)[1]] = value
	elseif #splitPeriod(line) == 2 then
		if carousel[sectionName][splitPeriod(line)[1]] == nil then
			carousel[sectionName][splitPeriod(line)[1]] = {}
		end
		carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] = value
	elseif #splitPeriod(line) == 3 then
		if carousel[sectionName][splitPeriod(line)[1]] == nil then
			carousel[sectionName][splitPeriod(line)[1]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] = {}
		end
		if carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] == nil then
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] = {}
		end
		carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] = value
	elseif #splitPeriod(line) == 4 then
		if carousel[sectionName][splitPeriod(line)[1]] == nil then
			carousel[sectionName][splitPeriod(line)[1]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] = {}
		end
		if carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] == nil then
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] = {}
		end
		if carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] == nil then
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] = {}
		end
		carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]][splitPeriod(line)[4]] = value
	elseif #splitPeriod(line) == 5 then
		if carousel[sectionName][splitPeriod(line)[1]] == nil then
			carousel[sectionName][splitPeriod(line)[1]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]][splitPeriod(line)[4]] = {}
		end
		if carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] == nil then
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]][splitPeriod(line)[4]] = {}
		end
		if carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] == nil then
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]] = {}
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]][splitPeriod(line)[4]] = {}
		end
		if carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]][splitPeriod(line)[4]] == nil then
			carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]][splitPeriod(line)[4]] = {}
		end
		carousel[sectionName][splitPeriod(line)[1]][splitPeriod(line)[2]][splitPeriod(line)[3]][splitPeriod(line)[4]][splitPeriod(line)[5]] = value
	end
end


-- The layout lives in system.def, the single config file of the package (the
-- [p1]/[p2]/[cursor]/[slide]/[spacing]/[stage] sections at the bottom).
carousel_def = nil
do
	local okC, infoC = pcall(function() return debug.getinfo(1, "S") end)
	local defSrc = (okC and type(infoC) == "table" and infoC.source) or ""
	defSrc = tostring(defSrc):gsub("[\\/]", "/")
	if defSrc:sub(1, 1) == "@" then defSrc = defSrc:sub(2) end
	local defDir = defSrc:match("^(.*/)[^/]*$") or "external/mods/SelectOptions/"
	for _, candidate in ipairs({
		defDir .. "system.def",
		"external/mods/SelectOptions/system.def",
		"external/mods/system.def",
	}) do
		local h = io.open(candidate, "r")
		if h ~= nil then
			h:close()
			carousel_def = candidate
			break
		end
	end
end
carousel = {}
local content = (type(carousel_def) == "string") and main.f_fileRead(carousel_def, "r", true) or nil
if type(content) ~= "string" then content = "" end
content = content:gsub('([^\r\n;]*)%s*;[^\r\n]*', '%1')
content = content:gsub('\n%s*\n', '\n')
-- system.def holds the stage-select and select-panel settings too, and their
-- keys can share a name with a dotted one ("style = ..." next to
-- "style.label = ..."), which the splitter cannot store. Only the layout
-- sections belong to this module -- the six plain ones and the six that hold
-- the numbers used while Cell Projection is OFF.
local layoutSections = {
	p1 = true, p2 = true, cursor = true, slide = true, spacing = true,
	general = true, stage = true,
	["p1 off"] = true, ["p2 off"] = true, ["cursor off"] = true,
	["slide off"] = true, ["spacing off"] = true, ["general off"] = true,
}
local startedLine = false
for line in content:gmatch('[^\r\n]+') do
	local lineCase = line:match('^%s*%[%s*([^%]]+)%s*%]')
	if lineCase then
		-- matched lowercased so that the [General] heading the def has always
		-- been written with lands in carousel['general'], where the draw reads it
		sectionName = lineCase:lower()
		startedLine = layoutSections[sectionName] == true
		if startedLine then carousel[sectionName] = {} end
	elseif startedLine then
		if string.gsub(line, "%s", "") ~= '' then
			if #split(line) > 1 then
				--carousel[sectionName][split(string.gsub(line, "%s", ""))[1]] = split(line)[2]
				setUpSeperation(split(line)[1], 1, sectionName, split(line)[2])
			end
		end		
	end
end
-- Every number below is stored twice: the projected set the sections above hold
-- and the flat one ([p1 off] ... [General off]) used while Cell Projection is
-- OFF.  Normalising means turning the "a, b, c" strings the def holds into
-- number lists, and a key the flat section does not carry starts at the
-- projected value -- copied, never shared, so the two sets drift apart on their
-- own as soon as the panel edits one of them.
local function f_copy(t)
	if type(t) ~= "table" then return t end
	local out = {}
	for k, v in pairs(t) do out[k] = f_copy(v) end
	return out
end

local function f_numList(v, dflt)
	if v == nil then return dflt end
	local out = {}
	if type(v) == "table" then
		for i, x in ipairs(v) do out[i] = tonumber(x) end
	else
		for i, x in ipairs(splitComma(tostring(v))) do out[i] = tonumber(x) end
	end
	if #out == 0 then return dflt end
	return out
end

local function f_num(v, dflt)
	local n = tonumber(v)
	if n == nil then return dflt end
	return n
end

local sideLists = {{"main", "pos"}, {"up", "left"}, {"up", "right"},
	{"down", "left"}, {"down", "right"}, {"cursor", "pos", "x"}}
local sideNums = {{"main", "left"}, {"main", "right"}, {"up", "rows"}, {"down", "rows"}}

local function f_normSide(t, on)
	if t == nil then return f_copy(on) end
	for _, p in ipairs(sideLists) do
		t[p[1]] = t[p[1]] or {}
		local base = (type(on) == "table") and on[p[1]] and on[p[1]][p[2]] or nil
		t[p[1]][p[2]] = f_numList(t[p[1]][p[2]], base)
	end
	for _, p in ipairs(sideNums) do
		t[p[1]] = t[p[1]] or {}
		local base = (type(on) == "table") and on[p[1]] and on[p[1]][p[2]] or nil
		t[p[1]][p[2]] = f_num(t[p[1]][p[2]], base)
	end
	-- No cap on up/down or on their sum.  The projection mapper already clamps
	-- each drawn row to the available cell.*-N table rows and spaces any
	-- overflow with the last real pitch, so tall fans stay valid.
	t.up = t.up or {}
	t.down = t.down or {}
	local up = math.floor(f_num(t.up.rows, 0))
	local down = math.floor(f_num(t.down.rows, 0))
	if up < 0 then up = 0 end
	if down < 0 then down = 0 end
	t.up.rows = up
	t.down.rows = down
	return t
end

for side = 1, 2 do
	local key = 'p' .. side
	-- a pack with no [p1] at all still gets the shape the draw guards against
	carousel[key] = f_normSide(carousel[key] or {}, nil)
	carousel[key .. 'Off'] = f_normSide(carousel[key .. ' off'], carousel[key])
	carousel[key .. ' off'] = nil
end
-- Cell Size: editable in the panel; the motif's cell.size is the fallback.
for _, s in ipairs({'p1', 'p2', 'p1Off', 'p2Off'}) do
	local m = carousel[s] and carousel[s].main or nil
	if type(m) ~= "table" then m = {} carousel[s].main = m end
	if type(m.cellSize) ~= "table" then m.cellSize = {} end
end
if type(carousel.general) ~= "table" then carousel.general = {} end
if type(carousel.generalOff) ~= "table" then carousel.generalOff = {} end
-- cell.size in the def is nested as general.cell.size by setUpSeperation; the
-- panel and f_cellSize read general.cellSize.  Promote the nested form (and a
-- bare string) into the flat array so Cell Size OFF/ON both see the def value
-- and panel edits land on the same table the draw uses.
local function f_normGeneralCellSize(g)
	if type(g) ~= "table" then return end
	if type(g.cellSize) ~= "table" then g.cellSize = {} end
	local src = g.cellSize
	if src[1] == nil and src[2] == nil then
		local nested = (type(g.cell) == "table") and g.cell.size or nil
		if nested ~= nil then
			local list = f_numList(nested, nil)
			if type(list) == "table" then
				src[1] = list[1]
				src[2] = list[2]
			end
		end
	else
		src[1] = tonumber(src[1]) or src[1]
		src[2] = tonumber(src[2]) or src[2]
	end
end
-- The promotion has to wait for f_normGeneral below: at this point the parsed
-- [General off] section still lives under carousel['general off'] and
-- carousel.generalOff is only an empty placeholder, so promoting here would be
-- thrown away when f_normGeneral installs the real table (leaving
-- generalOff.cellSize nil and making every OFF Cell Size edit a no-op).

-- Cell Projection is a host setting (the panel row edits it).  This chunk runs
-- in its own environment, so the flag arrives as a closure; the standalone file
-- keeps the engine's own default, ON.
-- The flag is read once per frame (updateDrawList / f_cellMovement / init drop
-- the memo) instead of once per call: a projected frame asks about a dozen times
-- per drawn cell, and every ask was a pcall into the host closure.
local projMemo = nil

-- Set to true to log the average time updateDrawList takes (ms) every 120 frames
-- to select_slide_debug.log -- compare Cell Projection ON against OFF to see
-- whether the draw itself or something else costs the frames.
-- Keep OFF in normal play: os.clock + disk append every couple of seconds was
-- itself a visible hitch with Cell Projection ON.
local PROFILE_DRAW = false
local profAcc, profFrames = 0, 0
local function f_projOn()
	if projMemo ~= nil then return projMemo end
	local fn = selectConfigCellProjection
	local result = true
	if type(fn) == "function" then
		local ok, v = pcall(fn)
		result = (ok and v ~= false)
	end
	projMemo = result
	return result
end

-- The draw and the rest of the module read the numbers through these five
-- accessors, so the projection switch needs no reload: it only changes which
-- table the very next frame reads.
local function f_pick(on, off)
	if f_projOn() or type(off) ~= "table" then return on end
	return off
end

local function f_carSide(side)
	-- constant keys: this runs several times per drawn cell, and building
	-- 'p' .. side .. 'Off' allocated and interned a string on every call
	if side == 1 then return f_pick(carousel['p1'], carousel['p1Off']) end
	return f_pick(carousel['p2'], carousel['p2Off'])
end

local function f_carCursor()
	return f_pick(carousel['cursor'], carousel['cursorOff'])
end

local function f_carSlide()
	return f_pick(carousel['slide'], carousel['slideOff'])
end

local function f_carSpacing()
	return f_pick(carousel['spacing'], carousel['spacingOff'])
end

local function f_carGeneral()
	return f_pick(carousel['general'], carousel['generalOff'])
end

-- [General] fillline / [General off] fillline: with it OFF a line that holds
-- fewer characters than carouselLineCols asks for leaves the extra slots empty
-- (the charsPerRow guard in updateDrawList); with it ON those slots are filled
-- by repeating the line's own characters.  Read through f_carGeneral so the
-- two Cell Projection states keep independent values.
local function f_fillLineChars()
	local g = f_carGeneral()
	if type(g) ~= 'table' then return false end
	local v = g['fillline']
	return v == true or v == 1 or v == '1' or v == 'on' or v == 'yes'
end

-- up.rows / down.rows go up to 30 but the per-line widths are a shorter list
-- (ten in the shipped def).  A line past the end repeats the last width: with
-- "or 0" those lines drew their anchor cell only, which looked like rows with
-- a single character.
function carouselLineCols(side, dir, which, n)
	local s = f_carSide(side)
	local list = s[dir][which]
	if type(list) == "table" then
		local v = list[n] or list[#list]
		if v ~= nil then return tonumber(v) or 0 end
	end
	return tonumber(s['main'][which]) or 0
end

-- The engine stores a select.def "newline" line and a character that failed to
-- load as the same empty cell, so a missing def used to cut a roster block in
-- two and leave the rest of the block alone on the next row (a one character
-- line).  Reading the roster back tells the two apart: only an explicit
-- "newline" starts a row, a broken line just leaves a hole.  Returns false
-- when the roster cannot be matched to the engine grid cell by cell.
function carouselRowBreaks()
	local cells = {}
	if type(main) ~= "table" or type(main.t_selGrid) ~= "table" then return false end
	if type(main.f_fileRead) ~= "function" then return false end
	local path = "data/select.def"
	if type(motif) == "table" and type(motif.files) == "table" and type(motif.files.select) == "string" then
		path = motif.files.select
	end
	local ok, text = pcall(function() return main.f_fileRead(path, "r", true) end)
	if (not ok or type(text) ~= "string") then
		ok, text = pcall(function() return main.f_fileRead(path) end)
	end
	if not ok or type(text) ~= "string" then return false end
	-- same preprocessing the engine applies before parsing the roster
	text = text:gsub('([^\r\n;]*)%s*;[^\r\n]*', '%1')
	text = text:gsub('\n%s*\n', '\n')
	local breaks = {}
	local count = 0
	local section = false
	local slot = false
	for line in text:gmatch('[^\r\n]+') do
		local lineCase = line:lower()
		if lineCase:match('^%s*%[%s*characters%s*%]') then
			section = true
		elseif lineCase:match('^%s*%[') then
			section = false
		elseif section then
			if lineCase:match('^%s*exclude%s*=%s*1') or lineCase:match(',%s*exclude%s*=%s*1') then
				-- those cells are appended at the end of the grid, so the
				-- roster line no longer matches the cell index
				return false
			elseif lineCase:match('^%s*slot%s*=*%s*{%s*$') then
				count = count + 1
				slot = true
			elseif slot and lineCase:match('^%s*}%s*$') then
				slot = false
			elseif not slot then
				count = count + 1
				if lineCase:match('^%s*newline%s*$') then breaks[count] = true end
			end
		end
	end
	-- extra cells (training character) only come after the parsed roster
	if count > #main.t_selGrid then return false end
	-- A def that never reached [Characters] gives count = 0, and a table with no
	-- marks is indistinguishable from one -- the caller would then treat every
	-- char-less cell as a hole and stack the whole roster in a single row.  Only
	-- an unreadable roster can be answered that way, so report it as unknown and
	-- let the caller fall back to breaking at every empty cell.  The same
	-- reasoning covers a text that no longer matches the grid: a mark that lands
	-- on a cell holding a character means the two are offset, so nothing here can
	-- be trusted.
	if count == 0 then return false end
	for i = 1, count do
		if breaks[i] == true then
			local g = main.t_selGrid[i]
			local ch = nil
			if g ~= nil and type(g.chars) == "table" and #g.chars > 0 then
				ch = main.t_selChars[g.chars[g.slot or 1]]
			end
			if ch ~= nil and ch.char ~= nil then return false end
			cells[i] = true
		end
	end
	return cells
end
-- "visible"/"slide" stay exactly as the def wrote them: the draw tests them for
-- truthiness, and a pack that says "slide = 0" has always meant the sliding
-- branch (a non-empty string is true in Lua), so coercing them would move the
-- cursor on screens that already look right.
local function f_normCursor(t, on)
	if t == nil then return f_copy(on) end
	if t.visible == nil and type(on) == "table" then t.visible = on.visible end
	if t.slide == nil and type(on) == "table" then t.slide = on.slide end
	return t
end

local function f_normSlide(t, on)
	if t == nil then return f_copy(on) end
	t.time = f_num(t.time, on and on.time)
	t.allcells = f_num(t.allcells, on and on.allcells)
	return t
end

local spacingDirs = {"up", "down", "left", "right"}

local function f_normSpacing(t, on)
	if t == nil then return f_copy(on) end
	for _, d in ipairs(spacingDirs) do
		t[d] = f_numList(t[d], on and on[d])
	end
	return t
end

-- [General]: portrait / bg / cursor scale and the portrait offset inside the
-- cell.  A missing line keeps the module defaults (1 / 1 / 1 / 0,0), which are
-- the values the motif itself uses.  "bend" is the optional fan factor the
-- projection reads.
local function f_normScalePair(v, dv)
	local function asPair(x, fallback)
		if type(x) == "table" then
			local sx = tonumber(x[1] or x.x or x.scaleX)
			local sy = tonumber(x[2] or x.y or x.scaleY or x[1] or x.x or x.scaleX)
			if sx == nil and sy == nil then return nil end
			if sx == nil then sx = sy end
			if sy == nil then sy = sx end
			return {sx, sy}
		end
		local n = tonumber(x)
		if n ~= nil then return {n, n} end
		return nil
	end
	local fb = asPair(dv, nil) or {1, 1}
	local p = asPair(v, fb) or fb
	p[1] = tonumber(p[1]) or tonumber(fb[1]) or 1
	p[2] = tonumber(p[2]) or tonumber(fb[2]) or p[1]
	return p
end

local function f_normGeneral(t, on)
	if t == nil then return f_copy(on) end
	-- Never alias nested tables from `on` (YES state) into OFF state.
	local op = (on and type(on['portrait']) == 'table') and on['portrait'] or nil
	local ob = (on and type(on['bg']) == 'table') and on['bg'] or nil
	local oc = (on and type(on['cursor']) == 'table') and on['cursor'] or nil
	t['portrait'] = (type(t['portrait']) == 'table') and t['portrait'] or {}
	t['bg'] = (type(t['bg']) == 'table') and t['bg'] or {}
	t['cursor'] = (type(t['cursor']) == 'table') and t['cursor'] or {}
	t['portrait']['scale'] = f_normScalePair(t['portrait']['scale'], op and op.scale)
	t['bg']['scale'] = f_normScalePair(t['bg']['scale'], ob and ob.scale)
	t['cursor']['scale'] = f_normScalePair(t['cursor']['scale'], oc and oc.scale)
	-- RANDOM cell scale: same treatment as the portraits, but its own pair (the
	-- def writes it as "a, b" and the panel as a table).
	t['random'] = (type(t['random']) == 'table') and t['random'] or {}
	local ornd = (on and type(on['random']) == 'table') and on['random'] or nil
	local rlist = f_numList(t['random']['scale'], nil)
	if rlist == nil then rlist = f_numList(ornd and ornd['scale'], nil) end
	if rlist == nil or #rlist == 0 then rlist = {1, 1} end
	if rlist[2] == nil then rlist[2] = rlist[1] end
	t['random']['scale'] = rlist
	-- RANDOM cell nudge from its slot, one pair per player (P1 X/Y, P2 X/Y):
	-- every pane draws its own RANDOM sprite, so the two can be tuned apart.
	local rpos = f_numList(t['random']['pos'], nil)
	if rpos == nil then rpos = f_numList(ornd and ornd['pos'], nil) end
	if rpos == nil or #rpos == 0 then rpos = {0, 0} end
	for i = 1, 4 do
		local v = tonumber(rpos[i])
		if v == nil then v = 0 end
		rpos[i] = v
	end
	t['random']['pos'] = rpos
	t['bend'] = f_num(t['bend'], on and on['bend'])
	local p = f_numList(t['portrait']['pos'], op and op.pos)
	if type(p) ~= "table" then p = {} end
	if tonumber(p[1]) == nil then p[1] = 0 end
	if tonumber(p[2]) == nil then p[2] = p[1] end
	t['portrait']['pos'] = p
	return t
end

carousel['cursor'] = f_normCursor(carousel['cursor'] or {}, nil)
carousel['cursorOff'] = f_normCursor(carousel['cursor off'], carousel['cursor'])
carousel['cursor off'] = nil
carousel['slide'] = f_normSlide(carousel['slide'] or {}, nil)
carousel['slideOff'] = f_normSlide(carousel['slide off'], carousel['slide'])
carousel['slide off'] = nil
carousel['spacing'] = f_normSpacing(carousel['spacing'] or {}, nil)
carousel['spacingOff'] = f_normSpacing(carousel['spacing off'], carousel['spacing'])
carousel['spacing off'] = nil
carousel['general'] = f_normGeneral(carousel['general'] or {}, nil)
carousel['generalOff'] = f_normGeneral(carousel['general off'], carousel['general'])
carousel['general off'] = nil
-- Promote nested cell.size into the flat pair both f_cellSize and the panel
-- read, now that the real [General] / [General off] tables are installed.
-- Without this carousel.generalOff.cellSize stayed nil, f_pathSet walked into
-- nil and Cell Size X/Y with Cell Projection OFF did nothing.
f_normGeneralCellSize(carousel['general'])
f_normGeneralCellSize(carousel['generalOff'])
-- OFF inherits ON size when the off section did not set one
if carousel.generalOff.cellSize[1] == nil and carousel.general.cellSize[1] ~= nil then
	carousel.generalOff.cellSize[1] = carousel.general.cellSize[1]
end
if carousel.generalOff.cellSize[2] == nil and carousel.general.cellSize[2] ~= nil then
	carousel.generalOff.cellSize[2] = carousel.general.cellSize[2]
end


posVal = splitComma(carousel['stage']['spacing']['right'])
for i = 1, #posVal do
	posVal[i] = tonumber(posVal[i])
end
carousel['stage']['spacing']['right']= posVal
posVal = splitComma(carousel['stage']['spacing']['left'])
for i = 1, #posVal do
	posVal[i] = tonumber(posVal[i])
end
carousel['stage']['spacing']['left'] = posVal
posVal = splitComma(carousel['stage']['spacing']['up'])
for i = 1, #posVal do
	posVal[i] = tonumber(posVal[i])
end
carousel['stage']['spacing']['up'] = posVal
posVal = splitComma(carousel['stage']['spacing']['down'])
for i = 1, #posVal do
	posVal[i] = tonumber(posVal[i])
end
carousel['stage']['spacing']['down']= posVal
carousel['stage']['slide']['time'] = tonumber(carousel['stage']['slide']['time'])
carousel['stage']['main']['right'] = tonumber(carousel['stage']['main']['right'])
carousel['stage']['main']['left'] = tonumber(carousel['stage']['main']['left'])
carousel['stage']['down']['rows'] = tonumber(carousel['stage']['down']['rows'])
carousel['stage']['up']['rows'] = tonumber(carousel['stage']['up']['rows'])

if enableCharacterSelect == true then

	-- [General] helpers.  The panel patches the active general table in place, so
	-- these read it on every frame.  The scales are put back right after each
	-- draw: the animations are shared with the native select screen, which must
	-- keep the sizes its own system.def asks for.
	local function f_generalScale(kind)
		local g = f_carGeneral()
		if type(g) ~= 'table' or type(g[kind]) ~= 'table' then return 1, 1 end
		local v = g[kind]['scale']
		if type(v) == 'table' then
			local sx = tonumber(v[1]) or 1
			local sy = tonumber(v[2]) or sx
			if sx <= 0 then sx = 1 end
			if sy <= 0 then sy = 1 end
			return sx, sy
		end
		local n = tonumber(v) or 1
		if n <= 0 then n = 1 end
		return n, n
	end

	local function f_generalPos()
		local g = f_carGeneral()
		local p = (type(g) == 'table' and type(g['portrait']) == 'table') and g['portrait']['pos'] or nil
		if type(p) ~= 'table' then return 0, 0 end
		return tonumber(p[1]) or 0, tonumber(p[2]) or 0
	end

	-- The scale main.f_materializeCharCell baked into cell_data, so it can be
	-- restored after a scaled draw (there is no animGetScale to read it back).
	local function f_nativePortraitScale(char_ref)
		local ps = motif.select_info.portrait.scale
		local bx = tonumber(ps and ps[1]) or 1
		local by = tonumber(ps and ps[2]) or bx
		local ch = main.t_selChars and main.t_selChars[char_ref + 1] or nil
		if ch ~= nil then
			local lc = (motif.info and motif.info.localcoord and motif.info.localcoord[1]) or 1280
			local cps = ch.portraitscale
			if type(cps) == "table" then cps = tonumber(cps[1]) or 1 else cps = tonumber(cps) or 1 end
			local clc = ch.localcoord
			if type(clc) == "table" then clc = tonumber(clc[1]) or lc else clc = tonumber(clc) or lc end
			if clc == 0 then clc = lc end
			local factor = cps * lc / clc
			bx, by = bx * factor, by * factor
		end
		return bx, by
	end

	-- Cell Projection ON lays the cross out with the screenpack's own per-cell
	-- numbers, exactly like the engine's grid builds start.t_grid: the slot's
	-- cell.*-N.spacing is added to the cell size and its cell.*-N.offset moves it,
	-- so a pack that describes one row of its fan per row of cells gets the same
	-- arc here.  OFF keeps the [spacing off] vectors and never reads a cell.*-N.
	-- The lookup key is the DRAWN slot (rows counted from the top of the cross,
	-- columns from its left edge), not the character's roster position: the
	-- projection belongs to the place on screen, so a character moving into the
	-- top row takes the top row's angle instead of the one it had at the bottom.
	carXf = {src = nil, gen = nil, map = {}, frame = 0}

	local passesProj = {'up', 'row', 'down', 'cursor'}
	local passesFlat = {'up', 'down', 'row', 'cursor'}

	function carXf:get(tc, tr)
		local cell = (type(motif) == "table" and type(motif.select_info) == "table")
			and motif.select_info.cell or nil
		if cell == nil then return nil end
		local frameMemo = self.frameMemo
		if frameMemo == nil then frameMemo = {}; self.frameMemo = frameMemo end
		local gen = frameMemo.projGeneration
		if gen == nil then
			gen = (type(getCellProjGen) == "function") and getCellProjGen() or 0
			frameMemo.projGeneration = gen
		end
		if self.src ~= cell or self.gen ~= gen then
			self.src = cell
			self.gen = gen
			self.map = {}
		end
		local key = tr * 512 + tc
		local e = self.map[key]
		if e ~= nil then return e end
		local sp = (type(getCellSpacing) == "function") and getCellSpacing(tc, tr) or nil
		local off = (type(getCellOffset) == "function") and getCellOffset(tc, tr) or nil
		local hasXf = (type(getCellTransform) == "function")
		local spx, spy = 0, 0
		if type(sp) == "table" then
			spx = f_num(sp[1], 0)
			spy = f_num(sp[2], spx)
		end
		local proj = hasXf and getCellTransform(tc, tr, "projection", nil) or nil
		-- keep a numeric 1/0 for the batch item; the host getter already maps
		-- "perspective" -> 1, but a motif string that slipped through still
		-- needs to count as ON or the cell is drawn flat
		if type(proj) == "string" then
			local s = proj:lower()
			if s == "perspective" or s == "true" or s == "yes" or s == "on" then proj = 1
			elseif s == "none" or s == "false" or s == "no" or s == "off" then proj = 0
			else proj = tonumber(proj) end
		end
		e = {
			sx = spx,
			sy = spy,
			ox = f_num(type(off) == "table" and off[1] or nil, 0),
			oy = f_num(type(off) == "table" and off[2] or nil, 0),
			scale = hasXf and getCellTransform(tc, tr, "scale", nil) or nil,
			xshear = hasXf and getCellTransform(tc, tr, "xshear", nil) or nil,
			angle = hasXf and getCellTransform(tc, tr, "angle", nil) or nil,
			xangle = hasXf and getCellTransform(tc, tr, "xangle", nil) or nil,
			yangle = hasXf and getCellTransform(tc, tr, "yangle", nil) or nil,
			projection = proj,
			focal = hasXf and getCellTransform(tc, tr, "focallength", nil) or nil,
			-- the override, not the resolved facing: f_setXf still falls back to
			-- the item's own base facing when the pack has none
			face = (type(getCellFacing) == "function") and getCellFacing(nil, tc, tr) or nil,
		}
		self.map[key] = e
		return e
	end

	-- One frame of the projected draw: the memo is keyed by the drawn slot and
	-- every cell resolves against the same handful of overrides, so it only has
	-- to be rebuilt when the numbers underneath it moved.  The generation the host
	-- publishes through getCellProjGen covers panel edits.  The map is dropped
	-- only when the generation changes (see the gen check in carXf:get); there is
	-- no periodic clear, so projected draws stay cached across frames instead of
	-- being re-resolved every 60 frames -- that was the main source of lag with
	-- Cell Projection ON.
	function carXf:tick()
	end

	-- The engine's perspective is built around the CENTRE OF THE SCREEN: a cell is
	-- tipped in proportion to how far it sits from that centre.  A cross parked
	-- beside it would only be sheared, and the two sides would tip opposite ways,
	-- so every item gets the displacement the engine would apply at the HINGE
	-- column subtracted from it and the fan turns around that column instead.
	-- The hinge is f_carHinge's answer: main.left, or -- with [p1] main.center --
	-- the pack's own flat column, where every row of the cross reaches the same x.
	-- Same formula the sliding pane uses, so Cell Projection ON matches Sliding.
	-- RenderParams uses rxadd = -xshear, which is why the distance is not negated.
	-- tan(angle) is constant for a given xangle; cache it so hundreds of cells
	-- per frame do not recompute math.tan.
	carXf.tanCache = carXf.tanCache or {}
	function carXf:shear(xf, base, ax, mid, sizeX)
		if xf == nil or base == nil or ax == nil then return 0 end
		local ang = f_num(xf.xangle, f_num(base.xangle, 0))
		local fl = f_num(xf.focal, f_num(base.focallength, 0))
		if ang == 0 or fl <= 0 then return 0 end
		-- Drawings use selectConfigRefLC (1280x720) regardless of the pack's
		-- localcoord; perspective must use the same space or the fan goes flat
		-- on 640x480 / 320x240 screenpacks.
		local lc = rawget(_G, "selectConfigRefLC") or {1280, 720}
		local lcx = f_num(lc and lc[1], 0)
		local lcy = f_num(lc and lc[2], 0)
		if lcx <= 0 or lcy <= 0 then return 0 end
		local g = f_carGeneral()
		local k = f_num(g and g.bend, 1)
		if k == 0 then return 0 end
		local ref = lcx
		if lcx * 3 > lcy * 4 then ref = lcy * 4 / 3 end
		local midTerm = 0
		if mid ~= nil and sizeX ~= nil then
			midTerm = mid * (sizeX + f_num(xf.sx, 0))
		end
		local tanA = self.tanCache[ang]
		if tanA == nil then
			tanA = math.tan(ang * math.pi / 180)
			self.tanCache[ang] = tanA
		end
		return (lcx / 2 - ax - midTerm - xf.ox) * tanA / (fl * (ref / 320)) * k
	end

	local function f_cellSize()
	local frameMemo = carXf ~= nil and carXf.frameMemo or nil
	if frameMemo ~= nil and frameMemo.cellSizeX ~= nil then
		return frameMemo.cellSizeX, frameMemo.cellSizeY
	end
		-- Every access below is guarded by an explicit type test: the engine's
		-- Lua VM (gopher-lua) crashes the whole chunk on some unguarded
		-- non-table indexes ("invalid memory address or nil pointer
		-- dereference"), and one failure here aborted the carousel module at
		-- boot, which removed CAROUSEL from the style selector.
		local g = f_carGeneral()
		local cellSize = nil
		if type(g) == "table" and type(g.cellSize) == "table" then
			cellSize = g.cellSize
		end
		-- Nested general.cell.size (how the def parser stores "cell.size = a, b")
		if cellSize == nil or (cellSize[1] == nil and cellSize[2] == nil) then
			local nested = nil
			if type(g) == "table" and type(g.cell) == "table" then
				nested = g.cell.size
			end
			if type(nested) == "table" then
				cellSize = nested
			elseif type(nested) == "string" or type(nested) == "number" then
				cellSize = f_numList(nested, nil)
			end
		end
		local c = nil
		if type(motif) == "table" and type(motif.select_info) == "table"
		   and type(motif.select_info.cell) == "table" then
			c = motif.select_info.cell
		end
		local motifSize = nil
		if type(c) == "table" and type(c.size) == "table" then motifSize = c.size end
		local sizeX = nil
		local sizeY = nil
		if type(cellSize) == "table" then
			sizeX = tonumber(cellSize[1])
			sizeY = tonumber(cellSize[2])
		end
		if sizeX == nil and type(motifSize) == "table" then sizeX = tonumber(motifSize[1]) end
		if sizeY == nil and type(motifSize) == "table" then sizeY = tonumber(motifSize[2]) end
		if sizeX == nil then sizeX = 40 end
		if sizeY == nil then sizeY = 40 end
		if carXf ~= nil then
			if carXf.frameMemo == nil then carXf.frameMemo = {} end
			carXf.frameMemo.cellSizeX = sizeX
			carXf.frameMemo.cellSizeY = sizeY
		end
		return sizeX, sizeY
	end

	-- The cross's own step vectors, rebuilt from [spacing] / [spacing off] at the
	-- top of every frame: the panel patches the live table in place and the
	-- projected draw needs the current values to take the flat steps back out.
	-- The default step vectors are created once and reused; only the components
	-- that come from [spacing] are overwritten, so no new tables are allocated
	-- per frame (that was a GC source of lag with Cell Projection ON).
	local _spacingDefault = nil
	local _spacingSizeX, _spacingSizeY, _spacingG = nil, nil, nil
	local function f_fillSpacing()
		carXf:tick()
		if type(spacing) ~= "table" then spacing = {} end
		local sizeX, sizeY = f_cellSize()
		local g = f_carGeneral()
		local gSpacing = (type(g) == "table") and f_num(g.spacing, 0) or 0
		-- Rebuild the orthogonal defaults whenever Cell Size or general spacing changes so Gap 0
		-- always steps by the current size+spacing, not a value captured at first draw.
		if _spacingDefault == nil or _spacingSizeX ~= sizeX or _spacingSizeY ~= sizeY or _spacingG ~= gSpacing then
			_spacingDefault = {{0, -1 * (sizeY + gSpacing)}, {0, sizeY + gSpacing}, {-1 * (sizeX + gSpacing), 0}, {sizeX + gSpacing, 0}}
			_spacingSizeX, _spacingSizeY, _spacingG = sizeX, sizeY, gSpacing
		end
		for k = 1, 4 do
			spacing[k] = _spacingDefault[k]
		end
		local sp = f_carSpacing()
		if type(sp) ~= "table" then return end
		-- Gaps are additive on top of the cell-size+spacing step, not a full replace.
		local dirs = {"up", "down", "left", "right"}
		for k = 1, 4 do
			local v = sp[dirs[k]]
			if type(v) == "table" then
				local base = _spacingDefault[k]
				spacing[k] = {
					f_num(base[1], 0) + f_num(v[1], 0),
					f_num(base[2], 0) + f_num(v[2], 0),
				}
			end
		end
	end

	local function f_anchorXY(side)
		local p = f_carSide(side)['main']['pos']
		if type(p) ~= "table" then return 0, 0 end
		return f_num(p[1], 0), f_num(p[2], 0)
	end

	-- (dRow, dCol) is the cell's place in the cross counted from main
	-- (dRow 0 = cursor row, negative = above, positive = below).
	-- The pack defines cell.*-0 .. cell.*-9 as ONE complete fan.  Main is
	-- anchored on pack row 9 - down.rows, so the last `down` table rows always
	-- sit below the cursor and the upper arm is drawn upward from there:
	--   main (dRow 0) -> tr 9 - down
	--   above         -> tr anchor - 1, anchor - 2, ... (never past 0)
	--   below         -> tr anchor + 1, anchor + 2, ... (never past 9)
	-- Every drawn row stays adjacent to main: lowering up.rows drops the
	-- topmost line, not the one directly above the cursor.  With up+down == 9
	-- (the shipped layouts) the anchor equals the old 1:1 index, so the fan is
	-- unchanged; a cross taller than ten rows clamps at the table ends and the
	-- line loop in f_projXY spaces the overflow with the last real pitch.
	-- main.projcol pins the column the fan is built around (the no-skew column),
	-- separate from main.left which is only a window count.  Shared between P1/P2
	-- (Players category), so read from the canonical side to keep one value.
	-- If the pack does not name one, fall back to main.left.
	local function f_carProjCol(s)
		local shared = f_carSide(1)
		local sm = shared['main'] or {}
		local n = f_num(sm['projcol'], nil)
		if n == nil then
			local m = s['main'] or {}
			n = f_num(m['projcol'], nil)
		end
		if n ~= nil then return n end
		local m = s['main'] or {}
		return f_num(m['left'], f_num(sm['left'], 0))
	end

	local function f_projSlot(side, dRow, dCol)
		local s = f_carSide(side)
		local down = f_num(s['down'] and s['down']['rows'], 0)
		local lf = f_carProjCol(s)
		local tc = math.max(0, lf + dCol)
		-- Main is pinned to the pack row that keeps every `down` line below
		-- it; the upper arm then grows straight up from main.  Reducing
		-- up.rows therefore drops the topmost line first and the row next to
		-- the cursor is always the one it grows from.
		local anchor = 9 - down
		if anchor < 0 then anchor = 0 elseif anchor > 9 then anchor = 9 end
		local tr = anchor + dRow
		if tr < 0 then tr = 0 elseif tr > 9 then tr = 9 end
		return tc, tr
	end

	-- Drawn-row index from the top of the cross (0 = top, up = main).
	local function f_carRowIdx(side, dRow)
		local s = f_carSide(side)
		local tr = f_num(s['up'] and s['up']['rows'], 0) + dRow
		if tr < 0 then return 0 end
		return tr
	end

	-- The pack's per-row cell.*-N numbers make every row of the cross pass
	-- through the same x: off_r = C - pivot * stride_r.  Solving that on the two
	-- rows that straddle the cursor's own row says how many columns to the right
	-- of the anchor the crossing sits, and that column is the only one the
	-- projection leaves straight.
	local function f_carFlatCol(tc, tr)
		local sizeX = f_cellSize()
		local function geo(r)
			local sp = (type(getCellSpacing) == "function") and getCellSpacing(tc, r) or nil
			local off = (type(getCellOffset) == "function") and getCellOffset(tc, r) or nil
			sp = type(sp) == "table" and sp or {}
			off = type(off) == "table" and off or {}
			return sizeX + f_num(sp[1], 0), f_num(off[1], 0)
		end
		local r1 = tr + 1
		if r1 > 9 then r1 = tr end
		local s0, o0 = geo(tr)
		local s1, o1 = geo(r1)
		if math.abs(s0 - s1) < 0.001 then return nil end
		local pivot = (o1 - o0) / (s0 - s1)
		if pivot < 0 then return nil end
		return pivot
	end

	-- Which column the fan turns around.  OFF: main.left, the count the pane is
	-- built with, as it always was.  ON ([p1] main.center): the pack's own flat
	-- column, so raising or lowering main.left / main.right no longer drags the
	-- straight cell sideways with it.  Memoised per side on the three numbers it
	-- reads -- the draw asks for this once per cell, every frame.
	local hingeMemo = {}
	local function f_carHinge(side)
		local frameMemo = carXf.frameMemo
		if frameMemo == nil then frameMemo = {}; carXf.frameMemo = frameMemo end
		local hingeOfSide = frameMemo.hingeOfSide
		if hingeOfSide == nil then hingeOfSide = {}; frameMemo.hingeOfSide = hingeOfSide end
		if hingeOfSide[side] ~= nil then return hingeOfSide[side] end
		local s = f_carSide(side)
		local sm = f_carSide(1)['main'] or {}
		local m = s['main'] or {}
		local col = f_carProjCol(s)
		local c = sm['center']
		if c == nil then c = m['center'] end
		local on = (c == 1 or c == "1" or c == true or c == "on" or c == "yes")
		if not on then hingeOfSide[side] = col; return col end
		-- main's anchored projection row, not the raw up count
		local _, trMain = f_projSlot(side, 0, 0)
		local up = f_num(s['up'] and s['up']['rows'], 0)
		local down = f_num(s['down'] and s['down']['rows'], 0)
		local gen = (type(getCellProjGen) == "function") and getCellProjGen() or 0
		local e = hingeMemo[side]
		if e ~= nil and e.col == col and e.tr == trMain and e.up == up
			and e.down == down and e.c == c and e.gen == gen then
			hingeOfSide[side] = e.hinge
			return e.hinge
		end
		local pivot = f_carFlatCol(col, trMain)
		local hinge = pivot or col
		-- P2 is mirrored on screen; with center ON the pivot-based hinge must
		-- be inverted so both players line up the same way.
		if side == 2 and on then hinge = -hinge end
		hingeMemo[side] = {
			col = col, tr = trMain, up = up, down = down,
			c = c, gen = gen, hinge = hinge,
		}
		hingeOfSide[side] = hinge
		return hinge
	end

	-- The caller's (x, y) is the flat position, already carrying the slide terms.
	-- Their row/column steps are taken back out and the engine grid's own formula
	-- put in their place, so the animation still rides the same vector:
	--   x = col * (cell.size[1] + cell.*-r.spacing[1]) + cell.*-r.offset[1]
	--   y = row * (cell.size[2] + cell.*-r.spacing[2]) + cell.*-r.offset[2]
	-- evaluated on the DRAWN slot's absolute column/row and on the selected
	-- slot's, the second subtracted from the first: the cursor stays on
	-- main.pos and every other cell lands where the native grid would put it.
	-- The column cannot use the relative step the old code used: every row of
	-- the fan has its own pitch (the shipped def runs 31.5, 32.75, 34, 38.5...),
	-- so col*stride - anchor*stride only matches native when both use the same
	-- row, and the selected row would otherwise drag every row's centre left by
	-- its offset -- the lower the row, the further left (that was the overlap).
	-- The hinge is the pack's flat column: with [p1] main.center OFF it is
	-- main.left, so the selected column stays straight through the fan; ON it is
	-- the pack's own no-skew column, exactly like Native/Sliding.
	local function f_projScaleY(ex)
		if ex == nil then return 1 end
		local sc = ex.scale
		if type(sc) == "table" then
			return f_num(sc[2], f_num(sc[1], 1))
		end
		return f_num(sc, 1)
	end

	-- Native absolute y for a projection-table row (0..9):
	--   y = row * (cell.size[2] + cell.*-row.spacing[2] + general.spacing) + cell.*-row.offset[2]
	local function f_nativeRowY(tc, row)
		local frameMemo = carXf.frameMemo
		if frameMemo == nil then frameMemo = {}; carXf.frameMemo = frameMemo end
		local rowYBySlot = frameMemo.nativeRowY
		local rowSlotBySlot = frameMemo.nativeRowSlot
		if rowYBySlot == nil then
			rowYBySlot = {}; rowSlotBySlot = {}
			frameMemo.nativeRowY = rowYBySlot; frameMemo.nativeRowSlot = rowSlotBySlot
		end
		local slotKey = row * 512 + tc
		if rowYBySlot[slotKey] ~= nil then return rowYBySlot[slotKey], rowSlotBySlot[slotKey] end
		local tr = row
		if tr < 0 then tr = 0 elseif tr > 9 then tr = 9 end
		local er = carXf:get(tc, tr)
		local sizeY = select(2, f_cellSize())
		local g = f_carGeneral()
		local gSpacing = (type(g) == "table") and f_num(g.spacing, 0) or 0
		local sy = er and er.sy or 0
		local oy = er and er.oy or 0
		local rowY = row * (sizeY + sy + gSpacing) + oy
		rowYBySlot[slotKey] = rowY
		rowSlotBySlot[slotKey] = er
		return rowY, er
	end

	-- Native gap between two consecutive pack rows (absolute formula).
	local function f_nativeStep(tc, rFrom, rTo)
		local y0 = select(1, f_nativeRowY(tc, rFrom))
		local y1 = select(1, f_nativeRowY(tc, rTo))
		return y1 - y0
	end

	local function f_projXY(side, dRow, dCol, x, y, e)
		local sizeX, sizeY = f_cellSize()
		local n = math.abs(dRow)
		local h = math.abs(dCol)
		local tcA, trA = f_projSlot(side, 0, 0)
		local _, tr = f_projSlot(side, dRow, dCol)
		local eA = carXf:get(tcA, trA)
		local dx, dy
		-- Gap spacing (from [spacing] section) adds to cell.*-N spacing
		-- so Gap parameters work with Cell Projection ON too.
		local sp = f_carSpacing()
		local g = f_carGeneral()
		local gSpacing = (type(g) == "table") and f_num(g.spacing, 0) or 0
		local stepX = sizeX + gSpacing
		local stepY = sizeY + gSpacing
		local gapX = 0
		if dCol < 0 then
			local v = type(sp) == "table" and sp.left or nil
			if type(v) == "table" then gapX = f_num(v[1], 0) end
		elseif dCol > 0 then
			local v = type(sp) == "table" and sp.right or nil
			if type(v) == "table" then gapX = f_num(v[1], 0) end
		end
		local gapY = 0
		if dRow < 0 then
			local v = type(sp) == "table" and sp.up or nil
			if type(v) == "table" then gapY = f_num(v[2], 0) end
		elseif dRow > 0 then
			local v = type(sp) == "table" and sp.down or nil
			if type(v) == "table" then gapY = f_num(v[2], 0) end
		end
		-- Caller baked the FLAT orthogonal step into x,y.  Projected layout
		-- replaces that step entirely, so peel it off before adding dx/dy.
		-- Cross components (Up/Down X, Left/Right Y) are part of the flat step
		-- and must be re-applied on the projected offset so those Gap rows work
		-- with Cell Projection ON.
		local flatX, flatY = 0, 0
		local crossX, crossY = 0, 0
		if dRow < 0 then
			local v = type(sp) == "table" and sp.up or nil
			local gx = f_num(type(v) == "table" and v[1], 0)
			local gy = f_num(type(v) == "table" and v[2], 0)
			flatX = flatX + gx * n
			flatY = flatY + (-stepY + gy) * n
			crossX = crossX + gx * n
		elseif dRow > 0 then
			local v = type(sp) == "table" and sp.down or nil
			local gx = f_num(type(v) == "table" and v[1], 0)
			local gy = f_num(type(v) == "table" and v[2], 0)
			flatX = flatX + gx * n
			flatY = flatY + ( stepY + gy) * n
			crossX = crossX + gx * n
		end
		if dCol < 0 then
			local v = type(sp) == "table" and sp.left or nil
			local gx = f_num(type(v) == "table" and v[1], 0)
			local gy = f_num(type(v) == "table" and v[2], 0)
			flatX = flatX + (-stepX + gx) * h
			flatY = flatY + gy * h
			crossY = crossY + gy * h
		elseif dCol > 0 then
			local v = type(sp) == "table" and sp.right or nil
			local gx = f_num(type(v) == "table" and v[1], 0)
			local gy = f_num(type(v) == "table" and v[2], 0)
			flatX = flatX + ( stepX + gx) * h
			flatY = flatY + gy * h
			crossY = crossY + gy * h
		end

		if eA ~= nil then
			local hinge = f_carHinge(side)
			local cAbs = tcA + dCol
			dx = (cAbs - hinge) * (sizeX + e.sx + gapX + gSpacing)
				- (tcA - hinge) * (sizeX + eA.sx + gapX + gSpacing)
			-- Walk pack rows from main to this cell one step at a time so each
			-- gap is the native consecutive step.  The pack's own pitch (it
			-- grows toward *-8/*-9) must be used for BOTH arms: capping it
			-- made the first line above main collapse onto the cursor when
			-- down=0 (main sits on the last pack row), while the very same
			-- lines spaced perfectly as soon as a lower arm existed.
			local s = f_carSide(side)
			local upN = f_num(s['up'] and s['up']['rows'], 0)
			local rAbs = f_carRowIdx(side, dRow)
			local rA = f_carRowIdx(side, 0)
			dy = 0
			if rAbs ~= rA then
				local step = (rAbs > rA) and 1 or -1
				local _, trAbs = f_projSlot(side, rAbs - upN, 0)
				local _, trBase = f_projSlot(side, rA - upN, 0)
				-- Fast path: when the drawn rows map one-to-one onto distinct
				-- cell rows, the sum of consecutive native gaps telescopes to
				-- nativeY(end) - nativeY(start).  Every layout up to ten drawn
				-- rows takes this path -- including down=0, whose upper arm
				-- now spaces exactly like the lower arm -- and it skips up to
				-- nine f_projSlot/getCellTransform pairs per cell, the
				-- rebuild cost that made a slide with Cell Projection ON lag.
				if math.abs(trAbs - trBase) == math.abs(rAbs - rA) then
					dy = f_nativeStep(tcA, trBase, trAbs) + (gapY * math.abs(dRow))
				else
					local r = rA
					while r ~= rAbs do
						local rTo = r + step
						local _, trFrom = f_projSlot(side, r - upN, 0)
						local _, trTo = f_projSlot(side, rTo - upN, 0)
						local gap
						if trFrom == trTo then
							-- clamped-row collision: invent a minimum step
							local eS = carXf:get(tcA, trTo)
							gap = stepY + (eS and eS.sy or 0)
							local minP = stepY * math.max(f_projScaleY(eS), 0.9)
							if gap < minP then gap = minP end
							-- A cross with more drawn rows than the pack's ten
							-- cell rows reuses the clamped end row (0 at the
							-- top, 9 at the bottom); that would stack the
							-- extra line on its neighbour.  Keep the last real
							-- pitch at that end so the overflow clears it.
							local last
							if trTo <= 0 then
								last = math.abs(f_nativeStep(tcA, 0, 1))
							elseif trTo >= 9 then
								last = math.abs(f_nativeStep(tcA, 8, 9))
							end
							if last ~= nil and last > math.abs(gap) then
								gap = (gap >= 0 and last or -last)
							end
						else
							gap = f_nativeStep(tcA, trFrom, trTo)
						end
						dy = dy + gap + gapY
						r = rTo
					end
				end
			end
			-- oy is already inside each native step (y includes offset); do not
			-- add e.oy - eA.oy again or row 0's -46 is applied twice and the
			-- lower rows open up with a visible extra band.
		else
			dx = dCol * (sizeX + e.sx + gapX + gSpacing) + e.ox
			dy = dRow * (sizeY + e.sy + gapY + gSpacing) + e.oy
		end
		-- Replace the flat step the caller baked in with the projected offset,
		-- then put the cross-axis Gap components back on (Up/Down X, Left/Right Y).
		return x - flatX + dx + crossX, y - flatY + dy + crossY
	end

	-- The eight numbers the engine writes on every cell item: this slot's
	-- cell.*-N override where the pack has one, the motif's base value where it
	-- has not, and mulX/mulY for the [General] scale factors.  Returns the facing
	-- the item has to be drawn with.  The override set is the memo entry, so the
	-- facing travels in it instead of costing another key-building lookup per item.
	local function f_setXf(a, xf, base, bend, mulX, mulY)
		if type(base) ~= "table" then base = {} end
		local sc = xf.scale
		if sc == nil then sc = base.scale end
		local sx, sy
		if type(sc) == "table" then
			sx = f_num(sc[1], 1)
			sy = f_num(sc[2], sx)
		else
			sx = f_num(sc, 1)
			sy = sx
		end
		local fc = xf.face
		if fc == nil then fc = f_num(base.facing, 1) end
		animSetScale(a, sx * mulX, sy * mulY)
		animSetFacing(a, fc)
		animSetXShear(a, f_num(xf.xshear, f_num(base.xshear, 0)) + bend)
		animSetAngle(a, f_num(xf.angle, f_num(base.angle, 0)))
		animSetXAngle(a, f_num(xf.xangle, f_num(base.xangle, 0)))
		animSetYAngle(a, f_num(xf.yangle, f_num(base.yangle, 0)))
		animSetProjection(a, f_num(xf.projection, f_num(base.projection, 0)))
		animSetFocalLength(a, f_num(xf.focal, f_num(base.focallength, 0)))
		return fc
	end

	-- The flat draws never write these numbers, so switching OFF hands the
	-- animations their motif base values back once -- otherwise the last cell of
	-- the fan would keep bending every later draw of the same picture.
	local function f_resetXf(a, base, sx, sy)
		if a == nil or type(base) ~= "table" then return end
		animSetScale(a, sx, sy)
		animSetFacing(a, f_num(base.facing, 1))
		animSetXShear(a, f_num(base.xshear, 0))
		animSetAngle(a, f_num(base.angle, 0))
		animSetXAngle(a, f_num(base.xangle, 0))
		animSetYAngle(a, f_num(base.yangle, 0))
		animSetProjection(a, f_num(base.projection, 0))
		animSetFocalLength(a, f_num(base.focallength, 0))
	end

	local function f_resetFlatSets()
		local si = (type(motif) == "table") and motif.select_info or nil
		if type(si) ~= "table" or type(si.cell) ~= "table" then return end
		f_resetXf(si.cell.bg and si.cell.bg.AnimData, si.cell.bg, 1, 1)
		f_resetXf(si.cell.random and si.cell.random.AnimData, si.cell.random, 1, 1)
		if type(main.t_selChars) ~= "table" then return end
		for i, ch in ipairs(main.t_selChars) do
			if type(ch) == "table" and ch.cell_data ~= nil then
				local bx, by = f_nativePortraitScale(i - 1)
				f_resetXf(ch.cell_data, si.portrait, bx, by)
			end
		end
	end

	-- The resolution factor the engine baked into a portrait's cell_data scale,
	-- on its own so a projected draw can multiply the cell.*-N scale by it.
	local function f_portraitFactor(char_ref)
		local ch = main.t_selChars and main.t_selChars[char_ref + 1] or nil
		if ch == nil then return 1 end
		local lc = 1280
		if type(motif) == "table" and type(motif.info) == "table" and type(motif.info.localcoord) == "table" then
			lc = tonumber(motif.info.localcoord[1]) or lc
		end
		local ps = ch.portraitscale
		if type(ps) == "table" then
			ps = tonumber(ps[1]) or 1
		else
			ps = tonumber(ps) or 1
		end
		local clc = ch.localcoord
		if type(clc) == "table" then
			clc = tonumber(clc[1]) or lc
		else
			clc = tonumber(clc) or lc
		end
		if clc == 0 then clc = lc end
		return ps * lc / clc
	end

	-- Vertical perspective compensation.
	-- Mode-1 (perspective) puts the camera at the screen centre, so a cell's
	-- apparent height is scaled by  cos(a) + Y * sin(a) / f  where Y is the
	-- cell's distance below the screen's horizontal midline and f the engine's
	-- own focal length (focallength * ref / 320, the same number carXf:shear
	-- uses for x).  The pack's cell.*-N table (scale AND the row pitch) was
	-- tuned with the grid at the pack's own select position, so the pitch only
	-- matches the cell height THERE.  Carousel draws the same table at another
	-- height (main.pos), and the rows below the midline grow while the ones
	-- above shrink -- the faces then spill over the pitch and cut each other.
	-- carXf:shear already cancels the horizontal half of this; this cancels the
	-- vertical half by scaling Y with  (1 + T*Yref) / (1 + T*Ycur),  T = tan(a)/f,
	-- Yref being where the pack's native grid would have put this very row.
	-- [General] vcomp = 0 turns it off (default 1).
	-- Motif nodes are filled in by the engine's Go loader, and a field that is
	-- not there yet arrives as a bare Go nil rather than Lua nil.  Indexing or
	-- tonumber()'ing that panics inside gopher-lua -- a runtime error, not a Lua
	-- error -- and charSelectInitalize runs while this chunk is still being
	-- loaded, so the panic killed the whole style and the panel quietly dropped
	-- the carousel option.  Every motif read below therefore goes through a
	-- pcall'd rawget and is tested with type(), never compared to nil.
	local function f_mRaw(t, k)
		if type(t) ~= "table" then return nil end
		local ok, v = pcall(rawget, t, k)
		if not ok then return nil end
		return v
	end

	local function f_mPosY(v)
		if type(v) ~= "table" then return nil end
		local y = f_mRaw(v, 2)
		if type(y) ~= "number" or math.abs(y) >= 10000 then return nil end
		return y
	end

	local packPosY, packPosYTries = nil, 0
	local function f_packPosY()
		if packPosY ~= nil or packPosYTries >= 4 then return packPosY end
		packPosYTries = packPosYTries + 1
		packPosY = f_mPosY(f_mRaw(f_mRaw(motif, "select_info"), "pos"))
		if packPosY == nil then packPosY = f_mPosY(onePlayerMenuPos) end
		-- Pack units -> 1280 reference space (geometry/fan use the reference).
		if packPosY ~= nil then
			local norm = type(selectConfigResNorm) == "function" and selectConfigResNorm() or 1
			if norm > 0 then packPosY = packPosY * norm end
		end
		return packPosY
	end

	local vcompTan = {}
	local function f_vertComp(pivotY, refDY, xangle, focal, projection)
		if refDY == nil or projection ~= 1 or focal <= 0 or xangle == 0 then return 1 end
		local frameMemo = carXf.frameMemo
		if frameMemo == nil then frameMemo = {}; carXf.frameMemo = frameMemo end
		local vcompConstants = frameMemo.vcomp
		if vcompConstants == nil then
			local g = f_carGeneral()
			vcompConstants = {off = false, lcy = 0, ref = 1}
			if f_num(type(g) == 'table' and g['vcomp'] or nil, 1) == 0 then vcompConstants.off = true end
			local lc = rawget(_G, "selectConfigRefLC") or {1280, 720}
			local lcx = f_num(lc and lc[1], 0)
			local lcy = f_num(lc and lc[2], 0)
			if lcx <= 0 or lcy <= 0 then vcompConstants.off = true end
			local ref = lcx
			if lcx * 3 > lcy * 4 then ref = lcy * 4 / 3 end
			vcompConstants.lcy = lcy
			vcompConstants.ref = ref
			frameMemo.vcomp = vcompConstants
		end
		if vcompConstants.off then return 1 end
		local lcy = vcompConstants.lcy
		local ref = vcompConstants.ref
		local tanA = vcompTan[xangle]
		if tanA == nil then
			tanA = math.tan(xangle * math.pi / 180)
			vcompTan[xangle] = tanA
		end
		local t = tanA / (focal * (ref / 320))
		local yCur = pivotY - lcy / 2
		local den = 1 + t * yCur
		local num = 1 + t * (yCur + refDY)
		if den <= 0.05 or num <= 0.05 then return 1 end
		local k = num / den
		if k < 0.5 then k = 0.5 elseif k > 2 then k = 2 end
		return k
	end

	-- Y the native grid would give this projection row, minus where it is drawn.
	local function f_refDY(tc, tr, drawnY)
		local refY = f_packPosY()
		if refY == nil then return nil end
		return refY + select(1, f_nativeRowY(tc, tr)) - drawnY
	end

	-- projection may arrive as 1/0 or as the screenpack string "perspective";
	-- tonumber("perspective") is nil so a plain f_num would write 0 and the
	-- engine would draw the cell flat -- that is why the carousel fan lost its
	-- left/right tip while native (which keeps the string or the engine's own
	-- 1) still leaned.
	local function f_projVal(v, dflt)
		if v == nil then return dflt end
		if type(v) == "string" then
			local s = v:lower()
			if s == "perspective" or s == "true" or s == "yes" or s == "on" then return 1 end
			if s == "none" or s == "false" or s == "no" or s == "off" then return 0 end
		end
		local n = tonumber(v)
		if n ~= nil then return n end
		return dflt
	end

	-- Helper: append one draw item to the current frame's list.  Building
	-- items instead of calling main.f_animPosDraw directly is what makes
	-- per-cell transforms work: animPosDraw queues the shared anim HANDLE and
	-- every queued item is drawn with whatever transform the anim has at
	-- flush time, i.e. always the LAST one written.  A batch item carries its
	-- own transform snapshot.
	-- Field layout matches start.f_updateDrawList / sliding getTransforms so
	-- batchDraw applies the same perspective path the native grid uses.
	local function f_pushItem(anim, x, y, e, base, bend, sx, sy)
		if anim == nil then return end
		f_applySelectRefLC(anim)
		if type(base) ~= 'table' then base = {} end
		local fc = e and e.face
		if fc == nil then fc = f_num(base.facing, 1) end
		local xshear = f_num(base.xshear, 0)
		local angle = f_num(base.angle, 0)
		local xangle = f_num(base.xangle, 0)
		local yangle = f_num(base.yangle, 0)
		local proj = f_projVal(base.projection, 0)
		local focal = f_num(base.focallength, 0)
		if e ~= nil then
			xshear = f_num(e.xshear, xshear)
			angle = f_num(e.angle, angle)
			xangle = f_num(e.xangle, xangle)
			yangle = f_num(e.yangle, yangle)
			proj = f_projVal(e.projection, proj)
			focal = f_num(e.focal, focal)
		end
		drawList[#drawList + 1] = {
			anim        = anim,
			x           = x,
			y           = y,
			facing      = fc,
			scale       = {sx, sy},
			xshear      = xshear + (bend or 0),
			angle       = angle,
			xangle      = xangle,
			yangle      = yangle,
			projection  = proj,
			focallength = focal,
		}
	end

	-- Final scale pair: the slot's override (or the motif's base value) times
	-- the caller's multiplier, so a projected draw and a flat draw share the
	-- same formula.
	local function f_scaleOf(base, e, mulX, mulY)
		local sc = (e ~= nil and e.scale ~= nil) and e.scale or base.scale
		local sx, sy
		if type(sc) == 'table' then
			sx = f_num(sc[1], 1)
			sy = f_num(sc[2], f_num(sc[1], 1))
		else
			sx = f_num(sc, 1)
			sy = sx
		end
		return sx * mulX, sy * mulY
	end

	-- One cell of the cross.  Transforms are resolved the same way as
	-- start.f_updateDrawList (native): getCellTransform(col, row, key, base)
	-- for every field, so xangle / projection / focallength cannot be lost
	-- inside a secondary memo.  carXf is still used for layout (spacing /
	-- offset) and for the hinge-compensation shear.
	local function f_drawCell(side, dRow, dCol, t, x, y)
		local si = motif.select_info
		local projected = f_projOn()
		local tc, tr = 0, 0
		local e = nil
		local slotLayout = nil
		if projected then
			-- What a slot looks like (its offset from the flat position, its
			-- native row y, its transform fields) depends only on the layout
			-- numbers in carXf:layoutKey, never on the slide terms.  During a
			-- slide every frame moves the same slots by a different translation,
			-- so it is resolved once per slot and reused until the key changes.
			if carXf.slotLayouts == nil then carXf.slotLayouts = {} end
			local slotLayoutKey = (side * 256 + dRow + 128) * 256 + dCol + 128
			slotLayout = carXf.slotLayouts[slotLayoutKey]
			if slotLayout == nil then
				slotLayout = {templates = {}}
				slotLayout.tc, slotLayout.tr = f_projSlot(side, dRow, dCol)
				slotLayout.e = carXf:get(slotLayout.tc, slotLayout.tr)
				if slotLayout.e ~= nil then
					-- f_projXY only adds constants to x and y, so asking it for
					-- (0, 0) returns exactly that offset
					slotLayout.offsetX, slotLayout.offsetY = f_projXY(side, dRow, dCol, 0, 0, slotLayout.e)
					local packPosY = f_packPosY()
					if packPosY ~= nil then
						slotLayout.refBaseY = packPosY + select(1, f_nativeRowY(slotLayout.tc, slotLayout.tr))
					end
				end
				carXf.slotLayouts[slotLayoutKey] = slotLayout
			end
			tc, tr, e = slotLayout.tc, slotLayout.tr, slotLayout.e
			if e ~= nil then
				x = x + slotLayout.offsetX
				y = y + slotLayout.offsetY
			end
		end
		local refDY = nil
		if slotLayout ~= nil and e ~= nil and slotLayout.refBaseY ~= nil then
			refDY = slotLayout.refBaseY - y
		end

		-- Identical field resolution to start.lua's getTransforms so the batch
		-- item carries the same numbers the native grid does for that slot.
		-- skipBend: portraits pass true so the pane hinge xshear is not added.
		-- Sprites whose select axis is off-centre (Dan, Sagat, ...) slide
		-- sideways under that extra shear; Native has no hinge bend and stays put.
		local function getTransforms(base, useProjScale, skipBend)
			if type(base) ~= "table" then base = {} end
			if not projected or type(getCellTransform) ~= "function" then
				return {
					facing      = f_num(base.facing, 1),
					scale       = base.scale,
					xshear      = f_num(base.xshear, 0),
					angle       = f_num(base.angle, 0),
					xangle      = f_num(base.xangle, 0),
					yangle      = f_num(base.yangle, 0),
					projection  = f_projVal(base.projection, 0),
					focallength = f_num(base.focallength, 0),
				}
			end
			-- carXf:get already resolved this exact slot from the cell.*-N
			-- table, so read its memo entry instead of asking the host getter
			-- for the same fields again.  A projected frame draws ~200 cells;
			-- saving six resolver calls per cell is what makes a slide with
			-- Cell Projection ON stay smooth.
			local facing = f_num(base.facing, 1)
			if e ~= nil and e.face ~= nil then
				facing = e.face
			elseif type(getCellFacing) == "function" then
				facing = getCellFacing(facing, tc, tr)
			end
			-- Prefer the cell.*-N override and fall back to the motif base,
			-- exactly like start.f_updateDrawList.  Testing base.scale first
			-- would skip the override whenever the base has a scale (the
			-- portrait always does: .25), flattening every row to that number
			-- and losing the pack's fan.
			local scale
			if useProjScale == false then scale = base.scale
			else
				scale = (e ~= nil and e.scale ~= nil) and e.scale
					or getCellTransform(tc, tr, "scale", base.scale)
			end
			local xshear = f_num((e ~= nil and e.xshear ~= nil) and e.xshear
				or getCellTransform(tc, tr, "xshear", base.xshear), 0)
			local angle = f_num((e ~= nil and e.angle ~= nil) and e.angle
				or getCellTransform(tc, tr, "angle", base.angle), 0)
			local xangle = f_num((e ~= nil and e.xangle ~= nil) and e.xangle
				or getCellTransform(tc, tr, "xangle", base.xangle), 0)
			local yangle = f_num((e ~= nil and e.yangle ~= nil) and e.yangle
				or getCellTransform(tc, tr, "yangle", base.yangle), 0)
			local proj = f_projVal((e ~= nil and e.projection ~= nil) and e.projection
				or getCellTransform(tc, tr, "projection", base.projection), 0)
			local focal = f_num((e ~= nil and e.focal ~= nil) and e.focal
				or getCellTransform(tc, tr, "focallength", base.focallength), 0)
			-- hinge compensation: shift the engine's screen-centre perspective
			-- onto the cross's own flat column (same idea as sliding)
			local bend = 0
			if e ~= nil and not skipBend then
				local ax = f_anchorXY(side)
				local sizeX = f_cellSize()
				local mid = f_carHinge(side)
				bend = carXf:shear(e, base, ax, mid, sizeX)
			end
			return {
				facing      = facing,
				scale       = scale,
				xshear      = xshear + bend,
				bend        = bend,
				angle       = angle,
				xangle      = xangle,
				yangle      = yangle,
				projection  = proj,
				focallength = focal,
			}
		end

		local function pushNativeStyle(anim, px, py, base, scaleMulX, scaleMulY, useProjScale, skipBend)
			if anim == nil then return end
			local item
			-- Slot elements with bend must be computed per-slot (bend depends on slot/column).
			-- Avoid reusing cached template for portraits so hinge bend is applied correctly.
			if slotLayout ~= nil and type(base) == "table" and not skipBend and base ~= si.portrait then
				local template = slotLayout.templates[base]
				if template == nil then
					template = getTransforms(base, useProjScale, false)
					slotLayout.templates[base] = template
				end
				item = {
					facing      = template.facing,
					scale       = template.scale,
					xshear      = template.xshear,
					angle       = template.angle,
					xangle      = template.xangle,
					yangle      = template.yangle,
					projection  = template.projection,
					focallength = template.focallength,
				}
			else
				item = getTransforms(base, useProjScale, skipBend)
			end
			item.anim = anim
			f_applySelectRefLC(anim)
			item.x = px
			item.y = py
			local sc = item.scale
			local sx, sy = 1, 1
			if type(sc) == "table" then
				sx = f_num(sc[1], 1)
				sy = f_num(sc[2], sx)
			else
				sx = f_num(sc, 1)
				sy = sx
			end
			sy = sy * (scaleMulY or 1)
			if refDY ~= nil then
				sy = sy * f_vertComp(py, refDY, item.xangle, item.focallength, item.projection)
			end
			-- Flat (Cell Projection OFF) portrait: the module's own portrait.scale
			-- is the whole base, the screenpack's [Select Info] pair is not read.
			-- scaleMulX/scaleMulY already carry the character's resFix.
			if useProjScale == false and (base == si.portrait or base == si.cell.bg) then
				item.scale = {scaleMulX or 1, scaleMulY or 1}
			else
				item.scale = {sx * (scaleMulX or 1), sy}
			end
			if not skipBend and base == si.portrait
			   and type(selectConfigTallFix) == "function" then
				pcall(selectConfigTallFix, anim, item)
			end
			drawList[#drawList + 1] = item
		end

		local bg = si.cell.bg
		if bg ~= nil and bg.AnimData ~= nil then
			local bgSX, bgSY = f_generalScale('bg')
			-- Background uses the panel value as its whole base (the pack's
			-- cell.bg.scale is not read), converted to the motif's localcoord
			-- exactly like the portraits.
			local bnorm = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
			if bnorm > 0 and bnorm ~= 1 then
				bgSX, bgSY = bgSX * bnorm, bgSY * bnorm
			end
			if projected then
				pushNativeStyle(bg.AnimData, x, y, bg, bgSX, bgSY, true)
			else
				pushNativeStyle(bg.AnimData, x, y, bg, bgSX, bgSY, false)
			end
		end

		local ref = t ~= nil and t.char_ref or nil
		local cellData = nil
		if ref ~= nil then
			local data = start.f_getCharData(ref)
			cellData = data and data.cell_data or nil
		end
		local gx, gy = f_generalPos()
		local pox, poy = 0, 0
		if type(si.portrait) == "table" and type(si.portrait.offset) == "table" then
			pox = tonumber(si.portrait.offset[1]) or 0
			poy = tonumber(si.portrait.offset[2]) or 0
		end
		-- The slot indicator sits on the cell itself, not on the portrait's
		-- nudge, so keep the pre-offset position for it.
		local iconX, iconY = x, y
		x, y = x + gx + pox, y + gy + poy

		if cellData == nil then
			local rnd = si.cell.random
			if rnd ~= nil and rnd.AnimData ~= nil then
				-- RANDOM cell: its own scale pair, converted to the loaded
				-- motif's localcoord just like the portraits.
				local rnx, rny = f_generalScale('random')
				local rnorm = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
				if not (rnorm > 0) then rnorm = 1 end
				-- RANDOM cell nudge (Players > "P1/P2 random position X/Y"): each
				-- pane draws its own RANDOM sprite, so the two sides keep separate
				-- pairs and can be centred without moving the portraits.
				local rg = f_carGeneral()
				local rpos = (type(rg) == 'table' and type(rg['random']) == 'table')
					and rg['random']['pos'] or nil
				if type(rpos) == 'table' then
					local rb = (side == 2) and 3 or 1
					x = x + (tonumber(rpos[rb]) or 0)
					y = y + (tonumber(rpos[rb + 1]) or 0)
				end
				if projected then
					pushNativeStyle(rnd.AnimData, x, y, rnd, rnx * rnorm, rny * rnorm, true)
				else
					pushNativeStyle(rnd.AnimData, x, y, rnd, rnx * rnorm, rny * rnorm, false)
				end
			end
			return
		end

		local psx, psy = f_generalScale('portrait')
		-- The engine multiplies every select portrait by
		--   resFix = portraitscale * motif.localcoord[1] / char.localcoord
		-- (main.f_materializeCharCell bakes it into cell_data and
		-- start.f_updateDrawList re-applies it over the cell.*-N scale).  This
		-- draw sets item.scale directly, so it must carry resFix too:
		-- without it, characters whose localcoord differs from the screen's
		-- come out smaller than in the native grid, and simply changing the
		-- menu's "Portrait scale" seems to do nothing.  f_portraitFactor is
		-- exactly that resFix, so at scale 1 portraits match Native.
		-- Keep the engine's resFix: characters with a different localcoord
		-- (e.g. kfm720 at 1280x720 on a small screenpack) need it to shrink.
		-- Convert the menu's portrait numbers from the 1280x720 reference they
		-- were calibrated in to the loaded motif's localcoord: the engine reads
		-- scales in the anim's own localcoord (localScale = localcoord[1]/320),
		-- so a 384x224 pack needs 1280/384 = 3.33x bigger numbers for the same
		-- visual size.  1280 packs multiply by 1 -- no change there.
		local pnorm = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
		if not (pnorm > 0) then pnorm = 1 end
		local pfx = f_portraitFactor(ref) * psx * pnorm
		local pfy = f_portraitFactor(ref) * psy * pnorm
		if projected then
			-- Apply full projection transform including hinge bend.
			pushNativeStyle(cellData, x, y, si.portrait, pfx, pfy, true, false)
		else
			-- OFF: pushNativeStyle replaces the portrait's scale with pfx/pfy
			-- (the module's own portrait.scale times resFix); the screenpack's
			-- [Select Info] portrait.scale is not read.
			pushNativeStyle(cellData, x, y, si.portrait, pfx, pfy, false, false)
		end
		-- Multi-char slot indicator: the same anim the native grid draws over
		-- a cell whose select.def slot holds more than one character.
		local rawIndex = tonumber(t and t.cell)
		local rawCell = rawIndex ~= nil and type(main.t_selGrid) == "table"
			and main.t_selGrid[rawIndex + 1] or nil
		if type(rawCell) == "table" and type(rawCell.chars) == "table"
		   and #rawCell.chars > 1 then
			local slotCfg = type(si.cell) == "table" and si.cell.slot or nil
			if type(slotCfg) == "table" and slotCfg.AnimData ~= nil then
				pushNativeStyle(slotCfg.AnimData, iconX, iconY, slotCfg, 1, 1, projected)
			end
		end
	end

	-- Last list built by updateDrawList and the inputs it was built from.  The
	-- panel preview asks for the list on every frame, so without this a steady
	-- screen rebuilt the whole fan (two sides, every arm, eight numbers per item)
	-- at 60 fps -- the ~25 ms Cell Projection ON measured in the debug log.
	local carKeep = {tick = 0}

	function charSelectInitalize() 
		projMemo = nil
		-- per-frame memo (cell size, projection generation, hinge, native row
		-- y, vertical-compensation constants): none of it can change inside a
		-- frame, and a projected frame used to re-resolve all of it per cell
		if carXf ~= nil then carXf.frameMemo = nil end
		-- the grid and the roster rows are rebuilt below, so the old list is no
		-- longer valid even when every number in its signature happens to match
		carKeep.sig = nil
		carKeep.list = nil
		
		
		
		spacing = {}
		f_fillSpacing()
		slideHor = {0, 0}
		slideVer = {0, 0}
		slideTimeHor = {}
		slideTimeVer = {}
		f_packPosY()
		motif.select_info['pos'] = {25000, 25000}
		-- remembered so the first projected frame after the switch OFF can hand
		-- the shared animations their motif values back
		carProjWasOn = f_projOn()
		for side = 1, 2 do
			slideTimeHor[side] = 0
			slideTimeVer[side] = 0
			start.c[side].trueX = 1
			start.c[side].trueY = 1
		end

		newGrid = {}
		newGrid[1] = {}
		row = 1
		col = 1
		cellNum = 0
		local rowBreaks = carouselRowBreaks()
		-- Always read the roster through the engine's raw f_selGrid.  Native
		-- (and sliding) leave a display->raw wrapper on start.f_selGrid that
		-- maps every index to a character and hides select.def `newline`s; with
		-- that wrapper every group collapses onto one row.  Prefer the
		-- snapshot published by the host (selectConfigRawSelGrid), then the
		-- current start.f_selGrid.
		local selFn = rawget(_G, "selectConfigRawSelGrid")
		if type(selFn) ~= "function" then selFn = start.f_selGrid end
		for i = 1, #main.t_selGrid do
			-- Newlines first: they alone decide where a row ends.  Checking
			-- char before the break table is what packed every group into one
			-- line when a wrapper still answered with a character at that index.
			if rowBreaks ~= false and rowBreaks[i] == true then
				if #newGrid[row] > 0 then
					row = row + 1
					newGrid[row] = {}
				end
				cellNum = cellNum + 1
			else
				local cell = selFn(i)
				if type(cell) == "table" and cell.char ~= nil then
					table.insert(newGrid[row], {
						char = cell.char,
						char_ref = cell.char_ref,
						hidden = cell.hidden,
						skip = cell.skip,
						cell = cellNum,
					})
					cellNum = cellNum + 1
				elseif type(main.t_selGrid[i]) == "table" and main.t_selGrid[i].slot ~= 1 then
					-- multi-slot continuation: stay on the same row
				else
					-- empty / missing def entry: keep the block on this row
					cellNum = cellNum + 1
				end
			end
		end


		numberOfRows = 0
		charsPerRow = {}
		charsInRow = {}
		charsRows = {}
		for i = 1, #newGrid do
			charsInRow[i] = {}
			rowChars = 0
			for v = 1, #newGrid[i] do
				local t = newGrid[i][v]
				if t.char ~= nil and t.hidden ~= nil and t.hidden ~= 2 then
					rowChars = rowChars + 1
					table.insert(charsInRow[i], v)
				end
				charsPerRow[i] = rowChars
			end
			if rowChars > 0 then
				numberOfRows = numberOfRows + 1
				table.insert(charsRows, i)
			end
		end
		hoverCharacters = {}
		for side = 1, 2 do
			hoverCharacters[side] = {}
			for i = 1, #newGrid do
				hoverCharacters[side][i] = 1
			end
		end

		-- (temporary init diagnostic removed)

		--[[prefix = {}
		for side = 1, 2 do
			prefix[side] = 'p' .. side .. '_cursor_active'
			-- create spr/anim data, if not existing yet
			if motif.select_info['p' .. side .. '_cursor_active' .. '_data'] == nil then
				-- if cell based variants are not defined we're defaulting to standard pX parameters
				for _, v in ipairs({'_anim', '_spr', '_offset', '_scale', '_facing'}) do
					if motif.select_info[prefix[side] .. v] == nil then
						motif.select_info[prefix[side] .. v] = start.f_getCursorData(pn, param .. v)
					end
				end
				motif.f_loadSprData(motif.select_info, {s = prefix[side] .. '_'})
			end
		end]]
		

	end
	
	function start.f_cellMovement(selX, selY, cmd, side, snd, dir)
		projMemo = nil
		-- per-frame memo (cell size, projection generation, hinge, native row
		-- y, vertical-compensation constants): none of it can change inside a
		-- frame, and a projected frame used to re-resolve all of it per cell
		if carXf ~= nil then carXf.frameMemo = nil end
		local slideT = f_num(f_carSlide()['time'], 1)
		moved = false
		if getInput({cmd}, motif.select_info.cell.up.key) or dir == 'U' then
			start.c[side].trueY = ((start.c[side].trueY - 2) % numberOfRows) + 1
			start.c[side].trueX = hoverCharacters[side][start.c[side].trueY]
			if f_num(numberOfRows, 0) > 1 then
				slideVer[side] = -1
				slideTimeVer[side] = carousel["slide"]['time']
			end
			moved = true
		elseif getInput({cmd}, motif.select_info.cell.down.key) or dir == 'D' then
			start.c[side].trueY = (start.c[side].trueY % numberOfRows) + 1
			while #charsInRow[start.c[side].trueY] == 0 do
				start.c[side].trueY = (start.c[side].trueY % numberOfRows) + 1
			end
			start.c[side].trueX = hoverCharacters[side][start.c[side].trueY]
			if f_num(numberOfRows, 0) > 1 then
				slideVer[side] = 1
				slideTimeVer[side] = carousel["slide"]['time']
			end
			moved = true
		elseif getInput({cmd}, motif.select_info.cell.right.key) or dir == 'F' then
			local rowY = start.c[side].trueY
			start.c[side].trueX = ((start.c[side].trueX) % charsPerRow[rowY] - 1) + 2
			hoverCharacters[side][rowY] = start.c[side].trueX
			if f_num(charsPerRow[rowY], 0) > 1 then
				slideHor[side] = 1
				slideTimeHor[side] = carousel["slide"]['time']
			end
			moved = true
		elseif getInput({cmd}, motif.select_info.cell.left.key) or dir == 'B' then
			local rowY = start.c[side].trueY
			start.c[side].trueX = ((start.c[side].trueX - 2) % charsPerRow[rowY]) + 1
			hoverCharacters[side][rowY] = start.c[side].trueX		
			if f_num(charsPerRow[rowY], 0) > 1 then
				slideHor[side] = -1
				slideTimeHor[side] = carousel["slide"]['time']
			end
			moved = true
		end
		if moved == true then
			sndPlay(motif.Snd, snd[1], snd[2])
		end
		-- The engine only calls updateDrawList while this flag is set, so it has to
		-- stay on for as long as this function runs -- a key press, a slide or the
		-- per-frame poll all have to reach updateDrawList.  The rebuild itself is
		-- filtered there by f_carSig, which ignores the flag and only rebuilds when
		-- something the fan is drawn from actually changed.
		start.needUpdateDrawList = true
		testVariable = newGrid[start.c[side].trueY][charsInRow[start.c[side].trueY][start.c[side].trueX]].cell
		return (testVariable % motif.select_info.columns ), math.floor(testVariable / motif.select_info.columns)
	end

	-- Everything the fan is built from, flattened into one comparable string.
	-- Reading ~a hundred numbers is far cheaper than rebuilding two hundred items,
	-- and it covers the live table the panel patches in place: position, counts,
	-- the per-line widths, the cursor, the slide timers and the general scales.
	-- The projection generation catches edits to the cell.*-N table itself, the
	-- cell table's identity catches a whole-table swap, and the ready-portrait
	-- count catches the lazy cell materialization that happens between frames.
	-- Select.def `slot` blocks hold several characters in one cell; cycling the
	-- active one changes what the engine resolves for that cell without moving
	-- the cursor.  Fold every multi-char slot into one number so the cached fan
	-- is rebuilt the moment one of them changes.
	local function f_carSlotSig()
		local sig = 0
		if type(main) ~= "table" or type(main.t_selGrid) ~= "table" then return sig end
		for i = 1, #main.t_selGrid do
			local g = main.t_selGrid[i]
			if type(g) == "table" and type(g.chars) == "table" and #g.chars > 1 then
				sig = sig + (tonumber(g.slot) or 1) * i
			end
		end
		return sig
	end

	local function f_carSig(proj)
		local t = {}
		local function put(v)
			t[#t + 1] = tostring(v)
		end
		put(proj and 1 or 0)
		put(f_carSlotSig())
		put((type(getCellProjGen) == "function") and getCellProjGen() or 0)
		-- Identity of the cell table itself: the panel can swap the whole table
		-- (theme switch) without bumping the generation of the old one.
		local si = motif.select_info
		put(tostring(si and si.cell))
		-- Portraits are materialized lazily.  Scanning the whole roster every
		-- frame cost more than the rebuild it was meant to trigger, so the
		-- count is refreshed every ~15 frames and reused in between.
		if carKeep.readyTick == nil then
			local ready = 0
			if type(main.t_selChars) == "table" then
				for i = 1, #main.t_selChars do
					local ch = main.t_selChars[i]
					if type(ch) == "table" and ch.cell_data_ready then
						ready = ready + 1
					end
				end
			end
			carKeep.ready = ready
			carKeep.readyTick = carKeep.tick or 0
		end
		put(carKeep.ready or 0)
		put(numberOfRows or 0)
		for side = 1, 2 do
			local s = f_carSide(side)
			local m = s['main'] or {}
			local up = s['up'] or {}
			local dn = s['down'] or {}
			local p = m['pos']
			local upR = f_num(up['rows'], 0)
			local dnR = f_num(dn['rows'], 0)
			put(f_num(p and p[1], 0)); put(f_num(p and p[2], 0))
			put(f_num(m['left'], 0)); put(f_num(m['right'], 0))
			put(upR); put(dnR)
			put(tostring(m['center']))
			-- projcol pins the no-skew column the fan turns around; without it
			-- in the signature a projcol edit would not force a fan rebuild and
			-- the two players could keep drawing with different anchor columns.
			put(f_num(m['projcol'], f_num(m['left'], 0)))
			for n = 1, math.max(upR, dnR) do
				put(carouselLineCols(side, 'up', 'left', n))
				put(carouselLineCols(side, 'up', 'right', n))
				put(carouselLineCols(side, 'down', 'left', n))
				put(carouselLineCols(side, 'down', 'right', n))
			end
			local c = (type(start.c) == 'table') and start.c[side] or nil
			local ty = c and c.trueY or 0
			put(c and c.trueX or 0); put(ty)
			-- The highlighted char drives the cursor's own portrait/face draws.
			put(tostring(c and c.selRef))
			put(hoverCharacters[side] and hoverCharacters[side][ty] or 0)
			put(slideTimeHor[side] or 0); put(slideTimeVer[side] or 0)
			put(slideHor[side] or 0); put(slideVer[side] or 0)
			local pp = (type(start.p) == 'table') and start.p[side] or nil
			put((pp and pp.selEnd == true) and 1 or 0)
			put((pp and pp.teamEnd == true) and 1 or 0)
		end
		for k = 1, 4 do
			put(spacing[k] and spacing[k][1] or 0)
			put(spacing[k] and spacing[k][2] or 0)
		end
		local cur = f_carCursor() or {}
		put(tostring(cur['visible'])); put(tostring(cur['slide']))
		put(tostring(carousel['hideoncompleteselection']))
		local g = f_carGeneral() or {}
		local gp = (type(g['portrait']) == 'table') and g['portrait'] or {}
		local gpPos = gp['pos']
		put(tostring(g['bend']))
		put(tostring(g['vcomp']))
		put(tostring(gp['scale']))
		put(tostring((type(g['bg']) == 'table') and g['bg']['scale'] or nil))
		-- RANDOM cell scale and nudge are applied when the list is built, so
		-- they must invalidate the cache too (a panel edit has to show up).
		local grnd = (type(g['random']) == 'table') and g['random'] or nil
		put(tostring(grnd and grnd['scale'] or nil))
		local grp = grnd and grnd['pos'] or nil
		put(tostring(grp and grp[1] or nil))
		put(tostring(grp and grp[2] or nil))
		put(tostring(grp and grp[3] or nil))
		put(tostring(grp and grp[4] or nil))
		put(tostring(gpPos and gpPos[1] or nil))
		put(tostring(gpPos and gpPos[2] or nil))
		-- General spacing affects flat/projected steps; include it so edits
		-- invalidate the cached draw list.
		put(f_num(g['spacing'], 0))
		-- Cell Size must invalidate the cache: with Projection OFF the flat
		-- cross is laid out from sizeX/sizeY + Gap, and without these in the
		-- signature a Cell Size edit left the previous draw list in place.
		local cs = type(g['cellSize']) == 'table' and g['cellSize'] or nil
		put(f_num(cs and cs[1], 0)); put(f_num(cs and cs[2], 0))
		put(tostring(main.cpuSide and main.cpuSide[2]))
		put(tostring(main.coop))
		return table.concat(t, ",")
	end

	-- Everything a slot's cached layout is computed from (see f_drawCell): the
	-- projection generation and cell table, the step vectors (cell size, general
	-- spacing and the gaps are all folded into `spacing`), the bend, the
	-- localcoord, the pack's select y and, per side, the numbers the hinge and
	-- the slot anchor read.  It leaves out the slide terms, the cursor and the
	-- roster on purpose: those change every frame of a slide and never move a slot.
	function carXf:layoutKey(proj)
		local parts = {}
		parts[#parts + 1] = proj and "1" or "0"
		parts[#parts + 1] = tostring((type(getCellProjGen) == "function") and getCellProjGen() or 0)
		local selectInfo = motif.select_info
		parts[#parts + 1] = tostring(selectInfo and selectInfo.cell)
		local sizeX, sizeY = f_cellSize()
		parts[#parts + 1] = tostring(sizeX)
		parts[#parts + 1] = tostring(sizeY)
		local general = f_carGeneral()
		parts[#parts + 1] = tostring(type(general) == "table" and f_num(general.spacing, 0) or 0)
		parts[#parts + 1] = tostring(type(general) == "table" and general.bend or nil)
		for stepIndex = 1, 4 do
			local step = spacing[stepIndex]
			parts[#parts + 1] = tostring(step and step[1] or 0)
			parts[#parts + 1] = tostring(step and step[2] or 0)
		end
		local localcoord = (type(motif) == "table" and type(motif.info) == "table") and motif.info.localcoord or nil
		parts[#parts + 1] = tostring(localcoord and localcoord[1])
		parts[#parts + 1] = tostring(localcoord and localcoord[2])
		parts[#parts + 1] = tostring(f_packPosY())
		for side = 1, 2 do
			local sideTable = f_carSide(side)
			local mainTable = sideTable['main'] or {}
			local mainPos = mainTable['pos']
			parts[#parts + 1] = tostring(mainPos and mainPos[1])
			parts[#parts + 1] = tostring(mainTable['projcol'])
			parts[#parts + 1] = tostring(mainTable['left'])
			parts[#parts + 1] = tostring(mainTable['center'])
			parts[#parts + 1] = tostring(sideTable['up'] and sideTable['up']['rows'])
			parts[#parts + 1] = tostring(sideTable['down'] and sideTable['down']['rows'])
		end
		return table.concat(parts, ",")
	end

	function start.updateDrawList()
		projMemo = nil
		-- per-frame memo (cell size, projection generation, hinge, native row
		-- y, vertical-compensation constants): none of it can change inside a
		-- frame, and a projected frame used to re-resolve all of it per cell
		if carXf ~= nil then carXf.frameMemo = nil end
		local profT0 = PROFILE_DRAW and os.clock() or nil
		for side = 1, 2 do
			for member = 1, 4 do
				if start.p[side].t_selected[member] ~= nil then
					start.p[side].t_selected[member].cursor[1] = 1
					start.p[side].t_selected[member].cursor[2] = 1
				end
			end
		end
		-- The projected draws leave the fan numbers on the shared animations and the
		-- flat ones never write them, so the frame Cell Projection goes OFF hands the
		-- motif base values back once.
		local proj = f_projOn()
		f_fillSpacing()
		-- A slot cycle changes which character a cell resolves to.  newGrid
		-- holds copies made at init, so refresh them before the fan is rebuilt
		-- from those copies (f_carSig also carries the slot state).
		local slotSig = f_carSlotSig()
		if carKeep.slotSig ~= slotSig then
			carKeep.slotSig = slotSig
			local selFn = rawget(_G, "selectConfigRawSelGrid")
			if type(selFn) ~= "function" then selFn = start.f_selGrid end
			if type(selFn) == "function" and type(newGrid) == "table" then
				for _, row in ipairs(newGrid) do
					for _, t in ipairs(row) do
						local raw = tonumber(t.cell)
						if raw ~= nil then
							local c = selFn(raw + 1)
							if type(c) == "table" and c.char ~= nil then
								t.char, t.char_ref = c.char, c.char_ref
								t.hidden, t.skip = c.hidden, c.skip
							end
						end
					end
				end
			end
		end
		-- Cursor scale is applied at draw time; avoid mutating motif cursor base
		-- scale to prevent double-application/compounding across style switches.
		-- The slide timers advance before the comparison, so every frame of a
		-- slide produces a different signature (and therefore a rebuild); once
		-- they reach zero the list is stable again.  They used to be decremented
		-- inside the per-side draw block, which left a hidden side's timer frozen
		-- and would have forced a rebuild every frame.
		carKeep.tick = (carKeep.tick or 0) + 1
		-- Refresh the portrait-ready count on a slow cadence (see f_carSig).
		if (carKeep.tick % 15) == 1 then carKeep.readyTick = nil end
		for side = 1, 2 do
			if (slideTimeHor[side] or 0) > 0 then
				slideTimeHor[side] = slideTimeHor[side] - 1
			end
			if (slideTimeVer[side] or 0) > 0 then
				slideTimeVer[side] = slideTimeVer[side] - 1
			end
		end
		-- No periodic force-rebuild: with Cell Projection ON a full fan rebuild
		-- is expensive (~hundreds of items) and a forced one every second was a
		-- visible hitch.  f_carSig already covers movement, slide timers, panel
		-- edits (getCellProjGen) and portrait readiness.
		local sig = f_carSig(proj)
		if carKeep.list ~= nil and carKeep.sig == sig then
			return carKeep.list
		end
		if carProjWasOn ~= false and proj == false then f_resetFlatSets() end
		carProjWasOn = proj
		local layoutKey = carXf:layoutKey(proj)
		if carXf.slotLayoutKey ~= layoutKey or carXf.slotLayouts == nil then
			carXf.slotLayoutKey = layoutKey
			carXf.slotLayouts = {}
		end
		drawList = {}
		for side = 1, 2 do
			local CS = f_carSide(side)
			local pos = (type(CS['main']) == 'table') and CS['main']['pos'] or nil
			if pos ~= nil then
				if start.p[side].teamEnd == true and (((start.p[side].selEnd == false) and (start.p[side].teamEnd == true)) or (carousel["hideoncompleteselection"] == false)) and (((start.p[1].selEnd and main.cpuSide[2]) or side == 1) or main.cpuSide[2] == false) then
					local px, py = f_num(pos[1], 0), f_num(pos[2], 0)
					local SLD = f_carSlide()
					local slideT = f_num(SLD['time'], 1)
					-- The cross's own step vectors, read once per side: the flat
					-- positions and the slide animation are built on top of them, and
					-- f_projXY takes exactly these steps back out when it lays the
					-- cells over the motif's per-cell spacing.
					local sizeX, sizeY = f_cellSize()
					-- Gap is ADDED to the orthogonal cell-size step.  Using
					-- sizeX on the up/down vectors (and sizeY on left/right)
					-- was what put every slot on a diagonal when gaps were 0:
					-- each "up" step also moved right by sizeX.
					--   up    = (gapX,      -(sizeY + gSpacing) + gapY)
					--   down  = (gapX,       (sizeY + gSpacing) + gapY)
					--   left  = (-(sizeX + gSpacing) + gapX, gapY)
					--   right = ( (sizeX + gSpacing) + gapX, gapY)
					local sp = f_carSpacing()
					local g = f_carGeneral()
					local gSpacing = (type(g) == "table") and f_num(g.spacing, 0) or 0
					local stepX = sizeX + gSpacing
					local stepY = sizeY + gSpacing
					local function gapVal(dir, comp)
						local v = type(sp) == "table" and sp[dir] or nil
						if type(v) == "table" then return f_num(v[comp], 0) end
						return 0
					end
					local gux, guy = gapVal("up", 1), gapVal("up", 2)
					local gdx, gdy = gapVal("down", 1), gapVal("down", 2)
					local glx, gly = gapVal("left", 1), gapVal("left", 2)
					local grx, gry = gapVal("right", 1), gapVal("right", 2)
					local ux, uy = gux, -stepY + guy
					local dx, dy = gdx,  stepY + gdy
					local lx, ly = -stepX + glx, gly
					local rx, ry =  stepX + grx, gry
					local vSlide = slideVer[side] * (dy / slideT * slideTimeVer[side])
					local hSlide = slideHor[side] * (rx / slideT * slideTimeHor[side])
					-- Vertical row changes must slide every column (all arms/rows)
					-- together, including with Cell Projection ON where projected
					-- positions are recomputed per slot.
					local aSlide = vSlide
					--vertical showcase
					-- Draw order. Cell Projection ON follows the engine's own grid: rows are painted
					-- top to bottom, so a lower row covers the bottom edge of the row above it (the
					-- projected cells are larger than the gap the pack leaves between the top rows).
					-- That means: upper arm from the farthest row to the nearest, then the cursor's
					-- own row, then the lower arm from the nearest row to the farthest. OFF keeps the
					-- old order (up, down, row) because the flat cross never overlaps.
					-- the cursor pass reads the main cell's position, so it is computed up here
					local mx, my = px + hSlide, py + vSlide
					local passes = passesFlat
					local upFirst, upLast, upStep = 1, f_num(CS['up']['rows'], 0), 1
					if proj then passes = passesProj end
					-- Avoid repeating the same roster row when fewer distinct rows
					-- exist than configured (e.g. 1 char, many rows).
					local maxExtraRows = math.max(0, f_num(numberOfRows, 0) - 1)
					local upRowsCount = math.min(f_num(CS['up']['rows'], 0), maxExtraRows)
					local downRowsCount = math.min(f_num(CS['down']['rows'], 0), maxExtraRows)
					if proj then upFirst, upLast, upStep = upRowsCount, 1, -1 else upFirst, upLast, upStep = 1, upRowsCount, 1 end
					-- Never draw the same roster cell twice in a frame. Prefer the
					-- main row (dRow==0) so slots stay aligned with the cursor.
					-- If a cell was already drawn in an extra row, allow drawing it
					-- once in the main row (keeps alignment; at most one extra copy)
					-- and then block all further draws of it.
					-- With fillline ON a line repeats its own characters on purpose,
					-- so that dedupe has to be skipped there (each repeat sits in a
					-- different slot: it is the same character drawn again, not a
					-- second copy of the roster cell).
					local fillLine = f_fillLineChars()
					local drawn = {} -- [cell] = 'main' | 'extra'
					local function drawOnce(side, dRow, dCol, t, x, y)
						if fillLine then
							f_drawCell(side, dRow, dCol, t, x, y)
							return
						end
						local k = (type(t) == 'table') and t.cell or nil
						if k ~= nil then
							local st = drawn[k]
							if st == 'main' then return end
							if st == 'extra' then
								if dRow == 0 then
									drawn[k] = 'main'
									f_drawCell(side, dRow, dCol, t, x, y)
								end
								return
							end
							drawn[k] = (dRow == 0) and 'main' or 'extra'
						end
						f_drawCell(side, dRow, dCol, t, x, y)
					end
					for _, pass in ipairs(passes) do
					if pass == 'up' then
						for n = upFirst, upLast, upStep do
							local rIdx = charsRows[((start.c[side].trueY - n - 1) % numberOfRows) + 1]
							-- the row that wraps back to the cursor's row is that same
							-- row: it slides with it instead of standing still
							local rowSlide = (rIdx == start.c[side].trueY) and hSlide or 0
							local x = px + (ux * n) + rowSlide
							local y = py + (uy * n) + vSlide
							local t = newGrid[rIdx][charsInRow[rIdx][hoverCharacters[side][rIdx]]]
							drawOnce(side, -n, 0, t, x, y)
							for h = 1, carouselLineCols(side, 'up', 'right', n) do
								if charsPerRow[rIdx] > 0 and (fillLine or charsPerRow[rIdx] > h) then
									local t2 = newGrid[rIdx][charsInRow[rIdx][((hoverCharacters[side][rIdx] + h - 1) % charsPerRow[rIdx]) + 1]]
									drawOnce(side, -n, h, t2,
										px + (ux * n) + rowSlide + (rx * h),
										py + (uy * n) + (ry * h) + aSlide
									)
								end
							end
							for h = 1, carouselLineCols(side, 'up', 'left', n) do
								if charsPerRow[rIdx] > 0 and (fillLine or charsPerRow[rIdx] > h) then
									local t2 = newGrid[rIdx][charsInRow[rIdx][((hoverCharacters[side][rIdx] - h - 1) % charsPerRow[rIdx]) + 1]]
									drawOnce(side, -n, -h, t2,
										px + (ux * n) + rowSlide + (lx * h),
										py + (uy * n) + (ly * h) + aSlide
									)
								end
							end
						end
					end
					if pass == 'down' then
						for n = 1, downRowsCount do
							local rIdx = charsRows[((start.c[side].trueY + n - 1) % numberOfRows) + 1]
							-- same as the rows above: a wrapped row is the cursor's
							-- own row, so it slides with it
							local rowSlide = (rIdx == start.c[side].trueY) and hSlide or 0
							local t = newGrid[rIdx][charsInRow[rIdx][hoverCharacters[side][rIdx]]]
							drawOnce(side, n, 0, t, px + (dx * n) + rowSlide, py + (dy * n) + vSlide)
							for h = 1, carouselLineCols(side, 'down', 'right', n) do
								if charsPerRow[rIdx] > 0 and (fillLine or charsPerRow[rIdx] > h) then
									local t2 = newGrid[rIdx][charsInRow[rIdx][((hoverCharacters[side][rIdx] + h - 1) % charsPerRow[rIdx]) + 1]]
									drawOnce(side, n, h, t2,
										px + (dx * n) + rowSlide + (rx * h),
										py + (dy * n) + (ry * h) + aSlide
									)
								end
							end
							for h = 1, carouselLineCols(side, 'down', 'left', n) do
								if charsPerRow[rIdx] > 0 and (fillLine or charsPerRow[rIdx] > h) then
									local t2 = newGrid[rIdx][charsInRow[rIdx][((hoverCharacters[side][rIdx] - h - 1) % charsPerRow[rIdx]) + 1]]
									drawOnce(side, n, -h, t2,
										px + (dx * n) + rowSlide + (lx * h),
										py + (dy * n) + (ly * h) + aSlide
									)
								end
							end
						end
					end
					if pass == 'row' then
						--=================================================================================
						--=================================================================================
						--=================================================================================
						--=================================================================================
						--horizontal displays
						for n = 1, f_num(CS['main']['right'], 0) do
							if charsPerRow[start.c[side].trueY] > 0
							   and (fillLine or charsPerRow[start.c[side].trueY] > n) then
								local t = newGrid[start.c[side].trueY][charsInRow[start.c[side].trueY][((start.c[side].trueX + n - 1) % charsPerRow[start.c[side].trueY]) + 1]]
								drawOnce(side, 0, n, t, px + (rx * n) + hSlide, py + (ry * n) + aSlide)
							end
						end
						for n = 1, f_num(CS['main']['left'], 0) do
							if charsPerRow[start.c[side].trueY] > 0
							   and (fillLine or charsPerRow[start.c[side].trueY] > n) then
								local t = newGrid[start.c[side].trueY][charsInRow[start.c[side].trueY][((start.c[side].trueX - n - 1) % charsPerRow[start.c[side].trueY]) + 1]]
								drawOnce(side, 0, -n, t, px + (lx * n) + hSlide, py + (ly * n) + aSlide)
							end
						end
						--=================================================================================
						--=================================================================================
						--=================================================================================
						--=================================================================================
						--main display
						local t = newGrid[start.c[side].trueY][charsInRow[start.c[side].trueY][((start.c[side].trueX - 1) % charsPerRow[start.c[side].trueY]) + 1]]
						drawOnce(side, 0, 0, t, mx, my)

					end
					if pass == 'cursor' then
						local CUR = f_carCursor()
						local params = motif.select_info['p' .. side].cursor['active'].default
						local a = params.AnimData

						if a ~= nil and CUR['visible'] then
							local cx, cy = px, py
							if CUR['slide'] then
								cx, cy = mx, my
							end
							local e = nil
							local bend = 0
							local refDYc = nil
							if proj then
								-- the icon sits on the selected cell, so it wears
								-- that cell's own projection
								local tc, tr = f_projSlot(side, 0, 0)
								e = carXf:get(tc, tr)
								if e ~= nil then
									local axx = f_anchorXY(side)
									local sizeX = f_cellSize()
									local mid = f_carHinge(side)
									cx, cy = f_projXY(side, 0, 0, cx, cy, e)
									bend = carXf:shear(e, params, axx, mid, sizeX)
									refDYc = f_refDY(tc, tr, cy)
								end
							end
							local fsx, fsy
							if proj then
								fsx, fsy = f_scaleOf(params, e, 1, 1)
							else
								-- OFF: the pack's cursor pair is not read; the panel's
								-- Cursor scale is the whole base, both axes.
								fsx, fsy = 1, 1
							end
							local csx, csy = f_generalScale('cursor')
							-- same localcoord conversion as the portraits
							local cnorm = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
							if cnorm > 0 and cnorm ~= 1 then
								csx, csy = csx * cnorm, csy * cnorm
							end
							fsx, fsy = fsx * csx, fsy * csy
							if refDYc ~= nil and e ~= nil then
								fsy = fsy * f_vertComp(cy, refDYc,
									f_num(e.xangle, f_num(params.xangle, 0)),
									f_num(e.focal, f_num(params.focallength, 0)),
									f_projVal(e.projection, f_projVal(params.projection, 0)))
							end
							-- per-player fine X nudge from [p1]/[p2] cursor.pos.x.
							-- Apply AFTER f_projXY (projection ON peels the flat
							-- step off x) and read the host's def, which the
							-- panel updates live, not this module's stale copy.
							if proj and type(selectConfigCarCursorNudge) == "function" then
								cx = cx + f_num(selectConfigCarCursorNudge(side), 0)
							end
							f_pushItem(a, cx, cy, e, params, bend, fsx, fsy)
						end
					end
					end
				end
			end
		end

		-- The engine calls batchDraw on the returned list (same contract as
		-- native's safeUpdateDrawList) and updates the anims itself.
		-- Calling batchDraw here too draws every item twice per frame; that
		-- was the ~20ms reading in select_slide_debug.log and the visible
		-- overlap (shared anim handles fighting across the two passes).
			

		carKeep.sig = sig
		carKeep.list = drawList
		return drawList
	end

	-- Nightly renamed the per-frame list builder to f_updateDrawList and calls
	-- it inside start.f_selectScreen; without this alias the engine never asks
	-- the carousel for its list and paints the native grid instead, so the fan
	-- only showed up in the panel preview (which calls updateDrawList itself).
	start.f_updateDrawList = start.updateDrawList

	--return true if the slot was selected, update newGrid
	function start.f_slotSelected(cell, side, cmd, player, x, y)
		if type(selectConfigSlotCycle) ~= "function" then
			return false, false
		end
		local rawReader = rawget(_G, "selectConfigRawSelGrid")
		if type(rawReader) ~= "function" then rawReader = start.f_selGrid end
		local selected, changed = selectConfigSlotCycle(cell, side, cmd, player, rawReader)
		if changed then
			-- the fan reads newGrid, not main.t_selGrid: put the character the
			-- slot now points at in the cell the cursor is on
			local entry = start.f_selGrid(cell)
			local c = start.c[side]
			local tY = c and c.trueY
			local tX = c and c.trueX
			local per = tY ~= nil and charsPerRow[tY] or nil
			if type(entry) == "table" and tY ~= nil and tX ~= nil
			   and type(newGrid) == "table" and type(newGrid[tY]) == "table"
			   and type(charsInRow[tY]) == "table"
			   and type(per) == "number" and per > 0 then
				local box = newGrid[tY][charsInRow[tY][((tX - 1) % per) + 1]]
				if box ~= nil then
					box.char, box.char_ref, box.hidden, box.skip =
						entry.char, entry.char_ref, entry.hidden, entry.skip
				end
			end
			start.needUpdateDrawList = true
		end
		return selected, changed
	end
	function start.f_drawCursor(pn, x, y, param, done)
		for side = 1, 2 do
			for member = 1, 4 do
				if start.p[side].t_selected[member] ~= nil then
					start.p[side].t_selected[member].cursor[1] = 1
					start.p[side].t_selected[member].cursor[2] = 1
					start.p[side].t_cursor[member].x = 1
					start.p[side].t_cursor[member].y = 1
				end
			end
		end
	end

	charSelectInitalize()
end

if enableStageSelect then
	
	NumStages = {}
	NumStages[1] = 5
	NumStages[2] = 5
	NumStages[3] = 3
	NumStages[4] = 1
	NumStages[5] = 5
	--NumStages[3] = 4
	--NumStages[4] = 4
	--NumStages[4] = 3
	--NumStages[5] = 3
	--NumStages[6] = 3
	motif.select_info.stage_fp_slide_time = carousel['stage']['slide']['time']
	backupPos = motif.select_info.stage.pos
	motif.select_info.stage.pos= {-10000, 0}
	backupStageBG = motif.select_info.stage_portrait_bg_data
	motif.select_info.stage_portrait_bg_data = nil
	--txt_selStage = main.f_createTextImg(motif.select_info, 'stage_active')
	stageActiveType = 'stage_active'
	stageActiveCount = 0
	StartNumbers = {}
	hoverStages = {}
	x = 0
	totalRows = 0
	for i, stagesNumber in ipairs(NumStages) do
		StartNumbers[i] = x
		hoverStages[i] = x + 1
		totalRows = totalRows + 1
		x = x + stagesNumber
	end
	currentStageRow = 0
	stageSlideHor = 0
	stageSlideVer = 0
	slideHorDir = 0
	slideVerDir = 0
	if motif.select_info.stage_spacing == nil then
		motif.select_info.stage_spacing = {}
		for i = 1, 2 do
			motif.select_info.stage_spacing[i] = 0
		end
	end
	
	stageListNo = 0
	if motif.select_info.stage_fp_slide_time == nil then
		motif.select_info.stage_fp_slide_time = 1
	end
	--;===========================================================
	--; STAGE MENU
	--;===========================================================
	function start.f_stageMenu()
		if timerSelect == -1 then
			stageEnd = true
			return
		elseif getInput({1}, motif.select_info.cell.left.key) or dir == 'B' then
			if currentStageRow ~= 0 then
				sndPlay(motif.Snd, motif.select_info.stage.move.snd[1], motif.select_info.stage.move.snd[2])
				stageListNo = ((stageListNo - 2 - StartNumbers[currentStageRow]) % (NumStages[currentStageRow])) + 1 + StartNumbers[currentStageRow]
				slideHorDir = -1
				stageSlideHor = motif.select_info.stage_fp_slide_time
				hoverStages[currentStageRow] = stageListNo
			end
		elseif getInput({1}, motif.select_info.cell.right.key) or dir == 'F' then
			if currentStageRow ~= 0 then
				sndPlay(motif.Snd, motif.select_info.stage.move.snd[1], motif.select_info.stage.move.snd[2])
				stageListNo = ((stageListNo - StartNumbers[currentStageRow]) % (NumStages[currentStageRow])) + 1 + StartNumbers[currentStageRow]
				slideHorDir = 1
				stageSlideHor = motif.select_info.stage_fp_slide_time
				hoverStages[currentStageRow] = stageListNo
			end
		elseif getInput({1}, motif.select_info.cell.up.key) or dir == 'U' then
			sndPlay(motif.Snd, motif.select_info.stage.move.snd[1], motif.select_info.stage.move.snd[2])
			currentStageRow = currentStageRow - 1
			if currentStageRow == 0 then
				stageListNo = 0
			elseif currentStageRow == -1 then
				currentStageRow = totalRows
				stageListNo = hoverStages[currentStageRow]
			else
				stageListNo = hoverStages[currentStageRow]
			end
			slideVerDir = -1
			stageSlideVer = motif.select_info.stage_fp_slide_time
		elseif getInput({1}, motif.select_info.cell.down.key) or dir == 'D' then
			sndPlay(motif.Snd, motif.select_info.stage.move.snd[1], motif.select_info.stage.move.snd[2])
			currentStageRow = currentStageRow + 1
			if currentStageRow == totalRows + 1 then
				stageListNo = 0
				currentStageRow = 0
			else
				stageListNo = hoverStages[currentStageRow]
			end
			
			slideVerDir = 1
			stageSlideVer = motif.select_info.stage_fp_slide_time
		end
		if n ~= stageListNo and stageListNo > 0 then
			animReset(main.t_selStages[main.t_selectableStages[stageListNo]].anim_data)
			animUpdate(main.t_selStages[main.t_selectableStages[stageListNo]].anim_data)
		end
		
		--draw stage portrait background
		main.f_animPosDraw(motif.select_info.stage_portrait_bg_data)
		--draw stage portrait (random)
		if stageListNo == 0 then
			main.f_animPosDraw(
				motif.select_info.stage_portrait_random_data,
				(stageSlideHor / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['right'][1] * slideHorDir,
				(stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2] * slideVerDir
			)
		--draw stage portrait loaded from stage SFF
		else
			main.f_animPosDraw(
				main.t_selStages[main.t_selectableStages[stageListNo]].anim_data,
				(backupPos[1] + motif.select_info.stage.portrait.offset[1])  + ( (stageSlideHor / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['right'][1] * slideHorDir),
				(backupPos[2] + motif.select_info.stage.portrait.offset[2]) + ( (stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2] * slideVerDir)
			)
			for n = 1, carousel['stage']['main']['right'] or 0 do
				main.f_animPosDraw(
					main.t_selStages[main.t_selectableStages[((stageListNo + n - 1 - StartNumbers[currentStageRow]) % (NumStages[currentStageRow])) + 1 + StartNumbers[currentStageRow]]].anim_data,
					(backupPos[1] + motif.select_info.stage.portrait.offset[1] + (n * carousel['stage']['spacing']['right'][1]))  + ( (stageSlideHor / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['right'][1]* slideHorDir),
					backupPos[2] + motif.select_info.stage.portrait.offset[2]
				)
			end
			for n = 1, carousel['stage']['main']['left'] or 0 do
				main.f_animPosDraw(
					main.t_selStages[main.t_selectableStages[((stageListNo - n - 1 - StartNumbers[currentStageRow]) % (NumStages[currentStageRow])) + 1 + StartNumbers[currentStageRow]]].anim_data,
					(backupPos[1] + motif.select_info.stage.portrait.offset[1] - (n * carousel['stage']['spacing']['right'][1]))  + ( (stageSlideHor / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['right'][1]* slideHorDir),
					backupPos[2] + motif.select_info.stage.portrait.offset[2]
				)
			end
		end
		for n = 1, carousel['stage']['down']['rows'] or 0 do
			if currentStageRow + n > totalRows then
				if (currentStageRow + n) % (totalRows + 1) == 0 then
					main.f_animPosDraw(
						motif.select_info.stage_portrait_random_data,
						0,
						((n * carousel['stage']['spacing']['down'][2])) + ( (stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2]* slideVerDir)
					)
				else
					main.f_animPosDraw(
						main.t_selStages[main.t_selectableStages[hoverStages[(currentStageRow - n) % #NumStages + 1]]].anim_data,
						backupPos[1] + motif.select_info.stage.portrait.offset[1],
						(backupPos[2] + motif.select_info.stage.portrait.offset[2] + (n * carousel['stage']['spacing']['down'][2])) + ( (stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2]* slideVerDir)
					)
				end
			else
				main.f_animPosDraw(
					main.t_selStages[main.t_selectableStages[hoverStages[currentStageRow + n]]].anim_data,
					backupPos[1] + motif.select_info.stage.portrait.offset[1],
					(backupPos[2] + motif.select_info.stage.portrait.offset[2] + (n * carousel['stage']['spacing']['down'][2])) + ( (stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2]* slideVerDir)
				)
			end
		end
		for n = 1, carousel['stage']['up']['rows'] or 0 do
			if currentStageRow - n <= 0 then
				--print((currentStageRow - n) % (totalRows + 1))
				if (currentStageRow - n) % (totalRows + 1) == 0 then
					main.f_animPosDraw(
						motif.select_info.stage_portrait_random_data,
						0,
						(-(n * carousel['stage']['spacing']['down'][2])) + ( (stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2]* slideVerDir)
					)
				else
					main.f_animPosDraw(
						main.t_selStages[main.t_selectableStages[hoverStages[(currentStageRow - n) % #NumStages + 1]]].anim_data,
						backupPos[1] + motif.select_info.stage.portrait.offset[1],
						(backupPos[2] + motif.select_info.stage.portrait.offset[2] - (n * carousel['stage']['spacing']['down'][2])) + ( (stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2]* slideVerDir)
					)
				end
			else
				main.f_animPosDraw(
					main.t_selStages[main.t_selectableStages[hoverStages[currentStageRow - n]]].anim_data,
					backupPos[1] + motif.select_info.stage.portrait.offset[1],
					(backupPos[2] + motif.select_info.stage.portrait.offset[2] - (n * carousel['stage']['spacing']['down'][2])) + ( (stageSlideVer / motif.select_info.stage_fp_slide_time) * carousel['stage']['spacing']['down'][2]* slideVerDir)
				)
			end
		end
		--draw stage name
		local t_txt = {}
		if stageListNo == 0 then
			t_txt[1] = motif.select_info.stage.random.text
		else
			local t = motif.select_info.stage.text:gsub('%%i', tostring(stageListNo))
			t = t:gsub('\n', '\\n')
			t = t:gsub('%%s', main.t_selStages[main.t_selectableStages[stageListNo]].name)
			for i, c in ipairs(main.f_strsplit('\\n', t)) do --split string using "\n" delimiter
				t_txt[i] = c
			end
		end
		if not stageEnd then
			if getInput({cmd}, 's') or timerSelect == -1 then
				sndPlay(motif.files.snd_data, motif.select_info.stage.done.snd[1], motif.select.info.stage.done.snd[2])
				stageActiveType = 'stage_done'
				stageEnd = true
			else
				if stageActiveType == 'stage_active' then
					stageActiveType = 'stage_active2'
				else
					stageActiveType = 'stage_active'
				end
				stageActiveCount = 0
			end
		end
		if stageSlideHor > 0 then
			stageSlideHor = stageSlideHor - 1
		end
		if stageSlideVer > 0 then
			stageSlideVer = stageSlideVer - 1
		end
	end
	
	--sets stage
	function start.f_setStage(num, assigned)
		if main.stageMenu then
			num = main.t_selectableStages[stageListNo]
			if stageListNo == 0 then
				num = main.t_selectableStages[math.random(1, #main.t_selectableStages)]
				stageListNo = num -- comment out to randomize stage after each fight in survival mode, when random stage is chosen
				stageRandom = true
			else
				num = main.t_selectableStages[stageListNo]
			end
			assigned = true
		end
		if not assigned then
			if main.charparam.stage and start.f_getCharData(start.p[2].t_selected[1].ref).stage ~= nil then --stage assigned as character param
				num = math.random(1, #start.f_getCharData(start.p[2].t_selected[1].ref).stage)
				num = start.f_getCharData(start.p[2].t_selected[1].ref).stage[num]
			elseif main.stageOrder and main.t_orderStages[start.f_getCharData(start.p[2].t_selected[1].ref).order] ~= nil then --stage assigned as stage order param
				num = math.random(1, #main.t_orderStages[start.f_getCharData(start.p[2].t_selected[1].ref).order])
				num = main.t_orderStages[start.f_getCharData(start.p[2].t_selected[1].ref).order][num]
			else --stage randomly selected
				num = main.t_includeStage[1][math.random(1, #main.t_includeStage[1])]
			end
		end
		selectStage(num)
		return num
	end
end
-- >>> END MODULE: carousel <<<
]=]

--[=[
-- >>> MODULE: sliding <<<
local function f_trim(s)
    return (tostring(s or ""):match("^%s*(.-)%s*$") or "")
end

local function f_boolVal(text, default)
    local t = f_trim(tostring(text or "")):lower()
    if t == "" then return default end
    return (t == "1" or t == "on" or t == "true" or t == "yes")
end

--; ============================================================================
--; SelectOptions.lua loads this layout and owns the style switch, so
--; the engine autoload is ignored while that module sits next to this file.
--; Delete it and the file installs itself again exactly like before.
--; ============================================================================
if selectConfigLoaderActive ~= true then
	local okI, info = pcall(function() debug.getinfo(1, "S") end)
	local hostSrc = (okI and type(info) == "table" and info.source) or ""
	hostSrc = tostring(hostSrc):gsub("[\\/]", "/")
	if hostSrc:sub(1, 1) == "@" then hostSrc = hostSrc:sub(2) end
	local hostDir = hostSrc:match("^(.*/)[^/]*$") or "external/mods/SelectOptions/"
	local hostFile = io.open(hostDir .. "SelectOptions.lua", "r")
	if hostFile ~= nil then
		hostFile:close()
		return
	end
end

--; ============================================================
--; SLIDING SELECT LIST
--; ------------------------------------------------------------
--; The engine grid is a fixed block of rows: the cursor can only walk inside
--; it.  This style turns the roster into one dense list and draws, for each
--; active player, a window whose first cell sits at the main.pos of
--; [Sliding p1] / [Sliding p2].
--; The cursor walks inside the window like in the native grid; only when it
--; reaches the last visible edge does the list scroll, sliding the hidden
--; row/column in while the opposite one leaves.  down.rows + 1 is the window
--; height and main.left + 1 + main.right its width: both counts are the cells
--; beyond the anchor one, so a count of 0 leaves a single column/row visible.
--; main.left hangs columns to the LEFT of main.pos, which keeps its place on
--; screen while the pane grows sideways.
--;
--; [Sliding general] direction picks which edge scrolls:
--;   down  (default) the grid is exactly the window wide and hides ROWS: they
--;         appear as the cursor walks past the last visible row, never columns.
--;   right the grid is never taller than the window (down.rows + 1) and hides
--;         COLUMNS: they appear as the cursor walks past the last visible
--;         column, never rows.
--; [Sliding general] chars.order picks which way the roster is numbered:
--;   Left > Right (default) a whole row at a time, so the partial edge is the
--;         last row.
--;   Up > Down a whole column at a time, so the partial edge is the last
--;         column (and the "land on the last character" wrap rules follow it).
--; The width is written back into motif.select_info.columns, which is what the
--; engine uses to turn a cursor position into a cell index.
--;
--; "Dense" means cells without a character are not part of the list:
--; select.def "newline" lines, characters that failed to load and the empty
--; cells the engine pads the roster with.  cellToRaw maps a list position
--; back to the engine cell for start.f_selGrid / start.f_slotSelected.
--;
--; [Sliding general] holds the portrait/bg scale and the portrait offset inside
--; the cell.  They only touch the batchDraw items built here, so the native
--; select screen keeps its own values.
--;
--; Cell Projection follows the panel option, like the native grid: ON lets the
--; per-cell overrides in cell.*-N (xangle, angle, shear, projection,
--; focallength, scale) reach the cells and the cursor, and lays the pane out
--; with the same per-cell spacing/offset the engine's own grid uses; OFF draws
--; the flat layout on the plain size + cell.spacing pitch.  There is no extra
--; universal gap: every pane slot takes its numbers from the screenpack.
--; main.left and main.center ("Left/right around flat column") only mean
--; something with projection ON: a flat pane has no skew, so there is no
--; column to hinge on and no left count to hide.
--; ============================================================

slideTimeStart = 12
slideTimeSide = {slideTimeStart, slideTimeStart}
slideDirection = {{0, 0}, {0, 0}}
controllingPlayer = 1
numberOfRows = 0

-- per-side scroll window: the first visible row and column
local slideView = {{top = 0, left = 0}, {top = 0, left = 0}}

--; Diagnostic file logging -- disabled.
local function slog(msg) end

-- the engine's own resolvers, kept aside because start.f_selGrid becomes the
-- dense-cell wrapper the select screen calls.  The panel hands the pristine
-- snapshot over as selectConfigEngine, since a reload happens while a style is
-- installed and start.* would otherwise hold that style's wrappers.
local base = (type(selectConfigEngine) == "table") and selectConfigEngine or {}
local engineSelGrid = base.f_selGrid or start.f_selGrid
local engineSlotSelected = base.f_slotSelected or start.f_slotSelected

local cellToRaw = {}
-- per-side pane geometry used by the current frame (cursor placement)
local slideFrameSide = {nil, nil}
-- dense cell of the roster's last character, needed by the wrap rules when the
-- last column is the partial one (Up > Down)
local slideLast = {x = 0, y = 0}

--;===========================================================
--; PANE CONFIGURATION ([Sliding ...] in system.def)
--;===========================================================
sliding = {
	p1 = {main = {pos = {100, 200}, right = 4, left = 0, center = false, cellSize = {}}, down = {rows = 5}},
	p2 = {main = {pos = {676, 200}, right = 4, left = 0, center = false, cellSize = {}}, down = {rows = 5}},
	general = {portrait = {scale = 1, pos = {0, 0}}, random = {scale = {1, 1}}, bg = {scale = 1}, cellSize = {}, spacing = 0,
		cursor = {scale = 1}, direction = "down", charsorder = "Left > Right", showemptyboxes = true, moveoveremptyboxes = true},
	-- Cell Projection OFF reads this second set ([Sliding ... off]); every
	-- number is seeded from the ON set until its own row is edited
	p1Off = {main = {pos = {100, 200}, right = 4, cellSize = {}}, down = {rows = 5}},
	p2Off = {main = {pos = {676, 200}, right = 4, cellSize = {}}, down = {rows = 5}},
	generalOff = {portrait = {scale = 1, pos = {0, 0}}, random = {scale = {1, 1}}, bg = {scale = 1}, cellSize = {}, spacing = 0,
		cursor = {scale = 1}, direction = "down", charsorder = "Left > Right", showemptyboxes = true, moveoveremptyboxes = true},
}

local function f_num(v, default)
	local n = tonumber(v)
	if n == nil then return default end
	return n
end

local function f_positive(v, default)
	local n = tonumber(v)
	if n == nil or n <= 0 then return default end
	return n
end

-- Four-component position: P1 X, P1 Y, P2 X, P2 Y.  Each pane draws its own
-- RANDOM sprite, so the nudge of one player never moves the other's.
local function f_pos4(v, d1, d2, d3, d4)
	local out = {d1 or 0, d2 or 0, d3, d4}
	local i = 0
	for part in tostring(v or ""):gmatch("[^,]+") do
		i = i + 1
		if i <= 4 then
			local n = tonumber(f_trim(part))
			if n ~= nil then out[i] = n end
		end
	end
	out[3] = out[3] or out[1]
	out[4] = out[4] or out[2]
	return out
end

local function f_pos2(v, d1, d2)
	local a, b = nil, nil
	for part in tostring(v or ""):gmatch("[^,]+") do
		local n = tonumber(f_trim(part))
		if a == nil then
			a = n
		elseif b == nil then
			b = n
		else
			break
		end
	end
	return {a or d1, b or d2}
end

local function f_scale2(v, d1, d2)
	local a, b = nil, nil
	for part in tostring(v or ""):gmatch("[^,]+") do
		local n = tonumber(f_trim(part))
		if a == nil then
			a = n
		elseif b == nil then
			b = n
		else
			break
		end
	end
	if a == nil and b == nil then
		a, b = d1, d2
	elseif b == nil then
		b = a
	end
	if a == nil then a = d1 end
	if b == nil then b = (a ~= nil and a or d2) end
	if a ~= nil and a <= 0 then a = d1 end
	if b ~= nil and b <= 0 then b = d2 or a end
	if a == nil then a = 1 end
	if b == nil then b = a end
	return {a, b}
end

local SLIDING_SECTIONS = {
	["sliding p1"] = "p1",
	["sliding p2"] = "p2",
	["sliding general"] = "general",
	["sliding p1 off"] = "p1off",
	["sliding p2 off"] = "p2off",
	["sliding general off"] = "generaloff",
}

-- An ON/OFF key: the panel writes 1/0 and the file may hold any of the words the
-- engine accepts for a switch.  An empty value (no line at all) keeps whatever
-- the set already had, which is how the OFF set inherits from the ON one.
local function f_readSlidingDef()
	local dir = nil
	do
		local okI, info = pcall(function() debug.getinfo(1, "S") end)
		local src = (okI and type(info) == "table" and info.source) or ""
		src = tostring(src):gsub("[\\/]", "/")
		if src:sub(1, 1) == "@" then src = src:sub(2) end
		dir = src:match("^(.*/)[^/]*$")
	end
	local candidates = {}
	if dir ~= nil then candidates[#candidates + 1] = dir .. "system.def" end
	candidates[#candidates + 1] = "external/mods/SelectOptions/system.def"
	candidates[#candidates + 1] = "external/mods/system.def"
	local path = nil
	for _, candidate in ipairs(candidates) do
		local okO, h = pcall(io.open, candidate, "r")
		if okO and h ~= nil then
			h:close()
			path = candidate
			break
		end
	end
	if path == nil then return end

	local content = nil
	if type(main.f_fileRead) == "function" then
		local okR, data = pcall(function() return main.f_fileRead(path, "r", true) end)
		if okR then content = data end
	end
	if type(content) ~= "string" then
		local okO, h = pcall(io.open, path, "r")
		if okO and h ~= nil then
			content = h:read("*a")
			h:close()
		end
	end
	if type(content) ~= "string" then return end

	local raw = {p1 = {}, p2 = {}, general = {}, p1off = {}, p2off = {}, generaloff = {}}
	local section = nil
	for line in (content .. "\n"):gmatch("(.-)\r?\n") do
		local name = line:match("^%s*%[%s*([^%]]+)%s*%]")
		if name ~= nil then
			section = SLIDING_SECTIONS[f_trim(name):lower()]
		elseif section ~= nil and line:match("^%s*;") == nil then
			local key, value = line:match("^%s*([%w%.]+)%s*=%s*(.-)%s*$")
			if key ~= nil then
				raw[section][key:lower()] = f_trim((value or ""):gsub(";.*$", ""))
			end
		end
	end

	local function side(tableKey, offKey, dx, dy)
		local r = raw[tableKey]
		local cfg = sliding[tableKey]
		cfg.main.pos = f_pos2(r["main.pos"], dx, dy)
		cfg.main.right = math.max(0, math.floor(f_num(r["main.right"], cfg.main.right)))
		cfg.down.rows = math.max(0, math.floor(f_num(r["down.rows"], cfg.down.rows)))
		-- the left count and the flat-column hinge are projection-ON-only, so the
		-- OFF set holds no key for them and the pane ignores both while flat
		cfg.main.left = math.max(0, math.floor(f_num(r["main.left"], cfg.main.left)))
		cfg.main.center = f_boolVal(r["main.center"], cfg.main.center)
		-- the OFF set starts from the ON numbers (a plain toggle moves nothing
		-- until one of its own rows is edited) and then its own section wins
		local ro = raw[offKey]
		local off = sliding[tableKey .. "Off"]
		off.main.pos = f_pos2(ro["main.pos"], cfg.main.pos[1], cfg.main.pos[2])
		off.main.right = math.max(0, math.floor(f_num(ro["main.right"], cfg.main.right)))
		off.down.rows = math.max(0, math.floor(f_num(ro["down.rows"], cfg.down.rows)))
	end
	side("p1", "p1off", 100, 200)
	side("p2", "p2off", 676, 200)

	local g = sliding.general
	local r = raw.general
	g.portrait.scale = f_scale2(r["portrait.scale"], 1, 1)
	g.random.scale = f_scale2(r["random.scale"], 1, 1)
	g.random.pos = f_pos4(r["random.pos"], 0, 0, 0, 0)
	g.bg.scale = f_scale2(r["bg.scale"], 1, 1)
	g.portrait.pos = f_pos2(r["portrait.pos"], 0, 0)
	-- list growth: "down" hides rows (default), "right" hides columns
	local dir = f_trim(tostring(r["direction"] or "")):lower()
	g.direction = (dir == "right" or dir == "horizontal" or dir == "columns") and "right" or "down"
	-- roster order: a whole row at a time (default) or a whole column at a time.
	-- The option word is what the panel row stores, so it is kept verbatim.
	local ord = f_trim(tostring(r["chars.order"] or "")):lower()
	g.charsorder = (ord:find("up") or ord:find("vertical") or ord:find("column")) and "Up > Down" or "Left > Right"
	-- how hard the pane is bent around its own middle instead of around the centre
	-- of the screen: 1 matches the native fan, 0 leaves the engine's own
	-- perspective untouched and a negative value tips the fan the other way
	g.bend = tonumber(r["projection.bend"]) or 1
	g.showemptyboxes = f_boolVal(r["showemptyboxes"], true)
	g.moveoveremptyboxes = f_boolVal(r["moveoveremptyboxes"], true)
	if type(g.cursor) ~= "table" then g.cursor = {} end
	g.cursor.scale = f_scale2(r["cursor.scale"], 1, 1)
	g.spacing = tonumber(r["spacing"]) or 0
	if type(g.cellSize) ~= "table" then g.cellSize = {} end
	do
		local cs = f_pos2(r["cell.size"], nil, nil)
		if type(cs) == "table" then
			g.cellSize[1] = cs[1]
			g.cellSize[2] = cs[2]
		end
	end

	local go = sliding.generalOff
	local ro = raw.generaloff
	local gps = g.portrait.scale or {1,1}
	local grs = g.random.scale or {1,1}
	local gbs = g.bg.scale or {1,1}
	local gcs = g.cursor.scale or {1,1}
	go.portrait.scale = f_scale2(ro["portrait.scale"], tonumber(gps[1]) or 1, tonumber(gps[2]) or tonumber(gps[1]) or 1)
	-- The RANDOM cell defaults to the same 1:1 base as the portraits.
	go.random.scale = f_scale2(ro["random.scale"], 1, 1)
	go.random.pos = f_pos4(ro["random.pos"], g.random.pos[1], g.random.pos[2],
		g.random.pos[3], g.random.pos[4])
	go.bg.scale = f_scale2(ro["bg.scale"], tonumber(gbs[1]) or 1, tonumber(gbs[2]) or tonumber(gbs[1]) or 1)
	go.portrait.pos = f_pos2(ro["portrait.pos"], g.portrait.pos[1], g.portrait.pos[2])
	go.showemptyboxes = f_boolVal(ro["showemptyboxes"], g.showemptyboxes)
	go.moveoveremptyboxes = f_boolVal(ro["moveoveremptyboxes"], g.moveoveremptyboxes)
	local dirOff = f_trim(tostring(ro["direction"] or "")):lower()
	go.direction = (dirOff == "") and g.direction
		or ((dirOff == "right" or dirOff == "horizontal" or dirOff == "columns") and "right" or "down")
	go.bend = tonumber(ro["projection.bend"]) or g.bend
	local ordOff = f_trim(tostring(ro["chars.order"] or "")):lower()
	go.charsorder = (ordOff == "") and g.charsorder
		or ((ordOff:find("up") or ordOff:find("vertical") or ordOff:find("column")) and "Up > Down" or "Left > Right")
	if type(go.cursor) ~= "table" then go.cursor = {} end
	go.cursor.scale = f_scale2(ro["cursor.scale"], tonumber(gcs[1]) or 1, tonumber(gcs[2]) or tonumber(gcs[1]) or 1)
	go.spacing = tonumber(ro["spacing"])
	if go.spacing == nil then go.spacing = g.spacing end
	if type(go.cellSize) ~= "table" then go.cellSize = {} end
	do
		local cs = f_pos2(ro["cell.size"], g.cellSize[1], g.cellSize[2])
		if type(cs) == "table" then
			go.cellSize[1] = cs[1]
			go.cellSize[2] = cs[2]
		end
	end
end

f_readSlidingDef()

-- Cell Projection is a host setting (the panel row edits it).  This chunk runs
-- in its own environment, so the host lends the current value as a closure; a
-- missing host (standalone file) keeps the native default, ON.
-- The pane builder asks for the flag several times per drawn cell (position,
-- step, item build), and every ask was a pcall into the host closure -- with
-- Cell Projection ON that alone was enough to make a full pane stutter.  One
-- answer per frame is enough; the three frame entry points below drop the memo.
local cellProjMemo = nil

local function f_cellProjection()
	-- No caching: cfg.cellProjection can be toggled at runtime (panel), and a
	-- stale memo made the sliding module read the ON config while the panel
	-- edited the OFF one (or vice versa), causing values such as "Right
	-- columns number" to appear to affect row spacing.
	local fn = selectConfigCellProjection
	local result = true
	if type(fn) == "function" then
		local ok, v = pcall(fn)
		result = (ok and v ~= false)
	end
	return result
end

-- Every editable value exists twice: the ON set ([Sliding ...]) and the OFF one
-- ([Sliding ... off]).  The pane and the draw read their numbers on every frame,
-- so the switch is made here instead of at load.
local function f_generalCfg()
	local g = f_cellProjection() and sliding.general or sliding.generalOff
	return type(g) == "table" and g or sliding.general
end

--;===========================================================
--; HELPERS
--;===========================================================
local function gridRows()
	local g = start.t_grid
	if g ~= nil and #g > 0 then return #g end
	if numberOfRows ~= nil and numberOfRows > 0 then return numberOfRows end
	return 0
end

local function f_sideCfg(side)
	local key = "p" .. side
	local cfg = f_cellProjection() and sliding[key] or sliding[key .. "Off"]
	if type(cfg) ~= "table" then cfg = sliding[key] end
	return cfg
end

local function f_sideAnchor(side)
	local cfg = f_sideCfg(side)
	local pos = cfg.main and cfg.main.pos
	return f_num(pos and pos[1], 0), f_num(pos and pos[2], 0)
end

local function f_paneShape(side)
	local cfg = f_sideCfg(side)
	-- The window only grows downwards from the selected row (main.pos is its
	-- top-left cell).  The columns hang on both sides of the anchor: main.right
	-- to the right of it and main.left to the left, so main.pos keeps its place
	-- while the pane grows sideways.  The left count is a projection-ON-only
	-- feature (the panel hides its row otherwise), so a flat pane never uses it.
	local left = 0
	if f_cellProjection() then
		left = math.max(0, math.floor(f_num(cfg.main and cfg.main.left, 0)))
	end
	return 0,
		math.max(0, math.floor(f_num(cfg.down and cfg.down.rows, 0))),
		left,
		math.max(0, math.floor(f_num(cfg.main and cfg.main.right, 0)))
end

-- Which way the list grows ([Sliding general] direction).  "down" hides rows:
-- the grid is exactly the pane wide.  "right" hides columns: the grid is kept
-- no taller than the pane, so the roster still reads left to right but the
-- extra columns scroll in as the cursor walks past the last visible one.
local function f_axis()
	local g = f_generalCfg()
	local d = tostring(g and g.direction or "down"):lower()
	if d == "right" or d == "horizontal" or d == "columns" then return "right" end
	return "down"
end

-- Which way the roster is numbered ([Sliding general] chars.order).  "left"
-- fills a whole row before starting the next one (the partial edge is the last
-- row); "up" fills a whole column before the next one (the partial edge is the
-- last column).
local function f_order()
	local g = f_generalCfg()
	local o = tostring(g and g.charsorder or "left"):lower()
	if o:find("up") or o:find("vertical") or o:find("column") then return "up" end
	return "left"
end

-- The grid width is written back into the motif because the engine derives the
-- flat cell index from it (f_gridCols decides the number).
local function f_setCols(cols)
	motif.select_info.columns = cols
end

local function f_cols()
	local c = math.floor(f_num(motif.select_info.columns, 0))
	if c < 1 then c = 1 end
	return c
end

-- visible rows/columns of one side's window
local function f_windowSize(side)
	local up, down, left, right = f_paneShape(side)
	return up + down + 1, left + right + 1
end

-- width the dense grid wants right now: the widest pane, nothing else.  The
-- motif's own count is deliberately NOT a floor: it made the grid wider than
-- the pane, leaving hidden columns on the right that the view only scrolled
-- sideways to reach.
local function f_wantCols()
	local cols = 1
	for s = 1, 2 do
		local _, w = f_windowSize(s)
		if w > cols then cols = w end
	end
	return cols
end

-- height of the shortest pane: "right" never hides a row, so the grid must not
-- be taller than this
local function f_wantRows()
	local rows = nil
	for s = 1, 2 do
		local h = f_windowSize(s)
		if rows == nil or h < rows then rows = h end
	end
	return math.max(1, rows or 1)
end

-- Columns the dense grid is built with.  "down" is exactly the widest pane.
-- "right" is one column per pane-full of characters, so the grid stays at most
-- as tall as the pane (no hidden rows) and the extra columns are the hidden
-- part.  The order only decides which cell comes next, never the grid shape.
local function f_gridCols(dense)
	if f_axis() ~= "right" then return f_wantCols() end
	return math.max(1, math.ceil(math.max(0, f_num(dense, 0)) / f_wantRows()))
end

local function f_clamp(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

-- Walk-then-scroll: the cursor moves freely inside the window; the window
-- follows only once it passes an edge, one step at a time.  Returns the
-- window displacement (0, +1 or -1) so the caller can animate a single row.
local function f_syncView(side, selX, selY)
	local view = slideView[side]
	local n = gridRows()
	local cols = f_cols()
	local h, w = f_windowSize(side)
	if n < 1 then n = 1 end
	local maxTop = math.max(0, n - h)
	local maxLeft = math.max(0, cols - w)
	local oldTop, oldLeft = view.top, view.left

	local top = oldTop
	if selY < top then
		top = selY
	elseif selY > top + h - 1 then
		top = selY - h + 1
	end
	view.top = f_clamp(top, 0, maxTop)

	local left = oldLeft
	if selX < left then
		left = selX
	elseif selX > left + w - 1 then
		left = selX - w + 1
	end
	view.left = f_clamp(left, 0, maxLeft)
	return view.top - oldTop, view.left - oldLeft
end

-- Cell size and the motif's own cell.spacing.  This plain pitch is what the
-- flat layout uses while Cell Projection is OFF and the seed of the dense grid
-- positions; there is no extra universal gap, every projected slot carries its
-- own numbers from the screenpack.
local function f_cellMetrics()
	-- Cell Size from the style's own general table (editable in the panel)
	-- takes precedence over the motif's cell.size; the motif is the fallback.
	-- Uses ON set when Cell Projection is ON, OFF set when OFF.
	-- Guard every index: gopher-lua aborts on some non-table indexes, and this
	-- is the same pattern that killed the carousel at boot.
	local g = f_generalCfg()
	local cellSize = nil
	if type(g) == "table" and type(g.cellSize) == "table" then
		cellSize = g.cellSize
	end
	local extraSpacing = 0
	if type(g) == "table" then extraSpacing = f_num(g.spacing, 0) end
	local cell = nil
	if type(motif) == "table" and type(motif.select_info) == "table"
	   and type(motif.select_info.cell) == "table" then
		cell = motif.select_info.cell
	end
	local sp = nil
	if type(cell) == "table" then sp = cell.spacing end
	local sx, sy = 0, 0
	if type(sp) == "table" then
		sx = f_num(sp[1], 0)
		sy = f_num(sp[2], sx)
	elseif type(sp) == "number" or type(sp) == "string" then
		local n = tonumber(sp)
		if n ~= nil then sx, sy = n, n end
	end
	sx = sx + extraSpacing
	sy = sy + extraSpacing
	local motifSize = nil
	if type(cell) == "table" and type(cell.size) == "table" then motifSize = cell.size end
	local sizeX = nil
	local sizeY = nil
	if type(cellSize) == "table" then
		sizeX = tonumber(cellSize[1])
		sizeY = tonumber(cellSize[2])
	end
	if sizeX == nil and type(motifSize) == "table" then sizeX = tonumber(motifSize[1]) end
	if sizeY == nil and type(motifSize) == "table" then sizeY = tonumber(motifSize[2]) end
	if sizeX == nil then sizeX = 40 end
	if sizeY == nil then sizeY = 40 end
	return sizeX, sizeY, sx, sy
end

local function f_panePitch()
	local sizeX, sizeY, sx, sy = f_cellMetrics()
	return sizeX + sx, sizeY + sy
end

local function f_clampSlot(slot, count)
	if count < 1 then return 0 end
	if slot < 0 then return 0 end
	if slot > count - 1 then return count - 1 end
	return slot
end

-- The motif's per-cell numbers come from getCellOverride, which builds four
-- concatenated keys ("col-row", "col-*", "*-row", "*-*") on every single call.
-- A projected pane is rebuilt from scratch every frame (its whole window times
-- two sides, and spacing/offset plus seven transforms for each of up to three
-- items per cell), so the lookups alone were allocating tens of thousands of
-- strings per second and the select screen dropped frames.  One memo per pane
-- slot, dropped as soon as the motif hands over a different cell table.
slideXf = {src = nil, gen = nil, map = {}, bend = nil, frame = 0}

function slideXf:get(tc, tr)
	local cell = (type(motif) == "table" and type(motif.select_info) == "table")
		and motif.select_info.cell or nil
	if cell == nil then return nil end
	local gen = (type(getCellProjGen) == "function") and getCellProjGen() or 0
	if self.src ~= cell or self.gen ~= gen then
		self.src = cell
		self.gen = gen
		self.map = {}
		self.bend = nil
	end
	local key = tr * 512 + tc
	local e = self.map[key]
	if e ~= nil then return e end
	local sp = (type(getCellSpacing) == "function") and getCellSpacing(tc, tr) or nil
	local off = (type(getCellOffset) == "function") and getCellOffset(tc, tr) or nil
	local hasXf = (type(getCellTransform) == "function")
	e = {
		sx = f_num(sp and sp[1], 0),
		sy = f_num(sp and sp[2], f_num(sp and sp[1], 0)),
		ox = f_num(off and off[1], 0),
		oy = f_num(off and off[2], 0),
		scale = hasXf and getCellTransform(tc, tr, "scale", nil) or nil,
		xshear = hasXf and getCellTransform(tc, tr, "xshear", nil) or nil,
		angle = hasXf and getCellTransform(tc, tr, "angle", nil) or nil,
		xangle = hasXf and getCellTransform(tc, tr, "xangle", nil) or nil,
		yangle = hasXf and getCellTransform(tc, tr, "yangle", nil) or nil,
		projection = hasXf and getCellTransform(tc, tr, "projection", nil) or nil,
		focal = hasXf and getCellTransform(tc, tr, "focallength", nil) or nil,
		-- the override, not the resolved facing: getTransforms still falls back to
		-- the item's own base facing when the pack has none
		face = (type(getCellFacing) == "function") and getCellFacing(nil, tc, tr) or nil,
	}
	self.map[key] = e
	return e
end

-- Called once per projected frame by the pane builder.  The memo survives a
-- steady screen, so the only reason to rebuild it is a number that moved: the
-- generation the host publishes through getCellProjGen covers panel edits, and
-- this periodic drop is what picks up a hand-edited [Cell] block.
function slideXf:tick()
	-- No periodic wipe: dropping the whole memo every 60 frames made every pane
	-- slot resolve again at once, one hitch per second with Cell Projection ON.
	-- Panel edits already invalidate through getCellProjGen (see slideXf:get).
end

-- The engine's perspective is built around the CENTRE OF THE SCREEN: a cell is
-- drawn with its top edge displaced towards that centre, in proportion to how far
-- it sits from it, so the native grid - wide enough to straddle the centre - opens
-- as a symmetric fan.  One sliding pane lies entirely on one side of the centre,
-- so all of its cells take the same displacement and the pane looks uniformly
-- tipped instead of fanned.  That displacement is a shift of the top edge against
-- the bottom one, which is exactly what xshear is, so every item of the pane gets
-- the displacement the engine would apply at the middle of the pane subtracted
-- from it: the fan then bends around the pane's own axis.  RenderParams uses
-- rxadd = -xshear, which is why the distance is negated here.
slideXf.tanCache = slideXf.tanCache or {}
function slideXf:shear(xf, base, ax, mid, sizeX)
	if xf == nil or base == nil or ax == nil or mid == nil or sizeX == nil then
		return 0
	end
	local ang = f_num(xf.xangle, f_num(base.xangle, 0))
	local fl = f_num(xf.focal, f_num(base.focallength, 0))
	if ang == 0 or fl <= 0 then return 0 end
	local lc = rawget(_G, "selectConfigRefLC") or {1280, 720}
	local lcx = f_num(lc and lc[1], 0)
	local lcy = f_num(lc and lc[2], 0)
	if lcx <= 0 or lcy <= 0 then return 0 end
	local k = f_num((type(f_generalCfg) == "function" and f_generalCfg() or {}).bend, 1)
	if k == 0 then return 0 end
	local ref = lcx
	if lcx * 3 > lcy * 4 then ref = lcy * 4 / 3 end
	local tanA = self.tanCache[ang]
	if tanA == nil then
		tanA = math.tan(ang * math.pi / 180)
		self.tanCache[ang] = tanA
	end
	return (lcx / 2 - ax - mid * (sizeX + xf.sx) - xf.ox)
		* tanA / (fl * (ref / 320)) * k
end

-- The pane is the same list of items tick after tick while nothing moves, and
-- rebuilding four hundred of them (each with its own tables) every frame is what
-- made the projected screen stutter.  slideKeep remembers one entry per side and
-- hands it back until the window, the cursor, the slide or the pack numbers move.
slideKeep = {rows = {}, tick = 0}

function slideKeep:same(a, b)
	if a == nil or b == nil then return false end
    for key, value in pairs(a) do
        if b[key] ~= value then return false end
    end
    for key, value in pairs(b) do
        if a[key] ~= value then return false end
    end
    return true
end

-- Step and offset of one pane slot on both axes.  Cell Projection ON reads the
-- same cell.*-N.spacing / .offset the engine's own grid uses (the pack sets the
-- gap per row, so no universal number is involved); OFF keeps the plain pitch
-- with no offset.
local function f_slotCell(slotX, slotY)
	local sizeX, sizeY, sx, sy = f_cellMetrics()
	local g = f_generalCfg()
	local extraSpacing = 0
	if type(g) == "table" then extraSpacing = f_num(g.spacing, 0) end
	if not f_cellProjection() then
		return sizeX + sx, sizeY + sy, 0, 0
	end
	local e = slideXf:get(slotX, slotY)
	if e == nil then
		return sizeX + sx, sizeY + sy, 0, 0
	end
	-- Same rule as the native grid: every row carries its own per-cell
	-- spacing/offset, so pitchY = sizeY + cell.*-r.sy.  No floor is applied
	-- here -- clamping a negative step (e.g. cell.*-1.spacing = .., -46 with
	-- sizeY = 40 gives -6) to 1 px would invent a false gap between row 0 and
	-- row 1.  The absolute position slot * pitchY + offY is what matters, and
	-- the engine computes it the same way without any floor.
	local pitchX = sizeX + e.sx + extraSpacing
	local pitchY = sizeY + e.sy + extraSpacing
	if pitchX < sizeX * 0.5 then pitchX = sizeX * 0.5 end
	-- (No file logging here: this runs several times per drawn cell, and an
	-- open/write/close per call is what made the row slide hitch.)
	return pitchX, pitchY, e.ox, e.oy
end

-- Position of a (possibly off-pane) slot on one axis, in the native grid's own
-- form: slot * (size + spacing(slot)) + offset(slot).  The lookup is already
-- clamped to the pane, so the row/column just outside the pane keeps the
-- edge's numbers.
local function f_slotPos(vertical, slot, lookX, lookY)
	local stepX, stepY, offX, offY = f_slotCell(lookX, lookY)
	if vertical then
		return slot * stepY + offY
	end
	return slot * stepX + offX
end

-- Which pane slot sits on the anchor (main.pos): the columns counted by
-- main.left hang to its left, so the anchor is slot number main.left of the
-- window.  main.projcol (when set) names the no-skew anchor column instead of
-- main.left, so the anchor stays put even when the left/right counts change.
-- With [Sliding p*] main.center ON the counts are measured around the flat
-- column instead, exactly like the native grid: the screenpack's per-row
-- cell.*-N numbers make every row of the fan pass through the same x (the pack
-- writes off_r = C - pivot * step_r to keep that column unsheared), so solving
-- it on the first two rows says where the hinge is, and the pane is moved by
-- the difference.  The hinge then stays put while the counts change instead of
-- sliding along with them.
local function f_slidingProjCol(side)
	local cfg = f_sideCfg(side)
	local m = cfg and cfg.main or {}
	local n = f_num(m['projcol'], nil)
	if n ~= nil then return n end
	return f_num(m['left'], 0)
end

local function f_paneShift(side)
	local _, _, left = f_paneShape(side)
	local cfg = f_sideCfg(side)
	if not f_cellProjection() then return f_slidingProjCol(side) end
	if cfg.main.center ~= true then return f_slidingProjCol(side) end
	local e0 = slideXf:get(0, 0)
	local e1 = slideXf:get(0, 1)
	if e0 == nil or e1 == nil then return f_slidingProjCol(side) end
	local sizeX = f_cellMetrics()
	local s0 = sizeX + e0.sx
	local s1 = sizeX + e1.sx
	if math.abs(s0 - s1) <= 0.001 then return f_slidingProjCol(side) end
	local pivot = (e1.ox - e0.ox) / (s0 - s1)
	if pivot < 0 then pivot = 0 end
	return f_slidingProjCol(side) - pivot
end

local function f_scalePairVal(g, kind)
	local t = g and g[kind] and g[kind].scale
	if type(t) == "table" then
		local x = tonumber(t[1]) or 1
		local y = tonumber(t[2]) or x
		if x <= 0 then x = 1 end
		if y <= 0 then y = 1 end
		return x, y
	end
	local n = tonumber(t) or 1
	if n <= 0 then n = 1 end
	return n, n
end

-- The General portrait numbers are calibrated in the 1280x720 reference (see
-- selectConfigResNorm).  The engine reads a scale in the anim's own localcoord
-- (localScale = localcoord[1]/320), so on a 384x224 pack the same number draws
-- 3.33x smaller unless it is converted here.  1280 packs get x1.
local function f_portraitScale()
	local x, y = f_scalePairVal(f_generalCfg(), "portrait")
	local n = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
	if n > 0 and n ~= 1 then
		x, y = x * n, y * n
	end
	return x, y
end

-- The RANDOM cell scale: same reference-space conversion as the portraits,
-- but its own pair so it can be tuned without moving a character's portrait.
local function f_randomScale()
	local x, y = f_scalePairVal(f_generalCfg(), "random")
	local n = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
	if n > 0 and n ~= 1 then
		x, y = x * n, y * n
	end
	return x, y
end

-- The RANDOM cell nudge: added after the portrait offset, so the picture can
-- be centred in its slot without moving the portraits.  Each pane has its own
-- RANDOM sprite, so the pair is picked by side (1: P1 X/Y, 2: P2 X/Y).
local function f_randomPos(side)
	local g = f_generalCfg()
	local p = g and g.random and g.random.pos
	if type(p) ~= "table" then return 0, 0 end
	local b = (side == 2) and 3 or 1
	return f_num(p[b], 0), f_num(p[b + 1], 0)
end

-- Background follows the portraits: the panel number is the whole base
-- (the pack's cell.bg.scale is not read) and it is converted to the loaded
-- motif's localcoord the same way, so 1280 packs multiply by 1.
local function f_bgScale()
	local x, y = f_scalePairVal(f_generalCfg(), "bg")
	local n = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
	if n > 0 and n ~= 1 then
		x, y = x * n, y * n
	end
	return x, y
end

local function f_portraitPos()
	local g = f_generalCfg()
	local p = g and g.portrait and g.portrait.pos
	if type(p) ~= "table" then return 0, 0 end
	return f_num(p[1], 0), f_num(p[2], 0)
end

		-- The scale is the motif's own base table (the list carries no per-cell
		-- override), so it is copied before it is multiplied: the native grid keeps
		-- reading its original values.
		local function f_scaleItem(item, factorX, factorY)
			if item == nil or item.scale == nil then return end
			local fx = tonumber(factorX) or 1
			local fy = tonumber(factorY) or fx
			if fx == 1 and fy == 1 then return end
			local s = item.scale
			if type(s) == "table" then
				local sx = f_num(s[1], 1)
				local sy = f_num(s[2], sx)
				item.scale = {sx * fx, sy * fy}
			else
				local sx = f_num(s, 1)
				item.scale = {sx * fx, sx * fy}
			end
		end

local function hasPortraitAnim(params)
	return params ~= nil and params.AnimData ~= nil and ((params.anim or -1) ~= -1 or (params.spr ~= nil and params.spr[1] ~= -1))
end

local verticalCompTan = {}
local function f_verticalRaw(t, k)
	if type(t) ~= "table" then return nil end
	local ok, value = pcall(rawget, t, k)
	return ok and value or nil
end

-- Match each projected cell's apparent height to its native grid position.
local function f_verticalMetrics()
	-- The pane cells are drawn in selectConfigRefLC space (1280x720), not in
	-- the screenpack's localcoord; using the pack's numbers here flattened the
	-- fan on 640x480 / 320x240 motifs.
	local lc = rawget(_G, "selectConfigRefLC") or {1280, 720}
	local localX = f_num(lc[1], 0)
	local localY = f_num(lc[2], 0)
	if localX <= 0 or localY <= 0 then return nil end
	local ref = localX
	if localX * 3 > localY * 4 then ref = localY * 4 / 3 end

	-- The pack's select.pos is in the pack's own units: convert it.
	local info = f_verticalRaw(motif, "info")
	local packLC = f_verticalRaw(info, "localcoord")
	local packX = f_num(f_verticalRaw(packLC, 1), 0)
	local scaleY = (packX > 0) and (localX / packX) or 1
	local selectInfo = f_verticalRaw(motif, "select_info")
	local selectPos = f_verticalRaw(selectInfo, "pos")
	local nativeY = tonumber(f_verticalRaw(selectPos, 2))
	if nativeY == nil or math.abs(nativeY) >= 10000 then
		local menuPos = f_verticalRaw(_G, "onePlayerMenuPos")
		nativeY = tonumber(f_verticalRaw(menuPos, 2))
	end
	if nativeY == nil or math.abs(nativeY) >= 10000 then return nil end
	return ref, localY, nativeY * scaleY
end

local function f_applyVerticalComp(item, cellY, refDY, ref, localY)
	if item == nil or refDY == nil or not f_cellProjection() then return end
	local projection = item.projection
	if type(projection) == "string" then
		local p = projection:lower()
		projection = (p == "perspective" or p == "true" or p == "yes" or p == "on") and 1 or 0
	else
		projection = f_num(projection, 0)
	end
	local xangle = f_num(item.xangle, 0)
	local focal = f_num(item.focallength, 0)
	if projection ~= 1 or xangle == 0 or focal <= 0 then return end

	local tanA = verticalCompTan[xangle]
	if tanA == nil then
		tanA = math.tan(xangle * math.pi / 180)
		verticalCompTan[xangle] = tanA
	end
	local t = tanA / (focal * (ref / 320))
	local yCur = cellY - localY / 2
	local den = 1 + t * yCur
	local num = 1 + t * (yCur + refDY)
	if den <= 0.05 or num <= 0.05 then return end
	local factor = num / den
	if factor < 0.5 then factor = 0.5 elseif factor > 2 then factor = 2 end

	local scale = item.scale
	if type(scale) == "table" then
		local sx = f_num(scale[1], 1)
		item.scale = {sx, f_num(scale[2], sx) * factor}
	else
		local sx = f_num(scale, 1)
		item.scale = {sx, sx * factor}
	end
end

-- one entry of the list, placed at dx,dy relative to the pane anchor.  c,r are
-- the dense grid position (identity of the entry); tc,tr are the pane slot it
-- is drawn in, which is what the motif's per-cell transforms are looked up by:
-- the projection is a property of the visible slot, so an entry scrolling into
-- row 9 takes row 9's numbers instead of keeping the ones from beyond the fan.
local function addCell(drawList, cell, dx, dy, c, r, baseX, baseY, tc, tr, side, scales)
	local charData = cell.raw and engineSelGrid(cell.raw) or nil
	baseX = baseX or 0
	baseY = baseY or 0
	tc, tr = tc or c, tr or r

	-- Cell Projection ON: the motif's per-cell overrides reach the items, same
	-- as the native grid, so the pane bends with the screenpack's own layout.
	-- OFF: flat layout, the per-cell overrides never leave the base values.
	local projected = f_cellProjection()
	local xf = projected and slideXf:get(tc, tr) or nil
	local cellY = baseY + dy
	local refDY, ref, localY
	if projected then
		ref, localY, refDY = f_verticalMetrics()
		if refDY ~= nil then
			refDY = refDY + f_slotPos(true, tr, tc, tr) - cellY
		end
	end

	local function fanShear(base)
		local b = slideXf.bend
		if b == nil then return 0 end
		return slideXf:shear(xf, base, b.ax, b.mid, b.sizeX)
	end

	-- skipBend: portraits pass true so the pane hinge xshear is not added.
	-- Off-centre select axes (Dan, Sagat) shift under that extra shear while
	-- Native (no hinge bend) keeps them aligned.
	local function getTransforms(base, skipBend)
		local facing = getCellFacing(base.facing, c, r)
		if xf == nil then
			return {
				facing      = facing,
				scale       = base.scale,
				xshear      = base.xshear,
				angle       = base.angle,
				xangle      = base.xangle,
				yangle      = base.yangle,
				projection  = base.projection,
				focallength = base.focallength
			}
		end
		local shear = f_num(xf.xshear, f_num(base.xshear, 0))
		local bend = 0
		if not skipBend then
			bend = fanShear(base)
			shear = shear + bend
		end
		local facing = xf.face
		if facing == nil then facing = f_num(base.facing, 1) end
		return {
			facing      = facing,
			scale       = xf.scale or base.scale,
			xshear      = shear,
			bend        = bend,
			angle       = xf.angle or base.angle,
			xangle      = xf.xangle or base.xangle,
			yangle      = xf.yangle or base.yangle,
			projection  = xf.projection or base.projection,
			focallength = xf.focal or base.focallength
		}
	end

	local slideShowEmpty = scales.showEmpty
	if slideShowEmpty == false and (charData == nil or charData.char == nil) then
		-- skip the empty cell entirely
	elseif (charData and charData.char ~= nil and (charData.hidden == 0 or charData.hidden == 3)) or slideShowEmpty then
		local item = getTransforms(motif.select_info.cell.bg)
		item.anim = motif.select_info.cell.bg.AnimData
		if item.anim ~= nil then f_applySelectRefLC(item.anim) end
		item.x = baseX + dx
		item.y = baseY + dy
		f_applyVerticalComp(item, cellY, refDY, ref, localY)
		local bgSX, bgSY = scales.bsx, scales.bsy
		if f_cellProjection() then
			f_scaleItem(item, bgSX, bgSY)
		else
			-- OFF: the panel's Background scale replaces the pack's
			-- cell.bg.scale pair -- both axes, independently.
			item.scale = {bgSX, bgSY}
		end
		table.insert(drawList, item)
	end

	local genX, genY = scales.px, scales.py
	local genPSX, genPSY = scales.psx, scales.psy
	local genRSX, genRSY = scales.rsx, scales.rsy

	if charData and (charData.char == 'randomselect' or charData.hidden == 3) then
		local item = getTransforms(motif.select_info.cell.random)
		item.anim = motif.select_info.cell.random.AnimData
		if item.anim ~= nil then f_applySelectRefLC(item.anim) end
		local rposX, rposY = scales.rpx, scales.rpy
		item.x = baseX + dx + motif.select_info.portrait.offset[1] + genX + rposX
		item.y = baseY + dy + motif.select_info.portrait.offset[2] + genY + rposY
		f_applyVerticalComp(item, cellY, refDY, ref, localY)
		f_scaleItem(item, genRSX, genRSY)
		table.insert(drawList, item)
	end

	if charData and charData.char_ref ~= nil and charData.hidden == 0 and charData.char ~= 'randomselect' then
		local portrait = motif.select_info.portrait
		local loadingPortrait = false
		if getCharPreloadStatus(charData.char_ref) ~= 'ready' and hasPortraitAnim(portrait.loading) then
			portrait = portrait.loading
			loadingPortrait = true
		end
		-- Apply full projection transform including hinge bend.
		local item = getTransforms(portrait, false)
		item.anim = loadingPortrait and portrait.AnimData or charData.cell_data
		if item.anim ~= nil then f_applySelectRefLC(item.anim) end
		item.x = baseX + dx
		item.y = baseY + dy
		f_applyVerticalComp(item, cellY, refDY, ref, localY)
		if not loadingPortrait then
			item.x = item.x + portrait.offset[1] + genX
			item.y = item.y + portrait.offset[2] + genY
		end
		if item.scale ~= nil and not loadingPortrait then
			local charInfo = main.t_selChars[charData.char_ref + 1]
			local resFix = nil
			if charInfo then
				local ps = charInfo.portraitscale or 1
				if type(ps) == "table" then ps = tonumber(ps[1]) or 1 else ps = tonumber(ps) or 1 end
				local clc = charInfo.localcoord or (motif.info and motif.info.localcoord and motif.info.localcoord[1]) or 1280
				if type(clc) == "table" then clc = tonumber(clc[1]) or 1280 else clc = tonumber(clc) or 1280 end
				local mlc = (motif.info and motif.info.localcoord and motif.info.localcoord[1]) or 1280
				if clc == 0 then clc = mlc end
				resFix = ps * mlc / clc
			end
			if not projected then
				-- Flat pane: the module's own portrait.scale is the whole base, the
				-- screenpack's [Select Info] pair is never read.  resFix stays (it is
				-- the character's own localcoord compensation, not the pack's).
				local base = resFix or 1
				item.scale = {base * genPSX, base * genPSY}
			else
				if resFix ~= nil then
					item.scale = {
						(tonumber(item.scale[1]) or 1) * resFix,
						(tonumber(item.scale[2]) or tonumber(item.scale[1]) or 1) * resFix
					}
				end
				f_scaleItem(item, genPSX, genPSY)
			end
		end
		if not loadingPortrait and item.anim ~= nil and type(selectConfigTallFix) == "function" then
			pcall(selectConfigTallFix, item.anim, item)
		end
		table.insert(drawList, item)
		local grid = cell.raw and main.t_selGrid[cell.raw]
		local hasMultipleChars = grid ~= nil and #grid.chars > 1
		local slotIcon = type(motif.select_info.cell) == "table" and motif.select_info.cell.slot or nil
		if hasMultipleChars and type(slotIcon) == "table" and slotIcon.AnimData ~= nil then
			local icon = getTransforms(slotIcon)
			icon.anim = slotIcon.AnimData
			if icon.anim ~= nil then f_applySelectRefLC(icon.anim) end
			icon.x = baseX + dx
			icon.y = baseY + dy
			f_applyVerticalComp(icon, cellY, refDY, ref, localY)
			table.insert(drawList, icon)
		end
	end
end

-- Which sides should show a box this frame (versus / coop / sequential).
local function sidesToDraw()
	local list = {}
	-- Always draw P1 while its team is open or selection not finished
	local function sideActive(side)
		if type(start.p) ~= "table" or start.p[side] == nil then
			return side == 1
		end
		local p = start.p[side]
		-- show while this side still needs to pick, or always in simultaneous vs
		if main.cpuSide and main.cpuSide[2] == false then
			-- human vs human: both boxes while either is selecting
			return (p.selEnd ~= true) or (start.p[3 - side] ~= nil and start.p[3 - side].selEnd ~= true)
		end
		if side == 1 then return true end
		-- P2 box: show when P2 is human or when P1 already finished (CPU pick)
		if main.cpuSide and main.cpuSide[2] == true then
			return start.p[1] ~= nil and start.p[1].selEnd == true
		end
		return p.selEnd ~= true
	end
	if sideActive(1) then list[#list + 1] = 1 end
	if sideActive(2) then list[#list + 1] = 2 end
	if #list == 0 then list[1] = 1 end
	return list
end

--;===========================================================
--; SELECT SCREEN
--;===========================================================
function start.updateDrawList()
	-- Engine path left empty: the selectScreenDecider hook owns the draw.
	return {}
end

-- Nightly renamed this builder to f_updateDrawList and calls it every frame
-- inside start.f_selectScreen.  Leaving the engine's builder there made it
-- paint the native grid behind the panes (a third column in the middle), so
-- both names hand back the empty list.  The record snapshot picks this up and
-- f_applyStyle installs it as the sliding style's own builder.
start.f_updateDrawList = start.updateDrawList

-- Build one side's window around the selected cell; fills slideFrameSide[side]
-- so the cursor lands on the very slot the cell was drawn in, including the
-- fractional row it rides while the list is scrolling.
-- Vertical slide with Cell Projection ON: false = the leaving row vanishes at once.
local slideLeavingRowVisible = false

local function buildSideDrawList(drawList, side)
	local n = gridRows()
	local cols = f_cols()
	if n == 0 then return end
	-- Resolve the General tunables ONCE per pane, not once per cell: addCell
	-- used to call f_portraitScale/f_randomScale/f_bgScale/f_generalCfg for
	-- every one of ~400 items, each of them reading motif.info.localcoord.
	local scales = {
		px = select(1, f_portraitPos()), py = select(2, f_portraitPos()),
		psx = select(1, f_portraitScale()), psy = select(2, f_portraitScale()),
		rsx = select(1, f_randomScale()), rsy = select(2, f_randomScale()),
		rpx = select(1, f_randomPos(side)), rpy = select(2, f_randomPos(side)),
		bsx = select(1, f_bgScale()), bsy = select(2, f_bgScale()),
		showEmpty = (type(f_generalCfg) == "function" and type(f_generalCfg()) == "table"
			and f_generalCfg().showemptyboxes ~= false),
	}

	local cursor = start.c ~= nil and start.c[side] or nil
	local selX = cursor ~= nil and math.floor(f_num(cursor.selX, 0)) or 0
	local selY = cursor ~= nil and math.floor(f_num(cursor.selY, 0)) or 0
	-- the cursor may jump without a move (wrap, CPU pick): keep it in view
	f_syncView(side, selX, selY)

	local top, left = slideView[side].top, slideView[side].left

	local upRows, downRows, leftCols, rightCols = f_paneShape(side)
	local h, w = upRows + downRows + 1, leftCols + rightCols + 1
	local ax, ay = f_sideAnchor(side)
	-- slot of the anchor column: everything is laid out from there, so the
	-- main.left columns get negative offsets and main.pos never moves
	local shift = f_paneShift(side)

	-- what addCell bends the fan around: the middle column of this pane
	if f_cellProjection() then
		local bd = slideXf.bend
		if bd == nil then
			bd = {}
			slideXf.bend = bd
		end
		bd.ax = ax
		bd.mid = (w - 1) / 2 - shift
		bd.sizeX = f_cellMetrics()
	else
		slideXf.bend = nil
	end

	local frac = 0
	if (slideTimeSide[side] or 0) > 0 then
		frac = slideTimeSide[side] / slideTimeStart
	end
	local dir = slideDirection[side] or {0, 0}
	local dirX, dirY = f_num(dir[1], 0), f_num(dir[2], 0)

	-- One slot's offset from the anchor.  At frac = 1 (start of the slide) the
	-- cell still sat one step back along the moving axis; at frac = 0 it rests
	-- on its slot.  Both ends are real slot positions, so rows with different
	-- cell.*-N gaps scroll smoothly instead of snapping from one layout to the
	-- other.  The lookup is clamped to the pane, which keeps the entering and
	-- leaving row on the edge's own numbers.
	-- Y of a pane slot.  Inside the pane it is the native grid's own
	-- slot * (size + spacing) + offset.  The row sliding in below the pane (or
	-- out above it) has no numbers of its own, and reusing the edge row's
	-- spacing put it only one small step from its neighbour, so for the first
	-- frames of a slide the last two rows overlapped.  Past the edge the fan
	-- simply keeps going at the pitch between the last two rows of the pane.
	local function fanY(py, lookX)
		local inside = f_clampSlot(py, h)
		if py == inside or not f_cellProjection() or h < 2 then
			return f_slotPos(true, py, lookX, inside)
		end
		local edge, neighbour = 0, 1
		if py > inside then edge, neighbour = h - 1, h - 2 end
		local edgeY = f_slotPos(true, edge, lookX, edge)
		local neighbourY = f_slotPos(true, neighbour, lookX, neighbour)
		local pitch = math.abs(edgeY - neighbourY)
		if py > inside then
			return edgeY + (py - edge) * pitch
		end
		return edgeY - (edge - py) * pitch
	end

	local function slotOffset(slotX, slotY, stepsBack)
		local px = slotX + dirX * stepsBack
		local py = slotY + dirY * stepsBack
		local lx = f_clampSlot(px, w)
		local ly = f_clampSlot(py, h)
		return f_slotPos(false, px - shift, lx, ly), fanY(py, lx)
	end

	-- pane slot coordinate of a grid position (not clamped: the row/column one
	-- past the pane is drawn while it slides in/out)
	local function panePlace(cx, cy)
		local x0, y0 = slotOffset(cx, cy, 1)
		local x1, y1 = slotOffset(cx, cy, 0)
		local t = 1 - frac
		return x0 + (x1 - x0) * t, y0 + (y1 - y0) * t
	end

	local cursorX, cursorY = panePlace(selX - left, selY - top)
	slideFrameSide[side] = {
		ax = ax, ay = ay, offX = 0, offY = 0,
		selX = selX, selY = selY, top = top, left = left,
		up = upRows, down = downRows, leftCols = leftCols, rightCols = rightCols,
		shift = shift,
		cursorX = ax + cursorX,
		cursorY = ay + cursorY,
	}

	-- during a scroll the row/column leaving the pane still has to be drawn
	-- Cell Projection ON: the row that leaves the pane disappears the moment
	-- the hidden row slides in (it used to stay on screen above the pane until
	-- the slide ended).  Set slideLeavingRowVisible = true to bring it back.
	local first, last = top, top + h - 1
	local keepLeavingRow = slideLeavingRowVisible or not f_cellProjection()
	if frac > 0 and dir[2] == 1 then
		if keepLeavingRow then first = top - 1 end
	elseif frac > 0 and dir[2] == -1 then
		if keepLeavingRow then last = top + h end
	end
	local firstC, lastC = left, left + w - 1
	if frac > 0 and dir[1] == 1 then
		firstC = left - 1
	elseif frac > 0 and dir[1] == -1 then
		lastC = left + w
	end

	-- pane slot of a grid position: the row/column actually on screen.  The row
	-- leaving the window (drawn one past the edge while it slides out) keeps the
	-- transform of the edge slot it came from, and the incoming one takes the
	-- edge slot it lands in.
	local function slotOf(x, y)
		return math.max(0, math.min(w - 1, x - left)),
			math.max(0, math.min(h - 1, y - top))
	end
	-- "Show empty boxes": the dense grid pads its last row with filler slots
	-- (skip + no raw cell) and those are the only empty boxes the pane has.  On,
	-- they are drawn as the motif's cell.bg with no portrait; off, the pane hides
	-- them like before.
	local showEmpty = f_generalCfg().showemptyboxes ~= false
	for r = first, last do
		if r >= 0 and r < n then
			local row = start.t_grid[r + 1]
			if row ~= nil then
				for c = firstC, lastC do
					if c >= 0 and c < cols then
						local cell = row[c + 1]
						if cell ~= nil and (cell.skip ~= 1 or (showEmpty and cell.raw == nil)) then
							local sc, sr = slotOf(c, r)
							local dx, dy = panePlace(c - left, r - top)
							addCell(drawList, cell, dx, dy, c, r, ax, ay, sc, sr, side, scales)
						end
					end
				end
			end
		end
	end
end

local slidingSeparateCursorDraw = false

-- Cycling a select.def `slot` rewrites start.t_grid in place with a different
-- char/char_ref for the same dense cell.  Fold those into the draw-list
-- signature; otherwise the cached pane keeps the portrait from before the swap.
local function f_slideCellCharsSig()
    local sig = 0
    local g = start.t_grid
    if type(g) ~= "table" then return sig end
    for r = 1, #g do
        local row = g[r]
        if type(row) == "table" then
            for c = 1, #row do
                local cell = row[c]
                if type(cell) == "table" then
                    sig = sig + (tonumber(cell.char_ref) or -1) * (r * 31 + c)
                end
            end
        end
    end
    return sig
end

function start.newUpdateDrawList()
	cellProjMemo = nil
	local drawList = {}
	slideFrameSide[1] = nil
	slideFrameSide[2] = nil

	if gridRows() == 0 then return drawList end

	local sides = sidesToDraw()
	local keep = slideKeep
	keep.tick = (keep.tick or 0) + 1
	-- needUpdateDrawList is raised by f_cellMovement every frame while the
	-- cursor lives on this style; it must NOT force a full pane rebuild or
	-- Cell Projection ON rebuilds hundreds of items at 60 fps.  The signature
	-- below already includes cursor, window, slide timer and selection end.
	-- Consume the flag so it cannot stick and force forever if some other
	-- reader expects it cleared.
	start.needUpdateDrawList = false
	slideXf:tick()
	local force = false
	if type(keep.rows) ~= "table" then keep.rows = {} end
	if #keep.rows ~= #sides then
		keep.rows = {}
		force = true
	end
	for i, side in ipairs(sides) do
		local p = (type(start.p) == "table") and start.p[side] or nil
		local paneH, paneW = f_windowSize(side)
		local ax, ay = f_sideAnchor(side)
		local upR, dnR, lfC, rtC = f_paneShape(side)
		-- The four General tunables (portrait scale, bg scale, portrait
		-- position X/Y), the shear bend and the pane shift are all baked
		-- into the cached draw items inside buildSideDrawList.  They were
		-- not part of the signature, so the frame that produced them was
		-- never thrown away after a panel edit -- the preview looked frozen
		-- until the cursor moved.  Capturing them here forces a rebuild the
		-- moment any of them changes.
		local genPSX, genPSY = f_portraitScale()
		local genRSX, genRSY = f_randomScale()
		local genRPX, genRPY = f_randomPos(side)
		local genBSX, genBSY = f_bgScale()
		local genPX, genPY = f_portraitPos()
		local genCfg = f_generalCfg()
		local genBend = f_num(genCfg and genCfg.bend, 1)
		local genShift = f_paneShift(side)
		local genCSX, genCSY = 1, 1
		do
			local csv = genCfg and genCfg.cursor and genCfg.cursor.scale
			if type(csv) == "table" then
				genCSX = tonumber(csv[1]) or 1
				genCSY = tonumber(csv[2]) or tonumber(csv[1]) or 1
			else
				genCSX = tonumber(csv) or 1
				genCSY = genCSX
			end
			if genCSX <= 0 then genCSX = 1 end
			if genCSY <= 0 then genCSY = 1 end
		end
		local cur = {
			side = side
			, top = slideView[side].top
			, left = slideView[side].left
			, selX = start.c ~= nil and start.c[side] and math.floor(f_num(start.c[side].selX, 0)) or -1
			, selY = start.c ~= nil and start.c[side] and math.floor(f_num(start.c[side].selY, 0)) or -1
			-- Quantised slide time: the raw timer changes every frame of a
			-- transition and forced a full ~400-item rebuild at 60 fps.
			-- Two steps per frame keeps the motion smooth enough without the hitch.
			, time = math.floor((slideTimeSide[side] or 0) / 2)
			, rows = gridRows()
			, cols = f_cols()
			, chars = f_slideCellCharsSig()
			, proj = f_cellProjection() and 1 or 0
			-- the empty boxes are part of the drawn pane, so toggling them has to
			-- throw the cached list away instead of waiting for a cursor move
			, se = (f_generalCfg().showemptyboxes ~= false) and 1 or 0
			, ph = paneH
			, pw = paneW
			, n = p ~= nil and p.t_selected and #p.t_selected or 0
			, e = p ~= nil and (p.selEnd == true and 1 or 0) or 0
			, ax = ax
			, ay = ay
			, upR = upR
			, dnR = dnR
			, lfC = lfC
			, rtC = rtC
			, axis = f_axis()
			, order = f_order()
			, psx = genPSX
			, psy = genPSY
			, rsx = genRSX
			, rsy = genRSY
			, rpx = genRPX
			, rpy = genRPY
			, bsx = genBSX
			, bsy = genBSY
			, csx = genCSX
			, csy = genCSY
			, px = genPX
			, py = genPY
			, bend = genBend
			, shift = genShift
		}
		local rec = keep.rows[i]
		local list = nil
		if not force and rec ~= nil and keep:same(rec.sig, cur) then
			list = rec.list
			slideFrameSide[side] = rec.frame
		else
			list = {}
			buildSideDrawList(list, side)
			if rec == nil then
				rec = {}
				keep.rows[i] = rec
			end
			rec.list = list
			rec.frame = slideFrameSide[side]
		end
		rec.sig = cur
		for _, item in ipairs(list) do
			drawList[#drawList + 1] = item
		end
	end

	-- For panel/preview (batchDraw-only) callers, include cursor in the batch list.
	-- Real select screen sets slidingSeparateCursorDraw and draws cursor separately
	-- to keep it on top with correct projection/scale without duplicates.
	if not slidingSeparateCursorDraw and type(slideFrameSide) == "table" then
		local g = (type(f_generalCfg) == "function" and f_generalCfg()) or {}
		local cscaleX, cscaleY = 1, 1
		do
			local csv = g.cursor and g.cursor.scale
			if type(csv) == "table" then
				cscaleX = tonumber(csv[1]) or 1
				cscaleY = tonumber(csv[2]) or tonumber(csv[1]) or 1
			else
				cscaleX = tonumber(csv) or 1
				cscaleY = cscaleX
			end
			if cscaleX <= 0 then cscaleX = 1 end
			if cscaleY <= 0 then cscaleY = 1 end
			-- same localcoord conversion as the portraits
			local cn = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
			if cn > 0 and cn ~= 1 then
				cscaleX, cscaleY = cscaleX * cn, cscaleY * cn
			end
		end
		local si = (type(motif) == "table") and motif.select_info or nil
		if type(si) == "table" then
			for side = 1, 2 do
				local p = si['p' .. side]
				local cur = type(p) == "table" and p.cursor or nil
				local active = type(cur) == "table" and cur.active or nil
				local params = type(active) == "table" and (active.default or active) or nil
				local anim = type(params) == "table" and params.AnimData or nil
				if anim == nil and type(si['p' .. side .. '_cursor_active_data']) == "table" then
					local d = si['p' .. side .. '_cursor_active_data']
					anim = d.AnimData or (type(d.default) == "table" and d.default.AnimData) or nil
					if params == nil then params = d.default or d end
				end
				if anim ~= nil then
					local sf = slideFrameSide[side]
					local cx, cy = nil, nil
					if type(sf) == "table" then
						cx = sf.cursorX or sf.ax
						cy = sf.cursorY or sf.ay
					end
					if cx == nil or cy == nil then
						local ax, ay = f_sideAnchor(side)
						cx, cy = ax, ay
					end
					local bsx, bsy = 1, 1
					if type(params) == "table" and type(params.scale) == "table" then
						bsx = tonumber(params.scale[1]) or 1
						bsy = tonumber(params.scale[2]) or tonumber(params.scale[1]) or 1
					elseif type(params) == "table" and params.scale ~= nil then
						bsx = tonumber(params.scale) or 1
						bsy = bsx
					end
					local xf, bend = nil, 0
					if f_cellProjection() and type(sf) == "table" and type(start) == "table" and type(start.c) == "table" then
						local c = start.c[side]
						local selX = math.floor(f_num(c and c.selX, 0))
						local selY = math.floor(f_num(c and c.selY, 0))
						local slotX = selX - math.floor(f_num(sf.left, 0))
						local slotY = selY - math.floor(f_num(sf.top, 0))
						if slotX < 0 then slotX = 0 end
						if slotY < 0 then slotY = 0 end
						local maxSX = math.floor(f_num(sf.leftCols, 0) + f_num(sf.rightCols, 0))
						local maxSY = math.floor(f_num(sf.up, 0) + f_num(sf.down, 0))
						if slotX > maxSX then slotX = maxSX end
						if slotY > maxSY then slotY = maxSY end
						xf = (type(slideXf) == "table" and type(slideXf.get) == "function") and slideXf:get(slotX, slotY) or nil
						if xf ~= nil and type(slideXf.shear) == "function" then
							local bAx = sf.ax or cx
							local bMid = (f_num(sf.leftCols, 0) + f_num(sf.rightCols, 0)) / 2 - f_num(sf.shift, 0)
							bend = slideXf:shear(xf, params or {}, bAx, bMid, f_cellMetrics())
						end
					end
					local psx, psy = 1, 1
					if xf ~= nil and xf.scale ~= nil then
						local psc = xf.scale
						if type(psc) == "table" then
							psx = tonumber(psc[1]) or 1
							psy = tonumber(psc[2]) or tonumber(psc[1]) or 1
						else
							psx = tonumber(psc) or 1
							psy = psx
						end
					end
					-- Preview path: same rule as the real cursor -- the cell.*-N
					-- scale replaces the motif base, so keep only the menu scale.
					local sx, sy
					if f_cellProjection() then
						if xf ~= nil and xf.scale ~= nil then
							sx, sy = psx * cscaleX, psy * cscaleY
						else
							sx, sy = bsx * cscaleX, bsy * cscaleY
						end
					else
						-- OFF: the panel value is the whole base, both axes -- the
						-- pack's cursor pair is not read.
						sx, sy = cscaleX, cscaleY
					end
					local function xfv(name, def)
						if xf == nil then return def end
						local key = (name == "focallength") and "focal" or name
						local v = xf[key]
						if v == nil then return def end
						return v
					end
					-- The preview cells get this vertical perspective
					-- compensation; the cursor must get the same one or its
					-- outline sits below the cell's white border.
					if f_cellProjection() then
						pcall(function()
							local ref, localY, refDY = f_verticalMetrics()
							if refDY ~= nil then
								refDY = refDY + f_slotPos(true, slotY, slotX, slotY) - cy
								local fake = {
									scale = {sx, sy},
									projection = f_num(xfv("projection", 0), 0),
									xangle = f_num(xfv("xangle", 0), 0),
									focallength = f_num(xfv("focallength", 0), 0),
								}
								pcall(f_applyVerticalComp, fake, cy, refDY, ref, localY)
								if type(fake.scale) == "table" then
									sx, sy = fake.scale[1], fake.scale[2]
								end
							end
						end)
					end
					f_applySelectRefLC(anim)
					if f_cellProjection() and type(selectConfigSlCursorNudge) == "function" then
						cx = cx + f_num(selectConfigSlCursorNudge(side), 0)
					end
					drawList[#drawList + 1] = {
						anim = anim,
						x = cx,
						y = cy,
						facing = f_num(xfv("facing", 1), 1),
						scale = {sx, sy},
						xshear = f_num(xfv("xshear", 0), 0) + bend,
						angle = f_num(xfv("angle", 0), 0),
						xangle = f_num(xfv("xangle", 0), 0),
						yangle = f_num(xfv("yangle", 0), 0),
						projection = f_num(xfv("projection", 0), 0),
						focallength = f_num(xfv("focallength", 0), 0),
					}
				end
			end
		end
	end
	return drawList
end

local slideMove, slideDraw

hook.add("start.f_selectScreen", "selectScreenDecider", function()
	if selectScreenStyle ~= 'sliding' then return end
	-- The settings panel draws its own preview behind the rows; drawing the
	-- live window too would add a third pane in the middle of the screen.
	-- published by the host: the module environment cannot see its local S
	if selectConfigPanelOpen then return end

	-- Cursor scale is applied in f_drawNewCursor (general.cursor.scale) so we
	-- don't overwrite motif cursor base scale or double-apply it.

	if slideMove ~= nil and start.f_cellMovement ~= slideMove then
		slog("HEAL f_cellMovement was replaced")
		start.f_cellMovement = slideMove
	end
	-- f_applyStyle restores every STYLE_FNS from the engine snapshot when the
	-- panel switches styles; the dense grid is still in place, so the raw
	-- resolvers would index main.t_selGrid with a dense cell and crash.
	if denseSlotSelected ~= nil and start.f_slotSelected ~= denseSlotSelected then
		slog("HEAL f_slotSelected was replaced")
		start.f_slotSelected = denseSlotSelected
	end
	if denseSelGrid ~= nil and start.f_selGrid ~= denseSelGrid then
		slog("HEAL f_selGrid was replaced")
		start.f_selGrid = denseSelGrid
	end
	if slideDraw ~= nil and start.newUpdateDrawList ~= slideDraw then
		slog("HEAL newUpdateDrawList was replaced")
		start.newUpdateDrawList = slideDraw
	end
	-- Only re-init the dense grid when it is actually gone or its packing
	-- signature changed.  Calling charSelectInitalize every frame was a major
	-- Cell Projection lag source (full roster repack + slideKeep wipe).
	if type(start.t_grid) ~= 'table' or start.t_grid.__slideDense ~= true then
		slog("HEAL grid was replaced")
		charSelectInitalize()
	elseif slideNeedsRebuild() then
		slog("HEAL grid width changed")
		charSelectInitalize()
	end

	-- Advance per-side slide timers
	for side = 1, 2 do
		if (slideTimeSide[side] or 0) > 0 then
			slideTimeSide[side] = slideTimeSide[side] - 1
		end
	end

	-- controllingPlayer tracking (sequential / coop hand-off)
	local function updateForNewPlayer()
		-- the pane is rebuilt from the live cursor on every frame, so there is
		-- nothing to reconcile when the active player changes
	end

	if start.p[1].t_selected[1] == nil and controllingPlayer ~= 1 then
		controllingPlayer = 1
		updateForNewPlayer()
	end
	if main.coop then
		if main.cpuSide[2] == false then
			if start.p[1].t_selected[1] ~= nil then
				if start.p[2].t_selected[1] ~= nil then
					if start.p[1].t_selected[2] ~= nil then
						if controllingPlayer ~= 4 then
							controllingPlayer = 4
							updateForNewPlayer()
						end
					else
						if controllingPlayer ~= 3 then
							controllingPlayer = 3
							updateForNewPlayer()
						end
					end
				else
					if controllingPlayer ~= 2 then
						controllingPlayer = 2
						updateForNewPlayer()
					end
				end
			end
		else
			for c, v in pairs(start.p[1].t_selected) do
				if c == controllingPlayer then
					controllingPlayer = c + 1
					updateForNewPlayer()
				end
			end
		end
	else
		if controllingPlayer == 1 and start.p[1].selEnd == true then
			controllingPlayer = 2
			updateForNewPlayer()
		end
	end

	slidingSeparateCursorDraw = true
	local newDrawList = start.newUpdateDrawList()
	slidingSeparateCursorDraw = false

	-- Draw cursors (immediate) after cells so they appear on top and apply
	-- projection/scale consistently on the real select screen.
	local function drawSlidingCursors()
		-- Cursor count (same rules as the engine's own select screen)
		local cursorsToDraw = 1
		if main.selectMenu[2] or main.cpuSide[2] == false then
			cursorsToDraw = cursorsToDraw * 2
		end
		if main.coop then
			cursorsToDraw = cursorsToDraw * 2
			if main.cpuSide[2] == true then
				cursorsToDraw = start.p[1].numChars
			end
		end

		local cursorFinished = {}
		for side = 1, 2 do
			if type(start.p) == "table" and start.p[side] and type(start.p[side].t_selCmd) == "table" then
				for k, v in ipairs(start.p[side].t_selCmd) do
					local member = main.f_tableLength(start.p[side].t_selected) + k
					local activeMember = true
					if main.coop and (side == 1 or gameMode('versuscoop')) then
						member = k
						if motif.select_info.coopqueue then
							activeMember = (k == main.f_tableLength(start.p[side].t_selected) + 1)
						end
					end
					if activeMember then
						cursorFinished[v.player] = false
						if v.selectState > 0 and motif.select_info.paletteselect > 0 then
							local cursorData = motif.select_info['p' .. side].cursor
							if cursorData.preview and cursorData.preview.default and
							   (cursorData.preview.default.anim ~= -1 or cursorData.preview.default.spr[1] ~= -1) then
								-- preview
							else
								cursorFinished[v.player] = true
							end
						end
					end
				end
			end
		end

		for player = 1, cursorsToDraw do
			local cursorStateName = 'active'
			if cursorFinished[player] == true then
				cursorStateName = 'done'
			end
			local c = start.c and start.c[player] or nil
			-- Map player index to side (1P / 2P). Coop members on side 1 share P1 box.
			local side = 1
			if player >= 2 and (main.selectMenu[2] or main.cpuSide[2] == false or controllingPlayer >= 2) then
				if main.coop and main.cpuSide[2] == true then
					side = 1
				elseif player == 2 or (not main.coop and player >= 2) then
					side = 2
				end
			end
			-- Better side mapping from start.p membership when available
			if type(start.p) == "table" then
				for s = 1, 2 do
					if start.p[s] and start.p[s].t_selCmd then
						for _, v in ipairs(start.p[s].t_selCmd) do
							if v.player == player then side = s break end
						end
					end
				end
			end

			local sf = slideFrameSide[side]
			if sf ~= nil and c ~= nil then
				local selX = math.floor(f_num(c.selX, 0))
				local selY = math.floor(f_num(c.selY, 0))
				-- the same slot mapping the cells use: the icon bends with the slot
				-- it sits in, not with the roster row the entry belongs to
				local slotX = math.max(0, math.min(sf.leftCols + sf.rightCols, selX - sf.left))
				local slotY = math.max(0, math.min(sf.up + sf.down, selY - sf.top))
				start.f_drawNewCursor(player, selX, selY + 1, cursorStateName, false,
					sf.offX, sf.offY, side, slotX, slotY)
			end
		end
	end
	for _, item in ipairs(newDrawList) do
		animUpdate(item.anim)
	end
	batchDraw(newDrawList)

	-- Draw cursors after cells so they remain visible on top.
	drawSlidingCursors()

	slideDbgFrame = (slideDbgFrame or 0) + 1
	if slideDbgFrame % 20 == 0 then
		local c1 = start.c and start.c[1]
		local c2 = start.c and start.c[2]
		local sf = slideFrameSide[controllingPlayer]
		slog(string.format(
			"HOOK f=%d style=%s cp=%s sel1=%s,%s sel2=%s,%s pane=%sx%s items=%d slide1=%s slide2=%s",
			slideDbgFrame, tostring(selectScreenStyle), tostring(controllingPlayer),
			tostring(c1 ~= nil and c1.selX), tostring(c1 ~= nil and c1.selY),
			tostring(c2 ~= nil and c2.selX), tostring(c2 ~= nil and c2.selY),
			tostring(sf ~= nil and (sf.leftCols + sf.rightCols + 1)), tostring(sf ~= nil and (sf.up + sf.down + 1)),
			#newDrawList, tostring(slideTimeSide[1]), tostring(slideTimeSide[2])))
	end
end)

--draw cursor (engine path unused)
function start.f_drawCursor(pn, x, y, param, done)
end

--draw cursor on the pane anchor of the given side
function start.f_drawNewCursor(pn, x, y, param, done, offX, offY, side, slotX, slotY)
	side = side or 1
	local pData = start.f_getCursorData(pn)
	if type(pData) ~= "table" or type(pData.cursor) ~= "table" then return end
	local state = pData.cursor[param]
	if type(state) ~= "table" then return end
	local params = state.default
	local key = x .. '-' .. y
	if state[key] ~= nil then
		params = state[key]
	end
	if type(params) ~= "table" or params.AnimData == nil then return end

	-- the pane already placed this cursor while building the frame
	local sf = slideFrameSide[side]
	local drawX, drawY = nil, nil
	if sf ~= nil and sf.cursorX ~= nil then
		drawX, drawY = sf.cursorX, sf.cursorY
	else
		local ax, ay = f_sideAnchor(side)
		drawX = ax + f_num(offX, 0)
		drawY = ay + f_num(offY, 0)
	end

	-- Cell Projection ON: the cursor follows its cell, taking the same cell.*-N
	-- overrides the cell got (only the selection moves; the pane pitch is
	-- regular).  OFF: flat icon, the cursor keeps only its own [p*.cursor]
	-- params, same as native with Cell Projection OFF.  The lookup uses the
	-- pane slot (slotX/slotY) when the caller is the sliding screen, so icon and
	-- cell always read the same row of the fan.
	local cellRow = y - 1
	local tCol, tRow = x, cellRow
	if type(slotX) == "number" and type(slotY) == "number" then
		tCol, tRow = slotX, slotY
	end
	local xf = f_cellProjection() and slideXf:get(tCol, tRow) or nil
	local function tf(name, default)
		if xf == nil then return default end
		local v = xf[name == "focallength" and "focal" or name]
		if v == nil then return default end
		return v
	end
	-- the cursor rides its cell, so it takes the same pane bend the cells got
	local bAx, bMid
	local pane = slideFrameSide[side]
	if pane ~= nil then
		bAx = pane.ax
		bMid = (f_num(pane.leftCols, 0) + f_num(pane.rightCols, 0)) / 2
			- f_num(pane.shift, 0)
	else
		bAx = f_sideAnchor(side)
		local _, bW = f_windowSize(side)
		bMid = (bW - 1) / 2 - f_paneShift(side)
	end
	local bend = slideXf:shear(xf, params, bAx, bMid, f_cellMetrics())
	local a = params.AnimData
	animSetFacing(a, getCellFacing(params.facing, x, y))
	-- Cursor/menu scale * projection slot scale (per-line) for size; other
	-- projection transforms come from the cell slot.
	local cscaleX, cscaleY = 1, 1
	if type(f_generalCfg) == "function" then
		local g = f_generalCfg() or {}
		local csv = g.cursor and g.cursor.scale
		if type(csv) == "table" then
			cscaleX = tonumber(csv[1]) or 1
			cscaleY = tonumber(csv[2]) or tonumber(csv[1]) or 1
		else
			cscaleX = tonumber(csv) or 1
			cscaleY = cscaleX
		end
		if cscaleX <= 0 then cscaleX = 1 end
		if cscaleY <= 0 then cscaleY = 1 end
		-- same localcoord conversion as the portraits
		local cn = (type(selectConfigResNorm) == "function") and selectConfigResNorm() or 1
		if cn > 0 and cn ~= 1 then
			cscaleX, cscaleY = cscaleX * cn, cscaleY * cn
		end
	end
	local bsx, bsy = 1, 1
	local baseScale = params.scale
	if type(baseScale) == "table" then
		bsx = tonumber(baseScale[1]) or 1
		bsy = tonumber(baseScale[2]) or tonumber(baseScale[1]) or 1
	else
		bsx = f_num(baseScale, 1)
		bsy = bsx
	end
	local psx, psy = 1, 1
	if f_cellProjection() and xf ~= nil and xf.scale ~= nil then
		local psc = xf.scale
		if type(psc) == "table" then
			psx = tonumber(psc[1]) or 1
			psy = tonumber(psc[2]) or tonumber(psc[1]) or 1
		else
			psx = tonumber(psc) or 1
			psy = psx
		end
	end
	-- With projection ON the cell.*-N scale REPLACES the motif base scale
	-- (that is what the cells/panel use).  Multiplying kept the base .25 too
	-- and made the cursor 4x too small when Cursor Scale was 1.
	local sx, sy
	if f_cellProjection() then
		if xf ~= nil and xf.scale ~= nil then
			sx, sy = psx * cscaleX, psy * cscaleY
		else
			sx, sy = bsx * cscaleX, bsy * cscaleY
		end
	else
		-- OFF: the panel value is the whole base, both axes -- the pack's
		-- cursor pair is not read.
		sx, sy = cscaleX, cscaleY
	end
	-- the pane cells get the native vertical perspective compensation; without
	-- it the cursor outline sits off the cell border with projection ON
	if f_cellProjection() then
		local ref, localY, refDY = f_verticalMetrics()
		if refDY ~= nil then
			refDY = refDY + f_slotPos(true, tRow, tCol, tRow) - drawY
			local fake = {
				scale = {sx, sy},
				projection = tf("projection", params.projection),
				xangle = tf("xangle", params.xangle),
				focallength = tf("focallength", params.focallength),
			}
			pcall(f_applyVerticalComp, fake, drawY, refDY, ref, localY)
			if type(fake.scale) == "table" then sx, sy = fake.scale[1], fake.scale[2] end
		end
	end
	animSetScale(a, sx, sy)
	-- The pane's hinge shear is what bends the cursor along with the fan.
	-- It was removed while chasing a horizontal offset, leaving the icon
	-- upright while every cell around it leans.
	animSetXShear(a, f_num(tf("xshear", params.xshear), 0) + bend)
	animSetAngle(a, tf("angle", params.angle))
	animSetXAngle(a, tf("xangle", params.xangle))
	animSetYAngle(a, tf("yangle", params.yangle))
	animSetProjection(a, tf("projection", params.projection))
	animSetFocalLength(a, tf("focallength", params.focallength))
	if f_cellProjection() and type(selectConfigSlCursorNudge) == "function" then
		drawX = drawX + f_num(selectConfigSlCursorNudge(side), 0)
	end
	f_applySelectRefLC(a)
	animUpdate(a)
	main.f_animPosDraw(a, drawX, drawY, getCellFacing(params.facing, x, y))
end

--returns correct cell position after moving the cursor
function start.f_cellMovement(selX, selY, cmd, side, snd, dir)
	cellProjMemo = nil
	local tmpX = selX
	local tmpY = selY
	local found = false
	local n = gridRows()
	local cols = f_cols()
	side = side or 1

	local function cellAt(x, y)
		local row = start.t_grid[y + 1]
		return row ~= nil and row[x + 1] or nil
	end
	local function validCell(x, y)
		local t = cellAt(x, y)
		local slideMoveEmpty = (type(f_generalCfg) == "function" and type(f_generalCfg()) == "table"
			and f_generalCfg().moveoveremptyboxes ~= false)
		if slideMoveEmpty == nil then slideMoveEmpty = false end
		-- "Move over empty boxes": the padded filler slots are empty boxes, so
		-- they are walkable only while that setting is on (the engine's own
		-- rule for cells with no character).
		return t ~= nil and (t.char ~= nil or slideMoveEmpty)
			and (t.skip ~= 1 or (slideMoveEmpty and t.raw == nil)) and t.hidden ~= 2
	end
	-- rightmost selectable column of a row (the roster's last character, on
	-- the last row)
	local function lastValidX(y)
		local row = start.t_grid[y + 1]
		if type(row) ~= "table" then return nil end
		for x = #row - 1, 0, -1 do
			if validCell(x, y) then return x end
		end
		return nil
	end
	-- up > down only: the last column can be shorter than the others, so a wrap
	-- that lands past it jumps to the list's last character instead
	local columnOrder = (f_order() == "up")

	if getInput(cmd, motif.select_info.cell.up.key) or dir == 'U' then
		for i = 1, n do
			selY = selY - 1
			if selY < 0 then
				selY = n - 1
				-- Same rule as going down, mirrored: from the first row the
				-- partial last row has no cell in this column, and the search
				-- used to keep climbing to the row above it.  Land on the last
				-- character of the last row instead.  With Up > Down the rows
				-- are full and the plain wrap is what is wanted.
				if not columnOrder and tmpY == 0 and not validCell(selX, selY) then
					local lastX = lastValidX(selY)
					if lastX ~= nil then
						selX, selY = lastX, selY
						found = true
						break
					end
				end
			end
			if dir ~= nil then
				found, selX = start.f_searchEmptyBoxes(selX, selY, side, -1)
			elseif validCell(selX, selY) then
				break
			elseif motif.select_info.searchemptyboxesup then
				found, selX = start.f_searchEmptyBoxes(selX, selY, side, 1)
			end
			if found then
				break
			end
		end
	elseif getInput(cmd, motif.select_info.cell.down.key) or dir == 'D' then
		for i = 1, n do
			selY = selY + 1
			if selY >= n then
				-- The roster rarely fills the last row to the last column.
				-- Going down a column that stops before it used to wrap all
				-- the way back to the top; land on the last character of the
				-- last row instead.  A cursor already on that row keeps the
				-- normal wrap.
				local lastX = nil
				if not columnOrder and tmpY < n - 1 then lastX = lastValidX(n - 1) end
				if lastX ~= nil then
					selX, selY = lastX, n - 1
					found = true
					break
				end
				selY = 0
			end
			if dir ~= nil then
				found, selX = start.f_searchEmptyBoxes(selX, selY, side, 1)
			elseif validCell(selX, selY) then
				break
			elseif motif.select_info.searchemptyboxesdown then
				found, selX = start.f_searchEmptyBoxes(selX, selY, side, 1)
			end
			if found then
				break
			end
		end
	elseif getInput(cmd, motif.select_info.cell.left.key) or dir == 'B' then
		if dir ~= nil then
			found, selX = start.f_searchEmptyBoxes(selX, selY, side, -1)
		else
			for i = 1, cols do
				selX = selX - 1
				if selX < 0 then
					-- Mirror of the row rule for Up > Down: the last column can
					-- stop before this row, so wrapping from the first column
					-- lands on the list's last character instead of climbing
					-- back to the left.
					if columnOrder and motif.select_info.wrapping
					   and not validCell(cols - 1, selY) then
						local lx, ly = slideLast.x, slideLast.y
						if not (lx == tmpX and ly == tmpY) and validCell(lx, ly) then
							selX, selY, found = lx, ly, true
							break
						end
					end
					if motif.select_info.wrapping then
						selX = cols - 1
					else
						selX = tmpX
					end
				end
				if validCell(selX, selY) then
					break
				end
			end
		end
	elseif getInput(cmd, motif.select_info.cell.right.key) or dir == 'F' then
		if dir ~= nil then
			found, selX = start.f_searchEmptyBoxes(selX, selY, side, 1)
		else
			for i = 1, cols do
				selX = selX + 1
				if selX >= cols then
					-- Other side of the same rule: walking right off the last
					-- column from inside the list ends on the last character
					-- instead of jumping back to the first one.
					if columnOrder and motif.select_info.wrapping and tmpX < cols - 1 then
						local lx, ly = slideLast.x, slideLast.y
						if not (lx == tmpX and ly == tmpY) and validCell(lx, ly) then
							selX, selY, found = lx, ly, true
							break
						end
					end
					if motif.select_info.wrapping then
						selX = 0
					else
						selX = tmpX
					end
				end
				if validCell(selX, selY) then
					break
				end
			end
		end
	end

	if tmpX ~= selX or tmpY ~= selY then
		-- slide only when the window moves a single row (or column); wraps and
		-- jumps snap
		local dTop, dLeft = f_syncView(side, selX, selY)
		if math.abs(dTop) + math.abs(dLeft) == 1 then
			slideDirection[side] = {dLeft, dTop}
			slideTimeSide[side] = slideTimeStart
		elseif dTop ~= 0 or dLeft ~= 0 then
			slideDirection[side] = {0, 0}
			slideTimeSide[side] = 0
		end
		slog(string.format("MOVE side=%s %d,%d -> %d,%d dTop=%s dLeft=%s slide=%s",
			tostring(side), tmpX, tmpY, selX, selY,
			tostring(dTop), tostring(dLeft), tostring(slideTimeSide[side])))
		if dir == nil then
			sndPlay(motif.Snd, snd[1], snd[2])
		end
	end
	return selX, selY
end

--;===========================================================
--; GRID
--; ===========================================================
function charSelectInitalize()
	cellProjMemo = nil
	-- the grid is being replaced: the remembered panes belong to the old one
	slideKeep.rows = {}
	slideKeep.tick = 0
	local axis = f_axis()

	-- The dense roster is counted first: in "right" mode the width follows
	-- from it (one column per pane-full of characters), in "down" mode the
	-- width is the pane's own.
	local dense = 0
	local rawOf = {}
	for i = 1, #main.t_selGrid do
		local data = engineSelGrid(i)
		local entry = main.t_selGrid[i]
		if data ~= nil and data.char ~= nil and data.skip ~= 1
		   and entry ~= nil and #entry.chars > 0 then
			dense = dense + 1
			rawOf[dense] = i
		end
	end

	local cols = f_gridCols(dense)
	f_setCols(cols)
	local nRows = math.max(1, math.ceil(dense / cols))
	local order = f_order()

	-- the dense grid keeps the plain pitch (size + cell.spacing): its cell.x/y
	-- are only a neutral fallback, the pane derives the projected positions from
	-- the visible slot on every frame
	local pitchX, pitchY = f_panePitch()
	local rows = {}
	local map = {}
	local lastX, lastY = 0, 0

	local function place(x, y)
		return {
			x = x * pitchX,
			y = y * pitchY
		}
	end

	for d = 1, dense do
		-- left > right fills a row at a time, up > down fills a column at a
		-- time; the grid shape itself is the same either way
		local x, y
		if order == "up" then
			y = (d - 1) % nRows
			x = (d - 1 - y) / nRows
		else
			x = (d - 1) % cols
			y = (d - 1 - x) / cols
		end
		local i = rawOf[d]
		local data = engineSelGrid(i)
		local entry = main.t_selGrid[i]
		lastX, lastY = x, y
		rows[y + 1] = rows[y + 1] or {}
		local cell = place(x, y)
		cell.char = data.char
		cell.char_ref = data.char_ref
		cell.hidden = data.hidden
		cell.raw = i
		rows[y + 1][x + 1] = cell
		-- the engine turns a cursor into cell.selX + columns*selY, so the table
		-- has to be keyed by that flat grid index, not by the dense position:
		-- with Up > Down the two are different numbers
		map[x + cols * y + 1] = i
		for j = 1, #entry.chars do
			local slotData = engineSelGrid(i, j)
			if slotData ~= nil then
				slotData.row = y + 1
				slotData.col = x + 1
			end
		end
	end

	for r = 1, nRows do
		rows[r] = rows[r] or {}
		for c = 1, cols do
			if rows[r][c] == nil then
				local cell = place(c - 1, r - 1)
				cell.skip = 1
				rows[r][c] = cell
			end
		end
	end

	start.t_grid = rows
	rows.__slideDense = true
	rows.__slideAxis = axis
	rows.__slideOrder = order
	rows.__slidePitchX = pitchX
	rows.__slidePitchY = pitchY
	rows.__slideCount = dense
	slideLast.x, slideLast.y = lastX, lastY
	cellToRaw = map
	numberOfRows = nRows
	slideTimeSide[1] = 0
	slideTimeSide[2] = 0
	slideDirection[1] = {0, 0}
	slideDirection[2] = {0, 0}
	slideView[1] = {top = 0, left = 0}
	slideView[2] = {top = 0, left = 0}
	slog(string.format("INIT dense=%d rows=%d cols=%s axis=%s order=%s roster=%d motifRows=%s",
		dense, nRows, tostring(cols), tostring(axis), tostring(order), #main.t_selGrid,
		tostring(motif.select_info.rows)))

	local n = numberOfRows > 0 and numberOfRows or 1
	for s = 1, 2 do
		local c = start.c and start.c[s]
		if c ~= nil then
			if c.selY == nil or c.selY < 0 or c.selY >= n then c.selY = 0 end
			if c.selX == nil or c.selX < 0 or c.selX >= cols then c.selX = 0 end
			c.cell = c.selX + cols * c.selY
		end
	end
end

-- The panel and the select-screen hook ask this before drawing: editing
-- main.right, the Sliding direction or the Chars order changes the packing, and
-- the roster has to be repacked before the new shape can show up.
function slideNeedsRebuild()
	local g = start.t_grid
	if type(g) ~= "table" or g.__slideDense ~= true then return true end
	local row = g[1]
	if type(row) ~= "table" then return true end
	if g.__slideAxis ~= f_axis() then return true end
	if g.__slideOrder ~= f_order() then return true end
	-- the plain pitch is constant per screenpack; keep it in the signature so a
	-- live cell.size/cell.spacing change (or a reload) still repacks
	local pitchX, pitchY = f_panePitch()
	if g.__slidePitchX ~= pitchX or g.__slidePitchY ~= pitchY then return true end
	return #row ~= f_gridCols(g.__slideCount)
end

charSelectInitalize()

--;===========================================================
--; DENSE CELL WRAPPERS
--;===========================================================
local denseSelGrid = function(cell, slot)
	if type(cell) ~= 'number' then return engineSelGrid(cell, slot) end
	local raw = cellToRaw[cell]
	if raw == nil then return {} end
	return engineSelGrid(raw, slot)
end

local denseSlotSelected = function(cell, side, cmd, player, x, y)
	if type(cell) ~= 'number' then
		return engineSlotSelected(cell, side, cmd, player, x, y)
	end
	local raw = cellToRaw[cell]
	if raw == nil then return false, false end
	-- Moving over an empty slot can land on a dense index whose raw entry is
	-- no longer in main.t_selGrid; cycling it would index nil.chars.
	if type(main) ~= "table" or type(main.t_selGrid) ~= "table"
	   or type(main.t_selGrid[raw]) ~= "table"
	   or type(main.t_selGrid[raw].chars) ~= "table" then
		return false, false
	end
	if type(selectConfigSlotCycle) ~= "function" then
		return engineSlotSelected(raw, side, cmd, player, x, y)
	end
	-- The cycle resolves the chosen character through the raw roster reader, so
	-- the dense wrapper never hands it a cell it cannot map back.
	local selected, changed = selectConfigSlotCycle(raw, side, cmd, player, engineSelGrid)
	if changed then
		-- keep the dense grid cell under the cursor in sync, exactly like the
		-- engine's own updateGridSlot does for native (t_grid[y + 1][x + 1])
		local entry = engineSelGrid(raw)
		local selX = math.floor(f_num(x, (start.c and start.c[player] and start.c[player].selX) or 0))
		local selY = math.floor(f_num(y, (start.c and start.c[player] and start.c[player].selY) or 0))
		local row = type(start.t_grid) == "table" and start.t_grid[selY + 1] or nil
		local box = type(row) == "table" and row[selX + 1] or nil
		if type(entry) == "table" and type(box) == "table" then
			box.char, box.char_ref, box.hidden, box.skip =
				entry.char, entry.char_ref, entry.hidden, entry.skip
		end
		start.needUpdateDrawList = true
	end
	return selected, changed
end

start.f_selGrid = denseSelGrid
start.f_slotSelected = denseSlotSelected

local engineSelectReset = start.f_selectReset
start.f_selectReset = function(hardReset, preserveProgress)
	if type(main.t_selGrid) == "table" then
		for i = 1, #main.t_selGrid do
			local entry = main.t_selGrid[i]
			if entry ~= nil and entry.slot ~= nil and entry.slot ~= 1 then
				entry.slot = 1
			end
		end
	end
	if type(engineSelectReset) == "function" then
		return engineSelectReset(hardReset, preserveProgress)
	end
end

onePlayerMenuPos = motif.select_info.pos

slideMove = start.f_cellMovement
slideDraw = start.newUpdateDrawList
slog(string.format("LOAD style=%s rows=%s cols=%s roster=%d grid=%s moveSet=%s",
	tostring(selectScreenStyle), tostring(motif.select_info.rows),
	tostring(motif.select_info.columns), #main.t_selGrid,
	tostring(type(start.t_grid) == 'table' and #start.t_grid or 'nil'),
	tostring(slideMove ~= nil)))

-- >>> END MODULE: sliding <<<
]=]

--[=[
-- >>> MODULE: stage <<<
    local function f_trim(s)
        return (tostring(s or ""):match("^%s*(.-)%s*$") or "")
    end

    local function f_boolVal(text, default)
        local t = f_trim(tostring(text or "")):lower()
        if t == "" then return default end
        return (t == "1" or t == "on" or t == "true" or t == "yes")
    end

-- =====================================================================
-- Carousel_Stage_Select.lua
-- Grid-style stage select carousel for Ikemen GO
-- =====================================================================

-- =====================================================================
-- CONFIGURABLE PARAMETERS
-- =====================================================================

-- Debug / diagnostic options (Desativado em uso normal para evitar lag de I/O de logs)
local DEBUG_STAGE_CAROUSEL   = false -- Print verbose carousel debug messages
local DEBUG_DUMP_FUNCTIONS   = false -- Dump stage/start/random related functions once
local FORCE_SELECTED_STAGE   = true  -- Force selected stage and block random stage hooks
local USE_DEBUG_INTERNALS    = true  -- Try to use the Lua debug library to force internal variables

-- Which stage screen runs: "carousel" (this module) or "classic" (the engine's
-- own stage list). SelectOptions.lua writes it as [Select] stage.style
-- and flips it live; "classic" hands start.f_stageMenu back to the engine and
-- restores the motif values this module had rewritten.
local STAGE_SELECT_STYLE     = "carousel"

-- Random Stage
local INCLUDE_RANDOM_STAGE   = true  -- Include "Random Stage" in the carousel
local RANDOM_STAGE_MARKER    = -1    -- Internal marker value used to represent Random Stage
local RANDOM_STAGE_OWN_ROW   = true  -- true = Random Stage gets its own row; false = first cell of row 1

-- Grid layout
local STAGE_ROWS_UP          = 2     -- Number of stage rows drawn ABOVE the selected row
local STAGE_ROWS_DOWN        = 2     -- Number of stage rows drawn BELOW the selected row
local STAGE_COLS_LEFT        = 2     -- Number of stage thumbnails drawn to the LEFT of the selected stage
local STAGE_COLS_RIGHT       = 2     -- Number of stage thumbnails drawn to the RIGHT of the selected stage
local STAGE_CELL_SPACING_X   = 640   -- Horizontal spacing between stage thumbnails, in pixels
local STAGE_CELL_SPACING_Y   = 360   -- Vertical spacing between stage rows, in pixels
local STAGE_SLIDE_TIME       = 30    -- Duration of the slide transition, in frames
-- A row with fewer stages than visible columns repeats its thumbnails around
-- the anchor instead of leaving holes; the RANDOM row (one cell) then fills the
-- whole pane (e.g. STAGE_COLS_RIGHT = 2 -> three RANDOM portraits).  Rows wide
-- enough to fill the pane keep drawing each stage only once.
local STAGE_REPEAT_SHORT_ROWS = true

-- Sliding: the same idea as the character sliding list (a dense list, a window
-- that walks with the cursor and scrolls one step at a time), for the stage
-- list.  The stage cursor is shared, so there is a single pane.  Distances are
-- in the reference space, like every other stage position below.
local STAGE_SLIDING_DEFAULTS = {
    pos        = {640, 450},   -- anchor of the window's first cell
    right      = 3,            -- columns drawn right of the first one
    down       = 2,            -- rows drawn below the first one
    spacingX   = 240,          -- distance between cells
    spacingY   = 100,
    scale      = 1,            -- multiplier over [Stage portraits] scale
    posX       = 0,            -- portrait offset inside the cell
    posY       = 0,
    bgScale    = 1,            -- multiplier over [Stage backgrounds] scale
    cursorScale = 1,           -- multiplier over the cursor sprite
    cursorX    = 0,            -- cursor nudge from the cell anchor
    cursorY    = 0,
    cursorTime = 8,            -- ticks per cursor frame
    randomX    = 0,            -- RANDOM cell: sprite offset from the cell anchor
    randomY    = 0,
    slotX      = -27,          -- multi-stage icon: offset from the cell anchor
    slotY      = -197,
    slotAngle  = 0,            -- icon rotation, in degrees
    slotScaleX = 0.11,         -- icon scale, independent of the portrait
    slotScaleY = 0.11,
    direction  = "down",       -- "down" hides rows, "right" hides columns
    order      = "left",       -- "left" fills a row, "up" fills a column
    time       = 12,           -- slide length, in frames
}

-- Filled by f_applyCfgOverrides from the [Stage Sliding] block, starting from
-- the defaults above.
local stageSlidingCfg = {}

-- Cursor: the module's own animation, group 0 of SelectOptions.sff
-- (frames 0..2, looping).  Resolved next to the module, like the row logos.
local STAGE_SLIDING_CURSOR_SFF_NAME = "SelectOptions.sff"
-- f_findModAsset resolves the real location (folder or files loose in
-- external/mods); this is only the last-resort path.
local STAGE_SLIDING_CURSOR_SFF_PATH = "external/mods/" .. STAGE_SLIDING_CURSOR_SFF_NAME
local stageSlidingCursorSff, stageSlidingCursorAnim = nil, nil
local stageSlidingCursorTried = false

-- Visual options
local HIDE_NATIVE_STAGE_PORTRAIT = true  -- Hide the native Ikemen GO stage portrait
local HIDE_NATIVE_BY_NIL         = false -- If the native portrait still appears, set this to true to nil its AnimData
local DRAW_STAGE_PORTRAIT_BG     = false -- Also draw the native portrait background inside carousel cells
local STAGE_LAYERN0              = 0     -- Layer number used by carousel images: 0 = behind, 1 = normal, 2 = front
local STAGE_EXTRA_OFFSET_X       = 0     -- Extra X offset applied to all carousel images
local STAGE_EXTRA_OFFSET_Y       = 0    -- Extra Y offset applied to all carousel images
local STAGE_TEXT_POS_X           = 0     -- Offset over the screenpack's stage.pos
local STAGE_TEXT_POS_Y           = 0     -- 0,0 = the position the screenpack wrote
local STAGE_TEXT_FONT_SCALE      = 1     -- Multiplier over the screenpack's text scale
-- RANDOM cell picture: the sprite was laid out for the native stage box, so in
-- the carousel it needs its own scale and screen position.  Globals on purpose:
-- the test harness compiles this file at the top level of one chunk, where the
-- 200-local limit is already reached (see DRAW_ROW_LOGOS).
STAGE_RANDOM_SCALE               = 0.25  -- Multiplier over the sprite's own scale
STAGE_RANDOM_OFFSET_X            = 0     -- Extra X over the cell position
STAGE_RANDOM_OFFSET_Y            = 0     -- Extra Y over the cell position
-- Multi-stage slot icon: the screenpack's stage.portrait.slot picture, drawn
-- inside a thumbnail whose slot holds more than one stage (the same sprite the
-- engine shows on its own stage screen).  Globals for the same 200-local
-- reason as the RANDOM cell numbers above, and one set per style: Carousel
-- (these), Sliding ([Stage Sliding] stage.sliding.slot.*) and Native
-- ([Native stage] stage.native.portrait.slot.*) never write each other's.
STAGE_SLOT_OFFSET_X              = -27   -- icon offset from the cell anchor
STAGE_SLOT_OFFSET_Y              = -197
STAGE_SLOT_ANGLE                 = 0     -- icon rotation, in degrees
STAGE_SLOT_SCALE_X               = 0.11  -- icon scale, independent of the portrait
STAGE_SLOT_SCALE_Y               = 0.11
local CAR_CURSOR_SHOW            = true  -- Animated cursor on the stage carousel
local CAR_CURSOR_POS_X           = 0
local CAR_CURSOR_POS_Y           = 0

-- Manual overrides
local STAGE_SPACING_X_OVERRIDE   = nil   -- Force horizontal spacing manually; nil = automatic/default
local STAGE_SPACING_Y_OVERRIDE   = nil   -- Force vertical spacing manually; nil = automatic/default
local STAGE_BASE_POS_X_OVERRIDE  = nil   -- Force base X position manually; nil = use native stage position
local STAGE_BASE_POS_Y_OVERRIDE  = nil   -- Force base Y position manually; nil = use native stage position

-- select.def detection fallback
local STAGE_SELECT_DEF_FALLBACK  = "data/select.def" -- Used only if automatic detection fails

-- Stage cell background configuration
local DRAW_STAGE_BG                = true  -- Toggle stage background sprite (true/false)
local STAGE_BG_LAYERN0             = 0     -- Layer number: 0 = behind, 1 = normal, 2 = front
local STAGE_BG_SCALE_X             = 0.5  -- X scale multiplier for the background sprite
local STAGE_BG_SCALE_Y             = 0.5  -- Y scale multiplier for the background sprite
local STAGE_BG_OFFSET_X            = 0     -- Custom X Offset for Background
local STAGE_BG_OFFSET_Y            = 0     -- Custom Y Offset for Background


-- =====================================================================
-- LOGO SFF CONFIGURATION
-- =====================================================================

-- SFF containing the row logos. Leave LOGO_SFF_PATH = nil for the automatic
-- search below (own folder -> external/mods/ -> ANY subfolder of
-- external/mods). Set a string here to force one exact path.
local LOGO_SFF_NAME = "Carousel_Stage_Select.sff"
local LOGO_SFF_PATH = nil

local ROW_LOGO_MAP = {
    [2] = {group = 0, number = 0, offsetX = -260, offsetY = -100, scaleX = 0.5, scaleY = 0.5},   -- Row 2: Marvel vs Capcom
    [3] = {group = 0, number = 1, offsetX = -260, offsetY = -100, scaleX = 0.5, scaleY = 0.5},   -- Row 3: Marvel Super Heroes
    [4] = {group = 0, number = 2, offsetX = -260, offsetY = -100, scaleX = 0.5, scaleY = 0.5},   -- Row 4: X-Men
    [5] = {group = 0, number = 3, offsetX = -260, offsetY = -100, scaleX = 0.5, scaleY = 0.5},   -- Row 5: Fatal Fury
    [6] = {group = 0, number = 4, offsetX = -260, offsetY = -100, scaleX = 0.5, scaleY = 0.5},   -- Row 6: etc.
}

local LOGO_LAYERN0 = 1  -- Layer number for logos: 0 = behind, 1 = normal, 2 = front

-- Row logos are parked: the .sff was taken out of the folder, so nothing is
-- loaded or drawn.  Everything below stays in place -- flip this back to true
-- (and put the .sff back) to bring them back.
DRAW_ROW_LOGOS = false


-- =====================================================================
-- INTERNAL STATE
-- =====================================================================

local stageGrid = {}
local stageHoverInRow = {}
local numberOfStageRows = 0

local stageTrueY = 1
local stageTrueX = 1

local stageSlideVer = 0
local stageSlideHor = 0
local stageSlideTimeVer = 0
local stageSlideTimeHor = 0

-- Sliding state: the dense list, its packed shape and the visible window.
local stageSlidingList = {}
local stageSlidingCols = 1
local stageSlidingRows = 1
local stageSlidingIndex = 1        -- 1-based position in stageSlidingList
local stageSlidingView = {top = 0, left = 0}
local stageSlidingTime = 0
local stageSlidingDir = {0, 0}
local stageSlidingInitialized = false

local stageCarouselInitialized = false
local stageCarouselConfirmed = false
local confirmExitAttempts = 0

local carouselSelectedStageNo = nil
local carouselSelectedListNo = nil
local carouselForceStageNo = nil

local lastAppliedStageNo = nil
local lastSyncedStageNo = nil

-- Stage slots.  A grid cell holds a stage ref, but the engine's cursor counts
-- menu POSITIONS: main.t_selectableStageSlots[i] is one select.def slot (every
-- plain [ExtraStages] line is a slot of its own) and group.slot is the member
-- shown in it.  stageGroupOfRef maps a ref back to its position, so a slot
-- change rewrites the cells that show it and every pushed value stays a
-- position the engine's f_stageMenuRef() can resolve.
local stageGroupOfRef = {}

local hookInstalled = {}
local originalFunctions = {}

local original_f_stageMenu = start.f_stageMenu

-- Both stage styles now use the engine's own stage cursor: stageListNo is a
-- position in main.t_selectableStageSlots (one position per select.def stage
-- slot) and group.available[group.slot] is the member shown there.  The classic
-- screen keeps the engine's own resolver, because there the engine moves that
-- number in a start.lua upvalue this chunk cannot read.  The fallback keeps the
-- lookup nil-safe: start.f_selectScreen indexes the result right after
-- f_stageMenu (that was the '.anim_data' crash).
local engine_f_stageMenuRef = start.f_stageMenuRef

local function f_stageMenuRef()
    if STAGE_SELECT_STYLE == "classic" and type(engine_f_stageMenuRef) == "function" then
        return engine_f_stageMenuRef()
    end
    local slots = main and main.t_selectableStageSlots
    if type(slots) ~= "table" then return nil end
    local n = tonumber(stageListNo) or tonumber(start and start.stageListNo)
    local group = n ~= nil and slots[n] or nil
    local ref = group and group.available and group.available[group.slot or 1]
    if ref ~= nil then return ref end
    for _, g in ipairs(slots) do
        local r = g.available and g.available[g.slot or 1]
        if r ~= nil then return r end
    end
    return nil
end

start.f_stageMenuRef = f_stageMenuRef

local dumpDone = false

-- Base position and offset used by the carousel
local stageCarouselBasePos = nil
local stagePortraitOffset = {0, 0}
local stageSpacingX = STAGE_CELL_SPACING_X
local stageSpacingY = STAGE_CELL_SPACING_Y

-- Path to select.def, detected automatically
local STAGE_SELECT_DEF_PATH = nil

-- Cache de leitura do select.def para evitar I/O de disco continuo
local cachedRawRows = nil

-- Logo SFF state
local logoSff = nil
local logoAnims = {}
local logoSffLoaded = false
-- the file the handle above was opened from (this engine build has no
-- sffDelete/animDelete, so an SFF must not be opened twice for one path)
local logoSffSource = nil

-- Stage background state
local stageBgAnim = nil
local stageBgLoaded = false


-- =====================================================================
-- DEBUG HELPER
-- =====================================================================
local dbg = function(msg)
    if DEBUG_STAGE_CAROUSEL or DEBUG_DUMP_FUNCTIONS then
        print("[Carousel_Stage_Select] " .. tostring(msg))
    end
end


-- =====================================================================
-- CHECK IF DEBUG LIBRARY IS AVAILABLE
-- =====================================================================
local debugAvailable = false

if USE_DEBUG_INTERNALS then
    pcall(function()
        if debug ~= nil
            and type(debug.getupvalue) == "function"
            and type(debug.getlocal) == "function" then
            debugAvailable = true
        end
    end)
end

-- =====================================================================
-- PATH & FILE HELPERS
-- =====================================================================
local function f_normalizePath(p)
    if type(p) ~= "string" then return p end
    return (p:gsub("\\", "/"))
end

local function f_fileReadRaw(path)
    path = f_normalizePath(path)
    if main ~= nil and type(main.f_fileRead) == "function" then
        local ok, data = pcall(main.f_fileRead, path, nil, true)
        if ok and data ~= nil then return data end
    end

    if io ~= nil and type(io.open) == "function" then
        local f = io.open(path, "r")
        if f ~= nil then
            local data = f:read("*a")
            f:close()
            return data
        end
    end
    return nil
end

local function f_fileExists(path)
    return f_fileReadRaw(path) ~= nil
end

local function f_getDirectoryFromFilePath(path)
    path = f_normalizePath(path)
    if type(path) ~= "string" or path == "" then return nil end
    local dir = path:match("^(.*/)")
    return dir or ""
end

-- =====================================================================
-- MOD ASSET SEARCH
-- =====================================================================
-- Same scheme TournamentMode uses for its sibling files, plus a recursive
-- sweep: Ikemen's getDirectoryFiles() walks a whole tree, so an asset may sit
-- in ANY subfolder of external/mods (the folder the module was dropped into is
-- never hardcoded). Listing is taken once and cached.
local carouselModDir = nil
do
    local okI, info = pcall(function() return debug.getinfo(1, "S") end)
    local src = (okI and type(info) == "table" and info.source) or ""
    src = f_normalizePath(tostring(src))
    if src:sub(1, 1) == "@" then src = src:sub(2) end
    src = src:gsub("^%./", "")
    carouselModDir = src:match("^(.*/)[^/]*$")
end

local carouselAssetListing = nil  -- false until the tree walk runs, then table|false

-- basename (case-insensitive) -> real game-relative path, or nil.
-- extraDirs (optional table) is appended to the explicit candidate list.
local function f_findModAsset(basename, extraDirs)
    if type(basename) ~= "string" or basename == "" then return nil end
    if io == nil or type(io.open) ~= "function" then return nil end
    local dirs = {}
    if type(carouselModDir) == "string" and carouselModDir ~= "" then
        dirs[#dirs + 1] = carouselModDir
    end
    dirs[#dirs + 1] = "external/mods/CarouselStageSelect/"
    dirs[#dirs + 1] = "external/mods/"
    if type(extraDirs) == "table" then
        for _, d in ipairs(extraDirs) do
            if type(d) == "string" and d ~= "" then dirs[#dirs + 1] = d end
        end
    end
    local seen = {}
    for _, d in ipairs(dirs) do
        if not seen[d] then
            seen[d] = true
            local p = tostring(d) .. tostring(basename)
            local f = io.open(p, "r")
            if f ~= nil then
                f:close()
                return p
            end
        end
    end
    -- Nothing beside the module: sweep external/mods recursively.
    if carouselAssetListing == nil then
        carouselAssetListing = false
        if type(getDirectoryFiles) == "function" then
            local ok, files = pcall(getDirectoryFiles, "external/mods")
            if ok and type(files) == "table" then carouselAssetListing = files end
        end
    end
    if type(carouselAssetListing) == "table" then
        local want = string.lower(tostring(basename))
        for _, p in ipairs(carouselAssetListing) do
            if type(p) == "string" then
                local np = f_normalizePath(p):gsub("^%./", "")
                local base = np:match("([^/]+)$")
                if base ~= nil and string.lower(base) == want then return np end
            end
        end
    end
    return nil
end

local function f_buildSelectDefPathFromMotif(motifPath)
    motifPath = f_normalizePath(motifPath)
    local dir = f_getDirectoryFromFilePath(motifPath)
    if dir == nil then return nil end
    return dir .. "select.def"
end

local function f_detectStageSelectDefPath()
    local internalCandidates = {}
    local function addCandidate(v)
        if type(v) == "string" and v ~= "" then table.insert(internalCandidates, v) end
    end

    if main ~= nil then
        addCandidate(main.motifDir)
        addCandidate(main.motifPath)
        addCandidate(main.motifFile)
        addCandidate(main.motifDef)
        if type(main.config) == "table" then
            addCandidate(main.config.motif)
            addCandidate(main.config.Motif)
        end
    end

    if motif ~= nil then
        addCandidate(motif.filename)
        addCandidate(motif.file)
        addCandidate(motif.path)
    end

    for _, motifCandidate in ipairs(internalCandidates) do
        local selectCandidate = f_buildSelectDefPathFromMotif(motifCandidate)
        if selectCandidate ~= nil and f_fileExists(selectCandidate) then
            return selectCandidate
        end
    end

    local configPaths = { "save/config.ini", "config.ini", "data/save/config.ini" }
    for _, configPath in ipairs(configPaths) do
        local raw = f_fileReadRaw(configPath)
        if raw ~= nil then
            for line in (raw .. "\n"):gmatch("(.-)\n") do
                line = line:gsub("\r$", ""):gsub(";.*$", ""):gsub("#.*$", "")
                local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
                if key ~= nil and key:lower() == "motif" and value ~= nil and value ~= "" then
                    value = f_normalizePath(value:gsub("^%s*[\"']", ""):gsub("[\"']%s*$", ""))
                    local candidate = f_buildSelectDefPathFromMotif(value)
                    if candidate ~= nil and f_fileExists(candidate) then
                        return candidate
                    end
                end
            end
        end
    end

    return STAGE_SELECT_DEF_FALLBACK
end


-- =====================================================================
-- MODULE system.def  (external/mods/CarouselStageSelect/system.def)
-- =====================================================================
-- Same convention TournamentMode uses for its own system.def: flat
-- "key = value" lines, ";" comments, "[Section]" headers are decoration
-- only. The module reads it itself, so the engine never sees this file.
-- A key that is absent keeps the default written above.
--
-- The trailing comment of every line is captured too (carouselCfgComment),
-- because the in-game menu rewrites the file and must not lose them. "# text"
-- after a value is stored WITHOUT the '#' marker: that is how a line is
-- removed from the file again ("DELETE PARAM LINE" in the menu).
local carouselCfg = {}
local carouselCfgCase = {}
local carouselCfgComment = {}
local carouselCfgPath = nil
-- The file kept line by line, plus where each key lives, so the in-game menu
-- can rewrite ONE line and leave the sections, the blank lines and the
-- standalone comments exactly as they are.
local carouselCfgLines = {}
local carouselCfgLine = {}

-- Blank-line hygiene and a write that cannot overflow.
-- system.def is rewritten on every change now, by several independent editors
-- that each keep their own copy of the lines.  Blank lines are meaningless to
-- every reader, yet they piled up (thousands of them), and table.concat over a
-- table that long overflows the engine's Lua registry ("registry overflow"),
-- which killed the game at the very first save.  Collapse runs of blank lines
-- to one, drop the ones at both ends, and write line by line.
local function f_compactBlankLines(lines)
    local out, lastBlank = {}, true
    for i = 1, #lines do
        local line = lines[i]
        if tostring(line):match("^%s*$") ~= nil then
            if not lastBlank then out[#out + 1] = "" end
            lastBlank = true
        else
            out[#out + 1] = line
            lastBlank = false
        end
    end
    if #out > 0 and out[#out] == "" then out[#out] = nil end
    return out
end

-- Never concat the whole table in one call: join slices, then the slices.
local function f_joinLines(lines)
    local parts, step = {}, 1000
    for i = 1, #lines, step do
        local last = i + step - 1
        if last > #lines then last = #lines end
        parts[#parts + 1] = table.concat(lines, "\n", i, last)
    end
    return table.concat(parts, "\n") .. "\n"
end

local function f_writeLines(handle, lines)
    for i = 1, #lines do handle:write(tostring(lines[i]), "\n") end
end

local function f_readCarouselCfg()
    for k in pairs(carouselCfg) do carouselCfg[k] = nil end
    for k in pairs(carouselCfgCase) do carouselCfgCase[k] = nil end
    for k in pairs(carouselCfgComment) do carouselCfgComment[k] = nil end
    for k in pairs(carouselCfgLine) do carouselCfgLine[k] = nil end

    local dirs = {}
    if type(carouselModDir) == "string" and carouselModDir ~= "" then
        dirs[#dirs + 1] = carouselModDir
    end
    dirs[#dirs + 1] = "external/mods/CarouselStageSelect/"
    carouselCfgPath = nil
    for _, d in ipairs(dirs) do
        local p = d .. "system.def"
        if carouselCfgPath == nil and f_fileExists(p) then carouselCfgPath = p end
    end
    if carouselCfgPath == nil then return end

    local raw = f_fileReadRaw(carouselCfgPath)
    if type(raw) ~= "string" then return end
    local lines = {}
    for line in (raw .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
    -- "a\n" is one line, not two: without this the writer would grow the file
    -- by a blank line at EOF on every save.
    if #lines > 0 and lines[#lines] == "" then table.remove(lines) end
    lines = f_compactBlankLines(lines)
    carouselCfgLines = lines

    for idx, line in ipairs(lines) do
        local t = line:match("^%s*(.-)%s*$")
        if t ~= "" and t:sub(1, 1) ~= ";" and t:sub(1, 1) ~= "[" then
            local comment = nil
            local semi = t:find(";", 1, true)
            if semi ~= nil then
                comment = t:sub(semi + 1):match("^%s*(.-)%s*$")
                t = (t:sub(1, semi - 1):match("^%s*(.-)%s*$") or "")
            end
            local k, v = t:match("^([^=]+)=(.*)$")
            if k then
                local raw_key = k:match("^%s*(.-)%s*$") or ""
                k = string.lower(raw_key)
                v = (v:match("^%s*(.-)%s*$") or "")
                v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
                v = (v:match("^%s*(.-)%s*$") or "")
                if k ~= "" and v ~= "" then
                    carouselCfg[k] = v
                    carouselCfgCase[k] = raw_key
                    carouselCfgLine[k] = idx
                    if comment ~= nil and comment ~= "" then
                        carouselCfgComment[k] = comment
                    end
                end
            end
        end
    end
end

f_readCarouselCfg()

local function f_cfgGet(key)
    local v = carouselCfg[string.lower(tostring(key))]
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

local function f_cfgBool(key, default)
    local v = f_cfgGet(key)
    if v == nil then return default end
    v = string.lower(v)
    if v == "true" or v == "1" or v == "yes" or v == "on" then return true end
    if v == "false" or v == "0" or v == "no" or v == "off" then return false end
    return default
end

local function f_cfgNumber(key, default)
    local v = f_cfgGet(key)
    if v == nil then return default end
    return tonumber(v:match("^[^,]*")) or default
end

local function f_cfgString(key, default)
    return f_cfgGet(key) or default
end

-- "a, b, c..." -> {a, b, c} of numbers, or nil when nothing numeric is there
local function f_cfgList(key)
    local v = f_cfgGet(key)
    if v == nil then return nil end
    local out = {}
    for part in v:gmatch("[^,]+") do
        local n = tonumber(part:match("^%s*(.-)%s*$"))
        if n ~= nil then out[#out + 1] = n end
    end
    if #out == 0 then return nil end
    return out
end

if carouselCfgPath ~= nil then
    local n = 0
    for _ in pairs(carouselCfg) do n = n + 1 end
    dbg("system.def -> " .. carouselCfgPath .. " (" .. n .. " keys)")
else
    dbg("system.def not found; using the defaults inside the Lua file")
end

-- The values written in the Lua file, before the system.def spoke. The
-- in-game menu uses them for "RESTORE DEFAULT VALUES" and to tell a key that
-- is absent from the file apart from one that is present.
local carouselCfgDefaults = {
    DEBUG_STAGE_CAROUSEL = DEBUG_STAGE_CAROUSEL,
    DEBUG_DUMP_FUNCTIONS = DEBUG_DUMP_FUNCTIONS,
    FORCE_SELECTED_STAGE = FORCE_SELECTED_STAGE,
    USE_DEBUG_INTERNALS = USE_DEBUG_INTERNALS,
    INCLUDE_RANDOM_STAGE = INCLUDE_RANDOM_STAGE,
    RANDOM_STAGE_MARKER = RANDOM_STAGE_MARKER,
    RANDOM_STAGE_OWN_ROW = RANDOM_STAGE_OWN_ROW,
    STAGE_ROWS_UP = STAGE_ROWS_UP,
    STAGE_ROWS_DOWN = STAGE_ROWS_DOWN,
    STAGE_COLS_LEFT = STAGE_COLS_LEFT,
    STAGE_COLS_RIGHT = STAGE_COLS_RIGHT,
    STAGE_CELL_SPACING_X = STAGE_CELL_SPACING_X,
    STAGE_CELL_SPACING_Y = STAGE_CELL_SPACING_Y,
    STAGE_SLIDE_TIME = STAGE_SLIDE_TIME,
    STAGE_REPEAT_SHORT_ROWS = STAGE_REPEAT_SHORT_ROWS,
    HIDE_NATIVE_STAGE_PORTRAIT = HIDE_NATIVE_STAGE_PORTRAIT,
    HIDE_NATIVE_BY_NIL = HIDE_NATIVE_BY_NIL,
    DRAW_STAGE_PORTRAIT_BG = DRAW_STAGE_PORTRAIT_BG,
    STAGE_LAYERN0 = STAGE_LAYERN0,
    STAGE_EXTRA_OFFSET_X = STAGE_EXTRA_OFFSET_X,
    STAGE_EXTRA_OFFSET_Y = STAGE_EXTRA_OFFSET_Y,
    STAGE_TEXT_POS_X = STAGE_TEXT_POS_X,
    STAGE_TEXT_POS_Y = STAGE_TEXT_POS_Y,
    STAGE_TEXT_FONT_SCALE = STAGE_TEXT_FONT_SCALE,
    STAGE_RANDOM_SCALE = STAGE_RANDOM_SCALE,
    STAGE_RANDOM_OFFSET_X = STAGE_RANDOM_OFFSET_X,
    STAGE_RANDOM_OFFSET_Y = STAGE_RANDOM_OFFSET_Y,
    STAGE_SLOT_OFFSET_X = STAGE_SLOT_OFFSET_X,
    STAGE_SLOT_OFFSET_Y = STAGE_SLOT_OFFSET_Y,
    STAGE_SLOT_ANGLE = STAGE_SLOT_ANGLE,
    STAGE_SLOT_SCALE_X = STAGE_SLOT_SCALE_X,
    STAGE_SLOT_SCALE_Y = STAGE_SLOT_SCALE_Y,
    STAGE_SELECT_DEF_FALLBACK = STAGE_SELECT_DEF_FALLBACK,
    DRAW_STAGE_BG = DRAW_STAGE_BG,
    STAGE_BG_LAYERN0 = STAGE_BG_LAYERN0,
    STAGE_BG_SCALE_X = STAGE_BG_SCALE_X,
    STAGE_BG_SCALE_Y = STAGE_BG_SCALE_Y,
    STAGE_BG_OFFSET_X = STAGE_BG_OFFSET_X,
    STAGE_BG_OFFSET_Y = STAGE_BG_OFFSET_Y,
    LOGO_SFF_NAME = LOGO_SFF_NAME,
    LOGO_LAYERN0 = LOGO_LAYERN0,
}

local carouselStageSettings = {}

-- ROW_LOGO_MAP as written above; f_applyCfgOverrides starts from it, so a row
-- deleted from the system.def (or from the in-game menu) goes back to default
-- instead of keeping a stale entry.
local carouselLogoDefaults = {}
for rowNo, cfg in pairs(ROW_LOGO_MAP) do
    local copy = {}
    for k, v in pairs(cfg) do copy[k] = v end
    carouselLogoDefaults[rowNo] = copy
end

-- ---------------------------------------------------------------------
-- Apply the file over the defaults above. Re-runnable on purpose: the
-- in-game settings menu changes the values in memory and calls this again,
-- so a tweak shows up the next time the stage select opens, without a
-- restart and without touching the file (saving is a separate action).
-- ---------------------------------------------------------------------
local function f_applyCfgOverrides()
    for rowNo in pairs(ROW_LOGO_MAP) do ROW_LOGO_MAP[rowNo] = nil end
    for rowNo, cfg in pairs(carouselLogoDefaults) do
        local copy = {}
        for k, v in pairs(cfg) do copy[k] = v end
        ROW_LOGO_MAP[rowNo] = copy
    end

    -- Keys whose Lua default is nil must be cleared BEFORE the file is read
    -- again, otherwise a value applied by the previous pass survives a line
    -- being deleted (f_cfg* falls back to the current variable) and the
    -- "manual override" rows could never go back to automatic.
    STAGE_SPACING_X_OVERRIDE  = nil
    STAGE_SPACING_Y_OVERRIDE  = nil
    STAGE_BASE_POS_X_OVERRIDE = nil
    STAGE_BASE_POS_Y_OVERRIDE = nil
    LOGO_SFF_PATH             = nil

    DEBUG_STAGE_CAROUSEL   = f_cfgBool("DEBUG_STAGE_CAROUSEL", DEBUG_STAGE_CAROUSEL)
    DEBUG_DUMP_FUNCTIONS   = f_cfgBool("DEBUG_DUMP_FUNCTIONS", DEBUG_DUMP_FUNCTIONS)
    FORCE_SELECTED_STAGE   = f_cfgBool("FORCE_SELECTED_STAGE", FORCE_SELECTED_STAGE)
    USE_DEBUG_INTERNALS    = f_cfgBool("USE_DEBUG_INTERNALS", USE_DEBUG_INTERNALS)

    -- written by the panel's stage style row; only these three exist
    STAGE_SELECT_STYLE = string.lower(tostring(f_cfgString("stage.style", STAGE_SELECT_STYLE) or "carousel"))
    if STAGE_SELECT_STYLE ~= "classic" and STAGE_SELECT_STYLE ~= "sliding" then
        STAGE_SELECT_STYLE = "carousel"
    end

    INCLUDE_RANDOM_STAGE   = f_cfgBool("INCLUDE_RANDOM_STAGE", INCLUDE_RANDOM_STAGE)
    RANDOM_STAGE_MARKER    = f_cfgNumber("RANDOM_STAGE_MARKER", RANDOM_STAGE_MARKER)
    RANDOM_STAGE_OWN_ROW   = f_cfgBool("RANDOM_STAGE_OWN_ROW", RANDOM_STAGE_OWN_ROW)

    STAGE_ROWS_UP          = f_cfgNumber("STAGE_ROWS_UP", STAGE_ROWS_UP)
    STAGE_ROWS_DOWN        = f_cfgNumber("STAGE_ROWS_DOWN", STAGE_ROWS_DOWN)
    STAGE_COLS_LEFT        = f_cfgNumber("STAGE_COLS_LEFT", STAGE_COLS_LEFT)
    STAGE_COLS_RIGHT       = f_cfgNumber("STAGE_COLS_RIGHT", STAGE_COLS_RIGHT)
    STAGE_CELL_SPACING_X   = f_cfgNumber("STAGE_CELL_SPACING_X", STAGE_CELL_SPACING_X)
    STAGE_CELL_SPACING_Y   = f_cfgNumber("STAGE_CELL_SPACING_Y", STAGE_CELL_SPACING_Y)
    STAGE_SLIDE_TIME       = f_cfgNumber("STAGE_SLIDE_TIME", STAGE_SLIDE_TIME)
    if (STAGE_SLIDE_TIME or 0) <= 0 then STAGE_SLIDE_TIME = 1 end
    STAGE_REPEAT_SHORT_ROWS = f_cfgBool("STAGE_REPEAT_SHORT_ROWS", STAGE_REPEAT_SHORT_ROWS)

    -- Sliding layout ([Stage Sliding] block).  The table starts from the Lua
    -- defaults on every pass, so a line deleted from the file falls back
    -- instead of keeping the value the previous pass pushed.
    for k, v in pairs(STAGE_SLIDING_DEFAULTS) do stageSlidingCfg[k] = v end
    local sp = f_cfgList("stage.sliding.pos")
    if sp ~= nil then stageSlidingCfg.pos = {sp[1], sp[2] or sp[1]} end
    stageSlidingCfg.right    = math.max(0, math.floor(f_cfgNumber("stage.sliding.right", stageSlidingCfg.right)))
    stageSlidingCfg.down     = math.max(0, math.floor(f_cfgNumber("stage.sliding.down", stageSlidingCfg.down)))
    stageSlidingCfg.spacingX = f_cfgNumber("stage.sliding.spacing.x", stageSlidingCfg.spacingX)
    stageSlidingCfg.spacingY = f_cfgNumber("stage.sliding.spacing.y", stageSlidingCfg.spacingY)
    stageSlidingCfg.scale    = f_cfgNumber("stage.sliding.portrait.scale", stageSlidingCfg.scale)
    if (stageSlidingCfg.scale or 0) <= 0 then stageSlidingCfg.scale = 1 end
    local spp = f_cfgList("stage.sliding.portrait.pos")
    if spp ~= nil then stageSlidingCfg.posX, stageSlidingCfg.posY = spp[1], spp[2] or 0 end
    stageSlidingCfg.bgScale  = f_cfgNumber("stage.sliding.bg.scale", stageSlidingCfg.bgScale)
    if (stageSlidingCfg.bgScale or 0) <= 0 then stageSlidingCfg.bgScale = 1 end
    stageSlidingCfg.cursorScale = f_cfgNumber("stage.sliding.cursor.scale", stageSlidingCfg.cursorScale)
    if (stageSlidingCfg.cursorScale or 0) <= 0 then stageSlidingCfg.cursorScale = 1 end
    local scp = f_cfgList("stage.sliding.cursor.pos")
    if scp ~= nil then stageSlidingCfg.cursorX, stageSlidingCfg.cursorY = scp[1], scp[2] or 0 end
    stageSlidingCfg.cursorTime = math.floor(f_cfgNumber("stage.sliding.cursor.time", stageSlidingCfg.cursorTime))
    if stageSlidingCfg.cursorTime < 1 then stageSlidingCfg.cursorTime = 1 end
    -- the frame count/ticks are baked into the anim: drop it so the next draw
    -- rebuilds from the new numbers
    stageSlidingCursorAnim, stageSlidingCursorTried = nil, false
    local srp = f_cfgList("stage.sliding.random.pos")
    if srp ~= nil then stageSlidingCfg.randomX, stageSlidingCfg.randomY = srp[1], srp[2] or 0 end
    -- multi-stage slot icon: its own numbers, written only in this block
    local ssp = f_cfgList("stage.sliding.slot.offset")
    if ssp ~= nil then stageSlidingCfg.slotX, stageSlidingCfg.slotY = ssp[1], ssp[2] or 0 end
    stageSlidingCfg.slotAngle = f_cfgNumber("stage.sliding.slot.angle", stageSlidingCfg.slotAngle)
    local sss = f_cfgList("stage.sliding.slot.scale")
    if sss ~= nil then
        stageSlidingCfg.slotScaleX = sss[1] or stageSlidingCfg.slotScaleX
        stageSlidingCfg.slotScaleY = sss[2] or sss[1] or stageSlidingCfg.slotScaleY
    end
    stageSlidingCfg.time     = math.floor(f_cfgNumber("stage.sliding.time", stageSlidingCfg.time))
    if stageSlidingCfg.time < 1 then stageSlidingCfg.time = 1 end
    local sd = string.lower(tostring(f_cfgString("stage.sliding.direction", stageSlidingCfg.direction)))
    stageSlidingCfg.direction = (sd == "right" or sd == "horizontal" or sd == "columns") and "right" or "down"
    local so = string.lower(tostring(f_cfgString("stage.sliding.order", stageSlidingCfg.order)))
    stageSlidingCfg.order = (so:find("up", 1, true) or so:find("vertical", 1, true)
        or so:find("column", 1, true)) and "up" or "left"

    -- the shape or the length may have changed: repack the list next time
    stageSlidingInitialized = false
    stageSlidingView = {top = 0, left = 0}
    stageSlidingTime = 0
    stageSlidingDir = {0, 0}

    HIDE_NATIVE_STAGE_PORTRAIT = f_cfgBool("HIDE_NATIVE_STAGE_PORTRAIT", HIDE_NATIVE_STAGE_PORTRAIT)
    HIDE_NATIVE_BY_NIL         = f_cfgBool("HIDE_NATIVE_BY_NIL", HIDE_NATIVE_BY_NIL)
    DRAW_STAGE_PORTRAIT_BG     = f_cfgBool("DRAW_STAGE_PORTRAIT_BG", DRAW_STAGE_PORTRAIT_BG)
    STAGE_LAYERN0              = f_cfgNumber("STAGE_LAYERN0", STAGE_LAYERN0)
    STAGE_EXTRA_OFFSET_X       = f_cfgNumber("STAGE_EXTRA_OFFSET_X", STAGE_EXTRA_OFFSET_X)
    STAGE_EXTRA_OFFSET_Y       = f_cfgNumber("STAGE_EXTRA_OFFSET_Y", STAGE_EXTRA_OFFSET_Y)
    STAGE_TEXT_POS_X           = f_cfgNumber("STAGE_TEXT_POS_X", STAGE_TEXT_POS_X)
    STAGE_TEXT_POS_Y           = f_cfgNumber("STAGE_TEXT_POS_Y", STAGE_TEXT_POS_Y)
    STAGE_TEXT_FONT_SCALE      = f_cfgNumber("STAGE_TEXT_FONT_SCALE", STAGE_TEXT_FONT_SCALE)
    STAGE_RANDOM_SCALE         = f_cfgNumber("STAGE_RANDOM_SCALE", STAGE_RANDOM_SCALE)
    STAGE_RANDOM_OFFSET_X      = f_cfgNumber("STAGE_RANDOM_OFFSET_X", STAGE_RANDOM_OFFSET_X)
    STAGE_RANDOM_OFFSET_Y      = f_cfgNumber("STAGE_RANDOM_OFFSET_Y", STAGE_RANDOM_OFFSET_Y)
    STAGE_SLOT_OFFSET_X        = f_cfgNumber("STAGE_SLOT_OFFSET_X", STAGE_SLOT_OFFSET_X)
    STAGE_SLOT_OFFSET_Y        = f_cfgNumber("STAGE_SLOT_OFFSET_Y", STAGE_SLOT_OFFSET_Y)
    STAGE_SLOT_ANGLE           = f_cfgNumber("STAGE_SLOT_ANGLE", STAGE_SLOT_ANGLE)
    STAGE_SLOT_SCALE_X         = f_cfgNumber("STAGE_SLOT_SCALE_X", STAGE_SLOT_SCALE_X)
    STAGE_SLOT_SCALE_Y         = f_cfgNumber("STAGE_SLOT_SCALE_Y", STAGE_SLOT_SCALE_Y)
    CAR_CURSOR_SHOW            = f_cfgBool("STAGE_CURSOR_SHOW", true)
    CAR_CURSOR_POS_X           = f_cfgNumber("STAGE_CURSOR_POS_X", 0)
    CAR_CURSOR_POS_Y           = f_cfgNumber("STAGE_CURSOR_POS_Y", 0)

    STAGE_SPACING_X_OVERRIDE   = f_cfgNumber("STAGE_SPACING_X_OVERRIDE", STAGE_SPACING_X_OVERRIDE)
    STAGE_SPACING_Y_OVERRIDE   = f_cfgNumber("STAGE_SPACING_Y_OVERRIDE", STAGE_SPACING_Y_OVERRIDE)
    STAGE_BASE_POS_X_OVERRIDE  = f_cfgNumber("STAGE_BASE_POS_X_OVERRIDE", STAGE_BASE_POS_X_OVERRIDE)
    STAGE_BASE_POS_Y_OVERRIDE  = f_cfgNumber("STAGE_BASE_POS_Y_OVERRIDE", STAGE_BASE_POS_Y_OVERRIDE)

    STAGE_SELECT_DEF_FALLBACK  = f_cfgString("STAGE_SELECT_DEF_FALLBACK", STAGE_SELECT_DEF_FALLBACK)

    DRAW_STAGE_BG      = f_cfgBool("DRAW_STAGE_BG", DRAW_STAGE_BG)
    STAGE_BG_LAYERN0   = f_cfgNumber("STAGE_BG_LAYERN0", STAGE_BG_LAYERN0)
    STAGE_BG_SCALE_X   = f_cfgNumber("STAGE_BG_SCALE_X", STAGE_BG_SCALE_X)
    STAGE_BG_SCALE_Y   = f_cfgNumber("STAGE_BG_SCALE_Y", STAGE_BG_SCALE_Y)
    STAGE_BG_OFFSET_X  = f_cfgNumber("STAGE_BG_OFFSET_X", STAGE_BG_OFFSET_X)
    STAGE_BG_OFFSET_Y  = f_cfgNumber("STAGE_BG_OFFSET_Y", STAGE_BG_OFFSET_Y)

    LOGO_SFF_NAME  = f_cfgString("LOGO_SFF_NAME", LOGO_SFF_NAME)
    LOGO_SFF_PATH  = f_cfgString("LOGO_SFF_PATH", LOGO_SFF_PATH)
    LOGO_LAYERN0   = f_cfgNumber("LOGO_LAYERN0", LOGO_LAYERN0)

    -- logo.rowN = group, number, offsetX, offsetY, scaleX, scaleY ("none" removes it)
    for k in pairs(carouselCfg) do
        local rowNo = k:match("^logo%.row(%d+)$")
        if rowNo ~= nil then
            local n = tonumber(rowNo)
            if f_cfgGet(k):lower() == "none" then
                ROW_LOGO_MAP[n] = nil
            else
                local l = f_cfgList(k)
                if l ~= nil and #l >= 2 then
                    ROW_LOGO_MAP[n] = {
                        group  = l[1],
                        number = l[2],
                        offsetX = l[3] or 0,
                        offsetY = l[4] or 0,
                        scaleX  = l[5] or 1,
                        scaleY  = l[6] or l[5] or 1,
                    }
                end
            end
        end
    end

    -- USE_DEBUG_INTERNALS may have just been switched off
    debugAvailable = false
    if USE_DEBUG_INTERNALS then
        pcall(function()
            if debug ~= nil
                and type(debug.getupvalue) == "function"
                and type(debug.getlocal) == "function" then
                debugAvailable = true
            end
        end)
    end

    -- Stage portrait settings (the [Stage select] / [Stage portraits] blocks),
    -- read in reference space and rescaled to the motif when applied.
    carouselStageSettings = {
    referenceLC     = f_cfgList("REFERENCE_LOCALCOORD") or {1280, 720},
    useStageBoxes   = f_cfgBool("USE_STAGE_BOXES", false),
    stagePos        = f_cfgList("stage.pos"),
    stageLayerno    = f_cfgNumber("stage.layerno", nil),
    portraitSpr     = f_cfgList("stage.portrait.spr"),
    portraitAnim    = f_cfgNumber("stage.portrait.anim", nil),
    portraitOffset  = f_cfgList("stage.portrait.offset"),
    portraitScale   = f_cfgList("stage.portrait.scale"),
    portraitLayerno = f_cfgNumber("stage.portrait.layerno", nil),
    boxBg           = {
        anim    = f_cfgNumber("stage.portrait.bg.anim", nil),
        spr     = f_cfgList("stage.portrait.bg.spr"),
        offset  = f_cfgList("stage.portrait.bg.offset"),
        scale   = f_cfgList("stage.portrait.bg.scale"),
        layerno = f_cfgNumber("stage.portrait.bg.layerno", nil),
    },
    boxRandom       = {
        anim    = f_cfgNumber("stage.portrait.random.anim", nil),
        spr     = f_cfgList("stage.portrait.random.spr"),
        offset  = f_cfgList("stage.portrait.random.offset"),
        scale   = f_cfgList("stage.portrait.random.scale"),
        layerno = f_cfgNumber("stage.portrait.random.layerno", nil),
    },
    boxLoading      = {
        anim    = f_cfgNumber("stage.portrait.loading.anim", nil),
        spr     = f_cfgList("stage.portrait.loading.spr"),
        offset  = f_cfgList("stage.portrait.loading.offset"),
        scale   = f_cfgList("stage.portrait.loading.scale"),
        layerno = f_cfgNumber("stage.portrait.loading.layerno", nil),
    },
    boxSlot         = {
        anim = f_cfgNumber("stage.portrait.slot.anim", nil),
        spr  = f_cfgList("stage.portrait.slot.spr"),
    },
    -- The engine's own stage block ([Select Info] stage.pos, the portrait and
    -- the name font), written by the "classic" stage rows.  Independent from
    -- the keys above: each style keeps its own placement.
    nativePos       = f_cfgList("stage.native.pos"),
    nativeScale     = f_cfgList("stage.native.portrait.scale"),
    nativeFontScale = f_cfgNumber("stage.native.font.scale", nil),
    nativeFontPos   = f_cfgList("stage.native.font.pos"),
    -- Multi-stage icon of the engine's own stage screen (the pack's
    -- stage.portrait.slot).  Own numbers; the carousel and sliding ones are
    -- written in their own sections and never reach this.
    nativeSlotOffset = f_cfgList("stage.native.portrait.slot.offset"),
    nativeSlotAngle  = f_cfgNumber("stage.native.portrait.slot.angle", nil),
    nativeSlotScale  = f_cfgList("stage.native.portrait.slot.scale"),
}
end

f_applyCfgOverrides()

STAGE_SELECT_DEF_PATH = f_detectStageSelectDefPath()

-- Logo SFF: resolved once at load (the walk is cached, so a miss later can
-- retry cheaply). dbg print so a wrong folder name is not a silent failure.
-- Re-called by the in-game menu after a LOGO_SFF_NAME / LOGO_SFF_PATH change.
local function f_resolveLogoSff()
    if not DRAW_ROW_LOGOS then return end
    if LOGO_SFF_PATH == nil then
        LOGO_SFF_PATH = f_findModAsset(LOGO_SFF_NAME)
        dbg("logo SFF -> " .. tostring(LOGO_SFF_PATH or "NOT FOUND under external/mods"))
    end
end

f_resolveLogoSff()


-- =====================================================================
-- SAFE INPUT / SOUND / HOOKS
-- =====================================================================
local function f_playStageSnd(paramName)
    if motif and motif.Snd and motif.select_info and motif.select_info.stage 
       and motif.select_info.stage[paramName] and motif.select_info.stage[paramName].snd then
        sndPlay(motif.Snd, motif.select_info.stage[paramName].snd[1], motif.select_info.stage[paramName].snd[2])
    end
end

local function f_safeGetInput(key)
    local ok, ret = pcall(getInput, -1, key)
    return ok and ret
end

local function f_applyStageVariables(reason)
    if carouselSelectedStageNo == nil then return end

    if carouselSelectedStageNo == RANDOM_STAGE_MARKER then
        carouselForceStageNo = nil
        stageNo = RANDOM_STAGE_MARKER
        stageListNo = 0
        if main then main.stageNo = RANDOM_STAGE_MARKER; main.stageListNo = 0 end
        if start then start.stageNo = RANDOM_STAGE_MARKER; start.stageListNo = 0 end
        return
    end

    if FORCE_SELECTED_STAGE then carouselForceStageNo = carouselSelectedStageNo end
    stageNo = carouselSelectedStageNo

    if carouselSelectedListNo ~= nil then stageListNo = carouselSelectedListNo end

    if main ~= nil then
        main.stageNo = carouselSelectedStageNo
        if carouselSelectedListNo ~= nil then main.stageListNo = carouselSelectedListNo end
        main.t_selectedStages = {carouselSelectedStageNo}
    end

    if start ~= nil then
        start.stageNo = carouselSelectedStageNo
        if carouselSelectedListNo ~= nil then start.stageListNo = carouselSelectedListNo end
        start.stageRef = carouselSelectedStageNo
        start.t_selectedStages = {carouselSelectedStageNo}
        start.selectedStageNo = carouselSelectedStageNo
        start.selectedStage = carouselSelectedStageNo

        if main and main.t_selStages and main.t_selStages[carouselSelectedStageNo] then
            start.stageData = main.t_selStages[carouselSelectedStageNo]
        end
    end

    if main ~= nil and type(main.f_preloadBoostStage) == "function" then
        pcall(main.f_preloadBoostStage, carouselSelectedStageNo)
    end
end

local function f_installRandomHooks()
    if not FORCE_SELECTED_STAGE then return end

    local function wrap(tbl, name, key)
        if tbl ~= nil and type(tbl[name]) == "function" and not hookInstalled[key] then
            originalFunctions[key] = tbl[name]
            tbl[name] = function(...)
                if carouselForceStageNo ~= nil then return carouselForceStageNo end
                return originalFunctions[key](...)
            end
            hookInstalled[key] = true
        end
    end

    wrap(main, "f_randomStage", "main_f_randomStage")
    wrap(main, "f_getRandomStage", "main_f_getRandomStage")
    wrap(start, "f_randomStage", "start_f_randomStage")
    wrap(start, "f_getRandomStage", "start_f_getRandomStage")
end


-- =====================================================================
-- INTERNAL DEBUG FORCE
-- =====================================================================
local function f_setFunctionUpvalues(fn, values, verbose)
    if not debugAvailable or type(fn) ~= "function" then return end
    local i = 1
    while true do
        local ok, name = pcall(debug.getupvalue, fn, i)
        if not ok or name == nil then break end
        if values[name] ~= nil then pcall(debug.setupvalue, fn, i, values[name]) end
        i = i + 1
    end
end

local function f_setTableFunctionUpvalues(tbl, values, verbose)
    if tbl == nil then return end
    for _, fn in pairs(tbl) do
        if type(fn) == "function" then f_setFunctionUpvalues(fn, values, verbose) end
    end
end

local function f_forceInternalStageSelection(confirm, verbose)
    if carouselSelectedStageNo == nil then return end
    local values = {}
    if carouselSelectedStageNo == RANDOM_STAGE_MARKER then
        values.stageListNo = 0
        values.stageNo = RANDOM_STAGE_MARKER
    else
        values.stageListNo = carouselSelectedListNo
        values.stageNo = carouselSelectedStageNo
    end

    if confirm then
        values.stageEnd = true
        values.stageMenu = false
        values.stageSelected = true
        values.stageDone = true
        values.stageSelectEnd = true
    end

    if not debugAvailable then return end

    if original_f_stageMenu ~= nil then f_setFunctionUpvalues(original_f_stageMenu, values, verbose) end
    f_setTableFunctionUpvalues(start, values, verbose)
    f_setTableFunctionUpvalues(main, values, verbose)
end


-- =====================================================================
-- MOTIF STAGE OVERRIDES (from the module system.def)
-- =====================================================================
-- The screenpack's [Stage select] block decides where the native portrait
-- sits, how big it is and which rect it is clipped to. The carousel draws the
-- SAME sprite in up to 25 scattered cells, so a clip rect authored for the
-- single native portrait cuts the other cells. These settings are written
-- into the loaded motif once per screenpack, before the grid captures its base
-- position and before main.f_materializeStagePortrait() builds st.anim_data
-- (that call reads motif.select_info.stage.portrait for scale/window).
local carouselStageAppliedMotif = nil

-- The loaded motif is mutated in place (stage.pos, the portrait fields, the
-- boxes).  The panel can send the stage screen back to the engine's own list
-- ("classic"), which must show the screenpack's values again, so the fields
-- this module writes are copied once, before the first rewrite.
-- What the classic placement last pushed onto the materialized thumbnails (the
-- clip rect, the scale, the parked boxes) and whether something rewrote them
-- since (a restore, or the carousel drawing its full-screen rect over them).
local classicPlacedSig = nil
local classicPlacementDirty = true

local function f_copyPair(t)
    if type(t) ~= "table" then return t end
    return {t[1], t[2]}
end

-- The engine prints the stage name through these text sprites (the carousel
-- blink/done states included), so the name line settings touch all of them.
local STAGE_TEXT_SECTIONS = {"active", "active2", "done"}

local function f_snapshotStageMotif()
    -- another mod reloaded the motif: the snapshot describes the old table, so
    -- restoring from it would write into objects the engine no longer draws
    if stageMotifOriginal ~= nil and stageMotifOriginal.motif ~= motif then
        stageMotifOriginal = nil
    end
    if stageMotifOriginal ~= nil then return end
    local stg = motif and motif.select_info and motif.select_info.stage
    if type(stg) ~= "table" then return end
    local function box(b)
        if type(b) ~= "table" then return nil end
        return {spr = f_copyPair(b.spr), anim = b.anim, offset = f_copyPair(b.offset),
                scale = f_copyPair(b.scale), layerno = b.layerno, pos = f_copyPair(b.pos),
                angle = tonumber(b.angle), AnimData = b.AnimData}
    end
    local function text(sec)
        if type(sec) ~= "table" then return nil end
        return {offset = f_copyPair(sec.offset) or {0, 0},
                scale = f_copyPair(sec.scale) or {1, 1}}
    end
    local art = stg.portrait
    stageMotifOriginal = {motif = motif, pos = f_copyPair(stg.pos), layerno = stg.layerno}
    classicPlacedSig, classicPlacementDirty = nil, true
    stageMotifOriginal.text = {
        active = text(stg.active), active2 = text(stg.active2), done = text(stg.done),
    }
    if type(art) == "table" then
        stageMotifOriginal.portrait = {
            spr = f_copyPair(art.spr), anim = art.anim, offset = f_copyPair(art.offset),
            scale = f_copyPair(art.scale), layerno = art.layerno, pos = f_copyPair(art.pos),
            window = type(art.window) == "table"
                and {art.window[1], art.window[2], art.window[3], art.window[4]} or art.window,
            AnimData = art.AnimData,
            bg = box(art.bg), random = box(art.random), loading = box(art.loading),
            -- multi-stage icon: its own numbers, so a key the def does not
            -- spell out hands that part back to the screenpack
            slot = box(art.slot),
        }
    end
end

local function f_restoreBox(dst, src)
    if type(dst) ~= "table" or type(src) ~= "table" then return end
    dst.spr, dst.anim = src.spr, src.anim
    dst.offset, dst.scale = src.offset, src.scale
    dst.layerno, dst.pos, dst.AnimData = src.layerno, src.pos, src.AnimData
end

-- The bg and RANDOM boxes are parked at (their def offset + stage.pos) once,
-- when the motif loads, and that sum lives in the anim (not in the motif
-- table), so a moved stage needs it written again.  The loading box is drawn
-- at stage.pos every frame and follows on its own.
local function f_parkStageBox(dst, src, px, py)
    if type(dst) ~= "table" or type(src) ~= "table" then return end
    local a = dst.AnimData
    if a == nil or type(animSetPos) ~= "function" then return end
    local ox = tonumber(src.offset and src.offset[1]) or 0
    local oy = tonumber(src.offset and src.offset[2]) or 0
    pcall(animSetPos, a, ox + px, oy + py)
end

-- Base position/scale of one of the stage name sprites, as the screenpack wrote
-- them (the snapshot is taken before the first rewrite).
local function f_stageTextBase(key)
    local o = stageMotifOriginal
    local t = o and o.text and o.text[key]
    local off, sc = t and t.offset or nil, t and t.scale or nil
    return (off and tonumber(off[1]) or 0), (off and tonumber(off[2]) or 0),
           (sc and tonumber(sc[1]) or 1), (sc and tonumber(sc[2]) or 1)
end

-- The engine resets the text sprites to their initial pos/scale before drawing
-- each frame, and textImgSetPos/textImgSetScale write those initials, so the
-- panel's numbers stick in the stage screen too.
local function f_applyStageTextSettings(stg)
    local o = stageMotifOriginal
    if o == nil or type(o.pos) ~= "table" then return end
    if type(textImgSetPos) ~= "function" then return end
    local baseX = (tonumber(o.pos[1]) or 0) + (STAGE_TEXT_POS_X or 0)
    local baseY = (tonumber(o.pos[2]) or 0) + (STAGE_TEXT_POS_Y or 0)
    local mul = STAGE_TEXT_FONT_SCALE or 1
    for _, key in ipairs(STAGE_TEXT_SECTIONS) do
        local sec = stg[key]
        local ts = type(sec) == "table" and sec.TextSpriteData or nil
        if ts ~= nil then
            local ox, oy, sx, sy = f_stageTextBase(key)
            pcall(textImgSetPos, ts, baseX + ox, baseY + oy)
            if type(textImgSetScale) == "function" then
                pcall(textImgSetScale, ts, sx * mul, sy * mul)
            end
        end
    end
end

-- The native stage name: the sprites were parked at the screenpack's stage.pos
-- when the motif loaded, so the configured position replaces that base and the
-- [Native stage] font numbers are applied on top of the screenpack's own
-- offsets and scales.  Independent from the carousel values above.
local function f_applyNativeStageText(stg, px, py)
    local o = stageMotifOriginal
    if o == nil or type(textImgSetPos) ~= "function" then return end
    local s = carouselStageSettings
    local fp = type(s.nativeFontPos) == "table" and s.nativeFontPos or nil
    local fx = (fp and tonumber(fp[1])) or 0
    local fy = (fp and tonumber(fp[2])) or 0
    local mul = s.nativeFontScale or 1
    for _, key in ipairs(STAGE_TEXT_SECTIONS) do
        local sec = stg[key]
        local ts = type(sec) == "table" and sec.TextSpriteData or nil
        if ts ~= nil then
            local ox, oy, sx, sy = f_stageTextBase(key)
            pcall(textImgSetPos, ts, px + ox + fx, py + oy + fy)
            if type(textImgSetScale) == "function" then
                pcall(textImgSetScale, ts, sx * mul, sy * mul)
            end
        end
    end
end


local function f_restoreStageMotif()
    local o = stageMotifOriginal
    local stg = motif and motif.select_info and motif.select_info.stage
    if o == nil or type(stg) ~= "table" then return false end
    if o.motif ~= nil and o.motif ~= motif then
        -- another screenpack: its own values were never captured
        stageMotifOriginal = nil
        return false
    end
    stg.pos, stg.layerno = o.pos, o.layerno
    local art, oa = stg.portrait, o.portrait
    if type(art) == "table" and oa ~= nil then
        art.spr, art.anim = oa.spr, oa.anim
        art.offset, art.scale = oa.offset, oa.scale
        art.layerno, art.pos = oa.layerno, oa.pos
        art.window, art.AnimData = oa.window, oa.AnimData
        f_restoreBox(art.bg, oa.bg)
        f_restoreBox(art.random, oa.random)
        f_restoreBox(art.loading, oa.loading)
        -- multi-stage icon must come back with the rest of the portrait block;
        -- without it the native preview has no AnimData to draw
if type(oa.slot) == "table" then
    if type(art.slot) ~= "table" then art.slot = {} end
    -- Preserve AnimData if it exists in the current motif (preview context)
    local keepAnimData = art.slot.AnimData
    f_restoreBox(art.slot, oa.slot)
    if keepAnimData ~= nil then art.slot.AnimData = keepAnimData end
    if oa.slot.angle ~= nil then art.slot.angle = oa.slot.angle end
end
        if type(o.pos) == "table" then
            local px, py = tonumber(o.pos[1]) or 0, tonumber(o.pos[2]) or 0
            f_parkStageBox(art.bg, oa.bg, px, py)
            f_parkStageBox(art.random, oa.random, px, py)
        end
    end
    if type(o.pos) == "table" then
        local baseX, baseY = tonumber(o.pos[1]) or 0, tonumber(o.pos[2]) or 0
        for _, key in ipairs(STAGE_TEXT_SECTIONS) do
            local sec = stg[key]
            local ts = type(sec) == "table" and sec.TextSpriteData or nil
            if ts ~= nil then
                local ox, oy, sx, sy = f_stageTextBase(key)
                pcall(textImgSetPos, ts, baseX + ox, baseY + oy)
                pcall(textImgSetScale, ts, sx, sy)
            end
        end
    end
    carouselStageAppliedMotif = nil
    classicPlacementDirty = true
    return true
end

-- Every stage thumbnail keeps the clip rect it was materialized with, so
-- rewriting the motif window only affects thumbnails materialized from then on.
-- Only the select screen's anims: vs_anim_data keeps the [VS Screen] rect.
local function f_setStageAnimsWindow(rect)
    if type(rect) ~= "table" or #rect < 4 or type(animSetWindow) ~= "function" then return end
    if type(main) ~= "table" or type(main.t_selStages) ~= "table" then return end
    for _, st in pairs(main.t_selStages) do
        if type(st) == "table" and st.anim_data ~= nil then
            pcall(animSetWindow, st.anim_data, rect[1], rect[2], rect[3], rect[4])
        end
    end
end

-- main.f_materializeStagePortrait bakes def scale x stage portraitscale x
-- localcoord ratio into each thumbnail when it builds it, so a new scale only
-- reaches the ones built afterwards; the existing ones are re-scaled here with
-- the same stack.
local function f_setStageAnimsScale(scale)
    if type(scale) ~= "table" or type(animSetScale) ~= "function" then return end
    if type(main) ~= "table" or type(main.t_selStages) ~= "table" then return end
    local motLC = tonumber(motif and motif.info and motif.info.localcoord
        and motif.info.localcoord[1]) or 0
    if motLC <= 0 then return end
    local sx = tonumber(scale[1]) or 1
    local sy = tonumber(scale[2]) or sx
    for _, st in pairs(main.t_selStages) do
        if type(st) == "table" and st.anim_data ~= nil then
            local stageLC = tonumber(st.localcoord) or motLC
            if stageLC > 0 then
                local mul = (tonumber(st.portraitscale) or 1) * motLC / stageLC
                pcall(animSetScale, st.anim_data, sx * mul, sy * mul)
            end
        end
    end
end

local function f_carouselMotifLocalcoord()
    if motif ~= nil and motif.info ~= nil and motif.info.localcoord ~= nil then
        local w = tonumber(motif.info.localcoord[1]) or 0
        local h = tonumber(motif.info.localcoord[2]) or 0
        if w > 0 and h > 0 then return w, h end
    end
    return 320, 240
end

-- Absolute screen coordinates (stage.pos and the *_offset extra values) are
-- written in the reference localcoord space, the same one the stock HD motif uses,
-- then scaled to the loaded motif: 640,707 of a 1280x720 pack lands on
-- 160,235.7 in a 320x240 one (that pack's own system.def asks 158,240).
-- Relative values (offset, scale) stay as written, in the loaded motif's units.
local function f_refScale()
    local mw, mh = f_carouselMotifLocalcoord()
    local ref = carouselStageSettings.referenceLC
    local rw = tonumber(ref and ref[1]) or mw
    local rh = tonumber(ref and ref[2]) or mh
    if rw <= 0 or rh <= 0 then return 1, 1 end
    return mw / rw, mh / rh
end

local function f_refToMotifPair(v)
    if v == nil then return nil end
    local sx, sy = f_refScale()
    return {v[1] * sx, v[2] * sy}
end

-- The engine draws the native stage portrait at stage.pos + portrait.offset and
-- clips it with portrait.window, a rect in ABSOLUTE screen coordinates (see
-- Anim.SetWindow in the engine source: the draw position is not added to it).
-- Moving the portrait therefore leaves the old box behind and crops it, so the
-- window is translated by exactly the same delta as the block.  The [Native
-- stage] rows supply the numbers; a key the def does not have yet keeps the
-- screenpack's own value, so an untouched install draws exactly as before.
local function f_applyClassicStagePlacement()
    if stageMotifOriginal == nil then f_snapshotStageMotif() end
    local o = stageMotifOriginal
    local stg = motif and motif.select_info and motif.select_info.stage
    if o == nil or type(o.pos) ~= "table" or type(stg) ~= "table" then return false end
    local oa = type(o.portrait) == "table" and o.portrait or nil
    if oa == nil then return false end
    local s = carouselStageSettings
    local sx, sy = f_refScale()

    local baseX = tonumber(o.pos[1]) or 0
    local baseY = tonumber(o.pos[2]) or 0
    local px, py = baseX, baseY
    local cp = s.nativePos
    if type(cp) == "table" then
        local nx, ny = tonumber(cp[1]), tonumber(cp[2])
        if nx ~= nil then px = nx * sx end
        if ny ~= nil then py = ny * sy end
    end

    -- the offset is the screenpack's: the rows move the whole block (portrait,
    -- boxes, name and clip) instead of detaching the picture from it
    local ox = tonumber(oa.offset and oa.offset[1]) or 0
    local oy = tonumber(oa.offset and oa.offset[2]) or 0
    local os = oa.scale or {1, 1}
    local cs = s.nativeScale
    local scale = {
        (cs and tonumber(cs[1])) or tonumber(os[1]) or 1,
        (cs and tonumber(cs[2])) or tonumber(os[2]) or tonumber(os[1]) or 1,
    }

    stg.pos = {px, py}
    local art = type(stg.portrait) == "table" and stg.portrait or nil
    if art ~= nil then
        art.offset = {ox, oy}
        -- the thumbnails materialized from here on read this one
        art.scale = {scale[1], scale[2]}
    end
    -- Multi-stage icon (the screenpack's stage.portrait.slot, drawn by the
    -- engine's own list builder when the slot has several stages).  Numbers are
    -- the pack's own units -- the same the [Select Info] block uses -- and a key
    -- the def does not spell out hands that part back to the screenpack.
    local slotCfg = nil
    local slot = art ~= nil and type(art.slot) == "table" and art.slot or nil
    if slot ~= nil then
        local oSlot = type(oa.slot) == "table" and oa.slot or nil
        local no = s.nativeSlotOffset
        if type(no) == "table" then
            slot.offset = {tonumber(no[1]) or 0, tonumber(no[2]) or 0}
        elseif oSlot ~= nil and type(oSlot.offset) == "table" then
            slot.offset = {oSlot.offset[1], oSlot.offset[2]}
        end
        local na = s.nativeSlotAngle
        if na ~= nil then
            slot.angle = na
        elseif oSlot ~= nil and oSlot.angle ~= nil then
            slot.angle = oSlot.angle
        end
        local ns = s.nativeSlotScale
        if type(ns) == "table" then
            slot.scale = {tonumber(ns[1]) or 1, tonumber(ns[2]) or tonumber(ns[1]) or 1}
        elseif oSlot ~= nil and type(oSlot.scale) == "table" then
            slot.scale = {oSlot.scale[1], oSlot.scale[2]}
        end
        slotCfg = table.concat({
            tonumber(slot.offset and slot.offset[1]) or 0,
            tonumber(slot.offset and slot.offset[2]) or 0,
            tonumber(slot.angle) or 0,
            tonumber(slot.scale and slot.scale[1]) or 1,
            tonumber(slot.scale and slot.scale[2]) or 1,
        }, ",")
        -- The engine draws this icon with main.f_animPosDraw(anim), i.e. at the
        -- position baked into the anim (stage.pos + offset at motif load), so
        -- the numbers above only reach the screen once the handle is moved --
        -- the same treatment f_parkStageBox gives the cell boxes.
        local slotAnim = slot.AnimData
        if slotAnim ~= nil then
            local sox = tonumber(slot.offset and slot.offset[1]) or 0
            local soy = tonumber(slot.offset and slot.offset[2]) or 0
            if type(animSetPos) == "function" then
                pcall(animSetPos, slotAnim, sox + px, soy + py)
            end
            if type(animSetScale) == "function" and type(slot.scale) == "table" then
                pcall(animSetScale, slotAnim, tonumber(slot.scale[1]) or 1,
                    tonumber(slot.scale[2]) or tonumber(slot.scale[1]) or 1)
            end
            if type(animSetAngle) == "function" then
                pcall(animSetAngle, slotAnim, tonumber(slot.angle) or 0)
            end
        end
    end
    f_applyNativeStageText(stg, px, py)

    local w = oa.window
    local rect = nil
    if type(w) == "table" and #w >= 4 then
        local dx, dy = px - baseX, py - baseY
        rect = (dx == 0 and dy == 0) and w or {w[1] + dx, w[2] + dy, w[3] + dx, w[4] + dy}
        if art ~= nil then art.window = rect end
    end

    -- the loops below walk every stage, so they only run again when one of the
    -- numbers (or a rewrite from elsewhere) changed the result
    local sig = table.concat({
        px, py, ox, oy, scale[1], scale[2],
        slotCfg or "",
        rect and rect[1] or "", rect and rect[2] or "",
        rect and rect[3] or "", rect and rect[4] or "",
    }, ",")
    if classicPlacementDirty or sig ~= classicPlacedSig then
        classicPlacedSig, classicPlacementDirty = sig, false
        f_parkStageBox(art and art.bg, oa.bg, px, py)
        f_parkStageBox(art and art.random, oa.random, px, py)
        if rect ~= nil then f_setStageAnimsWindow(rect) end
        f_setStageAnimsScale(scale)
        dbg("classic stage pos=" .. tostring(px) .. "," .. tostring(py)
            .. " scale=" .. table.concat(scale, ",")
            .. " window=" .. (rect and table.concat(rect, ",") or "none"))
    end
    return true
end

-- main.f_materializeStagePortrait loops over BOTH params.anim and params.spr
-- and keeps the first sprite it finds (pairs() order is not stable), so the
-- two keys must not point at different pictures at the same time: whichever
-- one the def does not spell out gets the engine's "none" value (-1).
local function f_pickAnimOrSpr(dst, animVal, sprVal)
    if dst == nil then return end
    if sprVal ~= nil then
        dst.spr = {sprVal[1], sprVal[2]}
        if animVal == nil then dst.anim = -1 end
    end
    if animVal ~= nil then
        dst.anim = animVal
        if sprVal == nil then dst.spr = {-1, -1} end
    end
end

local function f_writeStageBox(dst, cfg)
    if dst == nil or cfg == nil then return end
    f_pickAnimOrSpr(dst, cfg.anim, cfg.spr)
    if cfg.offset  ~= nil then dst.offset = {cfg.offset[1], cfg.offset[2]} end
    if cfg.scale   ~= nil then dst.scale = {cfg.scale[1], cfg.scale[2]} end
    if cfg.layerno ~= nil then dst.layerno = cfg.layerno end
end

-- The number a [Native stage] row shows while the def has no line for it: the
-- screenpack's own value.  Absolute positions are read back into the reference
-- space the rows edit, so the pair the panel prints is the pair it writes.
-- There is no screenpack key for the name font size/position (stock packs only
-- carry the font index and colours), so those two start at neutral values.
local function f_nativeStageBase(key, comp)
    if key == "stage.native.font.scale" then return 1 end
    if key == "stage.native.font.pos" then return 0 end
    local o = stageMotifOriginal
    if o == nil then return nil end
    comp = tonumber(comp) or 1
    if key == "stage.native.pos" then
        local p = o.pos
        if type(p) ~= "table" then return nil end
        local sx, sy = f_refScale()
        local k = (comp == 2) and sy or sx
        if k <= 0 then return nil end
        return (tonumber(p[comp]) or 0) / k
    end
    if key == "stage.native.portrait.scale" then
        local sc = o.portrait and o.portrait.scale
        if type(sc) ~= "table" then return nil end
        return tonumber(sc[comp])
    end
    -- multi-stage icon: the screenpack's own numbers, read back in the units
    -- the rows edit (the pack's), so an untouched install prints them here
    if key == "stage.native.portrait.slot.offset" or key == "stage.native.portrait.slot.scale" then
        local slot = o.portrait and o.portrait.slot
        local v = type(slot) == "table"
            and slot[key == "stage.native.portrait.slot.offset" and "offset" or "scale"] or nil
        if type(v) ~= "table" then return nil end
        return tonumber(v[comp])
    end
    if key == "stage.native.portrait.slot.angle" then
        local slot = o.portrait and o.portrait.slot
        if type(slot) ~= "table" then return nil end
        return tonumber(slot.angle)
    end
    return nil
end


-- The carousel draws its thumbnails all over the screen, so they must never be
-- clipped: the screenpack's stage box rect (motif stage.portrait.window, e.g.
-- 521,567,759,665 in the stock motif) would cut every cell outside it.  The
-- ====================================================================
-- Stage carousel module wrapper (keeps top-level local count under 200)
-- ====================================================================
local function f_stageCarouselModule()
-- full localcoord rect is the only way to clear a clip an anim already carries
-- -- Anim.SetWindow(0,0,0,0) is ignored and keeps the old rect.
local function f_carouselWindowRect()
    local w, h = f_carouselMotifLocalcoord()
    return {0, 0, w, h}
end

local function f_applyCarouselStageSettings()
    local s = carouselStageSettings
    -- Re-read the (possibly just-edited) main position so a change to
    -- "Main offset X/Y" is not reverted to the value captured at load.
    if type(f_cfgList) == "function" then
        local sp = f_cfgList("stage.pos")
        if sp ~= nil then s.stagePos = sp end
    end
    if motif == nil or motif.select_info == nil then return end
    if carouselStageAppliedMotif == motif then return end
    local stg = motif.select_info.stage
    if stg == nil then return end
    f_snapshotStageMotif()
    carouselStageAppliedMotif = motif

    if s.stagePos ~= nil then stg.pos = f_refToMotifPair(s.stagePos) end
    if s.stageLayerno ~= nil then stg.layerno = s.stageLayerno end

    f_applyStageTextSettings(stg)

    local art = stg.portrait
    if art == nil then return end

    f_pickAnimOrSpr(art, s.portraitAnim, s.portraitSpr)
    if s.portraitOffset ~= nil then art.offset = {s.portraitOffset[1], s.portraitOffset[2]} end
    if s.portraitScale  ~= nil then art.scale = {s.portraitScale[1], s.portraitScale[2]} end
    if s.portraitLayerno ~= nil then art.layerno = s.portraitLayerno end
    -- no clip in the carousel (the engine bakes this into every thumbnail it
    -- materializes from here on)
    art.window = f_carouselWindowRect()

    -- bg / random / loading live in the SCREENPACK's system.sff (groups 110,
    -- 111, 113 of the stock HD motif), so they are only overridden when the
    -- def asks for it; otherwise a pack without those sprites loses its
    -- RANDOM cell and its boxes.
    if s.useStageBoxes then
        f_writeStageBox(art.bg, s.boxBg)
        f_writeStageBox(art.random, s.boxRandom)
        f_writeStageBox(art.loading, s.boxLoading)
    end
    local originalSlot = stageMotifOriginal and stageMotifOriginal.portrait
        and stageMotifOriginal.portrait.slot
    local slotCfg = s.boxSlot
    if type(slotCfg) == "table" and (slotCfg.anim ~= nil or slotCfg.spr ~= nil) then
        if type(art.slot) ~= "table" and type(originalSlot) == "table" then
            art.slot = {}
            for k, v in pairs(originalSlot) do art.slot[k] = v end
        end
        if type(art.slot) == "table" then
            -- Keep the anim handle so the icon stays drawable in preview/live
            -- (nil'ing it made f_ensureStageSlotAnim fall back to a snapshot
            -- that could already have lost AnimData).  Only drop it when the
            -- anim number actually changed, so a new sprite can be materialized
            -- on the next reload.
            local oldAnim = art.slot.anim
            if slotCfg.anim ~= nil and oldAnim ~= nil
               and tonumber(slotCfg.anim) ~= tonumber(oldAnim) then
                art.slot.AnimData = nil
            end
            f_pickAnimOrSpr(art.slot, slotCfg.anim, slotCfg.spr)
        end
    elseif type(art.slot) == "table" and type(originalSlot) == "table" then
        art.slot.spr = f_copyPair(originalSlot.spr)
        art.slot.anim = originalSlot.anim
        art.slot.AnimData = originalSlot.AnimData
    end
end

-- Re-applied on every cell draw, so thumbnails materialized before the module
-- ran (native select, previous screenpack) get the same treatment.  extra is an
-- optional multiplier over the [Stage portraits] scale (the sliding list's own
-- "Portrait scale" row); the carousel passes none.
local function f_applyStageAnimSettings(anim, stageNo, extra)
    local s = carouselStageSettings
    if anim == nil then return end

    -- the window is baked in by main.f_materializeStagePortrait with whatever
    -- the motif said; clear it here too, or a thumbnail produced before the
    -- carousel took over keeps the screenpack's stage box clip
    if type(animSetWindow) == "function" then
        local w = f_carouselWindowRect()
        pcall(animSetWindow, anim, w[1], w[2], w[3], w[4])
    end

    if stageNo == nil or stageNo == RANDOM_STAGE_MARKER then return end
    if type(s.portraitScale) ~= "table" or type(animSetScale) ~= "function" then return end
    local st = main ~= nil and main.t_selStages and main.t_selStages[stageNo] or nil
    if st == nil then return end
    local motLC = tonumber(motif and motif.info and motif.info.localcoord
        and motif.info.localcoord[1]) or f_carouselMotifLocalcoord()
    local stageLC = tonumber(st.localcoord) or motLC
    if stageLC <= 0 or motLC <= 0 then return end
    local mul = (tonumber(st.portraitscale) or 1) * motLC / stageLC
    -- same stack main.f_materializeStagePortrait uses: def scale x stage
    -- portraitscale x motif localcoord / stage localcoord
    local k = tonumber(extra) or 1
    pcall(animSetScale, anim, s.portraitScale[1] * mul * k, s.portraitScale[2] * mul * k)
end


-- =====================================================================
-- CAROUSEL DISPLAY SETUP
-- =====================================================================
local function f_setupStageCarouselDisplay()
    if motif == nil or motif.select_info == nil or motif.select_info.stage == nil then return end
    -- Do not re-read system.def here.  The panel's applyOverrides() path
    -- already reloads the file, merges pending edits and calls
    -- cfgMenu.f_applyLive(), which refreshes the motif and invalidates the
    -- cached carousel geometry.  Re-reading on every draw can overwrite the
    -- just-applied runtime values (especially when the panel is editing its
    -- in-memory/JSON override set) while the per-motif guard still considers
    -- the motif current, leaving the preview stuck on old positions/spacing.
    f_applyCarouselStageSettings()

    -- The bg/RANDOM boxes carry their position INSIDE the anim (offset +
    -- stage.pos at motif load) and Anim.SetPos overwrites the base that
    -- Anim.Reset restores, so every coordinate-less draw and the additive
    -- cell draw read it.  The classic placement and the native preview park
    -- them on the [Native stage] numbers and nothing puts the load-time base
    -- back, so the RANDOM cell would sit at a different height than the one
    -- the offsets were tuned against.  Re-assert the snapshot base on every
    -- setup (deposited in the snapshot boxes, whose AnimData survives the
    -- native handles being nil'd), making the cell depend only on the def.
    do
        -- a swapped motif leaves the snapshot holding handles the engine has
        -- already dropped; animSetPos on those faults inside the engine, so the
        -- snapshot is refreshed (or dropped) before it is read here
        f_snapshotStageMotif()
        local o = stageMotifOriginal
        local oa = o and o.portrait
        if oa ~= nil and type(o.pos) == "table" then
            local px, py = tonumber(o.pos[1]) or 0, tonumber(o.pos[2]) or 0
            f_parkStageBox(oa.bg, oa.bg, px, py)
            f_parkStageBox(oa.random, oa.random, px, py)
            -- the classic list parks the same boxes on its own anchor; the
            -- placement is skipped while its signature is unchanged, so it
            -- must know the base was taken back
            classicPlacementDirty = true
        end
    end

    if stageCarouselBasePos == nil then
        if motif.select_info.stage.pos ~= nil then
            stageCarouselBasePos = { motif.select_info.stage.pos[1], motif.select_info.stage.pos[2] }
        else
            stageCarouselBasePos = {0, 0}
        end

        if STAGE_BASE_POS_X_OVERRIDE ~= nil then stageCarouselBasePos[1] = STAGE_BASE_POS_X_OVERRIDE end
        if STAGE_BASE_POS_Y_OVERRIDE ~= nil then stageCarouselBasePos[2] = STAGE_BASE_POS_Y_OVERRIDE end

        local portraitOffsetX = 0
        local portraitOffsetY = 0

        if motif.select_info.stage.portrait and motif.select_info.stage.portrait.offset then
            portraitOffsetX = motif.select_info.stage.portrait.offset[1] or 0
            portraitOffsetY = motif.select_info.stage.portrait.offset[2] or 0
        end

        stagePortraitOffset = {
            portraitOffsetX + STAGE_EXTRA_OFFSET_X,
            portraitOffsetY + STAGE_EXTRA_OFFSET_Y
        }

        stageSpacingX = STAGE_SPACING_X_OVERRIDE or STAGE_CELL_SPACING_X
        stageSpacingY = STAGE_SPACING_Y_OVERRIDE or STAGE_CELL_SPACING_Y
    end

    -- The panel preview draws its own handles. Outside the panel, suppress the
    -- native slot handle so the configured module marker is not drawn twice.
    local panelOpen = (stagePreviewSlotIcon == true)
        or (rawget(_G, "selectConfigPanelOpen") == true)
    if HIDE_NATIVE_STAGE_PORTRAIT and not panelOpen then
        local hiddenPos = {25000, 25000}
        if motif.select_info.stage.portrait ~= nil then
            if motif.select_info.stage.portrait.pos ~= nil then
                motif.select_info.stage.portrait.pos = hiddenPos
            end
            if motif.select_info.stage.portrait.bg ~= nil then
                if motif.select_info.stage.portrait.bg.pos ~= nil then
                    motif.select_info.stage.portrait.bg.pos = hiddenPos
                end
                motif.select_info.stage.portrait.bg.AnimData = nil
            end
            -- the engine draws the RANDOM picture itself while stageListNo == 0
            -- (start.f_selectScreen), and the module sets that for its RANDOM
            -- cell - leaving the handle in place paints a second copy.  The
            -- snapshot keeps it, so the cell draw still has one and the classic
            -- screen gets it back through f_restoreStageMotif.
            if motif.select_info.stage.portrait.random ~= nil then
                motif.select_info.stage.portrait.random.AnimData = nil
            end
            if type(motif.select_info.stage.portrait.slot) == "table" then
                motif.select_info.stage.portrait.slot.AnimData = nil
            end
        end
        motif.select_info.stage.pos = hiddenPos
    end
end


-- =====================================================================
-- BUILD STAGE GRID (COM CACHE)
-- =====================================================================
local function f_parseSelectDefRowsOnce()
    if cachedRawRows ~= nil then return cachedRawRows end

    cachedRawRows = {}
    local ok, raw = pcall(main.f_fileRead, STAGE_SELECT_DEF_PATH, nil, true)

    if ok and raw ~= nil then
        local inSection = false
        local inSlot = false
        local currentRow = {}

        for line in (raw .. "\n"):gmatch("(.-)\r?\n") do
            local trimmed = line:match("^%s*(.-)%s*$")
            if trimmed:match("^%[") then
                inSection = (trimmed:lower() == "[extrastages]")
            elseif inSection then
                if trimmed:lower() == "newline" then
                    if #currentRow > 0 then
                        table.insert(cachedRawRows, currentRow)
                        currentRow = {}
                    end
                elseif trimmed ~= "" and not trimmed:match("^;") then
                    -- select.def slot blocks wrap their stages in "slot {" ... "}":
                    -- the members are still listed in file order, so only the
                    -- braces are dropped instead of being read as stage paths
                    -- (an extra entry per slot shifted every later row of the
                    -- carousel grid).  Several stages per line are counted too,
                    -- the same way the engine adds them.
                    local noComment = trimmed:gsub(";.*$", "")
                    -- One entry per MENU POSITION, the way the engine groups
                    -- [ExtraStages]: a plain line is a position of its own, and
                    -- a "slot { ... }" block (even spread over several lines)
                    -- is a single position holding every listed stage.
                    if noComment:match("^%s*slot%s*{%s*") then
                        table.insert(currentRow, 1)
                        inSlot = not noComment:match("}%s*$")
                    elseif not inSlot then
                        table.insert(currentRow, 1)
                    elseif noComment:match("}%s*$") then
                        inSlot = false
                    end
                end
            end
        end

        if #currentRow > 0 then
            table.insert(cachedRawRows, currentRow)
        end
    end

    return cachedRawRows
end

local function f_buildStageGrid()
    stageGrid = {}
    stageHoverInRow = {}

    stageGroupOfRef = {}

    local slots = type(main.t_selectableStageSlots) == "table" and main.t_selectableStageSlots or nil
    if slots == nil or #slots == 0 then return end

    -- One cell per menu position (one per stage slot), showing the member the
    -- slot currently has selected -- the same picture the engine's own stage
    -- screen would draw for that position.
    local entries = {}
    for gi, group in ipairs(slots) do
        local refs = group.available
        local ref = refs and (refs[group.slot] or refs[1]) or nil
        if ref ~= nil then
            entries[#entries + 1] = ref
            stageGroupOfRef[ref] = gi
        end
    end
    if #entries == 0 then return end

    local rawRows = f_parseSelectDefRowsOnce()
    local idx = 1

    if #rawRows > 0 then
        for _, rawRow in ipairs(rawRows) do
            local row = {}
            for _ = 1, #rawRow do
                if idx <= #entries then
                    table.insert(row, entries[idx])
                    idx = idx + 1
                end
            end
            if #row > 0 then
                table.insert(stageGrid, row)
                stageHoverInRow[#stageGrid] = 1
            end
        end
    end

    -- positions the select.def layout did not describe (hidden stages or ones
    -- added at runtime by character parameters) still need a cell
    if idx <= #entries then
        local row = {}
        for i = idx, #entries do table.insert(row, entries[i]) end
        table.insert(stageGrid, row)
        stageHoverInRow[#stageGrid] = 1
    end

    if INCLUDE_RANDOM_STAGE then
        if RANDOM_STAGE_OWN_ROW then
            table.insert(stageGrid, 1, {RANDOM_STAGE_MARKER})
            table.insert(stageHoverInRow, 1, 1)
        elseif #stageGrid > 0 then
            table.insert(stageGrid[1], 1, RANDOM_STAGE_MARKER)
            stageHoverInRow[1] = 1
        end
    end

    numberOfStageRows = #stageGrid
end


-- =====================================================================
-- SYNCHRONIZE CURRENT SELECTION
-- =====================================================================
-- One stage number pushed onto the engine (and the forced-stage hooks).  The
-- carousel calls it with the cell under its cursor, the sliding list with the
-- cell under its own; everything downstream reads the same globals.
local function f_commitStageSelection(currentStageNo)
    if currentStageNo == nil then return end

    if currentStageNo == RANDOM_STAGE_MARKER then
        carouselSelectedStageNo = RANDOM_STAGE_MARKER
        carouselSelectedListNo = 0
        f_applyStageVariables("sync:random")
        if lastSyncedStageNo ~= RANDOM_STAGE_MARKER then
            f_forceInternalStageSelection(false, false)
            lastSyncedStageNo = RANDOM_STAGE_MARKER
        end
        return
    end

    -- The number pushed to the engine is the slot POSITION, not the index in
    -- the flat stage pool: f_stageMenuRef() resolves the position to the active
    -- member, and feeding it a flat index made it answer nil.
    local gi = stageGroupOfRef[currentStageNo]
    if gi == nil and type(main.t_selectableStageSlots) == "table" then
        for i, group in ipairs(main.t_selectableStageSlots) do
            for _, ref in ipairs(group.available or {}) do
                if ref == currentStageNo then
                    gi = i
                    stageGroupOfRef[currentStageNo] = i
                    break
                end
            end
            if gi ~= nil then break end
        end
    end

    if gi ~= nil then
        carouselSelectedStageNo = currentStageNo
        carouselSelectedListNo = gi
        f_applyStageVariables("sync")
        if lastSyncedStageNo ~= currentStageNo then
            f_forceInternalStageSelection(false, false)
            lastSyncedStageNo = currentStageNo
        end
        return
    end

    carouselSelectedStageNo = currentStageNo
    carouselSelectedListNo = nil
    f_applyStageVariables("sync:fallback")
    if lastSyncedStageNo ~= currentStageNo then
        f_forceInternalStageSelection(false, false)
        lastSyncedStageNo = currentStageNo
    end
end

local function f_syncStageListNo()
    if numberOfStageRows == 0 or stageGrid[stageTrueY] == nil or stageGrid[stageTrueY][stageTrueX] == nil then
        return
    end

    f_commitStageSelection(stageGrid[stageTrueY][stageTrueX])
end

-- Slot switching, reused from the engine: start.f_stageSlotSelected() reads the
-- select.def 'select' commands and [Select Info] cell.slot.next/previous and
-- moves group.slot, exactly like the engine's own stage screen does.  When the
-- member changes, every cell showing that position is repainted with the new
-- stage and the pick is pushed again.
local function f_stageSlotStep()
    local slots = type(main.t_selectableStageSlots) == "table" and main.t_selectableStageSlots or nil
    local gi = carouselSelectedListNo
    local group = slots and gi and slots[gi] or nil
    if group == nil then return false, false end
    local step = start.f_stageSlotSelected
    if type(step) ~= "function" then return false, false end

    local before = group.available and group.available[group.slot] or nil
    local ok, selected, handled = pcall(step, group)
    if not ok then return false, false end
    local after = group.available and group.available[group.slot] or nil
    if after == nil or after == before then return selected, handled end

    stageGroupOfRef[after] = gi
    for r = 1, #stageGrid do
        local row = stageGrid[r]
        for c = 1, #row do
            if stageGroupOfRef[row[c]] == gi then row[c] = after end
        end
    end
    for i = 1, #stageSlidingList do
        if stageGroupOfRef[stageSlidingList[i]] == gi then stageSlidingList[i] = after end
    end

    carouselSelectedStageNo = after
    lastSyncedStageNo = nil
    f_applyStageVariables("sync:slot")
    f_forceInternalStageSelection(false, false)
    if type(resetStagePortraitAnim) == "function" then
        pcall(resetStagePortraitAnim, after, "anim_data")
    end
    if type(main.f_materializeStagePortrait) == "function" then
        pcall(main.f_materializeStagePortrait, after)
    end
    return selected, handled
end


-- =====================================================================
-- SLIDING LIST (dense list + walking window)
-- ---------------------------------------------------------------------
-- The same idea as the character sliding list: the roster becomes one dense
-- list and a window (down + 1 rows by right + 1 columns) follows the cursor,
-- scrolling a single row/column in when it walks past an edge.  The stage
-- cursor is shared by both players, so there is a single pane.  stageGrid and
-- stageTrueX/stageTrueY stay the carousel's cursor and are never touched here.
--
-- [Stage Sliding] direction picks the edge that scrolls:
--   down  (default) the list is exactly as wide as the window and hides ROWS
--   right the list is never taller than the window and hides COLUMNS
-- order picks how the list is numbered: left fills a row at a time (the last
-- row is the partial one), up fills a column at a time (the last column is).
-- =====================================================================
-- list shape for the current direction and window size
local function f_slidingPack()
    local n = #stageSlidingList
    local w = math.max(1, math.floor(tonumber(stageSlidingCfg.right) or 0) + 1)
    local h = math.max(1, math.floor(tonumber(stageSlidingCfg.down) or 0) + 1)
    if stageSlidingCfg.direction == "right" then
        stageSlidingRows = h
        stageSlidingCols = math.max(1, math.ceil(n / h))
    else
        stageSlidingCols = w
        stageSlidingRows = math.max(1, math.ceil(n / w))
    end
end

-- grid position of a list index (inverse of the numbering below)
local function f_slidingCellOf(i)
    local cols = math.max(1, stageSlidingCols)
    local rows = math.max(1, stageSlidingRows)
    if stageSlidingCfg.order == "up" then
        return math.floor((i - 1) / rows), (i - 1) % rows
    end
    return (i - 1) % cols, math.floor((i - 1) / cols)
end

-- list index of a grid position, or nil when the position is past the roster
local function f_slidingIndexAt(x, y)
    local cols = math.max(1, stageSlidingCols)
    local rows = math.max(1, stageSlidingRows)
    if x < 0 or y < 0 or x >= cols or y >= rows then return nil end
    local i
    if stageSlidingCfg.order == "up" then
        i = x * rows + y + 1
    else
        i = y * cols + x + 1
    end
    if i < 1 or i > #stageSlidingList then return nil end
    return i
end

-- rightmost cell of one row (the partial row of "left" order stops early)
local function f_slidingLastX(y)
    for x = math.max(1, stageSlidingCols) - 1, 0, -1 do
        if f_slidingIndexAt(x, y) ~= nil then return x end
    end
    return nil
end

-- Walk-then-scroll: the cursor moves freely inside the window and the window
-- only follows once it passes an edge.  Returns the displacement so the caller
-- can animate one row/column.
local function f_slidingSync(x, y)
    local w = math.max(1, math.floor(tonumber(stageSlidingCfg.right) or 0) + 1)
    local h = math.max(1, math.floor(tonumber(stageSlidingCfg.down) or 0) + 1)
    local view = stageSlidingView
    local oldTop, oldLeft = view.top, view.left

    local top = oldTop
    if y < top then
        top = y
    elseif y > top + h - 1 then
        top = y - h + 1
    end
    view.top = math.max(0, math.min(top, math.max(0, stageSlidingRows - h)))

    local left = oldLeft
    if x < left then
        left = x
    elseif x > left + w - 1 then
        left = x - w + 1
    end
    view.left = math.max(0, math.min(left, math.max(0, stageSlidingCols - w)))

    return view.top - oldTop, view.left - oldLeft
end

-- flattens the carousel grid into the dense list (RANDOM included, holes out)
local function f_buildStageSlidingList()
    stageSlidingList = {}
    for r = 1, #stageGrid do
        local row = stageGrid[r]
        for c = 1, #row do
            if row[c] ~= nil then stageSlidingList[#stageSlidingList + 1] = row[c] end
        end
    end
    f_slidingPack()
    stageSlidingIndex = 1
end

-- One step in a direction, with the same wrap the carousel uses (the list is
-- circular) plus the partial row/column clamp the dense packing needs.
local function f_moveStageSliding(dir)
    local n = #stageSlidingList
    if n == 0 then return end
    local x, y = f_slidingCellOf(stageSlidingIndex)
    local nx, ny = x, y
    local rows = math.max(1, stageSlidingRows)
    local cols = math.max(1, stageSlidingCols)

    if dir == "up" then
        ny = (y - 1 < 0) and (rows - 1) or (y - 1)
        if f_slidingIndexAt(nx, ny) == nil then
            local lx = f_slidingLastX(ny)
            if lx == nil then return end
            nx = lx
        end
    elseif dir == "down" then
        ny = (y + 1 >= rows) and 0 or (y + 1)
        if f_slidingIndexAt(nx, ny) == nil then
            local lx = f_slidingLastX(ny)
            if lx == nil then return end
            nx = lx
        end
    elseif dir == "left" then
        nx = (x - 1 < 0) and (cols - 1) or (x - 1)
        if f_slidingIndexAt(nx, ny) == nil then
            local lx = f_slidingLastX(ny)
            if lx == nil then return end
            nx = lx
        end
    elseif dir == "right" then
        nx = (x + 1 >= cols) and 0 or (x + 1)
        if f_slidingIndexAt(nx, ny) == nil then
            nx = 0
            if f_slidingIndexAt(nx, ny) == nil then return end
        end
    else
        return
    end

    local i = f_slidingIndexAt(nx, ny)
    if i == nil or i == stageSlidingIndex then return end

    stageSlidingIndex = i
    f_playStageSnd("move")
    local dTop, dLeft = f_slidingSync(nx, ny)
    -- a one-step window walk animates; wraps and jumps snap
    if math.abs(dTop) + math.abs(dLeft) == 1 then
        stageSlidingDir = {dLeft, dTop}
        stageSlidingTime = math.max(1, math.floor(tonumber(stageSlidingCfg.time) or 12))
    elseif dTop ~= 0 or dLeft ~= 0 then
        stageSlidingDir = {0, 0}
        stageSlidingTime = 0
    end
    f_commitStageSelection(stageSlidingList[i])
end



-- =====================================================================
-- LOAD ASSETS (PRELOAD SAFE)
-- =====================================================================
local function f_loadLogoSff()
    if not DRAW_ROW_LOGOS then return end
    if logoSffLoaded then return end
    -- Path may still be unresolved (module folder renamed after boot, or the
    -- walk ran before the file existed). Retry is cheap: the listing is cached.
    if LOGO_SFF_PATH == nil or LOGO_SFF_PATH == "" then
        LOGO_SFF_PATH = f_findModAsset(LOGO_SFF_NAME)
        if LOGO_SFF_PATH ~= nil then dbg("logo SFF (late) -> " .. tostring(LOGO_SFF_PATH)) end
    end
    if LOGO_SFF_PATH == nil or LOGO_SFF_PATH == "" or type(sffNew) ~= "function" then return end
    logoSffLoaded = true
    logoAnims = {}

    local result = nil
    if logoSff ~= nil and logoSffSource == LOGO_SFF_PATH then
        result = logoSff -- the file did not change, so the handle is still good
    else
        local ok, fresh = pcall(sffNew, LOGO_SFF_PATH)
        if ok and fresh ~= nil then
            result = fresh
            logoSffSource = LOGO_SFF_PATH
        end
    end
    if result ~= nil then
        logoSff = result
        -- Carrega todos os logos do MAP UMA ÃšNICA VEZ
        for rowIndex, spriteInfo in pairs(ROW_LOGO_MAP) do
            if spriteInfo and spriteInfo.group ~= nil then
                local animStr = (spriteInfo.group or 0) .. ", " .. (spriteInfo.number or 0) .. ", 0, 0, -1"
                local okAnim, anim = pcall(animNew, logoSff, animStr)
                if okAnim and anim ~= nil then
                    -- Aplica a escala logo na criaÃ§Ã£o!
                    if type(animSetScale) == "function" then
                        pcall(animSetScale, anim, spriteInfo.scaleX or 1.0, spriteInfo.scaleY or 1.0)
                    end
                    
                    -- Salva o objeto estÃ¡tico com tudo que ele precisa
                    logoAnims[rowIndex] = {
                        anim = anim,
                        offsetX = spriteInfo.offsetX or 0,
                        offsetY = spriteInfo.offsetY or 0
                    }
                end
            end
        end
    else
        dbg("sffNew FAILED for " .. tostring(LOGO_SFF_PATH))
    end
end

local function f_loadStageBg()
    if stageBgLoaded or not DRAW_STAGE_BG then return end
    stageBgLoaded = true

    if motif.select_info.stage == nil or motif.select_info.stage.portrait == nil or motif.select_info.stage.portrait.bg == nil then
        return
    end

    local bgData = motif.select_info.stage.portrait.bg
    local sprGroup, sprNumber = nil, nil

    if bgData.spr ~= nil then
        if type(bgData.spr) == "table" then
            sprGroup, sprNumber = bgData.spr[1], bgData.spr[2]
        elseif type(bgData.spr) == "string" then
            local g, n = bgData.spr:match("(%d+)%s*,%s*(%d+)")
            if g and n then sprGroup, sprNumber = tonumber(g), tonumber(n) end
        end
    end

    if sprGroup == nil or sprGroup < 0 then return end

    local motifSffPath = nil
    if STAGE_SELECT_DEF_PATH ~= nil then
        local dir = f_getDirectoryFromFilePath(f_normalizePath(STAGE_SELECT_DEF_PATH))
        if dir and dir ~= "" then motifSffPath = dir .. "system.sff" end
    end

    if motifSffPath ~= nil and type(sffNew) == "function" then
        local ok, sff = pcall(sffNew, motifSffPath)
        if ok and sff ~= nil then
            local animStr = sprGroup .. ", " .. (sprNumber or 0) .. ", 0, 0, -1"
            local ok2, anim = pcall(animNew, sff, animStr)
            if ok2 and anim ~= nil then stageBgAnim = anim end
        end
    end
end


-- =====================================================================
-- INITIALIZATION / RESET
-- =====================================================================
local function f_initStageCarousel()
    f_installRandomHooks()
    f_applyCarouselStageSettings()

    if main.t_selectableStages == nil or #main.t_selectableStages == 0 then return false end

    f_buildStageGrid()

    if numberOfStageRows == 0 then return false end

    f_loadLogoSff()
    f_loadStageBg()

    stageTrueY = 1
    stageTrueX = 1
    stageHoverInRow[stageTrueY] = stageTrueX
    stageSlideVer = 0
    stageSlideHor = 0
    stageSlideTimeVer = 0
    stageSlideTimeHor = 0
    stageCarouselConfirmed = false
    confirmExitAttempts = 0

    f_setupStageCarouselDisplay()
    f_syncStageListNo()

    stageCarouselInitialized = true
    return true
end

-- Same as above for the sliding list: the stage grid is still what supplies the
-- roster (and the RANDOM cell), only the cursor is the dense list's own.
local function f_initStageSliding()
    f_installRandomHooks()
    f_applyCarouselStageSettings()

    if main.t_selectableStages == nil or #main.t_selectableStages == 0 then return false end

    f_buildStageGrid()
    if numberOfStageRows == 0 then return false end

    f_loadLogoSff()
    f_loadStageBg()

    f_buildStageSlidingList()
    if #stageSlidingList == 0 then return false end

    -- open on the stage the engine already had selected, when it is in the list
    stageSlidingIndex = 1
    local want = tonumber(stageNo)
    local ln = tonumber(stageListNo)
    if want == nil and ln ~= nil and ln > 0 and type(main.t_selectableStageSlots) == "table" then
        local g = main.t_selectableStageSlots[ln]
        want = g and g.available and g.available[g.slot] or nil
    end
    if want ~= nil then
        for i, stNo in ipairs(stageSlidingList) do
            if stNo == want then stageSlidingIndex = i break end
        end
    end

    stageSlidingView = {top = 0, left = 0}
    stageSlidingTime = 0
    stageSlidingDir = {0, 0}
    stageCarouselConfirmed = false
    confirmExitAttempts = 0

    f_setupStageCarouselDisplay()
    local x, y = f_slidingCellOf(stageSlidingIndex)
    f_slidingSync(x, y)
    f_commitStageSelection(stageSlidingList[stageSlidingIndex])

    stageSlidingInitialized = true
    return true
end

local f_selectResetOriginal = start.f_selectReset
function start.f_selectReset(...)
    if f_selectResetOriginal ~= nil then f_selectResetOriginal(...) end
    -- The stage module hides the native RANDOM handle while its custom list
    -- is active. Restore the screenpack motif after the engine reset.
    pcall(f_restoreStageMotif)
    -- main.f_default() may hand the motif's own [Select Info] values back, so
    -- the stage area is rewritten on every entry into the select screen.
    carouselStageAppliedMotif = nil
    stageCarouselInitialized = false
    stageCarouselConfirmed = false
    confirmExitAttempts = 0
    stageTrueY = 1
    stageTrueX = 1
    stageSlideVer = 0
    stageSlideHor = 0
    stageSlideTimeVer = 0
    stageSlideTimeHor = 0
    stageSlidingInitialized = false
    stageSlidingView = {top = 0, left = 0}
    stageSlidingTime = 0
    stageSlidingDir = {0, 0}
end


-- =====================================================================
-- DRAW FUNCTIONS
-- =====================================================================
-- Multi-stage slot icon -------------------------------------------------
-- One slot can hold several stages (a slot block in select.def, or several
-- stages sharing a position): the engine's own stage screen marks that cell
-- with the pack's stage.portrait.slot picture.  The carousel and the sliding
-- list draw the same sprite, each with ITS OWN numbers ([Carousel]
-- STAGE_SLOT_* / [Stage Sliding] stage.sliding.slot.*), on each cell whose slot
-- really has more than one member. The panel preview forces the marker on its
-- selected cell, including RANDOM, so its placement can be configured.
local stagePreviewSlotIcon = false
local stagePreviewStyle
local stageSlotIconSig
local randomStageFallbackAnim, randomStageFallbackKey, randomStageFallbackMotif

-- Reuse the screenpack handle. The engine creates this from its preloaded
-- stage data, which is not necessarily available through animNew(spr_data).
local function f_ensureStageSlotAnim()
    local stg = motif and motif.select_info and motif.select_info.stage
    local art = type(stg) == "table" and stg.portrait or nil
    local slot = type(art) == "table" and art.slot or nil
    if type(slot) ~= "table" then
        -- recover the whole slot table from the snapshot
        local os = stageMotifOriginal and stageMotifOriginal.portrait and stageMotifOriginal.portrait.slot
        if type(os) == "table" and type(art) == "table" then
            art.slot = {}
            for k, v in pairs(os) do art.slot[k] = v end
            slot = art.slot
        else
            return nil
        end
    end
    local originalSlot = stageMotifOriginal and stageMotifOriginal.portrait
        and stageMotifOriginal.portrait.slot
    local anim = slot.AnimData
        or (type(originalSlot) == "table" and originalSlot.AnimData)
    if anim ~= nil then slot.AnimData = anim end
    return anim, slot
end


local function f_stageSlotGroup(stageNo)
    if stageNo == nil or stageNo == RANDOM_STAGE_MARKER then return nil end
    local gi = stageGroupOfRef[stageNo]
    local slots = (type(main) == "table") and main.t_selectableStageSlots or nil
    local group = (gi ~= nil and type(slots) == "table") and slots[gi] or nil
    if type(group) ~= "table" or type(group.available) ~= "table" then return nil end
    return group
end

local function f_drawStageSlotIcon(stageNo, x, y, cfg)
    local group = f_stageSlotGroup(stageNo)
    if type(x) ~= "number" or type(y) ~= "number" then return end
    -- Live drawing follows the engine's multi-stage rule. During the options
    -- preview, force one marker at the selected cell (including RANDOM) so the
    -- placement settings remain visible and editable.
    local c = (type(cfg) == "table") and cfg or nil
    local count = type(group) == "table" and #group.available or 0
    local preview = (c ~= nil and c.preview == true)
        or stagePreviewSlotIcon == true
        or rawget(_G, "selectConfigPanelOpen") == true
    if count < 2 and not preview then return end

    local anim, slot = f_ensureStageSlotAnim()
    local sig = tostring(preview) .. "|" .. tostring(count) .. "|" .. tostring(anim ~= nil)
    if sig ~= stageSlotIconSig then
        stageSlotIconSig = sig
        dbg("slot icon: preview=" .. tostring(preview) .. " count=" .. tostring(count)
            .. " anim=" .. tostring(anim ~= nil)
            .. " group=" .. tostring(group ~= nil)
            .. " panel=" .. tostring(selectConfigPanelOpen))
    end
    if anim == nil or type(main.f_animPosDraw) ~= "function" then return end
    if type(slot) ~= "table" then slot = {} end

    local angle = tonumber(c and c.angle) or tonumber(STAGE_SLOT_ANGLE) or 0
    local sclX = tonumber(c and c.scaleX) or tonumber(STAGE_SLOT_SCALE_X) or 1
    local sclY = tonumber(c and c.scaleY) or tonumber(STAGE_SLOT_SCALE_Y) or sclX
    local offX = tonumber(c and c.offX) or tonumber(STAGE_SLOT_OFFSET_X) or 0
    local offY = tonumber(c and c.offY) or tonumber(STAGE_SLOT_OFFSET_Y) or 0

    -- Restore the configured base values after drawing so style overrides do
    -- not leak into another preview mode.
    local baseX = (type(slot.scale) == "table") and tonumber(slot.scale[1]) or 1
    local baseY = (type(slot.scale) == "table") and tonumber(slot.scale[2]) or baseX
    local baseAngle = tonumber(slot.angle) or 0
    if type(animSetScale) == "function" then pcall(animSetScale, anim, sclX, sclY) end
    if type(animSetAngle) == "function" then pcall(animSetAngle, anim, angle) end
    if type(animSetLayerno) == "function" then
        pcall(animSetLayerno, anim, tonumber(c and c.layerno) or tonumber(slot.layerno)
            or tonumber(motif.select_info.stage.portrait.layerno) or 2)
    end
    if type(animUpdate) == "function" then pcall(animUpdate, anim) end
    if type(animSetPos) == "function" then
        pcall(animSetPos, anim, x + offX, y + offY)
    end
    main.f_animPosDraw(anim)
    -- start.lua draws motif.select_info.stage.portrait.slot.AnimData later in
    -- the same frame. Keep the original handle available for this draw, then
    -- hide it from the engine so the configured marker appears only once.
    if not preview and motif and motif.select_info and motif.select_info.stage
       and motif.select_info.stage.portrait
       and motif.select_info.stage.portrait.slot == slot then
        slot.AnimData = nil
    end
    if type(animSetScale) == "function" then pcall(animSetScale, anim, baseX, baseY) end
    if type(animSetAngle) == "function" then pcall(animSetAngle, anim, baseAngle) end
end

-- The panel's native stage preview has no engine grid to inherit, so
-- f_drawNativeStage calls this only for a multi-stage slot. The handle keeps
-- the screenpack's native position.
local function f_previewNativeSlotIcon()
    local anim, slot = f_ensureStageSlotAnim()
    if anim == nil or type(main.f_animPosDraw) ~= "function" then
        return
    end
    if type(slot) ~= "table" then slot = {} end
    -- Apply the [Native stage] slot numbers so the five panel rows are visible
    -- immediately (placement may not have touched this handle yet).
    local s = carouselStageSettings
    local ns = (type(s) == "table") and s.nativeSlotScale or nil
    local na = (type(s) == "table") and s.nativeSlotAngle or nil
    local sclX = (type(ns) == "table" and tonumber(ns[1])) or (type(slot.scale) == "table" and tonumber(slot.scale[1])) or 1
    local sclY = (type(ns) == "table" and tonumber(ns[2])) or (type(slot.scale) == "table" and tonumber(slot.scale[2])) or sclX
    local ang = (na ~= nil and tonumber(na)) or tonumber(slot.angle) or 0
    local baseX = (type(slot.scale) == "table" and tonumber(slot.scale[1])) or 1
    local baseY = (type(slot.scale) == "table" and tonumber(slot.scale[2])) or baseX
    local baseAngle = tonumber(slot.angle) or 0
    local stg = motif and motif.select_info and motif.select_info.stage
    local stagePos = type(stg) == "table" and stg.pos or nil
    local offset = type(slot.offset) == "table" and slot.offset or nil
    if type(animSetScale) == "function" then pcall(animSetScale, anim, sclX, sclY) end
    if type(animSetAngle) == "function" then pcall(animSetAngle, anim, ang) end
    if type(animSetLayerno) == "function" then
        pcall(animSetLayerno, anim, tonumber(slot.layerno)
            or tonumber(stg and stg.portrait and stg.portrait.layerno) or 2)
    end
    if type(animUpdate) == "function" then pcall(animUpdate, anim) end
    if type(animSetPos) == "function" then
        pcall(animSetPos, anim,
            (tonumber(stagePos and stagePos[1]) or 0) + (tonumber(offset and offset[1]) or 0),
            (tonumber(stagePos and stagePos[2]) or 0) + (tonumber(offset and offset[2]) or 0))
    end
    main.f_animPosDraw(anim)
    -- FIX: AnimData kept alive (preview-only draw; was nilled here)
    if type(animSetScale) == "function" then pcall(animSetScale, anim, baseX, baseY) end
    if type(animSetAngle) == "function" then pcall(animSetAngle, anim, baseAngle) end
end
rawset(_G, "_nativeSlotIconFn", f_previewNativeSlotIcon)

local function f_drawStageCell(stageNo, x, y, scaleMul)
    if stageNo == nil then return end

    if stageNo == RANDOM_STAGE_MARKER then
        -- The engine's own RANDOM draw is silenced by f_setupStageCarouselDisplay
        -- (its handle is nil'd, the snapshot keeps it), so this is the only copy.
        local art = motif.select_info.stage.portrait
        local rndBox = type(art) == "table" and art.random or nil
        local o = stageMotifOriginal
        local snapBox = type(o) == "table" and type(o.portrait) == "table" and o.portrait.random or nil

        local source = type(rndBox) == "table" and rndBox or snapBox
        local anim = (type(rndBox) == "table" and rndBox.AnimData)
            or (type(snapBox) == "table" and snapBox.AnimData)
            or (motif.select_info.stage.random and motif.select_info.stage.random.AnimData)
        if anim == nil and source ~= nil and type(animNew) == "function" then
            local sprData = motif and motif.files and motif.files.spr_data or nil
            local action = tonumber(source.anim)
            local group = tonumber(source.spr and source.spr[1])
            local number = tonumber(source.spr and source.spr[2])
            local sourceKey = tostring(action) .. ":" .. tostring(group) .. ":" .. tostring(number)
            if randomStageFallbackMotif == motif and randomStageFallbackKey == sourceKey then
                anim = randomStageFallbackAnim
            elseif sprData ~= nil then
                local ok, built
                if action ~= nil and action >= 0 then
                    ok, built = pcall(animNew, sprData, action)
                elseif group ~= nil and number ~= nil then
                    ok, built = pcall(animNew, sprData,
                        string.format("%d,%d, 0,0, -1", group, number))
                end
                if ok and built ~= nil then
                    anim = built
                    randomStageFallbackAnim = built
                    randomStageFallbackKey = sourceKey
                    randomStageFallbackMotif = motif
                    if type(animReset) == "function" then pcall(animReset, built) end
                    if type(animSetLayerno) == "function" then
                        pcall(animSetLayerno, built, tonumber(source.layerno)
                            or tonumber(art and art.layerno) or 2)
                    end
                end
            end
        end
        if anim == nil then return end

        f_applyStageAnimSettings(anim, stageNo)

        -- The picture was laid out for the native box. Each style therefore
        -- positions it relative to that box, while scale is restored after the
        -- draw so the screenpack's native screen keeps its own values.
        local baseX, baseY = 1, 1
        local scaleBox = type(rndBox) == "table" and rndBox or snapBox
        if type(scaleBox) == "table" and type(scaleBox.scale) == "table" then
            baseX = tonumber(scaleBox.scale[1]) or 1
            baseY = tonumber(scaleBox.scale[2]) or 1
        end
        local mul = (tonumber(STAGE_RANDOM_SCALE) or 1) * (tonumber(scaleMul) or 1)
        local canScale = type(animSetScale) == "function"
        if canScale then pcall(animSetScale, anim, baseX * mul, baseY * mul) end
        local targetX, targetY
        if scaleMul ~= nil then
            -- Carousel offsets are absolute tuning for its own anchor and can
            -- move RANDOM entirely off the sliding pane. Sliding uses its cell
            -- position plus the dedicated [Stage Sliding] nudge instead.
            local sx, sy = f_refScale()
            targetX = x + (tonumber(stageSlidingCfg.randomX) or 0) * sx
            targetY = y + (tonumber(stageSlidingCfg.randomY) or 0) * sy
        else
            targetX = x + (tonumber(STAGE_RANDOM_OFFSET_X) or 0)
                + (tonumber(stageSlidingCfg.randomX) or 0)
            targetY = y + (tonumber(STAGE_RANDOM_OFFSET_Y) or 0)
                + (tonumber(stageSlidingCfg.randomY) or 0)
        end
        local portraitOffset = art and art.offset
        local randomOffset = scaleBox and scaleBox.offset
        targetX = targetX + (tonumber(randomOffset and randomOffset[1]) or 0)
            - (tonumber(portraitOffset and portraitOffset[1]) or 0)
        targetY = targetY + (tonumber(randomOffset and randomOffset[2]) or 0)
            - (tonumber(portraitOffset and portraitOffset[2]) or 0)
        if type(animSetLayerno) == "function" then
            pcall(animSetLayerno, anim, tonumber(scaleBox and scaleBox.layerno)
                or tonumber(art and art.layerno) or 2)
        end
        if type(animUpdate) == "function" then pcall(animUpdate, anim) end
        if type(animSetPos) == "function" then pcall(animSetPos, anim, targetX, targetY) end
        main.f_animPosDraw(anim)
        if canScale then pcall(animSetScale, anim, baseX, baseY) end
        return
    end

    local st = main.t_selStages[stageNo]
    if st == nil then return end

    if main.f_preloadBoostStage then pcall(main.f_preloadBoostStage, stageNo) end
    -- Preview runs outside the real stage screen, so portraits may never have
    -- been materialized.  Force it here; the engine no-ops once ready.
    if (st.anim_data == nil or not st.anim_data_ready)
       and type(main.f_materializeStagePortrait) == "function" then
        pcall(main.f_materializeStagePortrait, stageNo)
    end

    -- stages whose def has no [Begin Action 9000] keep the engine's invisible
    -- placeholder anim, so anim_data alone is not proof of a portrait -- but
    -- without materialize the preview stayed blank forever
    if st.anim_data ~= nil then
        f_applyStageAnimSettings(st.anim_data, stageNo, scaleMul)
        -- do not pass STAGE_LAYERN0 as the 4th arg: main.f_animPosDraw treats
        -- it as facing; 0 hides the sprite. Layer is set on the anim itself.
        main.f_animPosDraw(st.anim_data, x, y)
    end
end

local function f_drawStageBg(baseX, baseY, scaleMul)
    if not DRAW_STAGE_BG or stageBgAnim == nil then return end

    if type(animSetScale) == "function" then
        local k = tonumber(scaleMul) or 1
        pcall(animSetScale, stageBgAnim, STAGE_BG_SCALE_X * k, STAGE_BG_SCALE_Y * k)
    end
    if type(animUpdate) == "function" then pcall(animUpdate, stageBgAnim) end

    local bgOffsetX = STAGE_BG_OFFSET_X
    local bgOffsetY = STAGE_BG_OFFSET_Y

    if motif.select_info.stage and motif.select_info.stage.portrait and motif.select_info.stage.portrait.bg and motif.select_info.stage.portrait.bg.offset then
        bgOffsetX = bgOffsetX + (motif.select_info.stage.portrait.bg.offset[1] or 0)
        bgOffsetY = bgOffsetY + (motif.select_info.stage.portrait.bg.offset[2] or 0)
    end

    main.f_animPosDraw(stageBgAnim, baseX + bgOffsetX, baseY + bgOffsetY, STAGE_BG_LAYERN0)
end

-- The engine prints the stage name inline in start.f_selectScreen; the carousel
-- preview is a separate draw, so it prints the same line itself: the engine's
-- text sprite, the screenpack's stage.text format and the cell under the grid
-- cursor (the one the engine's stageListNo points at).  stageNo is for the
-- sliding list, whose cursor is not the carousel's; nil = the carousel's cell.
local function f_drawStageNameText(stageNo)
    local stg = motif and motif.select_info and motif.select_info.stage
    if stg == nil then return end
    local sec = stg.active
    local ts = type(sec) == "table" and sec.TextSpriteData or nil
    if ts == nil or type(textImgDraw) ~= "function" then return end

    local cell = stageNo
    if cell == nil then
        local row = stageGrid and stageGrid[stageTrueY or 1]
        cell = row and row[stageTrueX or 1] or nil
        if cell == nil and row ~= nil then cell = row[1] end
        if cell == nil and stageGrid and stageGrid[1] then cell = stageGrid[1][1] end
    end

    local text = nil
    if cell == RANDOM_STAGE_MARKER then
        local rnd = stg.random
        if type(rnd) == "table" then text = rnd.text end
    elseif cell ~= nil then
        local st = type(main.t_selStages) == "table" and main.t_selStages[cell] or nil
        if st ~= nil then
            -- {i} is the menu position, which is also what the engine names
            -- (the slot position), not the index in the flat stage pool
            local idx = stageGroupOfRef[cell]
            if idx == nil and type(main.t_selectableStages) == "table" then
                for i, stNo in ipairs(main.t_selectableStages) do
                    if stNo == cell then idx = i break end
                end
            end
            if idx ~= nil and type(stg.text) == "string"
               and type(main.f_formatBySpec) == "function" then
                text = main.f_formatBySpec(stg.text, {i = idx, s = st.name})
            else
                text = st.name
            end
        end
    end
    if text == nil then return end

    if type(textImgReset) == "function" then pcall(textImgReset, ts) end
    if type(textImgSetText) == "function" then pcall(textImgSetText, ts, text) end
    pcall(textImgDraw, ts)
end


-- =====================================================================
-- SLIDING CURSOR: THE MODULE'S OWN SFF
-- =====================================================================
-- Group 0 of SelectOptions.sff holds the cursor as a 3-frame loop drawn
-- in the stock HD 1280x720 space, so the anim keeps that localcoord on every
-- screenpack: inheriting a 320x240 motif's space (localScale 1 instead of 3)
-- drew the sprite three times too large.
-- The engine normalises each anim's localcoord into a 320-wide virtual area
-- (anim.go: localScale = v/320, v = lx unless lx*3 > ly*4 then ly*4/3, and
-- offsetX centres that area), so the cell anchor has to be converted from the
-- motif's units for the cursor to keep landing on it.
local STAGE_CURSOR_LC = {1280, 720}

-- localScale/offsetX the engine derives from a localcoord pair
local function f_animLocalcoord(lx, ly)
    local v = lx
    if lx * 3 > ly * 4 then v = ly * 4 / 3 end
    local scale = v / 320
    return scale, -math.floor((lx / scale - 320) / 2)
end

-- motif-space position -> position for an anim drawn with STAGE_CURSOR_LC
local function f_motifToCursorPos(x, y)
    local mw, mh = f_carouselMotifLocalcoord()
    local mScale, mOffset = f_animLocalcoord(mw, mh)
    local cScale, cOffset = f_animLocalcoord(STAGE_CURSOR_LC[1], STAGE_CURSOR_LC[2])
    return (x / mScale + mOffset - cOffset) * cScale,
           (y / mScale) * cScale
end

local function f_slidingCursorAnim()
    if stageSlidingCursorAnim ~= nil then return stageSlidingCursorAnim end
    if stageSlidingCursorTried then return nil end
    stageSlidingCursorTried = true
    if type(sffNew) ~= "function" or type(animNew) ~= "function" then return nil end

    local path = STAGE_SLIDING_CURSOR_SFF_PATH
    local found = f_findModAsset(STAGE_SLIDING_CURSOR_SFF_NAME)
    if found ~= nil then path = found end
    local ok, sff = pcall(sffNew, path)
    if not ok or sff == nil then
        dbg("sliding cursor: sffNew failed for " .. tostring(path))
        return nil
    end

    local ticks = math.max(1, math.floor(tonumber(stageSlidingCfg.cursorTime) or 8))
    local air = "Loopstart\n0,0, 0,0, " .. ticks
        .. "\n0,1, 0,0, " .. ticks
        .. "\n0,2, 0,0, " .. ticks
    local ok2, anim = pcall(animNew, sff, air)
    if not ok2 or anim == nil then
        dbg("sliding cursor: animNew failed on " .. tostring(path))
        return nil
    end

    -- keep the sff handle: the anim only borrows the sprites
    stageSlidingCursorSff, stageSlidingCursorAnim = sff, anim
    dbg("sliding cursor: sff " .. tostring(path))
    return anim
end

local function f_drawStageSlidingCursor(x, y)
    local anim = f_slidingCursorAnim()
    if anim == nil or type(animSetPos) ~= "function" then return end

    -- The engine paints animations by layer, not by call order: the stage
    -- portraits keep stage.portrait.layerno (2 in most packs) and an anim born
    -- from animNew starts at 0, so it would still slide behind them.  Take the
    -- portraits' own number, which is also where the screenpack's box sat.
    if type(animSetLayerno) == "function" then
        local art = motif and motif.select_info and motif.select_info.stage
                and motif.select_info.stage.portrait
        local lay = tonumber(art and art.layerno)
        if lay == nil then
            local o = stageMotifOriginal
            lay = tonumber(o and o.portrait and o.portrait.bg and o.portrait.bg.layerno)
        end
        pcall(animSetLayerno, anim, lay or 2)
    end
    if type(animSetLocalcoord) == "function" then
        pcall(animSetLocalcoord, anim, STAGE_CURSOR_LC[1], STAGE_CURSOR_LC[2])
    end
    if type(animSetScale) == "function" then
        local k = tonumber(stageSlidingCfg.cursorScale) or 1
        pcall(animSetScale, anim, k, k)
    end
    -- the nudge is written in the reference space like pos/spacing; without the
    -- conversion the same number meant a 4x smaller shift on a 1280x720 pack
    -- than on a 320x240 one, so the cursor only sat on the cell in the pack it
    -- was tuned on
    local rsx, rsy = f_refScale()
    local px, py = f_motifToCursorPos(
        x + (tonumber(stageSlidingCfg.cursorX) or 0) * rsx,
        y + (tonumber(stageSlidingCfg.cursorY) or 0) * rsy)
    pcall(animSetPos, anim, px, py)
    pcall(main.f_animPosDraw, anim)
end


-- =====================================================================
-- DRAW SLIDING
-- =====================================================================
-- The window is placed on [Stage Sliding] stage.sliding.pos (reference space,
-- like the other stage positions) and its cells sit on a regular pitch, the
-- same way the character sliding list draws its pane.  While a scroll is
-- running the row/column that is leaving is still drawn, so it slides out
-- instead of popping.  The cursor is the module's own 3-frame sprite (group 0
-- of SelectOptions.sff), painted over the selected cell.
local function f_drawStageSliding()
    f_setupStageCarouselDisplay()
    if not stageSlidingInitialized or #stageSlidingList == 0 then return end

    local cols = math.max(1, stageSlidingCols)
    local rows = math.max(1, stageSlidingRows)
    local w = math.max(1, math.floor(tonumber(stageSlidingCfg.right) or 0) + 1)
    local h = math.max(1, math.floor(tonumber(stageSlidingCfg.down) or 0) + 1)

    local sx, sy = f_refScale()
    local pos = stageSlidingCfg.pos or {}
    local ax = (tonumber(pos[1]) or 0) * sx
    local ay = (tonumber(pos[2]) or 0) * sy
    -- a spacing read that came back 0/absent would pile every cell on the same
    -- point, so the defaults stand in for it (0 spacing is never a usable
    -- layout, and the pane then looks like one single stage picture)
    local pitchX = (tonumber(stageSlidingCfg.spacingX) or 0) * sx
    if pitchX == 0 then pitchX = (tonumber(STAGE_SLIDING_DEFAULTS.spacingX) or 240) * sx end
    local pitchY = (tonumber(stageSlidingCfg.spacingY) or 0) * sy
    if pitchY == 0 then pitchY = (tonumber(STAGE_SLIDING_DEFAULTS.spacingY) or 100) * sy end
    local offX = tonumber(stageSlidingCfg.posX) or 0
    local offY = tonumber(stageSlidingCfg.posY) or 0
    local scaleMul = tonumber(stageSlidingCfg.scale) or 1

    f_drawStageBg(ax, ay, tonumber(stageSlidingCfg.bgScale) or 1)

    local total = math.max(1, math.floor(tonumber(stageSlidingCfg.time) or 1))
    local frac = (stageSlidingTime > 0) and (stageSlidingTime / total) or 0
    local dirX = stageSlidingDir[1] or 0
    local dirY = stageSlidingDir[2] or 0
    -- fractional window origin: at frac = 1 the list still sits at the old
    -- window, so the incoming row/column enters from just outside it
    local top = stageSlidingView.top - dirY * frac
    local left = stageSlidingView.left - dirX * frac

    local first, last = stageSlidingView.top, stageSlidingView.top + h - 1
    if frac > 0 and dirY == 1 then
        first = first - 1
    elseif frac > 0 and dirY == -1 then
        last = last + 1
    end
    local firstC, lastC = stageSlidingView.left, stageSlidingView.left + w - 1
    if frac > 0 and dirX == 1 then
        firstC = firstC - 1
    elseif frac > 0 and dirX == -1 then
        lastC = lastC + 1
    end

    for r = first, last do
        if r >= 0 and r < rows then
            for c = firstC, lastC do
                if c >= 0 and c < cols then
                    local i = f_slidingIndexAt(c, r)
                    if i ~= nil then
                        local stageNo = stageSlidingList[i]
                        local cellX = ax + (c - left) * pitchX + offX
                        local cellY = ay + (r - top) * pitchY + offY
                        f_drawStageCell(stageNo, cellX, cellY, scaleMul)
                    end
                end
            end
        end
    end

    -- The cursor is last so it stays in front of the portraits and slot markers.
    local selC, selR = f_slidingCellOf(stageSlidingIndex)
    if selC ~= nil then
        local cx = ax + (selC - left) * pitchX + offX
        local cy = ay + (selR - top) * pitchY + offY
        f_drawStageSlidingCursor(cx, cy)
        local markerIndex = stageSlidingIndex
        local markerC, markerR = f_slidingCellOf(markerIndex)
        if markerC ~= nil then
            local markerX = ax + (markerC - left) * pitchX + offX
            local markerY = ay + (markerR - top) * pitchY + offY
            -- In the options preview, draw the slot indicator directly over
            -- the first cell (RANDOM) regardless of its stage-slot membership.
            f_drawStageSlotIcon(stageSlidingList[markerIndex], markerX, markerY, {
                offX = tonumber(stageSlidingCfg.slotX) or 0,
                offY = tonumber(stageSlidingCfg.slotY) or 0,
                angle = tonumber(stageSlidingCfg.slotAngle) or 0,
                scaleX = tonumber(stageSlidingCfg.slotScaleX) or 1,
                scaleY = tonumber(stageSlidingCfg.slotScaleY) or 1,
                preview = stagePreviewSlotIcon == true,
            })
        end
    end
end

-- Panel preview of the sliding list.  The real list opens on whatever stage the
-- select screen had selected, so the preview used to start wherever the cursor
-- had been left; here the cursor is always the FIRST slot, and the index/window
-- are put back after the frame so the running list does not move.
local function f_previewStageSliding()
    -- Always rebuild when the list is empty: a previous visit to the real
    -- stage screen may have left stageSlidingInitialized true while a style
    -- switch (or motif restore) cleared the grid underneath.
    if stageSlidingInitialized ~= true or #stageSlidingList == 0 or numberOfStageRows == 0 then
        stageSlidingInitialized = false
        -- ensure the engine tables the grid builder needs exist (panel may open
        -- before the real stage screen has built them)
        if type(main) == "table" then
            if (type(main.t_selectableStages) ~= "table" or #main.t_selectableStages == 0)
               and type(main.t_selStages) == "table" then
                local built = {}
                for i, st in pairs(main.t_selStages) do
                    local n = tonumber(i)
                    if n ~= nil and type(st) == "table" then built[#built + 1] = n end
                end
                table.sort(built)
                if #built > 0 then main.t_selectableStages = built end
            end
            if (type(main.t_selectableStageSlots) ~= "table" or #main.t_selectableStageSlots == 0)
               and type(main.t_selectableStages) == "table" then
                local slots = {}
                for _, ref in ipairs(main.t_selectableStages) do
                    slots[#slots + 1] = {available = {ref}, slot = 1}
                end
                if #slots > 0 then main.t_selectableStageSlots = slots end
            end
        end
        f_initStageSliding()
    end
    if stageSlidingInitialized ~= true or #stageSlidingList == 0 then
        return false
    end

    local keepIndex = stageSlidingIndex
    local keepView = stageSlidingView
    local keepDir = stageSlidingDir
    local keepTime = stageSlidingTime

    stageSlidingIndex = 1
    stageSlidingView = {top = 0, left = 0}
    stageSlidingDir = {0, 0}
    stageSlidingTime = 0
    local x, y = f_slidingCellOf(stageSlidingIndex)
    f_slidingSync(x, y)

    -- the list is what the preview is for, so it is drawn in its own call: an
    -- error in the name text below must not throw the whole frame away (the
    -- panel would then paint the engine's stage block over it)
    local drawn, err = false, nil
    local okList, listErr = pcall(f_drawStageSliding)
    if okList then
        drawn = true
        -- the engine prints the name in start.f_selectScreen; the panel paints
        -- the select screen on its own, and the sliding cursor is the dense
        -- list's, so it is passed in
        local okName, nameErr = pcall(f_drawStageNameText, stageSlidingList[stageSlidingIndex])
        if not okName then err = nameErr end
    else
        err = listErr
    end

    stageSlidingIndex = keepIndex
    stageSlidingView = keepView
    stageSlidingDir = keepDir
    stageSlidingTime = keepTime
    if err ~= nil then dbg("stage sliding preview failed: " .. tostring(err)) end
    return drawn
end
rawset(_G, "_slidingPreviewFn", f_previewStageSliding)


-- =====================================================================
-- DRAW CAROUSEL
-- =====================================================================
local function f_drawStageCarousel()
    f_setupStageCarouselDisplay()
    if not stageCarouselInitialized or numberOfStageRows == 0 or stageCarouselBasePos == nil then return end

    local baseX = stageCarouselBasePos[1] + stagePortraitOffset[1]
    local baseY = stageCarouselBasePos[2] + stagePortraitOffset[2]

    -- Fundo Ãºnico (estÃ¡tico)
    f_drawStageBg(baseX, baseY)

    local offsetVer = stageSlideVer * (stageSpacingY / STAGE_SLIDE_TIME * stageSlideTimeVer)
    local offsetHor = stageSlideHor * (stageSpacingX / STAGE_SLIDE_TIME * stageSlideTimeHor)

    -- =================================================================
    -- 1. DESENHA OS THUMBNAILS DOS STAGES (apenas linhas visÃ­veis)
    -- =================================================================
    local function f_drawRowWithNeighbors(row, rowX, rowY, anchorCol)
        local rowData = stageGrid[row]
        if rowData == nil or #rowData == 0 then return end

        local colCount = #rowData
        local anchor = math.min(anchorCol or 1, colCount)
        -- A row with fewer stages than visible columns repeats its thumbnails around
        -- the anchor instead of leaving holes; the RANDOM row (one cell) then fills the
        -- whole pane (e.g. 2 right columns -> three RANDOM portraits).  Rows wide
        -- enough to fill the pane keep drawing each stage only once.
        local repeatFill = STAGE_REPEAT_SHORT_ROWS
            and colCount < (math.floor(tonumber(STAGE_COLS_LEFT) or 0) + 1
                + math.floor(tonumber(STAGE_COLS_RIGHT) or 0))
        local used = {}
        used[anchor] = true
        f_drawStageCell(rowData[anchor], rowX, rowY)

        for h = 1, STAGE_COLS_RIGHT do
            local col = ((anchor + h - 1) % colCount) + 1
            if repeatFill or not used[col] then
                used[col] = true
                f_drawStageCell(rowData[col], rowX + (stageSpacingX * h), rowY)
            end
        end
        for h = 1, STAGE_COLS_LEFT do
            local col = ((anchor - h - 1) % colCount) + 1
            if repeatFill or not used[col] then
                used[col] = true
                f_drawStageCell(rowData[col], rowX - (stageSpacingX * h), rowY)
            end
        end
    end

    -- Fileira Central (Ativa)
    f_drawRowWithNeighbors(stageTrueY, baseX + offsetHor, baseY + offsetVer, stageTrueX)

    -- The row that wraps back above/below the cursor (the grid is smaller than
    -- the visible rows) is the cursor's own row: same anchor, same slide.  The
    -- other rows keep their own anchor and stay put.
    local function f_rowX(row)
        return (row == stageTrueY) and (baseX + offsetHor) or baseX
    end

    -- Fileiras Acima
    for n = 1, STAGE_ROWS_UP do
        local row = ((stageTrueY - n - 1) % numberOfStageRows) + 1
        if stageGrid[row] ~= nil then
            local rowY = baseY - (stageSpacingY * n) + offsetVer
            f_drawRowWithNeighbors(row, f_rowX(row), rowY, math.min(stageHoverInRow[row] or 1, #stageGrid[row]))
        end
    end

    -- Fileiras Abaixo
    for n = 1, STAGE_ROWS_DOWN do
        local row = ((stageTrueY + n - 1) % numberOfStageRows) + 1
        if stageGrid[row] ~= nil then
            local rowY = baseY + (stageSpacingY * n) + offsetVer
            f_drawRowWithNeighbors(row, f_rowX(row), rowY, math.min(stageHoverInRow[row] or 1, #stageGrid[row]))
        end
    end

    -- =================================================================
    -- 2. DESENHA OS LOGOS DAS LINHAS (DireÃ§Ã£o e AnimaÃ§Ã£o Corrigidas)
    -- =================================================================
    if DRAW_ROW_LOGOS and logoSff ~= nil then
        -- CÃ¡lculo da distÃ¢ncia vertical dinÃ¢mica
        local screenHeight = (config and config.Height) or 480
        local baseHeight = (motif and motif.info and motif.info.localcoord and motif.info.localcoord[2]) or 720
        local scaleY = screenHeight / baseHeight
        local dynamicLogoSpacingY = (stageSpacingY * scaleY) / 2

        -- AnimaÃ§Ã£o alinhada com a direÃ§Ã£o natural do movimento
        local animatedOffsetY = 0
        if stageSlideTimeVer > 0 then
            animatedOffsetY = stageSlideVer * (dynamicLogoSpacingY / STAGE_SLIDE_TIME * stageSlideTimeVer)
        end

        -- FunÃ§Ã£o auxiliar de desenho direto
        local function f_drawLogoAtRow(gridRow, targetY)
            local validRow = ((gridRow - 1) % numberOfStageRows) + 1
            local logoObj = logoAnims[validRow]

            if logoObj ~= nil then
                if type(animUpdate) == "function" then
                    pcall(animUpdate, logoObj.anim)
                end

                main.f_animPosDraw(
                    logoObj.anim,
                    baseX + logoObj.offsetX,
                    targetY + logoObj.offsetY,
                    LOGO_LAYERN0
                )
            end
        end

        -- 1. LINHA CENTRAL
        f_drawLogoAtRow(stageTrueY, baseY + animatedOffsetY)

        -- 2. LINHAS DE CIMA
        for n = 1, STAGE_ROWS_UP do
            local rowY = baseY - (dynamicLogoSpacingY * n) + animatedOffsetY
            f_drawLogoAtRow(stageTrueY - n, rowY)
        end

        -- 3. LINHAS DE BAIXO
        for n = 1, STAGE_ROWS_DOWN do
            local rowY = baseY + (dynamicLogoSpacingY * n) + animatedOffsetY
            f_drawLogoAtRow(stageTrueY + n, rowY)
        end
    end

    -- Animated stage cursor LAST so it sits in front of portraits and logos.
    -- Uses the same sprite as the sliding stage list; position/nudge are the
    -- new [Carousel] keys below.  The multi-stage marker rides with it: the
    -- cursor is the grid centre, so those five [Carousel] slot rows are read
    -- from there (and the preview reaches it even over the RANDOM cell).
    local rowData = stageGrid[stageTrueY]
    local col = math.min(stageTrueX, rowData and #rowData or 1)
    local selX = baseX + offsetHor + (col - stageTrueX) * stageSpacingX
    local selY = baseY + offsetVer
    if CAR_CURSOR_SHOW ~= false then
        local rsx, rsy = f_refScale()
        f_drawStageSlidingCursor(
            selX + (tonumber(CAR_CURSOR_POS_X) or 0) * rsx,
            selY + (tonumber(CAR_CURSOR_POS_Y) or 0) * rsy)
    end
    f_drawStageSlotIcon(rowData and rowData[col] or nil, selX, selY)
end

-- =====================================================================
-- CONFIRMATION & MENU OVERRIDE
-- =====================================================================
local function f_confirmPressed(cmd)
    if type(main.f_btnPalNo) == "function" then
        if cmd ~= nil then
            local ok, val = pcall(main.f_btnPalNo, cmd)
            if ok and val ~= nil and val > 0 then return true end
        end
        if main.p1Cmd ~= nil then
            local ok, val = pcall(main.f_btnPalNo, main.p1Cmd)
            if ok and val ~= nil and val > 0 then return true end
        end
    end

    local buttons = {"a", "b", "c", "x", "y", "z", "s"}
    for _, b in ipairs(buttons) do
        if f_safeGetInput(b) or f_safeGetInput("$" .. b) then return true end
    end
    return false
end

-- The stage screen keeps drawing for a few frames after the pick while the
-- engine leaves it; both stage styles share that tail.
local function f_stageConfirmedFrame(drawFn)
    confirmExitAttempts = confirmExitAttempts + 1
    f_applyStageVariables("confirmed:frame")
    f_forceInternalStageSelection(true, confirmExitAttempts <= 3)
    if drawFn ~= nil then drawFn() end

    start.stageEnd = true
    start.stageMenu = false
    start.stageSelected = true
    start.stageSelect = false
    start.stageSelectMenu = false
    start.stageScreen = false
    return true
end

-- Commit the stage under the cursor and leave the stage screen.  Shared by both
-- stage styles: the carousel already synced its cell into the globals above,
-- the sliding list does the same on every move.
local function f_stageConfirm(cmd)
    stageCarouselConfirmed = true
    confirmExitAttempts = 1
    f_playStageSnd("done")

    carouselForceStageNo = (carouselSelectedStageNo == RANDOM_STAGE_MARKER) and nil or carouselSelectedStageNo

    f_applyStageVariables("confirm:before")
    f_forceInternalStageSelection(true, true)

    if type(start.f_stageSelect) == "function" then pcall(start.f_stageSelect, cmd) end
    if type(main.f_stageSelect) == "function" then pcall(main.f_stageSelect, cmd) end

    if carouselSelectedStageNo ~= RANDOM_STAGE_MARKER then
        if type(start.f_setStage) == "function" then pcall(start.f_setStage, carouselSelectedStageNo) end
        if type(main.f_setStage) == "function" then pcall(main.f_setStage, carouselSelectedStageNo) end
    end

    if original_f_stageMenu ~= nil and original_f_stageMenu ~= start.f_stageMenu then
        pcall(original_f_stageMenu, cmd)
    end

    f_applyStageVariables("confirm:after")
    f_forceInternalStageSelection(true, true)

    start.stageEnd = true
    start.stageMenu = false
    start.stageSelected = true
    start.stageSelect = false
    start.stageSelectMenu = false
    start.stageScreen = false
    return true
end

-- Sliding stage screen: the walking window instead of the carousel grid.  The
-- engine still prints the stage name itself (it reads the globals this list
-- syncs on every move), so there is nothing to draw besides the cells.
local function f_stageMenuSliding(cmd)
    if not stageSlidingInitialized then f_initStageSliding() end
    if not stageSlidingInitialized then return false end

    if stageCarouselConfirmed then return f_stageConfirmedFrame(f_drawStageSliding) end

    if stageSlidingTime > 0 then stageSlidingTime = stageSlidingTime - 1 end

    local cell = motif.select_info.cell
    if getInput(-1, cell.up.key) then
        f_moveStageSliding("up")
    elseif getInput(-1, cell.down.key) then
        f_moveStageSliding("down")
    elseif getInput(-1, cell.left.key) then
        f_moveStageSliding("left")
    elseif getInput(-1, cell.right.key) then
        f_moveStageSliding("right")
    end

    local slotSelected, slotHandled = f_stageSlotStep()
    f_drawStageSliding()

    if carouselSelectedStageNo ~= nil
        and (slotSelected or (not slotHandled and f_confirmPressed(cmd))) then
        return f_stageConfirm(cmd)
    end
    return false
end

function start.f_stageMenu(...)
    local cmd = ...
    if STAGE_SELECT_STYLE == "classic" then
        -- the panel chose the engine's own stage list: keep the forced-stage
        -- hooks out of the way and let the untouched function run
        carouselForceStageNo = nil
        if original_f_stageMenu ~= nil then
            -- the motif only exists once the select screen is built, so the
            -- placement is re-asserted here (no-op unless something moved)
            pcall(f_applyClassicStagePlacement)
            return original_f_stageMenu(cmd)
        end
        return false
    end

    f_installRandomHooks()

    if STAGE_SELECT_STYLE == "sliding" then
        return f_stageMenuSliding(cmd)
    end

    if not stageCarouselInitialized then f_initStageCarousel() end
    if not stageCarouselInitialized then return false end

    if stageCarouselConfirmed then
        return f_stageConfirmedFrame(f_drawStageCarousel)
    end

    if stageSlideTimeVer > 0 then stageSlideTimeVer = stageSlideTimeVer - 1 end
    if stageSlideTimeHor > 0 then stageSlideTimeHor = stageSlideTimeHor - 1 end

    if getInput(-1, motif.select_info.cell.up.key) then
        f_playStageSnd("move")
        stageHoverInRow[stageTrueY] = stageTrueX
        stageTrueY = ((stageTrueY - 2) % numberOfStageRows) + 1
        stageTrueX = math.min(stageHoverInRow[stageTrueY] or 1, #stageGrid[stageTrueY])
        stageSlideVer = -1
        stageSlideTimeVer = STAGE_SLIDE_TIME

    elseif getInput(-1, motif.select_info.cell.down.key) then
        f_playStageSnd("move")
        stageHoverInRow[stageTrueY] = stageTrueX
        stageTrueY = (stageTrueY % numberOfStageRows) + 1
        stageTrueX = math.min(stageHoverInRow[stageTrueY] or 1, #stageGrid[stageTrueY])
        stageSlideVer = 1
        stageSlideTimeVer = STAGE_SLIDE_TIME

    elseif getInput(-1, motif.select_info.cell.right.key) then
        if stageGrid[stageTrueY] ~= nil and #stageGrid[stageTrueY] > 1 then
            f_playStageSnd("move")
            stageTrueX = (stageTrueX % #stageGrid[stageTrueY]) + 1
            stageHoverInRow[stageTrueY] = stageTrueX
            stageSlideHor = 1
            stageSlideTimeHor = STAGE_SLIDE_TIME
        end

    elseif getInput(-1, motif.select_info.cell.left.key) then
        if stageGrid[stageTrueY] ~= nil and #stageGrid[stageTrueY] > 1 then
            f_playStageSnd("move")
            stageTrueX = ((stageTrueX - 2) % #stageGrid[stageTrueY]) + 1
            stageHoverInRow[stageTrueY] = stageTrueX
            stageSlideHor = -1
            stageSlideTimeHor = STAGE_SLIDE_TIME
        end
    end

    f_syncStageListNo()
    local slotSelected, slotHandled = f_stageSlotStep()
    f_drawStageCarousel()

    -- same rule as the engine's stage menu: a slot press owns the frame, and a
    -- 'select' command that picked a member confirms right away
    if carouselSelectedStageNo ~= nil
        and (slotSelected or (not slotHandled and f_confirmPressed(cmd))) then
        return f_stageConfirm(cmd)
    end

    return false
end

    return {
        f_buildStageGrid = f_buildStageGrid,
        f_drawStageCarousel = f_drawStageCarousel,
        f_drawStageSliding = f_drawStageSliding,
        f_drawStageNameText = f_drawStageNameText,
        f_initStageSliding = f_initStageSliding,
        f_applyCarouselStageSettings = f_applyCarouselStageSettings,
        f_loadLogoSff = f_loadLogoSff,
        f_loadStageBg = f_loadStageBg,
        f_parseSelectDefRowsOnce = f_parseSelectDefRowsOnce,
    }
end

local SC = f_stageCarouselModule()


-- =====================================================================
-- INITIAL HOOKS & PRELOAD ASSETS
-- =====================================================================
f_installRandomHooks()

-- PrÃ©-carrega o select.def e os SFFs no boot do jogo
pcall(function()
    SC.f_parseSelectDefRowsOnce()
    SC.f_loadLogoSff()
    SC.f_loadStageBg()
    local _zz = motif.select_info.stage.portrait
    print(string.format("[ZZL] portrait.layerno=%s bg.layerno=%s random.layerno=%s loading.layerno=%s portrait.spr=%s bg.spr=%s bg.anim=%s",
        tostring(_zz.layerno), tostring(_zz.bg and _zz.bg.layerno), tostring(_zz.random and _zz.random.layerno),
        tostring(_zz.loading and _zz.loading.layerno), tostring(_zz.spr), tostring(_zz.bg and _zz.bg.spr),
        tostring(_zz.bg and _zz.bg.anim)))
end)


-- =====================================================================
-- IN-GAME SETTINGS MENU  (CONFIGURATIONS > CAROUSEL STAGE)
-- =====================================================================
-- The module adds its own entry to the title menu and edits
-- external/mods/CarouselStageSelect/system.def from inside the game, so the
-- carousel can be tuned without a text editor. Nothing restarts: every change
-- goes straight through f_applyCfgOverrides(), so it is live the next time the
-- stage select opens. Saving is a separate action and rewrites ONLY the lines
-- that changed, keeping the sections, the blank lines and the comments.
--
-- Def keys that drive this section (all of them optional):
--   menu.itemname.configurations  label of the parent submenu
--   menu.itemname.carouselstage   label of our entry
--   menu.submenu.carouselstage    where CONFIGURATIONS goes:
--       MAIN (default) | FIRST | BEFORE:<item> | AFTER:<item> | IN:<group>
--       with an optional second directive: IN:<group> FIRST | IN:<group> AFTER:<item>
--   When both label keys are missing (or commented out) the module stays out
--   of the main menu entirely.
local cfgMenu = {dirty = {}, removed = {}, old = {}, items = {}, byName = {}, rowByKey = {}, groupOf = {}}
rawset(_G, "cfgMenu", cfgMenu)

-- One row per editable line of system.def.
--   k = def key as the reader stores it (lowercase)
--   n = how the menu spells it, and how a new line is written
--   t = bool | num | opt (nil = automatic) | list | text
--   d = shipped value (shown when the key is absent); nil = "no default line"
--   s = what R/L adds, lo/hi = clamp, base = first value for an absent num
--   h = the line the title shows while the cursor rests on the row
-- Appended one section at a time: a single constructor holding all of them
-- needs one register per entry, and this chunk already sits close to the
-- compiler's register budget (gopher-lua calls it "too many local variables").
local function f_cfgRows(list)
    for _, row in ipairs(list) do cfgMenu.rows[#cfgMenu.rows + 1] = row end
end

cfgMenu.rows = {}
f_cfgRows({
    {g = "STAGE SELECT"},
    {k = "reference_localcoord", n = "REFERENCE_LOCALCOORD", t = "list", d = "1280, 720", h = "space the absolute coords are written in"},
    {k = "stage.pos",            n = "stage.pos",            t = "list", d = "640, 707",   h = "carousel grid anchor"},
    {k = "stage.layerno",        n = "stage.layerno",        t = "num",  d = "2", s = 1, lo = 0, hi = 2, base = 0, h = "layer of the native stage area"},

})
f_cfgRows({
    {g = "NATIVE STAGE"},
    {k = "stage.native.pos",            n = "stage.native.pos",            t = "list", d = "640, 707",     h = "native block: anchor; moves portrait, boxes, name and clip"},
    {k = "stage.native.portrait.scale", n = "stage.native.portrait.scale", t = "list", d = "0.25, 0.25",   h = "native portrait: scale"},
    {k = "stage.native.font.scale",     n = "stage.native.font.scale",     t = "num",  d = "1", s = 0.1, lo = 0.1, hi = 100, base = 1, h = "native stage name: size"},
    {k = "stage.native.font.pos",       n = "stage.native.font.pos",       t = "list", d = "0, 0",         h = "native stage name: offset from the anchor"},

})
f_cfgRows({
    {g = "STAGE PORTRAIT"},
    {k = "stage.portrait.spr",    n = "stage.portrait.spr",    t = "list", d = "9000, 1",    h = "thumbnail sprite: group, number"},
    {k = "stage.portrait.anim",   n = "stage.portrait.anim",   t = "num",  d = nil, base = 9000, s = 1, lo = -1, h = "thumbnail anim instead of .spr"},
    {k = "stage.portrait.offset", n = "stage.portrait.offset", t = "list", d = "-121, -141", h = "thumbnail offset; shifts the native portrait and its clip"},
    {k = "stage.portrait.scale",  n = "stage.portrait.scale",  t = "list", d = "0.25, 0.25", h = "thumbnail scale"},
    {k = "stage.portrait.layerno", n = "stage.portrait.layerno", t = "num", d = "2", s = 1, lo = 0, hi = 2, base = 0, h = "thumbnail layer"},
    {k = "stage.portrait.slot.anim", n = "stage.portrait.slot.anim", t = "num", d = nil, base = 156, s = 1, lo = -1, h = "multi-stage slot icon: anim"},
    {k = "stage.portrait.slot.spr", n = "stage.portrait.slot.spr", t = "list", d = nil, h = "multi-stage slot icon: group, number"},

})
f_cfgRows({
    {g = "CELL BOXES"},
    {k = "use_stage_boxes", n = "USE_STAGE_BOXES", t = "bool", d = "false", h = "write the three boxes below into the motif"},
    {k = "stage.portrait.bg.anim",      n = "stage.portrait.bg.anim",      t = "num",  d = "110", base = 110, s = 1, lo = -1, h = "normal cell: anim"},
    {k = "stage.portrait.bg.spr",       n = "stage.portrait.bg.spr",       t = "list", d = nil,   h = "normal cell: group, number"},
    {k = "stage.portrait.bg.offset",    n = "stage.portrait.bg.offset",    t = "list", d = "-163, -144", h = "normal cell: offset"},
    {k = "stage.portrait.bg.scale",     n = "stage.portrait.bg.scale",     t = "list", d = "1.0, 1.0",   h = "normal cell: scale"},
    {k = "stage.portrait.bg.layerno",   n = "stage.portrait.bg.layerno",   t = "num",  d = "2", base = 0, s = 1, lo = 0, hi = 2, h = "normal cell: layer"},
})
f_cfgRows({
    {k = "stage.portrait.random.anim",  n = "stage.portrait.random.anim",  t = "num",  d = nil, base = 111, s = 1, lo = -1, h = "RANDOM cell: anim"},
    {k = "stage.portrait.random.spr",   n = "stage.portrait.random.spr",   t = "list", d = "111, 0", h = "RANDOM cell: group, number"},
    {k = "stage.portrait.random.offset", n = "stage.portrait.random.offset", t = "list", d = "-163, -144", h = "RANDOM cell: offset"},
    {k = "stage.portrait.random.scale",  n = "stage.portrait.random.scale",  t = "list", d = "1.0, 1.0",   h = "RANDOM cell: scale"},
    {k = "stage.portrait.random.layerno", n = "stage.portrait.random.layerno", t = "num", d = "2", base = 0, s = 1, lo = 0, hi = 2, h = "RANDOM cell: layer"},
})
f_cfgRows({
    {k = "stage.portrait.loading.anim", n = "stage.portrait.loading.anim", t = "num", d = "113", base = 113, s = 1, lo = -1, h = "loading cell: anim"},
    {k = "stage.portrait.loading.spr",  n = "stage.portrait.loading.spr",  t = "list", d = nil, h = "loading cell: group, number"},
    {k = "stage.portrait.loading.offset", n = "stage.portrait.loading.offset", t = "list", d = "-163, -144", h = "loading cell: offset"},
    {k = "stage.portrait.loading.scale",  n = "stage.portrait.loading.scale",  t = "list", d = "1.0, 1.0",   h = "loading cell: scale"},
    {k = "stage.portrait.loading.layerno", n = "stage.portrait.loading.layerno", t = "num", d = "2", base = 0, s = 1, lo = 0, hi = 2, h = "loading cell: layer"},

})
f_cfgRows({
    {g = "DIAGNOSTICS"},
    {k = "debug_stage_carousel", n = "DEBUG_STAGE_CAROUSEL", t = "bool", d = "false", h = "verbose prints in the console"},
    {k = "debug_dump_functions", n = "DEBUG_DUMP_FUNCTIONS", t = "bool", d = "false", h = "dump stage/start/random functions"},
    {k = "force_selected_stage", n = "FORCE_SELECTED_STAGE", t = "bool", d = "true",  h = "keep the chosen stage, block random"},
    {k = "use_debug_internals",  n = "USE_DEBUG_INTERNALS",  t = "bool", d = "true",  h = "Lua debug library for engine internals"},

})
f_cfgRows({
    {g = "RANDOM STAGE"},
    {k = "include_random_stage", n = "INCLUDE_RANDOM_STAGE", t = "bool", d = "true",  h = "show a Random Stage cell"},
    {k = "random_stage_marker",  n = "RANDOM_STAGE_MARKER",  t = "num",  d = "-1", base = -1, s = 1, h = "internal marker for that cell"},
    {k = "random_stage_own_row", n = "RANDOM_STAGE_OWN_ROW", t = "bool", d = "true", h = "true = own row, false = first cell"},
    {k = "stage_random_scale",    n = "STAGE_RANDOM_SCALE",    t = "num", d = "0.25", s = 0.1, lo = 0.01, hi = 100, base = 1, h = "RANDOM cell picture: scale"},
    {k = "stage_random_offset_x", n = "STAGE_RANDOM_OFFSET_X", t = "num", d = "0", s = 1, lo = -2000, hi = 2000, base = 0, h = "RANDOM cell picture: X offset"},
    {k = "stage_random_offset_y", n = "STAGE_RANDOM_OFFSET_Y", t = "num", d = "0", s = 1, lo = -2000, hi = 2000, base = 0, h = "RANDOM cell picture: Y offset"},

})
f_cfgRows({
    {g = "GRID LAYOUT"},
    {k = "stage_rows_up",        n = "STAGE_ROWS_UP",        t = "num", d = "2", s = 1, lo = 0, hi = 8, base = 0, h = "rows drawn above the selected one"},
    {k = "stage_rows_down",      n = "STAGE_ROWS_DOWN",      t = "num", d = "2", s = 1, lo = 0, hi = 8, base = 0, h = "rows drawn below it"},
    {k = "stage_cols_left",      n = "STAGE_COLS_LEFT",      t = "num", d = "2", s = 1, lo = 0, hi = 8, base = 0, h = "thumbnails drawn to the left"},
    {k = "stage_cols_right",     n = "STAGE_COLS_RIGHT",     t = "num", d = "2", s = 1, lo = 0, hi = 8, base = 0, h = "thumbnails drawn to the right"},
    {k = "stage_cell_spacing_x", n = "STAGE_CELL_SPACING_X", t = "num", d = "640", s = 1, lo = 0, base = 640, h = "distance between thumbnails"},
    {k = "stage_cell_spacing_y", n = "STAGE_CELL_SPACING_Y", t = "num", d = "360", s = 1, lo = 0, base = 360, h = "distance between rows"},
    {k = "stage_slide_time",     n = "STAGE_SLIDE_TIME",     t = "num", d = "30",  s = 1, lo = 1, hi = 240, base = 1, h = "slide length, in frames"},
    {k = "stage_repeat_short_rows", n = "STAGE_REPEAT_SHORT_ROWS", t = "bool", d = "true", h = "repeat a short row's cells to fill the pane (RANDOM row)"},

})
f_cfgRows({
    {g = "VISUAL"},
    {k = "hide_native_stage_portrait", n = "HIDE_NATIVE_STAGE_PORTRAIT", t = "bool", d = "true",  h = "hide the screenpack's own portrait"},
    {k = "hide_native_by_nil",         n = "HIDE_NATIVE_BY_NIL",         t = "bool", d = "false", h = "stronger hide: nils its AnimData"},
    {k = "draw_stage_portrait_bg",     n = "DRAW_STAGE_PORTRAIT_BG",     t = "bool", d = "false", h = "draw the native box inside cells"},
    {k = "stage_layern0",   n = "STAGE_LAYERN0",     t = "num", d = "0", s = 1, lo = 0, hi = 2, base = 0, h = "0 behind, 1 normal, 2 front"},
    {k = "logo_layern0",    n = "LOGO_LAYERN0",      t = "num", d = "1", s = 1, lo = 0, hi = 2, base = 1, h = "logo layer, same scale"},
    {k = "stage_extra_offset_x", n = "STAGE_EXTRA_OFFSET_X", t = "num", d = "0",  s = 5, base = 0, h = "extra X on every carousel image"},
    {k = "stage_extra_offset_y", n = "STAGE_EXTRA_OFFSET_Y", t = "num", d = "60", s = 5, base = 0, h = "extra Y on every carousel image"},

})
f_cfgRows({
    {g = "MANUAL OVERRIDES"},
    {k = "stage_spacing_x_override",  n = "STAGE_SPACING_X_OVERRIDE",  t = "opt", d = nil, s = 10, lo = 0, base = 640, h = "grid X spacing, auto from SPACING_X"},
    {k = "stage_spacing_y_override",  n = "STAGE_SPACING_Y_OVERRIDE",  t = "opt", d = nil, s = 10, lo = 0, base = 360, h = "grid Y spacing, auto from SPACING_Y"},
    {k = "stage_base_pos_x_override", n = "STAGE_BASE_POS_X_OVERRIDE", t = "opt", d = nil, s = 5,  base = 640, h = "grid anchor X, auto from stage.pos"},
    {k = "stage_base_pos_y_override", n = "STAGE_BASE_POS_Y_OVERRIDE", t = "opt", d = nil, s = 5,  base = 707, h = "grid anchor Y, auto from stage.pos"},

})
f_cfgRows({
    {g = "SELECT.DEF"},
    {k = "stage_select_def_fallback", n = "STAGE_SELECT_DEF_FALLBACK", t = "text", d = "data/select.def", h = "used when auto detection fails"},

})
f_cfgRows({
    {g = "CELL BACKGROUND SPRITE"},
    {k = "draw_stage_bg",       n = "DRAW_STAGE_BG",      t = "bool", d = "false", h = "draw a sprite behind every cell"},
    {k = "stage_bg_layern0",    n = "STAGE_BG_LAYERN0",   t = "num",  d = "0", s = 1, lo = 0, hi = 2, base = 0, h = "0 behind, 1 normal, 2 front"},
    {k = "stage_bg_scale_x",    n = "STAGE_BG_SCALE_X",   t = "num",  d = "0.5", s = 0.05, lo = 0.05, hi = 8, base = 1, h = "X scale of that sprite"},
    {k = "stage_bg_scale_y",    n = "STAGE_BG_SCALE_Y",   t = "num",  d = "0.5", s = 0.05, lo = 0.05, hi = 8, base = 1, h = "Y scale of that sprite"},
    {k = "stage_bg_offset_x",   n = "STAGE_BG_OFFSET_X",  t = "num",  d = "0", s = 5, base = 0, h = "X offset of that sprite"},
    {k = "stage_bg_offset_y",   n = "STAGE_BG_OFFSET_Y",  t = "num",  d = "0", s = 5, base = 0, h = "Y offset of that sprite"},

})
f_cfgRows({
    {g = "ROW LOGOS (carousel_Stage_Select.sff)"},
    {k = "logo_sff_name", n = "LOGO_SFF_NAME", t = "text", d = "Carousel_Stage_Select.sff", h = "file searched for under external/mods"},
    {k = "logo_sff_path", n = "LOGO_SFF_PATH", t = "text", d = nil, h = "force one exact path; none = search"},
    {k = "logo.row2", n = "logo.row2", t = "list", d = "0, 0, -260, -100, 0.5, 0.5", h = "row 2: group, num, offX, offY, scale"},
    {k = "logo.row3", n = "logo.row3", t = "list", d = "0, 1, -260, -100, 0.5, 0.5", h = "row 3: group, num, offX, offY, scale"},
    {k = "logo.row4", n = "logo.row4", t = "list", d = "0, 2, -260, -100, 0.5, 0.5", h = "row 4: group, num, offX, offY, scale"},
    {k = "logo.row5", n = "logo.row5", t = "list", d = "0, 3, -260, -100, 0.5, 0.5", h = "row 5: group, num, offX, offY, scale"},
    {k = "logo.row6", n = "logo.row6", t = "list", d = "0, 4, -260, -100, 0.5, 0.5", h = "row 6: group, num, offX, offY, scale"},
})

-- The three buttons at the top of the list (the parameter list is long, so
-- they are reachable without scrolling).
cfgMenu.actions = {
    {k = "cfgsave",   n = "SAVE CHANGES TO SYSTEM.DEF",  h = "writes the file back, comments kept"},
    {k = "cfgreload", n = "RELOAD FROM SYSTEM.DEF",      h = "throws the unsaved changes away"},
    {k = "cfgreset",  n = "RESET ALL PARAMS TO SHIPPED", h = "the values this module ships with; save to keep"},
}

for _, row in ipairs(cfgMenu.rows) do
    if row.k ~= nil then cfgMenu.rowByKey[row.k] = row end
end

-- Rows whose pictures can only be refreshed by opening an SFF again. Editing
-- one of them restarts the cache; the others never touch the assets.
cfgMenu.logoKeys = {
    logo_sff_name = 1, logo_sff_path = 1, logo_layern0 = 1,
    ['logo.row2'] = 1, ['logo.row3'] = 1, ['logo.row4'] = 1,
    ['logo.row5'] = 1, ['logo.row6'] = 1,
}
cfgMenu.stageBgKeys = {
    draw_stage_bg = 1, stage_bg_layern0 = 1, stage_bg_scale_x = 1, stage_bg_scale_y = 1,
    stage_bg_offset_x = 1, stage_bg_offset_y = 1, stage_select_def_fallback = 1,
    ['stage.portrait.bg.spr'] = 1, ['stage.portrait.bg.anim'] = 1,
}

function cfgMenu.f_touched(keys)
    for key in pairs(cfgMenu.dirty) do
        if keys[key] ~= nil then return true end
    end
    return false
end

-- ---------------------------------------------------------------------
-- value <-> text
-- ---------------------------------------------------------------------
function cfgMenu.f_boolOf(s)
    s = string.lower(tostring(s or ""))
    return s == "true" or s == "1" or s == "yes" or s == "on"
end

-- 640 -> "640", 0.25 -> "0.25" (never "0.250000" or "6.4e+02")
function cfgMenu.f_numText(n)
    n = tonumber(n)
    if n == nil then return "" end
    local s = string.format("%.4f", n)
    s = s:gsub("0+$", ""):gsub("%.$", "")
    if s == "-0" or s == "" then s = "0" end
    return s
end

-- the string the module would read for this row right now
function cfgMenu.f_raw(row)
    return carouselCfg[row.k] or row.d
end

function cfgMenu.f_display(row)
    local v = cfgMenu.f_raw(row)
    if row.t == "bool" then
        return cfgMenu.f_boolOf(v) and "TRUE" or "FALSE"
    elseif row.t == "opt" then
        if v == nil or v == "" then return "auto" end
        return v
    end
    if v == nil or v == "" then return "none" end
    return v
end

-- ---------------------------------------------------------------------
-- editing
-- ---------------------------------------------------------------------
-- .anim and .spr of the same box cannot both point at a picture: the engine
-- materializes the first sprite pairs() gives it, so the other one has to be
-- gone from the def. Setting one drops the other.
function cfgMenu.f_siblingKeyClear(row)
    local sib = nil
    if row.k:match("%.anim$") then
        sib = row.k:gsub("%.anim$", ".spr")
    elseif row.k:match("%.spr$") then
        sib = row.k:gsub("%.spr$", ".anim")
    end
    if sib == nil or carouselCfg[sib] == nil then return end
    cfgMenu.old[sib] = carouselCfg[sib]
    carouselCfg[sib] = nil
    cfgMenu.removed[sib] = true
    cfgMenu.dirty[sib] = true
end

function cfgMenu.f_set(row, text, quiet)
    if text == nil or text == ""
       or string.lower(tostring(text)) == "none"
       or string.lower(tostring(text)) == "auto" then
        cfgMenu.f_remove(row, quiet)
        return
    end
    if row.t == "bool" then
        text = cfgMenu.f_boolOf(text) and "true" or "false"
    end
    carouselCfg[row.k] = tostring(text)
    cfgMenu.removed[row.k] = nil
    cfgMenu.dirty[row.k] = true
    if carouselCfgCase[row.k] == nil then carouselCfgCase[row.k] = row.n end
    if carouselCfgComment[row.k] == nil and row.h ~= nil then carouselCfgComment[row.k] = row.h end
    cfgMenu.f_siblingKeyClear(row)
    if quiet ~= true then cfgMenu.f_applyLive() end
end

-- DELETE on a row: the value stays visible in the file, commented out, so the
-- line can be brought back by hand (and the module falls back to its default).
function cfgMenu.f_remove(row, quiet)
    if carouselCfg[row.k] ~= nil then
        cfgMenu.old[row.k] = carouselCfg[row.k]
        carouselCfg[row.k] = nil
    end
    cfgMenu.removed[row.k] = true
    cfgMenu.dirty[row.k] = true
    if quiet ~= true then cfgMenu.f_applyLive() end
end

function cfgMenu.f_step(row, dir)
    if row.t == "bool" then
        cfgMenu.f_set(row, cfgMenu.f_boolOf(cfgMenu.f_raw(row)) and "false" or "true")
        return true
    end
    if row.t == "list" or row.t == "text" then return false end
    local cur = tonumber(cfgMenu.f_raw(row))
    if cur == nil then
        cur = row.base or 0
    else
        cur = cur + (row.s or 1) * dir
    end
    if row.lo ~= nil and cur < row.lo then cur = row.lo end
    if row.hi ~= nil and cur > row.hi then cur = row.hi end
    cfgMenu.f_set(row, cfgMenu.f_numText(cur))
    return true
end

-- ENTER: type the exact value. Empty input and ESC both mean "cancel", so a
-- line is removed with DELETE (or by typing "none").
function cfgMenu.f_type(row, sec, bg)
    local cur = cfgMenu.f_raw(row) or ""
    local txt = main.f_drawInput(
        sec.textinput.TextSpriteData,
        "SET " .. row.n .. "\n" .. (row.h or "") .. "\nType none + ENTER to drop the line.",
        sec,
        bg,
        sec.textinput.overlay.RectData,
        cur
    )
    txt = (tostring(txt or ""):match("^%s*(.-)%s*$") or "")
    if txt == "" or txt == cur then return false end
    if string.lower(txt) == "none" or string.lower(txt) == "auto" then
        cfgMenu.f_remove(row)
        return true
    end
    if row.t == "bool" then
        local lv = string.lower(txt)
        if lv ~= "true" and lv ~= "false" and lv ~= "1" and lv ~= "0"
           and lv ~= "yes" and lv ~= "no" and lv ~= "on" and lv ~= "off" then
            return false
        end
    elseif row.t == "num" or row.t == "opt" then
        if tonumber(txt) == nil then return false end
        txt = cfgMenu.f_numText(tonumber(txt))
    else
        if txt:find(";", 1, true) ~= nil then return false end
    end
    cfgMenu.f_set(row, txt)
    return true
end

-- ---------------------------------------------------------------------
-- live apply
-- ---------------------------------------------------------------------
-- Everything the boot path does after f_applyCfgOverrides, so a tweak is
-- visible on the next stage select instead of the next restart.
function cfgMenu.f_applyLive(force)
    f_applyCfgOverrides()
    -- JSON edits (saveToModule off) are pushed into the live style tables so
    -- changes to Portrait scale, BG scale, Portrait position X/Y etc. take
    -- effect immediately on the select screen, not only at load/reload.
    ov.applyLive("carousel")
    ov.applyLive("sliding")
    ov.applyLive("native")

    -- the motif rewrite is guarded per motif so it runs once; drop the guard
    carouselStageAppliedMotif = nil
    if motif ~= nil and motif.select_info ~= nil then
        if STAGE_SELECT_STYLE == "classic" then
            -- the engine's list draws from the screenpack values plus the
            -- [Native stage] numbers, not from the carousel ones
            pcall(f_restoreStageMotif)
            classicPlacementDirty = true
            pcall(f_applyClassicStagePlacement)
        else
            pcall(SC.f_applyCarouselStageSettings)
        end
    end

    -- anchor, portrait offset and spacing are captured once per motif
    stageCarouselBasePos = nil

    -- The sprite caches below can only be dropped by opening the SFF again, and
    -- this engine build has no release function, so they are rebuilt only when a
    -- key that selects those pictures actually moved (force = whole reload).
    if force == true or cfgMenu.f_touched(cfgMenu.logoKeys) then
        logoSffLoaded = false
        logoAnims = {}
        pcall(f_resolveLogoSff)
    end
    if force == true or cfgMenu.f_touched(cfgMenu.stageBgKeys) then
        stageBgLoaded = false
        stageBgAnim = nil
    end

    -- reading config.ini costs disk I/O, so only redo the detection when the
    -- key it depends on is the one that changed
    if cfgMenu.dirty["stage_select_def_fallback"] ~= nil then
        STAGE_SELECT_DEF_PATH = f_detectStageSelectDefPath()
        cachedRawRows = nil
    end
end

-- ---------------------------------------------------------------------
-- system.def writer (comment preserving)
-- ---------------------------------------------------------------------
function cfgMenu.f_line(key)
    local row = cfgMenu.rowByKey[key]
    local name = carouselCfgCase[key] or (row and row.n) or key
    local val = carouselCfg[key]
    if val == nil then val = cfgMenu.old[key] or (row and row.d) or "" end
    local comment = carouselCfgComment[key] or (row and row.h)
    local text = name .. " = " .. val
    if comment ~= nil and comment ~= "" then
        text = text .. "   ; " .. comment
    end
    if carouselCfg[key] == nil then text = ";" .. text end
    return text
end

-- Only used when the file is gone: a minimal, valid system.def with the
-- values currently in memory.
function cfgMenu.f_skeleton()
    local lines = {
        "; Carousel_Stage_Select - system.def (rewritten by the in-game menu)",
        "; key = value, one per line, ; starts a comment.",
        "",
    }
    for _, row in ipairs(cfgMenu.rows) do
        if row.g ~= nil then
            lines[#lines + 1] = ""
            lines[#lines + 1] = "; " .. row.g
        elseif carouselCfg[row.k] ~= nil then
            lines[#lines + 1] = cfgMenu.f_line(row.k)
            carouselCfgLine[row.k] = #lines
        end
    end
    carouselCfgLines = lines
end

-- Commented-out placeholders (";STAGE_BASE_POS_X_OVERRIDE = 640") are invisible
-- to the reader, so a key that has no active line would otherwise be appended
-- at the bottom of the file while its placeholder stays untouched. Point the
-- registry at the placeholder instead: editing it then uncomments IN PLACE.
function cfgMenu.f_index()
    for idx, line in ipairs(carouselCfgLines) do
        local body = line:match("^%s*;+%s*(.-)%s*$")
        if body ~= nil and body:sub(1, 1) ~= "[" then
            local raw_key = body:match("^([^=]+)=")
            if raw_key ~= nil then
                local key = string.lower((raw_key:match("^%s*(.-)%s*$") or ""))
                if key ~= "" and cfgMenu.rowByKey[key] ~= nil
                   and carouselCfgLine[key] == nil then
                    carouselCfgLine[key] = idx
                end
            end
        end
    end
end

-- SelectOptions.lua edits this same file while the game runs, so the
-- lines cached at startup can be stale by the time this menu saves. Re-read
-- them here, re-point the index at the fresh file, and let f_write() rewrite
-- only the dirty keys: the select-screen edits are never clobbered.
local function f_syncCarouselCfgLines()
    local raw = f_fileReadRaw(carouselCfgPath)
    if type(raw) ~= "string" then return end
    local lines = {}
    for line in (raw .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
    if #lines > 0 and lines[#lines] == "" then table.remove(lines) end
    lines = f_compactBlankLines(lines)
    carouselCfgLines = lines
    for k in pairs(carouselCfgLine) do carouselCfgLine[k] = nil end
    for idx, line in ipairs(lines) do
        local t = line:match("^%s*(.-)%s*$")
        if t ~= "" and t:sub(1, 1) ~= ";" and t:sub(1, 1) ~= "[" then
            local comment = nil
            local semi = t:find(";", 1, true)
            if semi ~= nil then
                comment = t:sub(semi + 1):match("^%s*(.-)%s*$")
                t = (t:sub(1, semi - 1):match("^%s*(.-)%s*$") or "")
            end
            local k, v = t:match("^([^=]+)=(.*)$")
            if k then
                local raw_key = k:match("^%s*(.-)%s*$") or ""
                k = string.lower(raw_key)
                v = (v:match("^%s*(.-)%s*$") or "")
                v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
                v = (v:match("^%s*(.-)%s*$") or "")
                if k ~= "" and v ~= "" then
                    carouselCfgLine[k] = idx
                    if cfgMenu.dirty[k] == nil then
                        carouselCfgCase[k] = raw_key
                        carouselCfgComment[k] = (comment ~= nil and comment ~= "") and comment or nil
                    end
                end
            end
        end
    end
    cfgMenu.f_index()
end

function cfgMenu.f_write()
    if carouselCfgPath == nil then
        local dir = (type(carouselModDir) == "string" and carouselModDir ~= "")
            and carouselModDir or "external/mods/CarouselStageSelect/"
        carouselCfgPath = dir .. "system.def"
        if next(carouselCfgLines) == nil then cfgMenu.f_skeleton() end
    else
        f_syncCarouselCfgLines()
    end
    for key in pairs(cfgMenu.dirty) do
        local line = cfgMenu.f_line(key)
        local idx = carouselCfgLine[key]
        if idx ~= nil then
            carouselCfgLines[idx] = line
        else
            carouselCfgLines[#carouselCfgLines + 1] = line
            carouselCfgLine[key] = #carouselCfgLines
        end
    end
    carouselCfgLines = f_compactBlankLines(carouselCfgLines)
    local ok, err = pcall(function()
        local f = io.open(carouselCfgPath, "w")
        if f == nil then error("cannot open for writing") end
        f_writeLines(f, carouselCfgLines)
        f:close()
    end)
    if ok then
        for key in pairs(cfgMenu.dirty) do cfgMenu.dirty[key] = nil end
        dbg("system.def saved -> " .. tostring(carouselCfgPath))
    else
        dbg("system.def SAVE FAILED: " .. tostring(err))
    end
    return ok, err
end

function cfgMenu.f_reload()
    f_readCarouselCfg()
    -- the reader only knows active lines; the placeholders have to be re-found
    cfgMenu.f_index()
    cfgMenu.dirty = {}
    cfgMenu.removed = {}
    cfgMenu.old = {}
    cfgMenu.f_applyLive(true)
end

function cfgMenu.f_resetAll()
    for _, row in ipairs(cfgMenu.rows) do
        if row.k ~= nil then
            if row.d == nil or row.d == "" then
                if carouselCfg[row.k] ~= nil then cfgMenu.f_remove(row, true) end
            elseif carouselCfg[row.k] ~= row.d then
                cfgMenu.f_set(row, row.d, true)
            end
        end
    end
    cfgMenu.f_applyLive(true)
end

-- ---------------------------------------------------------------------
-- the screen itself
-- ---------------------------------------------------------------------
function cfgMenu.f_refresh()
    for _, it in ipairs(cfgMenu.items) do
        local row = cfgMenu.rowByKey[it.itemname]
        if row ~= nil then it.vardisplay = cfgMenu.f_display(row) end
    end
    local n = 0
    for _ in pairs(cfgMenu.dirty) do n = n + 1 end
    local st = cfgMenu.byName["cfgstatus"]
    if st ~= nil then
        st.displayname = "STATUS"
        st.vardisplay = (n > 0) and (n .. " not saved") or "all saved"
    end
end

function cfgMenu.f_buildItems()
    cfgMenu.f_index()
    local items = {}
    items[#items + 1] = {itemname = "cfgstatus", displayname = "STATUS", paramname = "cfgstatus"}
    for _, a in ipairs(cfgMenu.actions) do
        items[#items + 1] = {itemname = a.k, displayname = a.n, paramname = a.k}
    end
    local spacerIdx = 0
    local currentGroup = nil
    for _, row in ipairs(cfgMenu.rows) do
        if row.g ~= nil then
            -- the engine treats "spacerN" rows as non-stoppable separators
            spacerIdx = spacerIdx + 1
            currentGroup = row.g
            items[#items + 1] = {itemname = "spacer" .. spacerIdx, displayname = row.g, paramname = "default"}
        else
            cfgMenu.groupOf[row.k] = currentGroup
            items[#items + 1] = {
                itemname = row.k,
                displayname = row.n,
                paramname = row.k,
                vardisplay = cfgMenu.f_display(row),
            }
        end
    end
    cfgMenu.items = items
    cfgMenu.byName = {}
    for _, it in ipairs(items) do cfgMenu.byName[it.itemname] = it end
    cfgMenu.f_refresh()
    return items
end

function cfgMenu.f_titleFor(it)
    if it == nil then return "CAROUSEL STAGE" end
    local row = cfgMenu.rowByKey[it.itemname]
    if row ~= nil then
        -- spacer rows are drawn empty by the engine, so the group name has to
        -- travel in the title line instead of in the list
        local group = cfgMenu.groupOf[it.itemname]
        if group ~= nil then
            return group .. "  >  " .. row.n .. "  -  " .. (row.h or "")
        end
        return row.n .. "  -  " .. (row.h or "")
    end
    for _, a in ipairs(cfgMenu.actions) do
        if a.k == it.itemname then return a.n .. "  -  " .. a.h end
    end
    return "CAROUSEL STAGE"
end

function cfgMenu.f_snd(sec, which)
    local snd = sec.cursor and sec.cursor[which] and sec.cursor[which].snd
    if snd == nil then snd = sec[which] and sec[which].snd end
    if snd == nil then return end
    pcall(sndPlay, motif.Snd, snd[1], snd[2])
end

function cfgMenu.f_runAction(name, sec, bg)
    if name == "cfgsave" then
        local ok = cfgMenu.f_write()
        main.f_warning(ok and "system.def updated." or "system.def could not be written.", sec, bg)
    elseif name == "cfgreload" then
        if main.f_warning("Reload system.def and lose the unsaved changes?", sec, bg) then
            cfgMenu.f_reload()
        end
    elseif name == "cfgreset" then
        if main.f_warning("Reset every parameter to the shipped value?", sec, bg) then
            cfgMenu.f_resetAll()
        end
    end
end

function cfgMenu.f_exitToTitle(sec, bg)
    if next(cfgMenu.dirty) ~= nil then
        if main.f_warning("Save the changes to system.def?", sec, bg) then
            cfgMenu.f_write()
        end
    end
    fadeOutInit(sec.fadeout.FadeData)
    if motif[main.background] ~= nil then
        bgReset(motif[main.background].BGDef)
    end
    if main.group ~= nil and motif[main.group] ~= nil then
        fadeInInit(motif[main.group].fadein.FadeData)
    end
    if type(playBgm) == "function" then
        pcall(playBgm, {source = "motif.title", interrupt = true})
    end
end

function cfgMenu.f_loop()
    local sec = motif ~= nil and motif.option_info or nil
    local bg = motif ~= nil and motif.optionbgdef or nil
    if sec == nil or bg == nil or type(sec.menu) ~= "table" or type(sec.cursor) ~= "table"
       or type(sec.textinput) ~= "table" or type(sec.title) ~= "table"
       or type(sec.fadein) ~= "table" or type(sec.fadeout) ~= "table" then
        dbg("settings menu: the loaded motif has no usable [Option Info]")
        return
    end
    local t = cfgMenu.f_buildItems()
    local item, cursorPosY, moveTxt = 1, 1, 0
    -- the DELETE key the title menu already uses for its own item removal
    local delCode = nil
    if motif.title_info ~= nil and motif.title_info.menu ~= nil
       and motif.title_info.menu.item ~= nil and motif.title_info.menu.item.delete ~= nil then
        delCode = motif.title_info.menu.item.delete.keycode
    end
    if delCode == nil or delCode == "" then delCode = "DELETE" end

    main.f_menuSnap(sec)
    main.f_menuItemBgAnimReset(sec)
    bgReset(bg.BGDef)
    fadeInInit(sec.fadein.FadeData)
    if type(playBgm) == "function" then pcall(playBgm, {source = "motif.option"}) end

    while true do
        main.f_menuCommonDraw(t, item, cursorPosY, moveTxt, sec, bg, false)
        textImgReset(sec.title.TextSpriteData)
        textImgSetText(sec.title.TextSpriteData, cfgMenu.f_titleFor(t[item]))

        if fadeActive() then
            if esc() or getInput(-1, sec.menu.cancel.key) then fadeSkip() end
        else
            cursorPosY, moveTxt, item = main.f_menuCommonCalc(t, item, cursorPosY, moveTxt, sec, sec.cursor)
            local name = t[item].itemname
            local row = cfgMenu.rowByKey[name]
            if esc() or getInput(-1, sec.menu.cancel.key) then
                cfgMenu.f_exitToTitle(sec, bg)
                break
            elseif getInput(-1, sec.menu.done.key) then
                -- only on the key: an action row resting here would otherwise
                -- save (or throw away the edits) on every single frame
                if row == nil then
                    if name:match("^cfg") then cfgMenu.f_runAction(name, sec, bg) end
                elseif cfgMenu.f_type(row, sec, bg) then
                    cfgMenu.f_snd(sec, "done")
                else
                    cfgMenu.f_snd(sec, "cancel")
                end
                cfgMenu.f_refresh()
            elseif row == nil then
                -- nothing else to press on STATUS / actions / separators
            elseif getKey(delCode) then
                if main.f_warning("Remove " .. row.n .. " from system.def?", sec, bg) then
                    cfgMenu.f_remove(row)
                    cfgMenu.f_snd(sec, "cancel")
                    cfgMenu.f_refresh()
                end
            elseif getInput(-1, sec.menu.add.key) or getInput(-1, sec.menu.subtract.key) then
                -- multi-part values cannot be stepped, so R/L opens the same
                -- text box ENTER does instead of staying silent
                if row.t == "list" or row.t == "text" then
                    if cfgMenu.f_type(row, sec, bg) then cfgMenu.f_snd(sec, "done") else cfgMenu.f_snd(sec, "cancel") end
                elseif cfgMenu.f_step(row, (getInput(-1, sec.menu.add.key)) and 1 or -1) then
                    cfgMenu.f_snd(sec, "move")
                end
                cfgMenu.f_refresh()
            end
        end
    end
end

-- The engine asks the handler for a function; it then fades out and runs it.
function cfgMenu.f_handler(t, item)
    return function() cfgMenu.f_loop() end
end

-- ---------------------------------------------------------------------
-- injection: CONFIGURATIONS > CAROUSEL STAGE
-- ---------------------------------------------------------------------
function cfgMenu.f_spec()
    local parentLabel = carouselCfg["menu.itemname.configurations"]
    local childLabel = carouselCfg["menu.itemname.carouselstage"]
    local pos = carouselCfg["menu.submenu.carouselstage"] or "MAIN"
    local parent, before, after, firstFlag = "", nil, nil, false
    pos = (tostring(pos):match("^%s*(.-)%s*$") or "MAIN")
    local kind, arg = pos:match("^(%a+):(.+)$")
    kind = tostring(kind or pos):upper()
    arg = (arg ~= nil) and (arg:match("^%s*(.-)%s*$") or arg) or nil
    if kind == "BEFORE" and arg ~= nil then
        before = arg
    elseif kind == "AFTER" and arg ~= nil then
        after = arg
    elseif kind == "FIRST" then
        firstFlag = true
    elseif kind == "IN" and arg ~= nil then
        local sub, extra = arg:match("^(%S+)%s+(.+)$")
        parent = sub or arg
        local k2, a2 = tostring(extra or ""):match("^(%a+):(%S+)$")
        local e = tostring(extra or ""):upper():gsub("%s+$", "")
        if k2 == "BEFORE" then before = a2
        elseif k2 == "AFTER" then after = a2
        elseif e == "FIRST" then firstFlag = true end
    end
    return parentLabel, childLabel, parent, before, after, firstFlag
end

-- The engine can only insert BEFORE an anchor, so AFTER:x resolves to the key
-- that follows x. MAIN means "above OPTIONS/EXIT", IN:<group> above that
-- group's own BACK entry.
function cfgMenu.f_beforeKey(m, parent, before, after, firstFlag)
    local order = (type(m) == "table" and type(m.itemname_order) == "table") and m.itemname_order or nil
    if order == nil then return before end
    if before ~= nil then return before end
    local function isChild(key)
        return parent ~= "" and tostring(key):find(parent .. "_", 1, true) == 1
    end
    if firstFlag then
        for _, key in ipairs(order) do
            if parent == "" then return key end
            if isChild(key) then return key end
        end
        return nil
    end
    if after ~= nil then
        local target = after
        if parent ~= "" and not tostring(after):find("_", 1, true) then
            target = parent .. "_" .. after
        end
        for i, key in ipairs(order) do
            if key == target then
                -- "AFTER:x" means after the whole x group: the engine writes
                -- itemname_order flat, so x's own children follow it directly
                local j = i
                while order[j] ~= nil and (order[j] == target
                        or tostring(order[j]):find(target .. "_", 1, true) == 1) do
                    j = j + 1
                end
                return order[j]
            end
        end
        return nil
    end
    if parent ~= "" then
        for _, key in ipairs(order) do
            if key == parent .. "_back" then return key end
        end
        return nil
    end
    for _, key in ipairs(order) do
        if key == "options" or key == "exit" then return key end
    end
    return nil
end

-- Strictly additive, and a no-op when the entry is already there, so it can be
-- called again after anything rebuilds itemname_order (another mod, a screenpack
-- switch). Global because the main chunk is close to Lua's 200-locals limit.
function f_ensureCarouselMenuItemNow()
    main.t_itemname = main.t_itemname or {}
    main.t_itemname["carouselstage"] = cfgMenu.f_handler
    local menuSec = motif and motif.title_info
    if type(menuSec) ~= "table" then return end
    local m = menuSec.menu
    if type(m) ~= "table" or type(m.itemname) ~= "table" or type(m.itemname_order) ~= "table" then return end
    if type(main.f_appendItemname) ~= "function" then return end

    local parentLabel, childLabel, parent, before, after, firstFlag = cfgMenu.f_spec()
    if parentLabel == nil or parentLabel == "" or childLabel == nil or childLabel == "" then return end

    local key = (parent ~= "" and (parent .. "_configurations")) or "configurations"
    for _, k in ipairs(m.itemname_order) do
        if k == key .. "_carouselstage" then
            -- already in: make sure our handler still answers for it
            main.t_itemname[key .. "_carouselstage"] = cfgMenu.f_handler
            return
        end
    end
    before = cfgMenu.f_beforeKey(m, parent, before, after, firstFlag)
    local added = main.f_appendItemname(m, parent, "configurations", {
        __value = parentLabel,
        __order = {"carouselstage", "back"},
        carouselstage = {__value = childLabel},
        back = "BACK",
    }, before)
    if not added then
        -- a screenpack already owns CONFIGURATIONS: put our item inside it
        added = main.f_appendItemname(m, key, "carouselstage", {__value = childLabel})
    end
    if added then
        main.t_itemname[key .. "_carouselstage"] = cfgMenu.f_handler
        dbg("menu item -> " .. key .. "_carouselstage")
    end
end

pcall(function()
    f_ensureCarouselMenuItemNow()
    -- The title menu is normally built after the modules load; if something
    -- already built it (a module loaded before this one, a screenpack switch),
    -- rebuild so the new entry shows up.
    if type(main.f_start) == "function" and main.menu ~= nil then
        local prevGroup = main.group
        main.group = "title_info"
        pcall(main.f_start)
        if prevGroup ~= nil then main.group = prevGroup end
    end
end)

if type(hook) == "table" and type(hook.add) == "function" then
    pcall(hook.add, "main.menu.loop", "carouselStageMenuItem", function()
        pcall(f_ensureCarouselMenuItemNow)
    end)
end

-- main.f_start() builds the menu FROM itemname_order, so re-assert ours just
-- before it: a rebuild (new screenpack) followed by a build still shows us.
if type(main) == "table" and type(main.f_start) == "function"
   and carouselMenuItemFStartWrapped ~= true then
    carouselMenuItemFStartWrapped = true
    local carouselOrigFStart = main.f_start
    main.f_start = function(...)
        pcall(f_ensureCarouselMenuItemNow)
        return carouselOrigFStart(...)
    end
end


-- The panel draws the stage list behind its own box while Category = Stages,
-- which happens outside the stage screen.  The display setup parks the engine's
-- stage area off-screen through the motif, so those values are put back on the
-- way out: the native stage screen and the vs screen read the same fields.  The
-- engine's own initialiser is deliberately not used here, because it also
-- forces the stage selection in start.lua -- a select-screen-only side effect.
-- style picks which list is painted: "sliding" or anything else (carousel).
local function f_previewStageCarousel(style)
    if motif == nil or motif.select_info == nil or motif.select_info.stage == nil then
        return false
    end

    local sliding = (string.lower(tostring(style or "")) == "sliding")
    -- The panel calls stageCarouselConfig.applyOverrides() after every edit.
    -- That is the single place that reloads/merges config and invalidates the
    -- live motif/cache.  Re-reading the file here would discard pending
    -- in-memory overrides immediately before painting the preview.
     carouselStageAppliedMotif = nil
    stageCarouselBasePos = nil
    SC.f_applyCarouselStageSettings()
    stagePreviewSlotIcon = true
    stagePreviewStyle = sliding and "sliding" or "carousel"

    local stg = motif.select_info.stage
    local art = stg.portrait
    local originalPortrait = stageMotifOriginal and stageMotifOriginal.portrait
    local originalRandom = type(originalPortrait) == "table" and originalPortrait.random or nil
    local originalSlot = type(originalPortrait) == "table" and originalPortrait.slot or nil
    local keep = {
        pos = stg.pos,
        randomAnim = type(art) == "table" and art.random and art.random.AnimData
            or (type(originalRandom) == "table" and originalRandom.AnimData),
        slotAnim = type(art) == "table" and art.slot and art.slot.AnimData
            or (type(originalSlot) == "table" and originalSlot.AnimData),
    }
    if type(art) == "table" then
        keep.artPos = art.pos
        if type(art.bg) == "table" then
            keep.bgPos = art.bg.pos
            keep.bgAnim = art.bg.AnimData
        end
    end

    local drawn = false
    local ok, err = pcall(function()
        if sliding then
            local _spf = rawget(_G, "_slidingPreviewFn")
            local okCall, r = pcall(_spf)
            if not (okCall and r) then return end
            drawn = true
            return
        end

        if stageCarouselInitialized ~= true or stageGrid == nil or numberOfStageRows == 0 then
            if main.t_selectableStages == nil or #main.t_selectableStages == 0 then return end
            SC.f_buildStageGrid()
            if numberOfStageRows == 0 then return end
            SC.f_loadLogoSff()
            SC.f_loadStageBg()
            stageTrueY = 1
            stageTrueX = 1
            stageHoverInRow[stageTrueY] = stageTrueX
            stageSlideVer = 0
            stageSlideHor = 0
            stageSlideTimeVer = 0
            stageSlideTimeHor = 0
            stageCarouselInitialized = true
        end
        SC.f_drawStageCarousel()
        drawn = true
        -- the engine prints the name in start.f_selectScreen; the panel paints
        -- the select screen on its own, so the preview prints it too.  Its own
        -- pcall: a name error must not hand the frame to the native block
        pcall(SC.f_drawStageNameText)
    end)

    stagePreviewSlotIcon = false
    stagePreviewStyle = nil
    stg.pos = keep.pos
    if type(art) == "table" then
        art.pos = keep.artPos
        if type(art.random) == "table" and keep.randomAnim ~= nil then
            art.random.AnimData = keep.randomAnim
        end
        if type(art.slot) == "table" and keep.slotAnim ~= nil then
            art.slot.AnimData = keep.slotAnim
        end
        if type(art.bg) == "table" then
            art.bg.pos = keep.bgPos
            art.bg.AnimData = keep.bgAnim
        end
    end
    if not ok then dbg("stage preview failed: " .. tostring(err)) end
    return ok and drawn
end


-- The engine's own stage block reads stage.pos/portrait straight from the
-- motif, and the carousel parks those values off-screen while it is active.
-- The panel previews the native block, so the snapshot is lent back for the
-- call and the parking repeated afterwards, leaving the select screen in the
-- state this module expects.
-- customStyle is the style the panel paints, i.e. the one "Select screen style"
-- records; the [Native stage] numbers belong to it.  STAGE_SELECT_STYLE is what
-- the engine currently uses, so it decides the state left behind, never whether
-- the placement is applied here.
local function f_previewNativeStage(drawFn, customStyle)
    if type(drawFn) ~= "function" then return false end
    local view = customStyle
    if view == nil then view = STAGE_SELECT_STYLE end
    view = string.lower(tostring(view))
    local hadSnapshot = stageMotifOriginal ~= nil
    if hadSnapshot then pcall(f_restoreStageMotif) end
    -- classic also honours the configured placement, so the preview shows what
    -- the engine's own stage list will show
    if view == "classic" then pcall(f_applyClassicStagePlacement) end

    local ok, err = pcall(drawFn)

    if hadSnapshot and STAGE_SELECT_STYLE ~= "classic" then
        pcall(SC.f_applyCarouselStageSettings)
        stageCarouselBasePos = nil
        pcall(f_setupStageCarouselDisplay)
    end
    if not ok then dbg("native stage preview failed: " .. tostring(err)) end
    return ok
end


-- =====================================================================
-- PANEL API (SelectOptions.lua)
-- =====================================================================
-- The panel edits the same system.def lines. It calls reload() after writing
-- one so the stage grid picks the value up without a restart, and setStyle()
-- when its Category = Stages rows switch between this carousel and the
-- engine's own stage list. Plain global: the panel runs in the same Lua state.
stageCarouselConfig = {
    getStyle = function()
        return STAGE_SELECT_STYLE
    end,
    setStyle = function(name)
        name = string.lower(tostring(name or "carousel"))
        if name ~= "classic" and name ~= "sliding" then name = "carousel" end
        STAGE_SELECT_STYLE = name
        -- the anchor/offset pair is captured from the motif, and the modes
        -- leave it in different places, so recapture it on the next setup
        stageCarouselBasePos = nil
        stagePortraitOffset = nil
        if name == "classic" then
            -- hand the stage area back exactly as the screenpack wrote it and
            -- forget both list states, so a later switch re-initialises
            carouselForceStageNo = nil
            stageCarouselInitialized = false
            stageSlidingInitialized = false
            pcall(f_restoreStageMotif)
            -- then re-apply the configured placement, with its clip window
            pcall(f_applyClassicStagePlacement)
        elseif name == "sliding" then
            -- the stage area stays parked for the sliding list too; only the
            -- cursor state is dropped so the next frame rebuilds it
            stageSlidingInitialized = false
            stageCarouselInitialized = false
        end
        return true
    end,
    reload = function()
        f_readCarouselCfg()
        if STAGE_SELECT_STYLE == "classic" then
            -- re-read the file, then put the configured portrait placement and
            -- its clip window back (stage.pos / stage.portrait.offset moved)
            f_applyCfgOverrides()
            pcall(f_applyClassicStagePlacement)
            stageCarouselBasePos = nil
            -- The panel previews the carousel as its background even here, and
            -- that preview draws from the motif values applied once at init.
            -- Drop the per-motif guard so the next preview frame re-applies the
            -- numbers just read; the stage screen itself is the engine's list,
            -- and leaving the panel restores the motif either way.
            carouselStageAppliedMotif = nil
        else
            -- no SFF reload: the rows only change layout keys, and f_applyLive
            -- already drops the caches when a logo/background key is the one
            -- that changed
            cfgMenu.f_applyLive()
        end
        return true
    end,
    -- draw the stage list once, for the panel's background preview; the module
    -- state is usable afterwards, but the real select screen still re-inits.
    -- style = "sliding" paints the sliding list, anything else the carousel.
    previewDraw = function(style)
        return f_previewStageCarousel(style)
    end,
    -- draw the engine's own stage block with the screenpack's motif values
    previewNative = function(drawFn, customStyle)
        return f_previewNativeStage(drawFn, customStyle)
    end,
    -- the multi-stage icon of that same block, painted by the panel's preview
    previewNativeSlot = function()
        local _fn = rawget(_G, "_nativeSlotIconFn")
        local okN, errN = pcall(_fn)
        if not okN then
            error(errN)
        end
        return errN
    end,
    -- the screenpack's own number for a [Native stage] key the def has not
    -- overridden yet (the panel prints it instead of a shipped default)
    nativeBase = function(key, comp)
        return f_nativeStageBase(key, comp)
    end,
    -- The panel stores its edits in the JSON config instead of writing this
    -- file, so it hands them over here: entries are {key = <def key>, value =
    -- <line text>} and go on top of whatever was just read from system.def.
    applyOverrides = function(entries)
        if type(entries) ~= "table" then return false end
        for _, e in ipairs(entries) do
            if type(e) == "table" and type(e.key) == "string" and e.value ~= nil then
                carouselCfg[string.lower(e.key)] = tostring(e.value)
            end
        end
        -- the file's [Select] stage.style lags behind the panel when the edits
        -- live in the JSON; keep showing the style setStyle() was asked for
        local keepStyle = STAGE_SELECT_STYLE
        f_applyCfgOverrides()
        STAGE_SELECT_STYLE = keepStyle
        if STAGE_SELECT_STYLE == "classic" then
            pcall(f_applyClassicStagePlacement)
            stageCarouselBasePos = nil
            carouselStageAppliedMotif = nil
        else
            cfgMenu.f_applyLive()
        end
        return true
    end,
    setting = function(key)
        return carouselCfg[string.lower(tostring(key))]
    end,
}
-- >>> END MODULE: stage <<<
]=]
