--[[
    hud.widgets - the allocation-free widget layer for the HUD settings menu.

    A SCRATCH buffer serves anything that round-trips through the config
    within one frame (a checkbox, a drag, a colour edit): copied in, run,
    copied back. Text fields get a persistent buffer each (a half-typed
    string lives between frames), re-seeded only when the config value
    changes. Colour editors keep a buffer, re-converted only when the stored
    ARGB changes. Requires what it needs; no injection.
]]

local M = { _VERSION = '0.1.2' }

local imgui  = require('akacross.mimgui')
local scaleM = require('akacross.scale')
local colorsM = require('akacross.colors')
local imguiFuncs = require('akacross.imgui_funcs')
local encoding = require('encoding')

local ffi = require('ffi')
local new, str, copy, fill = imgui.new, ffi.string, ffi.copy, ffi.fill
local u8 = encoding.UTF8

-- ---------------------------------------------------------------------------
-- Scaling
-- ---------------------------------------------------------------------------
-- The menu's pixel constants are 1920x1080 design pixels; akacross.scale is 1.0
-- there and grow-only. f() allocates nothing.
function M.sf(v)
    return scaleM.f(v)
end

-- One scratch vector for every SetCursorPos in the menu.
local scratchVec = imgui.ImVec2(0, 0)

--- Takes design pixels.
function M.setCursor(x, y)
    scratchVec.x, scratchVec.y = scaleM.f(x), scaleM.f(y)
    imgui.SetCursorPos(scratchVec)
end

-- ---------------------------------------------------------------------------
-- Interned strings
-- ---------------------------------------------------------------------------
-- Widget ids, built once.
local idCache = {}
function M.idFor(prefix, n)
    local byPrefix = idCache[prefix]
    if not byPrefix then byPrefix = {}; idCache[prefix] = byPrefix end
    local id = byPrefix[n]
    if not id then id = prefix .. n; byPrefix[n] = id end
    return id
end

-- idFor2(prefix, a, b): an id from two parts, cached one level deeper so the
-- composite key is never concatenated.
local idCache2 = {}
function M.idFor2(prefix, a, b)
    local byPrefix = idCache2[prefix]
    if not byPrefix then byPrefix = {}; idCache2[prefix] = byPrefix end
    local byA = byPrefix[a]
    if not byA then byA = {}; byPrefix[a] = byA end
    local id = byA[b]
    if not id then id = prefix .. a .. b; byA[b] = id end
    return id
end

-- Small integers rendered as text (font sizes), interned once.
local intLabels = {}
function M.intLabel(n)
    local label = intLabels[n]
    if not label then label = tostring(n); intLabels[n] = label end
    return label
end

-- ---------------------------------------------------------------------------
-- Buffers
-- ---------------------------------------------------------------------------
local scratchBool = new.bool(false)
local scratchF1, scratchF2, scratchF3, scratchF4 =
    new.float[1](), new.float[2](), new.float[3](), new.float[4]()

--- For a checkbox over a value that is not a table field (the pending renderer).
M.scratchBool = scratchBool

local TEXT_LEN = 30
M.TEXT_LEN = TEXT_LEN

local textBuffers = {}

--- A persistent char buffer per widget id. `seed` is shown when not editing; nil
--- for a field that starts empty and is cleared explicitly (the file prompts).
function M.textBuf(id, seed)
    local slot = textBuffers[id]
    if not slot then
        slot = {buf = new.char[TEXT_LEN](), last = false}
        textBuffers[id] = slot
        if seed == nil then slot.last = nil end
    end
    if seed ~= nil and slot.last ~= seed then
        slot.last = seed
        fill(slot.buf, TEXT_LEN, 0)
        if #seed > 0 then copy(slot.buf, seed, math.min(#seed, TEXT_LEN - 1)) end
    end
    return slot.buf
end

-- Call right after an InputText: forgetting the seed once the field stops being
-- edited makes an abandoned edit show the config's value again ("Aria" while
-- the font is still "Arial").
function M.releaseTextBuf(id)
    if not imgui.IsItemActive() then
        local slot = textBuffers[id]
        if slot then slot.last = false end
    end
end

function M.clearTextBuf(id)
    local slot = textBuffers[id]
    if slot then
        fill(slot.buf, TEXT_LEN, 0)
        slot.last = nil
    end
end

--- The edited string, decoded back out of a buffer.
function M.textValue(buf)
    return u8:decode(str(buf))
end

-- ---------------------------------------------------------------------------
-- Widgets
-- ---------------------------------------------------------------------------
--- A checkbox over a plain Lua boolean at t[k]. True when it changed.
function M.checkbox(label, t, k)
    scratchBool[0] = t[k] and true or false
    if imgui.Checkbox(label, scratchBool) then
        t[k] = scratchBool[0]
        return true
    end
    return false
end

--- DragFloat over loose numbers; the caller writes results back. Returns nothing
--- when untouched.
function M.drag1(label, speed, min, max, v)
    scratchF1[0] = v
    if imgui.DragFloat(label, scratchF1, speed, min, max, "%.1f") then
        return scratchF1[0]
    end
end

function M.drag2(label, speed, min, max, a, b)
    scratchF2[0], scratchF2[1] = a, b
    if imgui.DragFloat2(label, scratchF2, speed, min, max, "%.1f") then
        return scratchF2[0], scratchF2[1]
    end
end

function M.drag4(label, speed, min, max, a, b, c, d)
    scratchF4[0], scratchF4[1], scratchF4[2], scratchF4[3] = a, b, c, d
    if imgui.DragFloat4(label, scratchF4, speed, min, max, "%.1f") then
        return scratchF4[0], scratchF4[1], scratchF4[2], scratchF4[3]
    end
end

local COLOR_FLAGS = imgui.ColorEditFlags.NoInputs + imgui.ColorEditFlags.NoLabel

local colorBuffers = {}

--- ARGB in, ARGB out; nothing when the picker was not touched.
function M.colorEdit(label, argb, withAlpha)
    local slot = colorBuffers[label]
    if not slot then
        slot = {buf = withAlpha and new.float[4]() or new.float[3](), last = nil}
        colorBuffers[label] = slot
    end
    local buf = slot.buf
    if slot.last ~= argb then
        slot.last = argb
        local c = colorsM.convertColor(argb, true, withAlpha, false)
        buf[0], buf[1], buf[2] = c.r, c.g, c.b
        if withAlpha then buf[3] = c.a end
    end

    -- The function is picked, then called once: `a and f() or g()` would run
    -- both editors on every frame the first returns false.
    local editor = withAlpha and imgui.ColorEdit4 or imgui.ColorEdit3
    local changed = editor(label, buf, COLOR_FLAGS)
    if changed then
        local out = withAlpha and colorsM.joinARGB(buf[3], buf[0], buf[1], buf[2], true)
                              or colorsM.joinARGB(255, buf[0], buf[1], buf[2], true)
        slot.last = out
        return out
    end
end

--- A labelled colour editor: the row every settings tab draws.
function M.colorRow(label, argb, caption, withAlpha)
    local out = M.colorEdit(label, argb, withAlpha)
    imgui.SameLine()
    imgui.Text(caption)
    return out
end

function M.tooltip(text)
    if imgui.IsItemHovered() then imgui.SetTooltip(text) end
end

-- A help marker: a dim (?) with a tooltip, built only while hovered.
function M.help(text)
    imgui.SameLine()
    imgui.TextDisabled('(?)')
    if imgui.IsItemHovered() then
        imgui.BeginTooltip()
        imgui.PushTextWrapPos(scaleM.f(320))
        imgui.TextUnformatted(text)
        imgui.PopTextWrapPos()
        imgui.EndTooltip()
    end
end

--- The shared CustomButton with an explicit palette (fixed-size prompt buttons).
function M.button(label, size, idle, hovered, active, text)
    return imguiFuncs.CustomButton(label, idle, hovered, active, text, size)
end

return M
