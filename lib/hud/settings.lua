--[[
    hud.settings - the HUD settings window, tab by tab:

        Elements   the bars, icons, stars and the eleven text rows, in one list
        Anchors    the named anchors elements hang off
        Server     the server's own textdraws
        Renderer   the drawing backend
        Files      the configuration picker, and Update
        Keybinds   the menu's binds
        Interface  the shared UI-scale tab

    The header card says whether the HUD is on and which renderer draws it;
    the footer is Save / Reload / Reset. Everything comes from the entry in
    setup(); nothing is read from _G.
]]

local M = { _VERSION = '0.1.9' }

local imgui   = require('akacross.mimgui')
local scaleM  = require('akacross.scale')
local style   = require('akacross.style')
local ifaceM  = require('akacross.interface')
local akui    = require('akacross.ui')
local W       = require('hud.widgets')

local sf, idFor, idFor2, intLabel = W.sf, W.idFor, W.idFor2, W.intLabel
local checkbox, drag1, drag2, drag4 = W.checkbox, W.drag1, W.drag2, W.drag4
local colorEdit, colorRow, tooltip, help = W.colorEdit, W.colorRow, W.tooltip, W.help
local textBuf, releaseTextBuf, textValue = W.textBuf, W.releaseTextBuf, W.textValue
local TEXT_LEN = W.TEXT_LEN

-- ---------------------------------------------------------------------------
-- Context
-- ---------------------------------------------------------------------------
-- Everything the entry owns, captured once (`hud` and `settings` are mutated in
-- place); anything that can be replaced is taken as a function.
local ctx = {}

function M.setup(c)
    ctx = c
    return M
end

local function icon(name)
    return ctx.icon and ctx.icon(name) or ''
end

-- ---------------------------------------------------------------------------
-- Labels
-- ---------------------------------------------------------------------------
-- ImGui reads min >= max as unbounded; offsets get a real range.
local OFF_MIN, OFF_MAX = -40000, 40000
local FREE_MIN, FREE_MAX = -24000, 24000

local ALIGN_CHOICES = {'left', 'center', 'right'}
local ALIGN_LABELS = {left = 'Left', center = 'Center', right = 'Right'}
local ALIGN_ITEMS = {'Left##1', 'Center##2', 'Right##3'}
local FLAG_FIELDS = {'bold', 'italics', 'border', 'shadow'}
local FLAG_LABELS = {'Bold', 'Italics', 'Border', 'Shadow'}

local L = {
    leftRight = 'Left/Right', upDown = 'Up/Down',
    width = 'Width', height = 'Height',
    border = 'Border', spacing = 'Spacing',
    maxValue = 'Max',
}

local TIP = {
    anchor = 'Which anchor this part hangs off. Move the anchor on the Anchors\n' ..
             'tab and everything attached to it moves together.',
    offsets = 'Offset from the anchor, in screen pixels. Drag, or hold CTRL and\n' ..
              'click to type an exact value.',
    size = 'Width and height of the box, in screen pixels.',
    font = 'Pick from the families installed on your system, or type any name -\n' ..
           'the box inside the list filters it, and ENTER accepts what you typed.\n' ..
           'A name that is not installed is substituted; /hud render reports\n' ..
           'what it resolved to.',
    flags = 'Bold and italics use the real font files. Border and shadow are\n' ..
            'drawn by the script.',
    fontSize = 'Point size, as the game measures it - not pixels.',
    max = 'The value the bar reads as full.',
    rounding = 'Rounds the corners of every bar.',
    matchRefresh = "Redraw the HUD at your monitor's refresh rate instead of 60 times a second.\n" ..
                   'Smoother draining bars (sprint, breath) on a 120 or 144 Hz screen, for a\n' ..
                   'little frame time. No difference on a 60 Hz screen.',
    originalHud = "Show the game's own HUD underneath this one. Off is the point of\n" ..
                  'the mod; on is useful while positioning.',
}

-- ---------------------------------------------------------------------------
-- Header card
-- ---------------------------------------------------------------------------
-- The master toggle and the live renderer (akacross.style.card).
local headCache = {onFor = nil, on = '', fileFor = nil, file = '', rendFor = nil, rend = ''}

-- The card's strings, each rebuilt only when its value changes (card calls
-- these every frame).
local function toggleText()
    local hud = ctx.hud
    if headCache.onFor ~= hud.toggle then
        headCache.onFor = hud.toggle
        headCache.on = ('%s  HUD %s'):format(
            icon(hud.toggle and 'CIRCLE_CHECK' or 'CIRCLE_XMARK'),
            hud.toggle and 'ON' or 'OFF')
    end
    return headCache.on
end

local function fileText()
    local settings = ctx.settings
    if headCache.fileFor ~= settings.JsonFile then
        headCache.fileFor = settings.JsonFile
        headCache.file = tostring(settings.JsonFile)
    end
    return headCache.file
end

local function rendererText()
    local live = ctx.activeRenderer and ctx.activeRenderer() or 'none'
    if headCache.rendFor ~= live then
        headCache.rendFor = live
        headCache.rend = (live == 'imgui') and 'ImGui renderer' or 'No renderer (mimgui unavailable)'
    end
    return headCache.rend
end

-- The line under the toggle: the most disabling reason wins. Keyed on the count
-- and the renderer, built whole (a concatenation per frame allocates).
local statusCache = {countKey = nil, rendKey = nil, text = ''}

local function statusLine()
    local hud = ctx.hud
    local count = ctx.enabledCount and ctx.enabledCount() or 0
    local countKey = hud.toggle and count or -1
    local rendKey = rendererText()

    if statusCache.countKey ~= countKey or statusCache.rendKey ~= rendKey then
        statusCache.countKey, statusCache.rendKey = countKey, rendKey
        if not hud.toggle then
            -- Only drawn while the window is open, when the HUD shows its demo
            -- values.
            statusCache.text = 'Switched off - shown while this window is open, to place it'
        elseif count == 0 then
            statusCache.text = 'Every element is switched off'
        else
            statusCache.text = ('%s  %d element(s) drawing'):format(rendKey, count)
        end
    end
    return statusCache.text
end

local CARD = {
    title   = toggleText,
    right   = fileText,
    status  = statusLine,
    tooltip = 'Click to switch the whole HUD on or off.',
    onClick = function() ctx.hud.toggle = not ctx.hud.toggle end,
}

function M.renderHeader()
    style.card(CARD)
end

-- ---------------------------------------------------------------------------
-- Shared rows
-- ---------------------------------------------------------------------------
-- The extra toggles an element carries. `altLabel` is for captions that are the
-- state ("12 Hour" / "24 Hour"); the label is also the imgui id.
local ELEMENT_EXTRAS = {
    health    = {{field = 'extended', label = '160 HP',
                  onChange = function(cfg) cfg.max = cfg.extended and 160 or 100 end}},
    armor     = {{field = 'stayOn', label = 'Stay On'}},
    sprint    = {{field = 'stayOn', label = 'Stay On'}},
    vehicle   = {{field = 'stayOn', label = 'Stay On'},
                 {field = 'bigVehicles', label = '2500 HP Vehicles'}},
    breath    = {{field = 'stayOn', label = 'Stay On'}},
    weapon    = {{field = 'frame', label = 'Frame'}, {field = 'splitAmmo', label = 'Split Ammo'}},
    money     = {{field = 'dollar', label = '($)'}, {field = 'comma', label = 'Comma'}},
    localTime = {{field = 'twelveHour', label = '12 Hour', altLabel = '24 Hour'}},
    ping      = {{field = 'showLabel', label = '(Ping:)'}},
    fps       = {{field = 'showLabel', label = '(FPS:)'}},
    direction = {{field = 'useCamera', label = 'Camera', altLabel = 'Heading'}},
    speed     = {{field = 'mph', label = 'MPH', altLabel = 'KMH'}},
}

-- Which colour fields each box part has (only the vehicle bar has the damage
-- colours).
local BOX_COLORS = {
    bar   = {{'color', 'Color'}, {'outline', 'Border'}, {'fade', 'Fade'},
             {'damageMid', '400-700'}, {'damageLow', '0-400'}},
    icon  = {{'color', 'Color'}, {'frameColor', 'Frame'}},
    stars = {{'color', 'Color'}},
}

--- The anchor this part hangs off. Its label is the anchor's editable NAME, so it
--- is built (only while the combo is open), not interned.
local function anchorCombo(id, part)
    local anchors = ctx.hud.anchors
    local current = anchors[part.anchor] or anchors[1]
    imgui.PushItemWidth(sf(95))
    if imgui.BeginCombo(id, current and current.name or '?') then
        for i = 1, #anchors do
            if imgui.Selectable(anchors[i].name .. idFor('##', i), part.anchor == i) then
                part.anchor = i
            end
        end
        imgui.EndCombo()
    end
    imgui.PopItemWidth()
end

local function positionHeadings(withSize)
    imgui.TextDisabled(L.leftRight)
    imgui.SameLine(sf(90))
    imgui.TextDisabled(L.upDown)
    if withSize then
        imgui.SameLine(sf(180))
        imgui.TextDisabled(L.width)
        imgui.SameLine(sf(260))
        imgui.TextDisabled(L.height)
    end
end

-- A box part (bar, weapon icon, stars): offsets, sizes, anchor, colours.
local function boxPartRow(key, cfg, partName, label)
    local part = cfg[partName]
    style.section(label)

    positionHeadings(true)
    imgui.PushItemWidth(sf(330))
    local x, y, w, h = drag4(idFor2('##box_', key, partName), 0.1, OFF_MIN, OFF_MAX,
        part.offx, part.offy, part.sizex, part.sizey)
    if x then
        part.offx, part.offy, part.sizex, part.sizey = x, y, w, h
    end
    imgui.PopItemWidth()
    help(TIP.offsets .. '\n\n' .. TIP.size)

    imgui.PushItemWidth(sf(70))
    if imgui.BeginCombo(idFor2('##boxcolors_', key, partName), 'Colors') then
        local fields = BOX_COLORS[partName] or {}
        for i = 1, #fields do
            local field, caption = fields[i][1], fields[i][2]
            if part[field] ~= nil then
                local value = colorRow(idFor2('##boxcolor_', key .. partName, field),
                    part[field], caption, true)
                if value then part[field] = value end
            end
        end
        imgui.EndCombo()
    end
    imgui.PopItemWidth()

    if part.border ~= nil then
        imgui.SameLine()
        imgui.PushItemWidth(sf(40))
        local border = drag1(L.border, 0.1, 0, 20, part.border)
        if border then part.border = border end
        imgui.PopItemWidth()
    end
    if part.spacing ~= nil then
        imgui.SameLine()
        imgui.PushItemWidth(sf(50))
        local spacing = drag1(L.spacing, 0.1, -100, 100, part.spacing)
        if spacing then part.spacing = spacing end
        imgui.PopItemWidth()
    end

    imgui.SameLine()
    anchorCombo(idFor2('##boxanchor_', key, partName), part)
    tooltip(TIP.anchor)
end

-- A text part: alignment, flags, face, anchor, offsets, size and colour.
local function textPartRow(key, cfg, partName, label)
    local part = cfg[partName]
    local widgetId = key .. partName
    if label then style.section(label) end

    imgui.PushItemWidth(sf(68))
    if imgui.BeginCombo(idFor('##align_', widgetId), ALIGN_LABELS[part.align] or part.align) then
        for i = 1, #ALIGN_CHOICES do
            if imgui.Selectable(ALIGN_ITEMS[i], part.align == ALIGN_CHOICES[i]) then
                part.align = ALIGN_CHOICES[i]
            end
        end
        imgui.EndCombo()
    end
    imgui.PopItemWidth()

    imgui.SameLine()
    imgui.PushItemWidth(sf(60))
    if imgui.BeginCombo(idFor('##flags_', widgetId), 'Flags') then
        for i = 1, #FLAG_FIELDS do
            if checkbox(FLAG_LABELS[i], part.flags, FLAG_FIELDS[i]) then
                ctx.createFont(key, partName)
            end
        end
        imgui.EndCombo()
    end
    imgui.PopItemWidth()
    tooltip(TIP.flags)

    imgui.SameLine()
    -- The families akacross.fonts vouches for, plus a filter box that still
    -- accepts any name (akacross.ui.fontCombo).
    local face = akui.fontCombo(idFor('##face_', widgetId), part.font, sf(95))
    if face then
        part.font = face
        ctx.createFont(key, partName)
    end
    tooltip(TIP.font)

    imgui.SameLine()
    anchorCombo(idFor('##textanchor_', widgetId), part)
    tooltip(TIP.anchor)

    imgui.PushItemWidth(sf(170))
    local x, y = drag2(idFor('##textpos_', widgetId), 0.1, OFF_MIN, OFF_MAX, part.offx, part.offy)
    if x then part.offx, part.offy = x, y end
    imgui.PopItemWidth()
    tooltip(TIP.offsets)

    imgui.SameLine()
    imgui.BeginGroup()
    if imgui.Button(idFor('+##', widgetId)) and part.size < 72 then
        part.size = part.size + 1
        ctx.createFont(key, partName)
    end
    imgui.SameLine()
    imgui.Text(intLabel(part.size))
    imgui.SameLine()
    if imgui.Button(idFor('-##', widgetId)) and part.size > 4 then
        part.size = part.size - 1
        ctx.createFont(key, partName)
    end
    imgui.EndGroup()
    tooltip(TIP.fontSize)

    imgui.SameLine()
    imgui.PushItemWidth(sf(95))
    local color = colorRow(idFor('##textcolor_', widgetId), part.color, 'Color', true)
    if color then part.color = color end
    imgui.PopItemWidth()
end

--- The toggles across the top of an element: one per part, then its extras.
local function elementToggles(key, cfg, parts)
    for p = 1, #parts do
        if p > 1 then imgui.SameLine() end
        -- Part labels are unique within an element and one element draws at a
        -- time, so the label is its own id.
        checkbox(parts[p].label, cfg[parts[p].name], 'enabled')
    end
    local extras = ELEMENT_EXTRAS[key]
    if not extras then return end
    for i = 1, #extras do
        local extra = extras[i]
        imgui.SameLine()
        local label = extra.altLabel and (cfg[extra.field] and extra.label or extra.altLabel)
                      or extra.label
        if checkbox(label, cfg, extra.field) and extra.onChange then
            extra.onChange(cfg)
        end
    end
end

-- ---------------------------------------------------------------------------
-- Tab: Elements
-- ---------------------------------------------------------------------------
-- One pane for every element (each is a list of parts), picked from a list on
-- the left: eighteen entries, in two groups.
local selected = 'health'

local LIST_W = 150

local function renderElementBody(key)
    local spec = ctx.Spec.byKey[key]
    local cfg = ctx.hud.elements[key]
    if not (spec and cfg) then
        imgui.TextDisabled('This element is not in the loaded configuration.')
        return
    end
    local parts = ctx.Spec.parts[spec.kind]

    elementToggles(key, cfg, parts)

    if cfg.max then
        imgui.PushItemWidth(sf(70))
        local max = drag1(L.maxValue, 1, 1, 100000, cfg.max)
        if max then cfg.max = max end
        imgui.PopItemWidth()
        tooltip(TIP.max)
    end

    for p = 1, #parts do
        local part = parts[p]
        if part.text then
            textPartRow(key, cfg, part.name, part.label)
        else
            boxPartRow(key, cfg, part.name, part.label)
        end
    end
end

-- Reused every frame.
local listSize = imgui.ImVec2(0, 0)
local paneSize = imgui.ImVec2(0, 0)

-- `body` is the height the tab bar measured: this tab draws its own two
-- children (a wrapping one would nest scrollbars).
-- The list captions, interned lazily (icon() answers only after OnInitialize
-- merged the glyphs).
local listLabels = nil

local function buildListLabels()
    if listLabels then return listLabels end
    local Spec = ctx.Spec
    listLabels = {}
    for _, key in ipairs(Spec.tabs) do
        local spec = Spec.byKey[key]
        local glyph = spec.icon and (icon(spec.icon) .. ' ') or '   '
        listLabels[key] = glyph .. spec.label .. '##sel_' .. key
    end
    for _, key in ipairs(Spec.misc) do
        listLabels[key] = '   ' .. Spec.byKey[key].label .. '##sel_' .. key
    end
    return listLabels
end

function M.renderElements(body)
    local Spec = ctx.Spec
    local labels = buildListLabels()
    local h = body and body.y or 0
    local top = imgui.GetCursorPosY()
    if imgui.Button('Edit Text On Screen') and ctx.editTextOnScreen then ctx.editTextOnScreen() end
    -- Reserve the actual button plus spacing from both measured child panes.
    local used = imgui.GetCursorPosY() - top
    h = h > 0 and math.max(1, h - used) or 0

    listSize.x, listSize.y = sf(LIST_W), h
    paneSize.x, paneSize.y = 0, h

    imgui.BeginChild('##hudElemList', listSize, imgui.ChildFlags.Borders)
        imgui.TextDisabled('SHAPES')
        imgui.Separator()
        for i = 1, #Spec.tabs do
            local key = Spec.tabs[i]
            if imgui.Selectable(labels[key], selected == key) then
                selected = key
            end
        end

        imgui.Spacing()
        imgui.TextDisabled('TEXT')
        imgui.Separator()
        for i = 1, #Spec.misc do
            local key = Spec.misc[i]
            if imgui.Selectable(labels[key], selected == key) then
                selected = key
            end
        end
    imgui.EndChild()

    imgui.SameLine()

    imgui.BeginChild('##hudElemBody', paneSize)
        renderElementBody(selected)
    imgui.EndChild()
end

-- ---------------------------------------------------------------------------
-- Tab: Anchors
-- ---------------------------------------------------------------------------
function M.renderAnchors()
    local hud = ctx.hud
    local anchors = hud.anchors

    style.section('Anchors')
    imgui.TextDisabled('Every part hangs off an anchor. Move the anchor and everything')
    imgui.TextDisabled('attached to it moves with it.')
    imgui.Spacing()

    -- Headings for the three boxes.
    imgui.TextDisabled('Name')
    imgui.SameLine(sf(140))
    imgui.TextDisabled('Left/Right')
    imgui.SameLine(sf(225))
    imgui.TextDisabled('Up/Down')

    for k = 1, #anchors do
        local anchor = anchors[k]

        imgui.PushItemWidth(sf(120))
        local nameId = idFor('##anchorname', k)
        local buf = textBuf(nameId, anchor.name)
        if imgui.InputText(nameId, buf, TEXT_LEN, imgui.InputTextFlags.EnterReturnsTrue) then
            anchor.name = textValue(buf)
        end
        releaseTextBuf(nameId)
        imgui.PopItemWidth()

        imgui.SameLine()
        imgui.PushItemWidth(sf(75))
        local x = drag1(idFor('##anchorx', k), 0.1, FREE_MIN, FREE_MAX, anchor.x)
        if x then anchor.x = x end
        imgui.PopItemWidth()

        imgui.SameLine()
        imgui.PushItemWidth(sf(75))
        local y = drag1(idFor('##anchory', k), 0.1, FREE_MIN, FREE_MAX, anchor.y)
        if y then anchor.y = y end
        imgui.PopItemWidth()

        imgui.SameLine()
        local moving = ctx.isAnchorMoving(anchor)
        if imgui.Button(idFor(moving and 'Undo##' or 'Move##', k)) then
            ctx.toggleAnchorMove(anchor)
        end
        tooltip(moving and 'Cancel the move.'
                       or 'Then click anywhere on screen to place this anchor.')

        imgui.SameLine()
        if k == 1 then
            -- The first anchor is every orphaned part's fallback: not removable.
            if imgui.Button('+') then
                anchors[#anchors + 1] = {name = 'new', x = 500, y = 500}
            end
            tooltip('Add an anchor.')
        elseif imgui.Button(idFor('x##', k)) then
            table.remove(anchors, k)
            -- Anything pointing past the end falls back to the first anchor.
            for _, cfg in pairs(hud.elements) do
                for _, part in pairs(cfg) do
                    if type(part) == 'table' and part.anchor then
                        if part.anchor == k then part.anchor = 1
                        elseif part.anchor > k then part.anchor = part.anchor - 1 end
                    end
                end
            end
            break
        end
    end
end

-- ---------------------------------------------------------------------------
-- Tab: Renderer
-- ---------------------------------------------------------------------------
function M.renderRenderer()
    local hud, settings, drawM = ctx.hud, ctx.settings, ctx.drawM

    style.section('Drawing')

    if drawM.can('rounding') then
        style.labelled('Corner rounding')
        local r = drag1('##rounding', 0.1, 0, 12, hud.rounding or 0)
        if r then hud.rounding = r end
        style.endLabelled()
        help(TIP.rounding)
    end

    -- how often the HUD is recorded (hudRefresh in hud.lua)
    checkbox('Match refresh rate', settings, 'matchRefresh')
    help(TIP.matchRefresh)

    style.section("The game's own HUD")
    if checkbox('Original HUD', hud, 'defaultHud') then
        ctx.displayHud(hud.defaultHud)
    end
    help(TIP.originalHud)
end

-- ---------------------------------------------------------------------------
-- Tab: Server
-- ---------------------------------------------------------------------------
-- One spec per server row: its toggles, text field, colours and position; any
-- change pushes the row to the live server draws.
local SERVER_ROWS = {
    {key = 'turf',       draw = 0, label = 'Turf',       pos = true},
    {key = 'turfOwner',  draw = 1, label = 'Turf Owner', pos = true, colors = {'color'}},
    {key = 'wristwatch', draw = 2, label = 'Wristwatch', pos = true, colors = {'color'}},
    {key = 'logo',       draw = 3, label = 'Logo',       pos = true,
     extra = {field = 'custom', label = 'Custom Logo'},
     textField = 'text', colors = {'color'}, colorsOnNewLine = true},
    {key = 'hpBar',      draw = 4, label = 'HP Bar', colors = {'color1', 'color2', 'color3'}},
    {key = 'hpText',     draw = 5, label = 'HP Text'},
    {key = 'armorText',  draw = 6, label = 'Armor Text'},
}

-- Row-based servers: every row hides, moves, recolours and resizes; `draw` is
-- the row key hud.server applies.
local ROW_SPEC = function(key, label)
    return {key = key, draw = key, label = label, pos = true, scale = true,
            extra = {field = 'customColor', label = 'Recolour##' .. key}, colors = {'color'}}
end
local SERVER_ROWS_BY = {
    hrp = SERVER_ROWS,
    urp = {
        ROW_SPEC('turf', 'Turf'),
        ROW_SPEC('zone', 'Zone'),
        ROW_SPEC('clock', 'Server Time'),
        ROW_SPEC('hpText', 'HP Text'),
        ROW_SPEC('armorText', 'Armor Text'),
        (function()
            local r = ROW_SPEC('logo', 'Logo')
            r.logoExtras = true
            return r
        end)(),
    },
}

-- Column stops, so toggles, colours and positions line up across rows with
-- different numbers of controls.
local SRV_COL_EXTRA = 150
local SRV_COL_FIELD = 280
local SRV_COL_POS   = 400

--- Which server's rows the tab edits: the detected one, unless the picker chose
--- another for this session (set up a layout for a server you are not on).
local editingServer = nil

--- Pushing only means anything on the live server; another server's layout
--- still saves.
local function noPush() end

local function renderServerRow(row)
    local cfg = ctx.hud[editingServer]
    cfg = cfg and cfg[row.key]
    if not cfg then return end
    local draw = row.draw
    local live = ctx.activeServer and ctx.activeServer() == editingServer
    local push = live and ctx.srvTextDraws or noPush

    if checkbox(row.label, cfg, 'enabled') then push(draw) end

    if row.extra then
        imgui.SameLine(sf(SRV_COL_EXTRA))
        if checkbox(row.extra.label, cfg, row.extra.field) then push(draw) end
    end

    if row.textField then
        imgui.SameLine(sf(SRV_COL_FIELD))
        imgui.PushItemWidth(sf(95))
        local id = idFor('##srvtext_', row.key)
        local buf = textBuf(id, cfg[row.textField])
        if imgui.InputText(id, buf, TEXT_LEN, imgui.InputTextFlags.EnterReturnsTrue) then
            cfg[row.textField] = textValue(buf)
            push(draw)
        end
        releaseTextBuf(id)
        imgui.PopItemWidth()
    end

    if row.scale then
        -- Recolour's swatch follows its checkbox; the size sits in the field column.
        imgui.SameLine()
        local value = colorEdit(idFor2('##srvcolor_', row.key, 'color'), cfg.color, false)
        if value then
            cfg.color = value
            if cfg.customColor then push(draw) end
        end
        imgui.SameLine(sf(SRV_COL_FIELD))
        imgui.PushItemWidth(sf(95))
        local scale = drag1(idFor('##srvscale_', row.key), 0.01, 0.1, 5, cfg.scale or 1)
        if scale then cfg.scale = scale; push(draw) end
        imgui.PopItemWidth()
    elseif row.colors then
        for i = 1, #row.colors do
            -- The logo's colour starts its own line.
            if row.colorsOnNewLine then
                if i > 1 then imgui.SameLine() end
            else
                imgui.SameLine(i == 1 and sf(SRV_COL_EXTRA) or nil)
            end
            local field = row.colors[i]
            local value = colorEdit(idFor2('##srvcolor_', row.key, field), cfg[field], false)
            if value then
                cfg[field] = value
                push(draw)
            end
        end
    end

    if row.pos then
        imgui.PushItemWidth(sf(68))
        -- colorsOnNewLine rows start their position pair on a new row.
        imgui.SameLine(row.colorsOnNewLine and nil or sf(SRV_COL_POS))
        local x = drag1(idFor('##srvx_', row.key), 1, FREE_MIN, FREE_MAX, cfg.x)
        if x then cfg.x = x; push(draw) end
        imgui.SameLine()
        local y = drag1(idFor('##srvy_', row.key), 1, FREE_MIN, FREE_MAX, cfg.y)
        if y then cfg.y = y; push(draw) end
        imgui.PopItemWidth()
    end

    if row.logoExtras then
        -- Second line: the banner text and the box beside it.
        imgui.Dummy(imgui.ImVec2(sf(20), 0))
        imgui.SameLine(sf(SRV_COL_EXTRA))
        if checkbox('Recolour box', cfg, 'customBoxColor') then push(draw) end
        imgui.SameLine()
        local box = colorEdit(idFor2('##srvcolor_', row.key, 'boxColor'), cfg.boxColor, false)
        if box then
            cfg.boxColor = box
            if cfg.customBoxColor then push(draw) end
        end
        imgui.SameLine(sf(SRV_COL_POS))
        if checkbox('Custom##srvlogotext', cfg, 'custom') then push(draw) end
        imgui.SameLine()
        imgui.PushItemWidth(sf(110))
        local id = idFor('##srvtext_', row.key)
        local buf = textBuf(id, cfg.text)
        if imgui.InputText(id, buf, TEXT_LEN, imgui.InputTextFlags.EnterReturnsTrue) then
            cfg.text = textValue(buf)
            push(draw)
        end
        releaseTextBuf(id)
        imgui.PopItemWidth()
    end
end

-- The tab edits one server's rows at a time and says which: the detected one,
-- or the picker's (single player has no server, and that is where people set
-- this up).
local SERVER_LABELS = {hrp = 'Horizon', urp = 'Unity Roleplay'}

local function serverPicker()
    local list = ctx.servers and ctx.servers() or {}
    local active = ctx.activeServer and ctx.activeServer() or nil

    -- Follow detection until the user picks for themselves.
    if not editingServer then editingServer = active or list[1] end
    if not editingServer then return false end

    imgui.PushItemWidth(sf(150))
    if imgui.BeginCombo('##srvpick', SERVER_LABELS[editingServer] or editingServer) then
        for i = 1, #list do
            local id = list[i]
            if imgui.Selectable(SERVER_LABELS[id] or id, id == editingServer) then
                editingServer = id
            end
        end
        imgui.EndCombo()
    end
    imgui.PopItemWidth()

    imgui.SameLine()
    if active == editingServer then
        imgui.TextDisabled('- connected, changes apply live')
    elseif active then
        imgui.TextDisabled(('- you are on %s; these are saved for later')
            :format(SERVER_LABELS[active] or active))
    else
        imgui.TextDisabled('- not on a known server; these are saved for later')
    end
    return true
end

function M.renderServer()
    style.section('Server textdraws')
    imgui.TextDisabled("Reposition, recolour or hide the server's own on-screen text.")
    imgui.TextDisabled('Each server is laid out separately, because each one draws these')
    imgui.TextDisabled('in a different place.')
    imgui.Spacing()

    if not serverPicker() then
        imgui.TextDisabled('No server profiles are available.')
        return
    end
    imgui.Spacing()

    local rows = SERVER_ROWS_BY[editingServer] or SERVER_ROWS
    imgui.TextDisabled('Draw')
    imgui.SameLine(sf(SRV_COL_EXTRA))
    imgui.TextDisabled('Colour')
    if rows ~= SERVER_ROWS then
        imgui.SameLine(sf(SRV_COL_FIELD))
        imgui.TextDisabled('Size')
    end
    imgui.SameLine(sf(SRV_COL_POS))
    imgui.TextDisabled('Left/Right')
    imgui.SameLine(sf(SRV_COL_POS + 82))
    imgui.TextDisabled('Up/Down')

    for i = 1, #rows do
        renderServerRow(rows[i])
    end
end

-- ---------------------------------------------------------------------------
-- Tab: Interface
-- ---------------------------------------------------------------------------
-- The shared UI-scale tab. One scale: the HUD is placed in screen pixels, so
-- only the menu scales.
local INTERFACE_OPTS

local function interfaceOpts()
    if not INTERFACE_OPTS then
        INTERFACE_OPTS = {
            uiScale = ctx.uiScale,
            onApply = function() ctx.onScaleChanged() end,
            scaleTooltip = 'Size of this settings window and every tooltip in it.\n' ..
                'The HUD itself is positioned in screen pixels and is not affected.',
            factors = {
                {label = 'Menu', value = scaleM.get},
            },
            notes = {
                'The HUD is placed in screen pixels, so it does not follow this slider.',
                'Use the Anchors tab to move the HUD itself.',
            },
        }
    end
    -- Re-pointed each frame: a config reset can swap the cdata.
    INTERFACE_OPTS.uiScale = ctx.uiScale
    return INTERFACE_OPTS
end

function M.renderInterface()
    ifaceM.render(interfaceOpts())
end

--- Re-read the pending UI scale after a reset (the cdata is rewritten), or the
--- slider would offer the old value back.
function M.resync()
    ifaceM.resync(ctx.uiScale)
end

--- Reset the element selection: a reload can drop the selected element.
function M.resetSelection()
    if not (ctx.hud and ctx.hud.elements and ctx.hud.elements[selected]) then
        selected = ctx.Spec and ctx.Spec.tabs[1] or 'health'
    end
end

return M
