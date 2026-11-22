-- SPDX-License-Identifier: GPL-3.0-or-later
--[[
    hud.server - the SERVER's own textdraws: the turf name and owner, the
    wristwatch, the logo, the HP bar and the HP/armour readouts, which hud
    repositions, recolours or hides per server (the Server tab); the two
    server facts the HUD reads (the turf draw's colour, the server's health
    pool); and `/hud td`, the capture a new profile is written from. The entry
    hands over `hud` (mutated, never replaced), registers adopt() with
    akacross.rp and forwards the two samp.events callbacks.

        setup{hud, placing, log, say}
        adopt(profile)              rpM.onProfile's listener
        active() / activeId()       the live server's descriptor / id, or nil
        ORDER, SERVERS              the Server tab's picker
        onShowTextDraw(id, data), onTextDrawSetString(id, text), onTextDrawHide(id)
        apply([row])                re-apply the overrides (the slot cache,
                                    else a pool sweep)
        invalidateSlots(), slotMatches(slot)
        updateTurfColor() -> bool   the Turf row's colour from the server draw
        health(hp) -> hp            the server's pool taken off
        report([filter])            /hud td
]]

local M = { _VERSION = '0.2.0' }

local okT, textdrawM = pcall(require, 'akacross.textdraw')
if not okT then textdrawM = nil end
local okR, rpM = pcall(require, 'akacross.rp')
if not okR then rpM = nil end

-- What the entry hands over (setup).
local ctx = {placing = function() return false end, say = function() end}
local hud
local log = {info = function() end, warn = function() end}

function M.setup(o)
    hud = assert(o.hud, 'hud.server.setup: hud is required')
    ctx.placing = o.placing or ctx.placing
    ctx.say = o.say or ctx.say
    log = o.log or log
    return M
end

-- Forward declarations: defined with the pool sweep further down.
local srvInvalidateSlots, srvTextDraws, srvSlotMatches
local srvId, srvKnown
-- Row profiles' remembered slots: slot -> {row, color = server ARGB, scale written}.
local rowSlots = {}

--- A server row shows at its configured place while the HUD is placed, even
--- when switched off; hudValues re-applies the rows when placing starts or ends.
local function srvRowShown(row)
    return row.enabled or ctx.placing()
end

--[[
    The server-side textdraw overrides. Servers draw the same seven things
    (turf, turf owner, wristwatch, logo, HP bar, HP text, armour text); what
    differs per server - letter-size signatures, the logo's fallback text,
    the turf string's form, readout positions - is in SERVERS, the rest is
    written once. Signatures are compared as PRINTED STRINGS (network floats
    never survive `==`), so they are written at full printed precision.
]]
-- Which of the three stacked HP-bar draws this is, or nil (`floor` first: the
-- positions are fractional). Two sit at the same position on Horizon, so the
-- pool split tells them apart: the fill is the per-player draw (ids 2048+).
-- splitById false matches on position alone.
local function hpBarByPos(id, posX, posY, x1, y1, x2, y2, splitById)
    local fx, fy = math.floor(posX), math.floor(posY)
    if fx == x1 and fy == y1 then return 1 end
    if splitById then
        if fx == x2 and fy == y2 then return id >= 2048 and 3 or 2 end
        return nil
    end
    if fx == x2 and fy == y2 then return 2 end
    if fx <= x2 and fy == y2 then return 3 end
    return nil
end

local SERVERS = {
    -- Captured from the live server, 2026-08-28, via `/hud td`: the turf name
    -- (id 2052), turf owner (6), logo (7), HP and armour readouts (2053/2054)
    -- and all three HP bar draws (0, 1, 2050). The wristwatch is only in the
    -- pool while worn: its signature is the one row taken on trust.
    hrp = {
        id = 'hrp', cfg = 'hrp', label = 'Horizon',
        verified = true,
        logoText = 'hzgaming.net',
        sig = {
            turfW = "0.23999999463558", turfH = "1.2000000476837",
            -- unconfirmed: no wristwatch in the capture
            wwW   = "0.5",              wwH   = "2",
            logoW = "0.3199990093708",  logoH = "1.3999999761581",
            textW = "0.25999900698662", textH = "1.2000000476837",
            turfOwner = "TURF OWNER:",
        },
        -- The readouts are rewritten at the server's own size when blanked and
        -- restored, or the slot stops matching its signature.
        textSize = {0.25999900698662, 1.2000000476837},
        --- Horizon sends the turf name on its own.
        turfText = function(text) return text end,
        --- Whole-pixel positions. 611 is what the capture shows; 577 is from
        --- older captures (an extra x costs nothing; y picks the role).
        hpArmorRole = function(posX, posY)
            if posX ~= 577 and posX ~= 611 then return nil end
            if posY == 65 then return 'hpText' end
            if posY == 43 then return 'armorText' end
            return nil
        end,
        -- The live pool's positions: 546 / 66.699996948242 and
        -- 548 / 68.800003051758, for both paths.
        hpBarShow  = function(id, x, y) return hpBarByPos(id, x, y, 546, 66, 548, 68, true) end,
        hpBarSweep = function(id, x, y) return hpBarByPos(id, x, y, 546, 66, 548, 68, true) end,
        -- Horizon runs a 5,000,000 pool; 100 is what is left on top of it.
        hpPool = 5000000,
        hpMax  = 100,
    },
    -- Captured 2026-11-22 from the live server; every row can be hidden,
    -- moved, recoloured and resized.
    urp = {
        id = 'urp', cfg = 'urp', label = 'Unity Roleplay',
        verified = true,
        rows = {
            {key = 'turf',      w = 0.2,  h = 0.95, x = 95,  y = 306,  gxt = 'turfText'},
            {key = 'zone',      w = 0.25, h = 1.8,  x = 95,  y = 319},
            {key = 'clock',     w = 0.31, h = 1.1,  x = 577, y = 24,   gxt = 'wwText'},
            {key = 'armorText', w = 0.17, h = 0.75, x = 577, y = 44.5},
            {key = 'hpText',    w = 0.17, h = 0.75, x = 577, y = 66.5},
            -- The banner shares the turf's letter size (right-aligned at the top).
            {key = 'logo',      w = 0.2,  h = 0.95, x = 633, y = 2,    text = 'UNITYRP.NET'},
            {key = 'logoBox',   w = 0.48, h = 1.12, x = 636, y = 3,    sprite = 'LD_SPAC:white',
             sx = 2, sy = 7.5, follow = 'logo'},
        },
    },
}

--- A fixed order for the settings picker.
local SERVER_ORDER = {'hrp', 'urp'}

-- Which server is live (akacross.rp, from the server name). Nothing touches a
-- server textdraw until it is known: the turf signature is shared, and an
-- unknown server's draw at that size must not be moved.
srvId, srvKnown = 'hrp', false

--- The active server descriptor, or nil when the server is not one we know.
local function srv()
    return srvKnown and SERVERS[srvId] or nil
end

--- The active server's config table. Same nil rule as srv().
local function srvCfg()
    return srvKnown and hud[SERVERS[srvId].cfg] or nil
end

-- Adopt a detected profile. A server SERVERS has no entry for leaves the
-- overrides off. The slot cache is dropped either way (its slots matched the
-- previous signatures).
local adoptedId = nil

--- rpM.onProfile's listener (the entry registers it).
function M.adopt(profile)
    -- Idempotent: a repeated announcement keeps a warm slot cache.
    if profile and adoptedId == profile.id then return end
    adoptedId = profile and profile.id or nil

    local known = profile and SERVERS[profile.id] ~= nil
    srvId = known and profile.id or srvId
    srvKnown = known
    srvInvalidateSlots()
    for k in pairs(rowSlots) do rowSlots[k] = nil end
    if known then
        local entry = SERVERS[profile.id]
        if entry.verified then
            log.info("server: %s (%s) - server textdraw overrides active", profile.name, profile.id)
        else
            -- Said plainly, so an unverified table is not mistaken for a
            -- broken feature.
            log.warn("server: %s (%s) - the textdraw signatures for this server are UNVERIFIED; "
                .. "run /hud td here and the dump can be turned into a working profile", profile.name, profile.id)
        end
        srvTextDraws()
    elseif profile then
        log.info("server: %s - no textdraw overrides for it, leaving the server HUD alone", profile.name)
    end
end

--[[
    Row-based profiles (SERVERS entries with `rows`): each row is one draw,
    matched by letter size within a tolerance; rows sharing a size are told
    apart by position, then text. A row with `sprite` matches only that
    sprite at its place; `follow` rows move, hide and scale with their owner
    row and keep their settings in it. A matched slot is remembered with its
    role, the server's colour and text and the scale written to it, so a
    moved or resized draw is still recognised.
]]
local NEAR = 1e-3

local function near(a, b) return math.abs(a - b) < NEAR end

local function rowScale(rcfg)
    local s = tonumber(rcfg and rcfg.scale) or 1
    return s > 0 and s or 1
end

--- The settings a row reads (its owner's for a follow row).
local function rowCfg(cfg, row) return cfg[row.follow or row.key] end

local function rowByKey(s, key)
    for i = 1, #s.rows do
        if s.rows[i].key == key then return s.rows[i] end
    end
end

--- Where a row is configured to sit.
local function rowPlace(s, cfg, row)
    local rcfg = rowCfg(cfg, row)
    if not row.follow then return rcfg.x, rcfg.y end
    local owner, scale = rowByKey(s, row.follow), rowScale(rcfg)
    return rcfg.x + (row.x - owner.x) * scale, rcfg.y + (row.y - owner.y) * scale
end

local function rowSized(row, w, h, scale)
    if row.sprite then return near(w, row.w) and near(h, row.h) end
    return (near(w, row.w) and near(h, row.h))
        or (near(w, row.w * scale) and near(h, row.h * scale))
end

local function rowAt(s, cfg, row, x, y)
    if near(x, row.x) and near(y, row.y) then return true end
    local cx, cy = rowPlace(s, cfg, row)
    return near(x, cx) and near(y, cy)
end

local function rowTexted(cfg, row, text)
    if not row.text then return false end
    local rcfg = rowCfg(cfg, row)
    return text == row.text or (rcfg.custom and text == rcfg.text)
end

-- The row a draw is, from its size, position and text.
local function rowClassify(s, cfg, w, h, x, y, text)
    local cands = {}
    for i = 1, #s.rows do
        local row = s.rows[i]
        if rowSized(row, w, h, rowScale(rowCfg(cfg, row)))
           and (not row.sprite or (text == row.sprite and rowAt(s, cfg, row, x, y))) then
            cands[#cands + 1] = row
        end
    end
    if #cands <= 1 then return cands[1] end
    for i = 1, #cands do
        if rowAt(s, cfg, cands[i], x, y) then return cands[i] end
    end
    for i = 1, #cands do
        if rowTexted(cfg, cands[i], text) then return cands[i] end
    end
    return nil
end

--- The text a row with `text` should show: the custom one, else the server's.
local function rowText(info, rcfg)
    if rcfg.custom and rcfg.text and rcfg.text ~= '' then return rcfg.text end
    return info.text or info.row.text
end

-- Remember the server's own text (never our custom one).
local function rowStashText(info, rcfg, text)
    if info.row.text and text and text ~= '' and not (rcfg.custom and text == rcfg.text) then
        info.text = text
    end
end

-- Write a row's configured place, size, colour and text to a remembered slot.
local function rowWrite(s, cfg, slot, info)
    local row, rcfg = info.row, rowCfg(cfg, info.row)
    local w, h, color = sampTextdrawGetLetterSizeAndColor(slot)
    if info.color == nil then info.color = color end
    local scale = rowScale(rcfg)
    info.scale = scale
    if row.sprite then
        sampTextdrawSetLetterSizeAndColor(slot, w, h,
            rcfg.customBoxColor and rcfg.boxColor or info.color)
        local box, boxColor = sampTextdrawGetBoxEnabledColorAndSize(slot)
        sampTextdrawSetBoxColorAndSize(slot, box, boxColor, row.sx * scale, row.sy * scale)
    else
        sampTextdrawSetLetterSizeAndColor(slot, row.w * scale, row.h * scale,
            rcfg.customColor and rcfg.color or info.color)
        if row.text then sampTextdrawSetString(slot, rowText(info, rcfg)) end
    end
    if srvRowShown(rcfg) then
        sampTextdrawSetPos(slot, rowPlace(s, cfg, row))
    else
        sampTextdrawSetPos(slot, -100, -100)
    end
end

local function rowCapture(row, text)
    if row.gxt and text and text ~= '' then setGxtEntry(row.gxt, text) end
end

local function rowOnShow(s, cfg, id, data)
    local row = rowClassify(s, cfg, data.letterWidth, data.letterHeight,
        data.position.x, data.position.y, data.text)
    if not row then
        rowSlots[id] = nil
        return nil
    end
    local info = {row = row}
    rowSlots[id] = info
    rowCapture(row, data.text)
    local rcfg = rowCfg(cfg, row)
    rowStashText(info, rcfg, data.text)
    local scale = rowScale(rcfg)
    if row.sprite then
        data.lineWidth, data.lineHeight = row.sx * scale, row.sy * scale
    else
        data.letterWidth, data.letterHeight = row.w * scale, row.h * scale
        if row.text then data.text = rowText(info, rcfg) end
    end
    if srvRowShown(rcfg) then
        data.position.x, data.position.y = rowPlace(s, cfg, row)
    else
        data.position.x, data.position.y = -100, -100
    end
    -- The colour is read back once the draw exists (the RPC's is in another order).
    lua_thread.create(function()
        wait(1)
        if rowSlots[id] == info and sampTextdrawIsExists(id) and srv() == s then
            rowWrite(s, srvCfg(), id, info)
        end
    end)
    return {id, data}
end

local function rowOnSetString(id, text)
    local info = rowSlots[id]
    if not info then return end
    rowCapture(info.row, text)
    if info.row.text then
        local rcfg = rowCfg(srvCfg(), info.row)
        rowStashText(info, rcfg, text)
        return {id, rowText(info, rcfg)}
    end
end

-- One slot of a row profile: remembered, else classified. `only` is a row key
-- (a follow row goes with its owner), 'probe' (match, write nothing) or nil.
local function rowApplySlot(s, cfg, slot, only)
    if not sampTextdrawIsExists(slot) then
        rowSlots[slot] = nil
        return false
    end
    local w, h = sampTextdrawGetLetterSizeAndColor(slot)
    local info = rowSlots[slot]
    if info and not rowSized(info.row, w, h, info.scale or 1) then info = nil end
    if not info then
        local x, y = sampTextdrawGetPos(slot)
        local text = sampTextdrawGetString(slot)
        local row = rowClassify(s, cfg, w, h, x, y, text)
        if not row then
            rowSlots[slot] = nil
            return false
        end
        info = {row = row, scale = rowScale(rowCfg(cfg, row))}
        rowSlots[slot] = info
        rowCapture(row, text)
        rowStashText(info, rowCfg(cfg, row), text)
    end
    if only == nil or only == (info.row.follow or info.row.key) then
        rowWrite(s, cfg, slot, info)
    end
    return true
end

local function rowTurfColor()
    for slot, info in pairs(rowSlots) do
        if info.row.key == 'turf' and sampTextdrawIsExists(slot) then
            if info.color then return info.color end
            local _, _, color = sampTextdrawGetLetterSizeAndColor(slot)
            return color
        end
    end
    return nil
end

-- Handle TextDraws
-- The owner label is matched by its text ("TURF OWNER:"), the name by letter
-- size: Horizon draws the label at letter size 0 / 0.
local function handleTurfTextDraw(id, data)
    local s, cfg = srv(), srvCfg()
    if not s then return false, data end
    local sig = s.sig

    if data.text ~= sig.turfOwner then
        if tostring(data.letterWidth) ~= sig.turfW or tostring(data.letterHeight) ~= sig.turfH then
            return false, data
        end
        setGxtEntry("turfText", s.turfText(data.text))
        if srvRowShown(cfg.turf) then
            data.position.x = cfg.turf.x
            data.position.y = cfg.turf.y
        else
            data.position.x = -100
            data.position.y = -100
        end
        return true, {id, data}
    end

    if srvRowShown(cfg.turfOwner) then
        data.position.x = cfg.turfOwner.x
        data.position.y = cfg.turfOwner.y
    else
        data.position.x = -100
        data.position.y = -100
    end
    lua_thread.create(function()
        wait(1)
        sampTextdrawSetLetterSizeAndColor(id, data.letterWidth, data.letterHeight, cfg.turfOwner.color)
    end)
    return true, {id, data}
end

local function handleWristwatchTextDraw(id, data)
    local s, cfg = srv(), srvCfg()
    if not s then return false, data end
    local sig = s.sig
    if tostring(data.letterWidth) ~= sig.wwW or tostring(data.letterHeight) ~= sig.wwH
       or not data.text:match("%W") then
        return false, data
    end

    setGxtEntry("wwText", data.text)
    if srvRowShown(cfg.wristwatch) then
        data.position.x = cfg.wristwatch.x
        data.position.y = cfg.wristwatch.y
    else
        data.position.x = -100
        data.position.y = -100
    end
    lua_thread.create(function()
        wait(1)
        sampTextdrawSetLetterSizeAndColor(id, data.letterWidth, data.letterHeight, cfg.wristwatch.color)
    end)
    return true, {id, data}
end

local function handleLogoTextDraw(id, data)
    local s, cfg = srv(), srvCfg()
    if not s then return false, data end
    local sig = s.sig
    if tostring(data.letterWidth) ~= sig.logoW or tostring(data.letterHeight) ~= sig.logoH then
        return false, data
    end

    if srvRowShown(cfg.logo) then
        data.text = cfg.logo.custom and cfg.logo.text or data.text
        data.position.x = cfg.logo.x
        data.position.y = cfg.logo.y
    else
        data.position.x = -100
        data.position.y = -100
    end
    lua_thread.create(function()
        wait(1)
        sampTextdrawSetLetterSizeAndColor(id, data.letterWidth, data.letterHeight, cfg.logo.color)
    end)
    return true, {id, data}
end

-- The real pool: 2048 server textdraws plus 256 player textdraws.
local TD_MAX = (textdrawM and textdrawM.MAX_ID) or 2303
M.TD_MAX = TD_MAX

-- The HP bar: three stacked draws matched by POSITION. The server's own
-- string is stashed on the way out: a blanked textdraw cannot be read back.
local srvHpBarText = {'', '', ''}
-- The readouts' own strings, kept the same way, so showing them again does not
-- wait for the server's next update.
local srvReadoutStash = {hpText = '', armorText = ''}

--- A readout's text as it should be drawn: blank while its row is hidden
--- (the server's string stashed), the server's string while it shows.
local function srvReadoutText(role, row, text)
    if srvRowShown(row) then
        if text ~= nil and text ~= '' then
            srvReadoutStash[role] = text
            return text
        end
        return srvReadoutStash[role]
    end
    if text ~= nil and text ~= '' then srvReadoutStash[role] = text end
    return ''
end

local function handleHPBarTextDraw(id, data)
    local s, cfg = srv(), srvCfg()
    if not s then return false, data end

    -- The RPC may carry pre-placement positions the pool sweep never sees.
    local bar = s.hpBarShow(id, data.position.x, data.position.y)
    if not bar then return false, data end

    if srvRowShown(cfg.hpBar) then
        if srvHpBarText[bar] ~= '' then data.text = srvHpBarText[bar] end
    else
        srvHpBarText[bar] = data.text
        data.text = ''
    end
    local color = cfg.hpBar['color' .. bar]
    -- The box width the three bars are drawn at. Only the first differs.
    local boxWidth = bar == 1 and 543.75 or 545.75
    lua_thread.create(function()
        wait(1)
        sampTextdrawSetBoxColorAndSize(id, 1, color, boxWidth, 0)
    end)
    return true, {id, data}
end

local function handleHPAndArmorTextDraw(id, data)
    local s, cfg = srv(), srvCfg()
    if not s then return false, data end
    local role = s.hpArmorRole(data.position.x, data.position.y)
    if not role then return false, data end

    data.text = srvReadoutText(role, cfg[role], data.text)
    return true, {id, data}
end

-- OnShowTextDraw
-- Built once (a server sends bursts of these on spawn and interior changes).
local TEXTDRAW_HANDLERS = {
    handleTurfTextDraw,
    handleWristwatchTextDraw,
    handleLogoTextDraw,
    handleHPBarTextDraw,
    handleHPAndArmorTextDraw
}

--- sampev.onShowTextDraw, through the entry: the RPC's replacement, or nil.
function M.onShowTextDraw(id, data)
    -- Something new is drawn: the next re-apply sweeps.
    srvInvalidateSlots()

    local s = srv()
    if s and s.rows then return rowOnShow(s, srvCfg(), id, data) end

    for i = 1, #TEXTDRAW_HANDLERS do
        local handled, result = TEXTDRAW_HANDLERS[i](id, data)
        if handled then
            return result
        end
    end
end

--- sampev.onTextDrawHide, through the entry: a row profile's captured text
--- goes with its draw.
function M.onTextDrawHide(id)
    local info = rowSlots[id]
    if not info then return end
    rowSlots[id] = nil
    if info.row.gxt then clearGxtEntry(info.row.gxt) end
end

-- OnTextDrawSetString
--- sampev.onTextDrawSetString, through the entry.
function M.onTextDrawSetString(id, text)
    local s, cfg = srv(), srvCfg()
    if not s then return end
    if s.rows then return rowOnSetString(id, text) end
    local sig = s.sig

    local posX, posY = sampTextdrawGetPos(id)
    local letSizeX, letSizeY, color = sampTextdrawGetLetterSizeAndColor(id)
    local letW, letH = tostring(letSizeX), tostring(letSizeY)

    if letW == sig.turfW and letH == sig.turfH and text ~= sig.turfOwner then
        setGxtEntry("turfText", s.turfText(text))
        hud.elements.turf.text.color = color
    end

    if letW == sig.wwW and letH == sig.wwH and text:match("%W") then
        setGxtEntry("wwText", text)
    end

    if letW == sig.textW and letH == sig.textH then
        local role = s.hpArmorRole(posX, posY)
        if role then
            return {id, srvReadoutText(role, cfg[role], text)}
        end
    end
end

-- ---- writing to the server's textdraws ----------------------------------
--- Move a row to its configured place, or off-screen when switched off.
local function setPosition(i, row)
    if srvRowShown(row) then
        sampTextdrawSetPos(i, row.x, row.y)
    else
        sampTextdrawSetPos(i, -100, -100)
    end
end

local function setStringAndColor(i, text, letterSizeX, letterSizeY, color)
    sampTextdrawSetLetterSizeAndColor(i, letterSizeX, letterSizeY, color)
    sampTextdrawSetString(i, text)
end

local function setHPBar(i, text, box, sizeX, sizeY, color)
    sampTextdrawSetString(i, text)
    sampTextdrawSetBoxColorAndSize(i, box, color, sizeX, sizeY)
end

-- The HP and armour readouts are blanked, not moved (moving would leave a hole
-- in the server's HUD block), and rewritten at the ACTIVE server's letter size
-- so the slot keeps matching its signature.
local function setHPAndArmorText(i, text, role, row)
    local size = SERVERS[srvId].textSize
    setStringAndColor(i, srvReadoutText(role, row, text), size[1], size[2], row.color)
end

-- Handle Textdraws
--[[
    The overrides, applied by sweeping the pool (2304 slots). The sweep is the
    fallback: matched slots are remembered and a re-apply walks those (the
    menu re-applies every frame of a DragFloat). The cache is dropped when
    the server draws something new, when a slot stops matching, and when the
    detected server changes.
]]
local srvSlots = {}          -- slots that matched any row on the last sweep
local srvSlotsValid = false

--- The server drew something new, or the profile changed: the next re-apply
--- sweeps.
function srvInvalidateSlots()
    srvSlotsValid = false
    for i = #srvSlots, 1, -1 do srvSlots[i] = nil end
end

-- Apply every row `slot` matches (`only`: one row, 0..6; nil: all) -> whether
-- the slot is ours (builds the cache). `only = 'probe'` matches no row number,
-- so nothing is written: `/hud td` counts with the same matching code.
local function srvApplySlot(slot, only)
    local s, cfg = srv(), srvCfg()
    if not s then return false end
    if s.rows then return rowApplySlot(s, cfg, slot, only) end
    if not sampTextdrawIsExists(slot) then return false end

    local sig = s.sig
    local posX, posY = sampTextdrawGetPos(slot)
    local letSizeX, letSizeY = sampTextdrawGetLetterSizeAndColor(slot)
    local letW, letH = tostring(letSizeX), tostring(letSizeY)
    local text = sampTextdrawGetString(slot)
    local matched = false

    -- The owner label by text, the turf name by letter size (see
    -- handleTurfTextDraw).
    if text == sig.turfOwner then
        matched = true
        if only == nil or only == 1 then
            setStringAndColor(slot, text, letSizeX, letSizeY, cfg.turfOwner.color)
            setPosition(slot, cfg.turfOwner)
        end
    elseif letW == sig.turfW and letH == sig.turfH then
        matched = true
        if only == nil or only == 0 then
            setPosition(slot, cfg.turf)
        end
    end

    if letW == sig.wwW and letH == sig.wwH and text:match("%W") then
        matched = true
        if only == nil or only == 2 then
            setStringAndColor(slot, text, letSizeX, letSizeY, cfg.wristwatch.color)
            setPosition(slot, cfg.wristwatch)
        end
    end

    if letW == sig.logoW and letH == sig.logoH then
        matched = true
        if only == nil or only == 3 then
            setStringAndColor(slot,
                cfg.logo.custom and cfg.logo.text or s.logoText,
                letSizeX, letSizeY, cfg.logo.color)
            setPosition(slot, cfg.logo)
        end
    end

    -- The HP bar by POSITION (three stacked draws), at the laid-out positions.
    local bar = s.hpBarSweep(slot, posX, posY)
    if bar then
        matched = true
        if only == nil or only == 4 then
            -- Stashed on the way out, so switching the bar back on restores it.
            local box, _, sizeX, sizeY = sampTextdrawGetBoxEnabledColorAndSize(slot)
            if srvRowShown(cfg.hpBar) then
                if srvHpBarText[bar] ~= '' then text = srvHpBarText[bar] end
            else
                srvHpBarText[bar] = text
                text = ''
            end
            setHPBar(slot, text, box, sizeX, sizeY, cfg.hpBar['color' .. bar])
        end
    end

    if letW == sig.textW and letH == sig.textH then
        local role = s.hpArmorRole(posX, posY)
        if role == 'hpText' then
            matched = true
            if only == nil or only == 5 then
                setHPAndArmorText(slot, text, 'hpText', cfg.hpText)
            end
        elseif role == 'armorText' then
            matched = true
            if only == nil or only == 6 then
                setHPAndArmorText(slot, text, 'armorText', cfg.armorText)
            end
        end
    end

    return matched
end

--- Does this slot match the active profile? No writes. See srvApplySlot's
--- `probe` note. /hud td counts with it.
function srvSlotMatches(slot)
    return srvApplySlot(slot, 'probe')
end

function srvTextDraws(id)
    -- Nothing to apply until the server is one we have a profile for.
    if not srv() then return end

    -- Fast path: the remembered slots, one existence check each; a slot that no
    -- longer matches drops the whole cache.
    if srvSlotsValid then
        for i = 1, #srvSlots do
            if not srvApplySlot(srvSlots[i], id) then
                srvSlotsValid = false
                break
            end
        end
        if srvSlotsValid then return end
    end

    for i = #srvSlots, 1, -1 do srvSlots[i] = nil end
    for slot = 0, TD_MAX do
        if srvApplySlot(slot, id) then
            srvSlots[#srvSlots + 1] = slot
        end
    end
    srvSlotsValid = true
end

-- The turf draw's colour (the Turf row is drawn in it). onTextDrawSetString is
-- the live signal; steady state re-reads the held slot (one native call), and
-- the pool is walked, at most twice a second, only when that slot stops being
-- the turf draw.
local TURF_RECONCILE = 0.5
local turfSlot, turfSweepStamp = nil, -math.huge

--- The colour if `slot` is the turf draw, else nil (nothing before a server is
--- detected).
local function turfColorAt(slot)
    local s = srv()
    if not s then return nil end
    if not sampTextdrawIsExists(slot) then return nil end
    local letSizeX, letSizeY, color = sampTextdrawGetLetterSizeAndColor(slot)
    if tostring(letSizeX) ~= s.sig.turfW or tostring(letSizeY) ~= s.sig.turfH then return nil end
    if sampTextdrawGetString(slot) == s.sig.turfOwner then return nil end
    return color
end

local function findTurfSlot()
    local s = srv()
    if not s then return nil end
    if textdrawM and textdrawM.first then
        -- `pos = false` halves the native calls (matched on size and text).
        local hit = textdrawM.first(function(id, text)
            if text == s.sig.turfOwner then return false end
            local letSizeX, letSizeY = sampTextdrawGetLetterSizeAndColor(id)
            return tostring(letSizeX) == s.sig.turfW and tostring(letSizeY) == s.sig.turfH
        end, {pos = false})
        return hit and hit.id
    end
    for slot = 0, TD_MAX do
        if turfColorAt(slot) then return slot end
    end
end

local function updateTextDrawColors()
    local s = srv()
    if s and s.rows then
        local c = rowTurfColor()
        if not c or hud.elements.turf.text.color == c then return false end
        hud.elements.turf.text.color = c
        return true
    end
    local color = turfSlot and turfColorAt(turfSlot)

    if not color then
        turfSlot = nil
        local now = os.clock()
        if now - turfSweepStamp < TURF_RECONCILE then return false end
        turfSweepStamp = now
        turfSlot = findTurfSlot()
        color = turfSlot and turfColorAt(turfSlot)
        if not color then return false end
    end

    if hud.elements.turf.text.color == color then return false end
    hud.elements.turf.text.color = color
    return true
end

--[[
    The server's health pool: a server can run the player on a huge internal
    HP figure (Horizon: 5,000,000) for finer damage steps, and what is shown
    is the remainder (max 100, `hud.elements.health.max`). Per server, from
    the akacross.rp profile; Unity's is unknown, so its figure passes through.
    A value below the pool passes through untouched (a server without one, or
    a value read before the pool applied).
]]
local function serverHealth(hp)
    local s = srv()
    if not s or not s.hpPool then return hp end
    if hp < s.hpPool then return hp end
    local shown = hp - s.hpPool
    -- Clamped: above `max` the bar would draw over-full.
    if shown > s.hpMax then shown = s.hpMax end
    return shown
end

--[[
    `/hud td [filter]`: the overrides match by printed letter size and
    position, which can only be captured from the server that sends them. It
    prints every live textdraw in the SERVERS table's form and how many the
    active profile matches (whether a profile is real). The full dump goes to
    moonloader.log.
]]
function M.report(filter)
    local s = srv()
    local profileName = 'none detected'
    if rpM and rpM.profile then
        local okP, prof = pcall(rpM.profile)
        if okP and prof then
            profileName = ('%s (%s)'):format(prof.name, prof.id)
        end
    end

    local lines = {}
    lines[#lines + 1] = ('server:  %s'):format(profileName)
    lines[#lines + 1] = ('profile: %s'):format(
        s and ('%s - overrides ACTIVE'):format(s.label) or 'no SERVERS entry - overrides inert')
    if filter then lines[#lines + 1] = ('filter:  %q'):format(filter) end
    lines[#lines + 1] = ''
    lines[#lines + 1] = ('%6s  %-34s  %-34s  %-10s  %s')
        :format('id', 'pos x / y', 'letter w / h', 'color', 'text')

    local shown, total, matched = 0, 0, 0
    local lower = filter and filter:lower() or nil

    for id = 0, TD_MAX do
        if sampTextdrawIsExists(id) then
            total = total + 1
            local okAll, posX, posY, letW, letH, color, text = pcall(function()
                local x, y = sampTextdrawGetPos(id)
                local w, h, c = sampTextdrawGetLetterSizeAndColor(id)
                return x, y, w, h, c, sampTextdrawGetString(id)
            end)
            if okAll then
                text = text or ''
                -- One line per draw (~n~ is the server's newline).
                local flat = text:gsub('~n~', ' | ')
                if not lower or flat:lower():find(lower, 1, true) then
                    shown = shown + 1
                    lines[#lines + 1] = ('%6d  %-34s  %-34s  %-10s  %s'):format(
                        id,
                        ('%s / %s'):format(tostring(posX), tostring(posY)),
                        ('%s / %s'):format(tostring(letW), tostring(letH)),
                        ('%08X'):format(color % 0x100000000),
                        flat)
                end
                -- Counted against the active profile, unfiltered: the health
                -- check, not the listing.
                if s and srvSlotMatches(id) then matched = matched + 1 end
            end
        end
    end

    lines[#lines + 1] = ''
    lines[#lines + 1] = ('%d textdraw(s) live, %d listed, %d matched by the active profile')
        :format(total, shown, matched)
    if s and matched == 0 and total > 0 then
        lines[#lines + 1] = ''
        lines[#lines + 1] = 'NOTHING MATCHED. The signatures for this server are wrong or stale.'
        lines[#lines + 1] = 'Copy the rows above into the SERVERS table in hud.lua - the letter'
        lines[#lines + 1] = 'w / h column is what sig.* holds, as the exact strings printed here.'
    end

    print('---- hud textdraw dump ----')    -- print: /hud td's output, to moonloader.log
    for i = 1, #lines do print(lines[i]) end  -- print: /hud td's output
    print('---------------------------')    -- print: /hud td's output

    ctx.say(('%d textdraw(s) live, %d matched by %s - detail in moonloader.log')
        :format(total, matched, s and s.label or 'no profile'), -1)
end

-- ---------------------------------------------------------------------------
-- The API's remaining names
-- ---------------------------------------------------------------------------
M.SERVERS, M.ORDER = SERVERS, SERVER_ORDER
M.active = srv
function M.activeId() return srvKnown and srvId or nil end
M.apply = srvTextDraws
M.invalidateSlots = srvInvalidateSlots
M.slotMatches = srvSlotMatches
M.updateTurfColor = updateTextDrawColors
M.health = serverHealth

return M
