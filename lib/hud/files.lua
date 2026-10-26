--[[
    hud.files - the configuration file picker (a tab) and its six prompts, as
    modal popups inside the settings window. One renderer over a spec: `body`
    draws what sits between the subject and the buttons, `confirm` is what
    Confirm does; Cancel always just clears the prompt.
]]

local M = { _VERSION = '0.1.3' }

local imgui  = require('akacross.mimgui')
local scaleM = require('akacross.scale')
local style  = require('akacross.style')
local W      = require('hud.widgets')
local encoding = require('encoding')

local u8 = encoding.UTF8
local sf = W.sf
local checkbox, tooltip = W.checkbox, W.tooltip
local textBuf, clearTextBuf, textValue = W.textBuf, W.clearTextBuf, W.textValue
local TEXT_LEN = W.TEXT_LEN

local ctx = {}

function M.setup(c)
    ctx = c
    return M
end

-- ---------------------------------------------------------------------------
-- Prompt state
-- ---------------------------------------------------------------------------
-- One table per prompt.
local prompts = {
    open   = {name = ''},
    rename = {name = ''},
    add    = {name = 'new.json', useCurrent = false},
    copy   = {selectedFile = nil},
    delete = {},
    update = {},
}

local ORDER = {'add', 'open', 'copy', 'rename', 'delete'}

-- Which prompt the modal should show. nil means no modal.
local active = nil
-- Raised for one frame so the draw pass calls OpenPopup (inside a frame, inside
-- the popup's window).
local openRequested = false

--- Raise a prompt: from this module's rows and, for `update`, the entry's check.
function M.prompt(key, fields)
    local t = prompts[key]
    if not t then return end
    if fields then
        for k, v in pairs(fields) do t[k] = v end
    end
    active = key
    openRequested = true
end

function M.isPrompting() return active ~= nil end

local function clearPrompt(key)
    local t = prompts[key]
    if not t then return end
    if t.name ~= nil then t.name = (key == 'add') and 'new.json' or '' end
    if t.useCurrent ~= nil then t.useCurrent = false end
    t.selectedFile = nil
    -- The filename box (shared by add and rename) is persistent: clear it.
    clearTextBuf('confirm.filename')
end

-- Every prompt back to rest and the modal closed (the settings window closed).
-- `except` leaves one standing: the update prompt came from the background
-- check, and closing the window does not answer it.
function M.reset(except)
    for i = 1, #ORDER do
        if ORDER[i] ~= except then clearPrompt(ORDER[i]) end
    end
    if active ~= except then
        active, openRequested = nil, false
    else
        -- Re-arm: OpenPopup was consumed by the frame that closed.
        openRequested = true
    end
end

-- ---------------------------------------------------------------------------
-- The directory scan
-- ---------------------------------------------------------------------------
-- Runs in the before-frame hook, but only when marked dirty (add, rename, copy,
-- delete) or once a second (a file dropped in from outside the game).
local SCAN_INTERVAL = 1.0
local scanStamp = -math.huge
local dirty = true

function M.markDirty() dirty = true end

function M.scanIfDue()
    local now = os.clock()
    if not dirty and (now - scanStamp) < SCAN_INTERVAL then return end
    dirty = false
    scanStamp = now
    ctx.scanConfigs()
end

-- ---------------------------------------------------------------------------
-- The prompts
-- ---------------------------------------------------------------------------
-- One prompt at a time, so one cached 'File: "..."' line.
local subjectCache = {value = false, text = ''}
local function subjectLine(value)
    if subjectCache.value ~= value then
        subjectCache.value = value
        subjectCache.text = 'File: "' .. tostring(value) .. '"'
    end
    return subjectCache.text
end

local function filenameField(t)
    imgui.PushItemWidth(sf(160))
    local buf = textBuf('confirm.filename')
    if imgui.InputText('Filename', buf, TEXT_LEN) then
        t.name = textValue(buf) .. '.json'
    end
    imgui.PopItemWidth()
    tooltip('Do not add ".json" to the end.')
end

local SPECS = {
    add = {
        title = 'New configuration',
        heading = 'Create a new configuration file.',
        body = function(t)
            filenameField(t)
            checkbox('Copy current settings?', t, 'useCurrent')
            tooltip('Off starts the new file from the shipped defaults.')
        end,
        confirm = function(t)
            ctx.saveHudAs(t.name, t.useCurrent)
            M.markDirty()
        end,
    },
    open = {
        title = 'Open configuration',
        heading = 'Do you want to open this file?',
        subject = function(t) return t.name end,
        confirm = function(t) ctx.openConfig(t.name) end,
    },
    copy = {
        title = 'Copy configuration',
        heading = 'Copy the current configuration over another file.',
        subject = function() return ctx.settings.JsonFile end,
        body = function(t)
            if imgui.BeginCombo('##hudCopyTarget', t.selectedFile or 'Select a file') then
                local list = ctx.configsDir
                for i = 1, #list do
                    local entry = list[i]
                    if entry.File ~= ctx.settings.JsonFile then
                        if imgui.Selectable(u8(entry.File), false) then
                            t.selectedFile = entry.File
                        end
                    end
                end
                imgui.EndCombo()
            end
        end,
        confirm = function(t)
            if not t.selectedFile then return end
            ctx.saveHudAs(t.selectedFile, true)
            M.markDirty()
        end,
    },
    rename = {
        title = 'Rename configuration',
        heading = 'Do you want to rename this file?',
        subject = function() return ctx.settings.JsonFile end,
        body = filenameField,
        confirm = function(t)
            if t.name == '' or t.name == '.json' then return end
            ctx.renameConfig(t.name)
            M.markDirty()
        end,
    },
    delete = {
        title = 'Delete configuration',
        heading = 'Do you want to delete this file?',
        subject = function() return ctx.settings.JsonFile end,
        confirm = function()
            ctx.deleteConfig()
            M.markDirty()
        end,
    },
}

-- The modal, from inside the settings window's Begin/End: a popup opened
-- outside its window never appears.
function M.renderModal()
    if not active then return end
    local spec = SPECS[active]
    if not spec then active = nil return end

    if openRequested then
        openRequested = false
        imgui.OpenPopup(spec.title)
    end

    -- AlwaysAutoResize: the prompts differ in height.
    if imgui.BeginPopupModal(spec.title, nil,
            imgui.WindowFlags.AlwaysAutoResize + imgui.WindowFlags.NoSavedSettings) then
        local t = prompts[active]

        imgui.Text(spec.heading)
        if spec.subject then
            -- printf: subjectLine wraps a FILENAME, so it goes in as an argument
            imgui.TextDisabled('%s', subjectLine(spec.subject(t)))
        end
        if spec.body then
            imgui.Spacing()
            spec.body(t)
        end

        imgui.Spacing()
        imgui.Separator()
        imgui.Spacing()

        if imgui.Button(spec.confirmLabel or 'Confirm', imgui.ImVec2(sf(110), 0)) then
            -- Cleared before the action for `open` and `delete`: both reload the
            -- config, which can replace what the prompt points at.
            local key = active
            spec.confirm(t)
            clearPrompt(key)
            active = nil
            imgui.CloseCurrentPopup()
        end
        imgui.SameLine()
        if imgui.Button('Cancel', imgui.ImVec2(sf(110), 0)) then
            clearPrompt(active)
            active = nil
            imgui.CloseCurrentPopup()
        end

        imgui.EndPopup()
    else
        -- Dismissed (click away, Escape): or it re-opens next frame.
        if not openRequested then
            clearPrompt(active)
            active = nil
        end
    end
end

-- ---------------------------------------------------------------------------
-- The tab
-- ---------------------------------------------------------------------------
local ACTIONS = {
    {label = 'New',    key = 'add',    tip = 'Create another configuration file.'},
    {label = 'Copy',   key = 'copy',   tip = 'Write these settings over another file.'},
    {label = 'Rename', key = 'rename', tip = 'Rename the file being edited.'},
    {label = 'Delete', key = 'delete', tip = 'Delete the file being edited.'},
}

function M.renderFiles()
    local settings = ctx.settings

    style.section('Configuration file')
    imgui.Text('Editing:')
    imgui.SameLine()
    -- igTextDisabled is printf: the filename goes in as an argument ('%' is
    -- legal in a Windows path).
    imgui.TextDisabled('%s', tostring(settings.JsonFile))
    imgui.Spacing()

    for i = 1, #ACTIONS do
        if i > 1 then imgui.SameLine() end
        local action = ACTIONS[i]
        if imgui.Button(action.label, imgui.ImVec2(sf(84), 0)) then
            M.prompt(action.key)
        end
        tooltip(action.tip)
    end

    style.section('Available files')

    local list = ctx.configsDir
    if #list == 0 then
        imgui.TextDisabled('No configuration files found.')
    end
    for i = 1, #list do
        local entry = list[i]
        if ctx.matchConfigFiles(entry.File) then
            local isCurrent = entry.File == settings.JsonFile
            if imgui.Selectable(u8(entry.File) .. '##hudcfg' .. i, isCurrent) and not isCurrent then
                M.prompt('open', {name = entry.File})
            end
        end
    end

    style.section('Startup')
    checkbox('Auto-save on exit', settings, 'autosave')
    tooltip('Writes the configuration when the game closes.')
    -- the update controls are the Interface tab's (akacross.update_ui)
end

return M
