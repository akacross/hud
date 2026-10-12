-- HUD text/config adapter. Geometry comes from the active renderer in hud.lua.
-- new{Spec,hud,defaults,partPosition,partHitBox,textPartValue,createFont,...}
-- forwards the shared editor's optional lifecycle/theme callbacks unchanged.
local M = { _VERSION = '0.1.1' }  -- 0.1.1: items are `shown` (hud draws a switched-off text part while the editor is up)
local shared = require('akacross.element_editor')
local FLAGS = {{'bold', 'Bold'}, {'italics', 'Italic'}, {'border', 'Border'}, {'shadow', 'Shadow'}}
local function fontSpec(part)
    local spec = part.font .. ':' .. part.size
    for _, f in ipairs(FLAGS) do spec = spec .. ':' .. tostring(part.flags[f[1]]) end
    return spec
end
local function copy(value)
    if type(value) ~= 'table' then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copy(v) end
    return out
end
function M.new(ctx)
    local registry = {}
    for _, spec in ipairs(ctx.Spec.list) do
        for _, part in ipairs(ctx.Spec.parts[spec.kind]) do
            if part.text then registry[spec.key .. '.' .. part.name] = {spec.key, part.name} end
        end
    end
    local function resolve(key)
        local id = registry[key]
        local cfg = id and ctx.hud.elements[id[1]]
        return cfg and cfg[id[2]], id
    end
    return shared.new{
        items = function()
            local items = {}
            for _, spec in ipairs(ctx.Spec.list) do
                local cfg = ctx.hud.elements[spec.key]
                for _, part in ipairs(ctx.Spec.parts[spec.kind]) do
                    local c = cfg and cfg[part.name]
                    if part.text and c then
                        local value = ctx.textPartValue(spec.key, cfg, part.name)
                        local x, y = ctx.partPosition(c)
                        local left, top, width, height = ctx.partHitBox(spec.key, cfg, part.name, true)
                        local flags = {}
                        for _, f in ipairs(FLAGS) do flags[#flags + 1] = {key = f[1], label = f[2], value = c.flags[f[1]] == true} end
                        items[#items + 1] = {
                            key = spec.key .. '.' .. part.name, label = spec.label .. ' / ' .. part.label,
                            -- shown: hud.lua draws a switched-off part's text while
                            -- the editor is up (placingHud), so it is boxed and tagged
                            text = value ~= nil and tostring(value) or '', enabled = c.enabled, shown = true,
                            position = {x = x, y = y},
                            bounds = left and {left = left, top = top, width = width, height = height} or nil,
                            align = c.align, font = c.font, size = c.size, flags = flags,
                            colors = {{key = 'text', label = 'Text', value = c.color}},
                        }
                    end
                end
            end
            return items
        end,
        setField = function(key, path, value)
            local c, id = resolve(key)
            if not c then return end
            local before = fontSpec(c)
            if path == 'enabled' or path == 'font' then c[path] = value
            elseif path == 'align' and (value == 'left' or value == 'center' or value == 'right') then c.align = value
            elseif path == 'size' then c.size = math.max(4, math.min(72, value))
            elseif path == 'colors.text' then c.color = value
            else
                for _, f in ipairs(FLAGS) do if path == 'flags.' .. f[1] then c.flags[f[1]] = value; break end end
            end
            if before ~= fontSpec(c) then ctx.createFont(id[1], id[2]) end
        end,
        setPosition = function(key, x, y)
            local c = resolve(key)
            if not c then return end
            local anchor = ctx.hud.anchors[c.anchor] or ctx.hud.anchors[1]
            c.offx, c.offy = x - anchor.x, y - anchor.y
        end,
        reset = function(key)
            local c, id = resolve(key)
            if not c then return end
            local defaults = type(ctx.defaults) == 'function' and ctx.defaults() or ctx.defaults
            local d = defaults.elements[id[1]][id[2]]
            local before = fontSpec(c)
            for k in pairs(c) do c[k] = nil end
            for k, v in pairs(d) do c[k] = copy(v) end
            if before ~= fontSpec(c) then ctx.createFont(id[1], id[2]) end
        end,
        settingsOpen = ctx.settingsOpen, setSettingsOpen = ctx.setSettingsOpen,
        editWhenSettingsOpen = false, beforeOpen = ctx.beforeOpen,
        accent = ctx.accent, font = ctx.font, scale = ctx.scale, icon = ctx.icon, log = ctx.log,
    }
end
return M
