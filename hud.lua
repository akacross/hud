-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("hud")
script_description("Customizable HUD")
script_version("1.4.59")
script_authors("akacross")
script_url("https://github.com/akacross/hud")

-- Profiler first (akacross.perf): it has to see every wait() and event handler
-- this script registers. Inert until /perf turns it on for every mod at once.
do local ok, perf = pcall(require, 'akacross.perf'); if ok then perf.setup{env = getfenv(1)} end end

-- Script Information
local thisScriptRef = thisScript()
local scriptPath    = thisScriptRef.path
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version
local shortName     = "hud"
local MOD_ID        = 'hud'
local REPO_URL      = 'https://updates.akacross.com/akacross/hud'
local RELEASE_REF   = 'v' .. scriptVersion

-- Exit gate: set in onScriptTerminate so the draw callback stops before the D3D
-- teardown (docs/CRASH_ANALYSIS.md step 0: drawing into a device being
-- released on /q).
local terminating = false

-- Dependencies. `globals = true`: the body reads its modules as bare globals
-- (`imgui`, `sampev`, `renderM`).
local DEPENDENCIES = {
    {name = 'moonloader',           var = 'moonloader', extras = {dlstatus = 'download_status'}},
    {name = 'ffi',                  var = 'ffi'},
    {name = 'lfs',                  var = 'lfs'},
    {name = 'memory',               var = 'mem'},
    {name = 'game.keys',            var = 'gkeys'},
    {name = 'akacross.mimgui',               var = 'imgui'},
    {name = 'encoding',             var = 'encoding'},
    {name = 'samp.events',          var = 'sampev'},
    {name = 'game.weapons',         var = 'weapons'},
    -- Optional: icon() falls back to '?' without it.
    {name = 'fAwesome6',            var = 'fa', required = false},
    -- The shared D3D font layer (lib/akacross/render.lua).
    {name = 'akacross.render',      var = 'renderM'},
    -- The drawing surface behind a swappable backend: every box, texture and
    -- line of text goes through `drawM`. renderM stays for what is backend-
    -- independent (flags(), ALIGN).
    {name = 'akacross.draw',        var = 'drawM'},
    -- The ImDrawList backend: optional, loaded for the side effect of
    -- registering `imgui` with drawM (the Screen tab's toggle).
    {name = 'akacross.draw_imgui',  var = 'drawImguiM', required = false},
    {name = 'akacross.colors',      var = 'colorsM'},
    -- CustomButton and friends; the shared one takes a TEXT colour before the
    -- size.
    {name = 'akacross.imgui_funcs', var = 'imguiFuncs'},
    -- The SA-MP textdraw pool reader.
    {name = 'akacross.textdraw',    var = 'textdrawM'},
    -- Resolution-aware sizing.
    {name = 'akacross.scale',       var = 'scaleM'},
    -- The refcounted cursor owner.
    {name = 'akacross.cursor',      var = 'cursorM'},
    {name = 'akacross.notifications', var = 'notification'},
    {name = 'akacross.log', var = 'logM'},
    {name = 'akacross.commands', var = 'cmdM'},   -- chat commands, handed back on terminate
    -- The config registry and the JSON layer under it.
    {name = 'akacross.carbJsonConfig', var = 'cjc'},
    {name = 'akacross.config',      var = 'configM'},
    -- The shared UI runtime: `window` (the registry), `style` (the theme),
    -- `keybinds` (the editor), `interface` (the UI-scale tab).
    {name = 'akacross.window',      var = 'windowM'},
    {name = 'akacross.app',         var = 'appM'},
    {name = 'akacross.style',       var = 'styleM'},
    {name = 'akacross.hotkeys',     var = 'hotkeysM'},   -- the bind set (editor: akacross.keybinds)
    {name = 'akacross.interface',   var = 'interfaceM'},
    -- keycheck and checkChatDialogScoreboardConsolePause, published into _G by
    -- install_globals() below.
    {name = 'akacross.functions',   var = 'extra_funcs'},
    -- The player-state readers (lib/akacross/player.lua).
    {name = 'akacross.player',      var = 'playerM'},
    -- Which server this is (by name): the server-textdraw overrides differ per
    -- server.
    {name = 'akacross.rp',          var = 'rpM'},
    -- The colour -> faction badge map, per server.
    {name = 'akacross.badges',      var = 'badgesM'},
    -- Cross-script ownership of the badge. Optional: without it everything
    -- resolves to owned.
    {name = 'akacross.claims',      var = 'claimsM'},
    -- The version check and the update flow.
    {name = 'akacross.updater',     var = 'updaterM'},
    {name = 'akacross.update_ui',   var = 'updateUiM'},
    -- akacross.keybinds' own dependency, listed so a missing copy is named here.
    {name = 'vkeys'},
    -- This script's own menu.
    {name = 'hud.widgets',          var = 'hudWidgetsM'},
    {name = 'hud.settings',         var = 'hudSettingsM'},
    {name = 'hud.element_editor',   var = 'hudEditorM'},
    {name = 'hud.server',           var = 'hudServerM'},   -- the server's own textdraws
    {name = 'hud.values',           var = 'hudValuesM'},   -- what the HUD shows
    {name = 'hud.files',            var = 'hudFilesM'},
}

--[[
    The assets this release draws with, for the release manifest. Literal
    paths and URLs: the generator reads this table from the file. The weapon
    icons are one DXT5 atlas (1024x1024, 128px cells), drawn through
    draw.textureUV; the per-icon files stand in when the atlas is missing.
]]
local ASSETS = {
    {
        path = 'hud/weapons.dds',
        url = 'https://updates.akacross.com/akacross/assets/-/raw/main/hud_weapons.dds',
        fallback = {
            path = 'hud/weapons.png',
            url = 'https://updates.akacross.com/akacross/assets/-/raw/main/hud_weapons.png',
        },
    },
    -- The per-icon files, for a missing atlas; literal, one per line, for the
    -- generator.
    {path = 'hud/weapons/0.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/0.dds', fallback = {path = 'hud/weapons/0.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/0.png'}},
    {path = 'hud/weapons/1.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/1.dds', fallback = {path = 'hud/weapons/1.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/1.png'}},
    {path = 'hud/weapons/2.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/2.dds', fallback = {path = 'hud/weapons/2.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/2.png'}},
    {path = 'hud/weapons/3.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/3.dds', fallback = {path = 'hud/weapons/3.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/3.png'}},
    {path = 'hud/weapons/4.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/4.dds', fallback = {path = 'hud/weapons/4.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/4.png'}},
    {path = 'hud/weapons/5.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/5.dds', fallback = {path = 'hud/weapons/5.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/5.png'}},
    {path = 'hud/weapons/6.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/6.dds', fallback = {path = 'hud/weapons/6.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/6.png'}},
    {path = 'hud/weapons/7.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/7.dds', fallback = {path = 'hud/weapons/7.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/7.png'}},
    {path = 'hud/weapons/8.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/8.dds', fallback = {path = 'hud/weapons/8.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/8.png'}},
    {path = 'hud/weapons/9.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/9.dds', fallback = {path = 'hud/weapons/9.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/9.png'}},
    {path = 'hud/weapons/10.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/10.dds', fallback = {path = 'hud/weapons/10.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/10.png'}},
    {path = 'hud/weapons/11.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/11.dds', fallback = {path = 'hud/weapons/11.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/11.png'}},
    {path = 'hud/weapons/12.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/12.dds', fallback = {path = 'hud/weapons/12.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/12.png'}},
    {path = 'hud/weapons/13.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/13.dds', fallback = {path = 'hud/weapons/13.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/13.png'}},
    {path = 'hud/weapons/14.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/14.dds', fallback = {path = 'hud/weapons/14.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/14.png'}},
    {path = 'hud/weapons/15.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/15.dds', fallback = {path = 'hud/weapons/15.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/15.png'}},
    {path = 'hud/weapons/16.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/16.dds', fallback = {path = 'hud/weapons/16.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/16.png'}},
    {path = 'hud/weapons/17.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/17.dds', fallback = {path = 'hud/weapons/17.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/17.png'}},
    {path = 'hud/weapons/18.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/18.dds', fallback = {path = 'hud/weapons/18.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/18.png'}},
    {path = 'hud/weapons/22.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/22.dds', fallback = {path = 'hud/weapons/22.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/22.png'}},
    {path = 'hud/weapons/23.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/23.dds', fallback = {path = 'hud/weapons/23.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/23.png'}},
    {path = 'hud/weapons/24.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/24.dds', fallback = {path = 'hud/weapons/24.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/24.png'}},
    {path = 'hud/weapons/25.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/25.dds', fallback = {path = 'hud/weapons/25.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/25.png'}},
    {path = 'hud/weapons/26.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/26.dds', fallback = {path = 'hud/weapons/26.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/26.png'}},
    {path = 'hud/weapons/27.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/27.dds', fallback = {path = 'hud/weapons/27.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/27.png'}},
    {path = 'hud/weapons/28.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/28.dds', fallback = {path = 'hud/weapons/28.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/28.png'}},
    {path = 'hud/weapons/29.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/29.dds', fallback = {path = 'hud/weapons/29.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/29.png'}},
    {path = 'hud/weapons/30.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/30.dds', fallback = {path = 'hud/weapons/30.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/30.png'}},
    {path = 'hud/weapons/31.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/31.dds', fallback = {path = 'hud/weapons/31.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/31.png'}},
    {path = 'hud/weapons/32.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/32.dds', fallback = {path = 'hud/weapons/32.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/32.png'}},
    {path = 'hud/weapons/33.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/33.dds', fallback = {path = 'hud/weapons/33.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/33.png'}},
    {path = 'hud/weapons/34.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/34.dds', fallback = {path = 'hud/weapons/34.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/34.png'}},
    {path = 'hud/weapons/35.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/35.dds', fallback = {path = 'hud/weapons/35.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/35.png'}},
    {path = 'hud/weapons/36.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/36.dds', fallback = {path = 'hud/weapons/36.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/36.png'}},
    {path = 'hud/weapons/37.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/37.dds', fallback = {path = 'hud/weapons/37.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/37.png'}},
    {path = 'hud/weapons/38.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/38.dds', fallback = {path = 'hud/weapons/38.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/38.png'}},
    {path = 'hud/weapons/39.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/39.dds', fallback = {path = 'hud/weapons/39.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/39.png'}},
    {path = 'hud/weapons/40.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/40.dds', fallback = {path = 'hud/weapons/40.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/40.png'}},
    {path = 'hud/weapons/41.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/41.dds', fallback = {path = 'hud/weapons/41.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/41.png'}},
    {path = 'hud/weapons/42.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/42.dds', fallback = {path = 'hud/weapons/42.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/42.png'}},
    {path = 'hud/weapons/43.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/43.dds', fallback = {path = 'hud/weapons/43.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/43.png'}},
    {path = 'hud/weapons/44.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/44.dds', fallback = {path = 'hud/weapons/44.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/44.png'}},
    {path = 'hud/weapons/45.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/45.dds', fallback = {path = 'hud/weapons/45.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/45.png'}},
    {path = 'hud/weapons/46.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/46.dds', fallback = {path = 'hud/weapons/46.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/46.png'}},
    {path = 'hud/weapons/47.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/47.dds', fallback = {path = 'hud/weapons/47.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/47.png'}},
    {path = 'hud/weapons/48.dds', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/48.dds', fallback = {path = 'hud/weapons/48.png', url = 'https://updates.akacross.com/akacross/hud/-/raw/main/resource/hud/weapons/48.png'}},
}

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF) and DEPENDENCIES above it differ. All it can
-- leave to the shared runtime is deps.boot (sync this release's manifest,
-- repair, load); what stays here fetches lib/akacross/deps.lua itself when it
-- is missing or too old to boot. Natives only: it repairs what it would import.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then return false end
    local wd = getWorkingDirectory()
    local path = wd .. '\\lib\\akacross\\deps.lua'
    local f = io.open(path, 'rb')
    local text = f and f:read('*a') or ''
    if f then f:close() end
    if text:find('function deps.boot', 1, true) then return false end

    -- this release's manifest, for THIS version only: it names deps.lua's URL
    -- (the shared runtime's tag the release was built with)
    local function manifestAt(file)
        local h = io.open(file, 'rb')
        local chunk = h and loadstring(h:read('*a') or '')
        if h then h:close() end
        if not chunk then return nil end
        local ok, m = pcall(setfenv(chunk, {}))
        return ok and type(m) == 'table' and m.version == scriptVersion and type(m.files) == 'table' and m or nil
    end
    -- download, prove it, install, reload
    local function fetch(url, target, proven)
        local staging = target .. '.new'
        createDirectory(target:match('^(.*)\\'))
        os.remove(staging)
        downloadUrlToFile(url, staging, function(_, status)
            if status ~= 6 then return end
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not proven(staging) then os.remove(staging) return end
                os.remove(target)
                if not os.rename(staging, target) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(target, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end)
    end

    local say = '[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing')
    local manifestPath = wd .. '\\lib\\' .. MOD_ID .. '\\manifest.lua'
    local m = manifestAt(manifestPath)
    if not m then
        print(say .. " - fetching this release's manifest to find it")
        fetch(REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/' .. MOD_ID .. '/manifest.lua', manifestPath, manifestAt)
        return true
    end
    local spec = m.files['akacross/deps.lua']
    local url = type(spec) == 'table' and type(spec.url) == 'string' and spec.url:find('^https://') and spec.url
    if not url then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local marker = wd .. '\\config\\' .. MOD_ID .. '\\.depsboot'
        local mf = io.open(marker, 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(wd .. '\\config\\' .. MOD_ID)
        mf = io.open(marker, 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end
    print(say .. ' - fetching it, then repairing the rest')
    fetch(url, path, function(file) return loadfile(file) ~= nil end)
    return true
end
-- 64-bit (ReSAMP's MoonLoader): the releases it would fetch are 32-bit, and deps.lua is
-- installed in lib64. bootstrapDeps itself stays the shared copy (entry_check).
if not (jit and jit.arch == 'x64') and bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- deps.boot: sync against this release's manifest (fetched once when absent),
-- repair what is missing, then load DEPENDENCIES in order. `repairing` means a
-- download is under way and the script reloads when it lands, so this
-- instance parks; a failed load has printed what is missing and installed a
-- main() that repeats it in chat - a module cannot end the chunk that called it.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.boot) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.boot{
    mod = MOD_ID, repo = REPO_URL, ref = RELEASE_REF, version = scriptVersion,
    label = shortName:upper(), script = thisScriptRef, dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
if not depReport.ok then return end

-- deps.load's `globals` option, applied here so the bootstrap block above
-- stays the shared one.
for var, mod in pairs(modules) do _G[var] = mod end

-- Dynamically set script dependencies based on loaded modules
script_dependencies(table.unpack(depReport.loaded))

-- The shared UI runtime bound to locals, at the top of the chunk: a local is
-- only visible below it, and onWindowMessage above the menu code uses them.
local playerM     = modules.playerM
local updaterM    = modules.updaterM
local updateUiM   = modules.updateUiM
-- The release (akacross.updater), made with the update section below.
local release
local windowM     = modules.windowM
local appM        = modules.appM
local styleM      = modules.styleM
local hotkeysM    = modules.hotkeysM
-- The bind set (akacross.hotkeys) and its actions, made with the Keybinds table
-- further down.
local bindSet, keyFunctions
local interfaceM  = modules.interfaceM
local extra_funcs = modules.extra_funcs
local hudWidgetsM  = modules.hudWidgetsM
local hudSettingsM = modules.hudSettingsM
local hudFilesM    = modules.hudFilesM
local hudEditorM   = modules.hudEditorM
local hudServerM   = modules.hudServerM
local hudValuesM   = modules.hudValuesM
local textEditor -- constructed after the renderer geometry and native drag locals

-- The script's logger (akacross.log).
local logM = modules.logM
local cmdM = modules.cmdM
local log = logM.setup{name = scriptName}

--[[
    The accent pair (akacross.style): ACCENT for small live marks (checks,
    grabs, headings, the card edge), ACCENT_DIM for large resting fills (tabs,
    headers, hovers, borders) - autofps's cyan pair. {r,g,b} floats (a hex
    integer is ignored). The title bar is akacross.app's dark #1A2029.
]]
local ACCENT = {0x3A / 255, 0xCF / 255, 0xDE / 255}   -- autofps cyan #3ACFDE
local ACCENT_DIM = {0x1C / 255, 0x6E / 255, 0x78 / 255}      -- the resting fill, #1C6E78

-- Encoding
encoding.default = 'CP1251'
local u8 = encoding.UTF8

-- akacross.functions defines its helpers on the module table (setfenv); this
-- publishes them into _G - without it keycheck is nil and the keybind poll
-- dies on the first press.
extra_funcs.install_globals()

-- Defined above the load-time code that uses it. The parentheses drop gsub's
-- second return value.

-- Get path
local function getPath(type)
    local config = getWorkingDirectory() .. '\\config\\'
    local resource = getWorkingDirectory() .. '\\resource\\'
    local settings = config .. scriptName .. '\\'
    local resources = resource .. scriptName .. '\\'

    local paths = {
        config = config,
        settings = settings,
        configs = settings .. 'configs\\',
        resource = resource,
        resources = resources,
        icons = resources .. 'weapons\\'
    }
    return type and (paths[type] or error("Invalid path type")) or paths
end

-- Get file paths
local function getFile(type)
    local files = {
        settings = getPath('settings') .. 'settings.json',
        update = getPath('settings') .. 'update.txt',
    }
    return files[type] or error("Invalid file type")
end

-- Fetch URLs (GitLab; beta is a branch). The icons ignore beta: the same files
-- on both branches.
local function fetchUrls(type, isBeta)
    local branch = isBeta and "beta" or "main"
    local baseUrl = ("https://updates.akacross.com/akacross/%s/-/raw/%s/"):format(scriptName, branch)
    local mainUrl = ("https://updates.akacross.com/akacross/%s/-/raw/main/"):format(scriptName)
    local paths = {
        script = baseUrl .. scriptName .. ".lua",
        update = baseUrl .. scriptName .. ".txt",
        -- The release manifest: an update brings every library it needs.
        manifest = baseUrl .. "update.json",
        icons = mainUrl .. "resource/" .. scriptName .. "/weapons/"
    }
    return paths[type] or error("Invalid URL type")
end

-- Global Variables
local ped, h = playerPed, playerHandle
local new, str, copy, fill = imgui.new, ffi.string, ffi.copy, ffi.fill

-- Configuration Directories and Extensions
local configsDir = {}
local configExtensions = {json = true, ini = true}


-- The config schema version, stamped into every file and checked against the
-- raw bytes of every file read (see the Config block).
local SCHEMA_VERSION = 2

-- Settings and HUD Configuration
local settings = {}
local settings_defaultSettings = {
    -- Every config this script writes carries its schema version.
    version = SCHEMA_VERSION,
    JsonFile = 'hud.json',
    autosave = false,
    -- The settings window's scale on top of the resolution factor (1.0 = auto
    -- only). Here, not in the HUD config: it must survive switching HUD
    -- files. The HUD itself is placed in screen pixels and does not follow it.
    uiScale = 1.0,
    -- Where the settings window sits (flat numbers; settings.json is flat).
    windowX = -1,
    windowY = -1,
    -- Record the HUD at the monitor's refresh rate instead of 60 Hz. Off by
    -- default: only the draining bars move between value changes.
    matchRefresh = false,
}

-- =========================================================================
-- HUD configuration
-- =========================================================================
--[[
    Every rendered thing has its own table:

        hud.elements.weapon.icon  = {enabled, anchor, offx, offy, sizex, sizey, color, frameColor}
        hud.elements.weapon.ammo  = {enabled, anchor, offx, offy, font, size, align, flags, color}
        hud.elements.weapon.name  = {enabled, anchor, offx, offy, font, size, align, flags, color}

    Drawing, drag hit-testing and the settings rows take a part table,
    whatever the element. Only user-editable values are saved; which elements
    and parts exist is code (ELEMENTS below), never config.
]]

-- Alignment is a word (akacross.render.ALIGN's keys), not 1/2/3.

-- The element registry - code, not config. `kind` picks the renderer; `misc`
-- marks the eleven text rows on the Other tab; the rest get tabs, in order.
local ELEMENTS = {
    {key = 'health',  label = 'Health',     icon = 'HEART',          kind = 'bar'},
    {key = 'armor',   label = 'Armor',      icon = 'SHIELD',         kind = 'bar'},
    {key = 'sprint',  label = 'Sprint',     icon = 'PERSON_RUNNING', kind = 'bar'},
    {key = 'vehicle', label = 'Vehicle',    icon = 'CAR',            kind = 'bar'},
    {key = 'breath',  label = 'Breath',     icon = 'MASK_SNORKEL',   kind = 'bar'},
    {key = 'weapon',  label = 'Weapon',     icon = 'GUN',            kind = 'weapon'},
    {key = 'money',   label = 'Stars/Cash', icon = nil,              kind = 'stars'},

    {key = 'name',        label = 'Name',          kind = 'text', misc = true},
    {key = 'localTime',   label = 'Local-Time',    kind = 'text', misc = true},
    {key = 'serverTime',  label = 'Server-Time',   kind = 'text', misc = true},
    {key = 'ping',        label = 'Ping',          kind = 'text', misc = true},
    {key = 'fps',         label = 'FPS',           kind = 'text', misc = true},
    {key = 'direction',   label = 'Direction',     kind = 'text', misc = true},
    {key = 'location',    label = 'Location',      kind = 'text', misc = true},
    {key = 'turf',        label = 'Turf',          kind = 'text', misc = true},
    {key = 'speed',       label = 'Vehicle Speed', kind = 'text', misc = true},
    {key = 'vehicleName', label = 'Vehicle Name',  kind = 'text', misc = true},
    {key = 'badge',       label = 'Badge',         kind = 'text', misc = true},
}

local Spec = {list = ELEMENTS, byKey = {}, misc = {}, tabs = {}}
for i = 1, #ELEMENTS do
    local spec = ELEMENTS[i]
    spec.index = i
    Spec.byKey[spec.key] = spec
    local bucket = spec.misc and Spec.misc or Spec.tabs
    bucket[#bucket + 1] = spec.key
end

-- Each kind's parts in draw order, with their settings names. The renderers,
-- hit-test and font manager walk this.
Spec.parts = {
    bar    = {{name = 'bar',   label = 'Bar',    text = false},
              {name = 'text',  label = 'Text',   text = true}},
    weapon = {{name = 'icon',  label = 'Icon',   text = false},
              {name = 'ammo',  label = 'Ammo',   text = true},
              {name = 'name',  label = 'Name',   text = true}},
    stars  = {{name = 'stars', label = 'Stars',  text = false},
              {name = 'text',  label = 'Cash',   text = true}},
    text   = {{name = 'text',  label = 'Text',   text = true}},
}

local function defaultElements()
    --- A text part, with the defaults every one of them shares.
    local function textPart(anchor, offx, offy, size, align, color, flags)
        return {
            enabled = true, anchor = anchor, offx = offx, offy = offy,
            font = 'Arial', size = size, align = align, color = color,
            flags = flags or {bold = true, italics = true, border = true, shadow = true},
        }
    end

    --- A bar part: the filled rectangle, its border and the fade behind it.
    local function barPart(offx, offy, color)
        return {
            enabled = true, anchor = 1, offx = offx, offy = offy,
            sizex = 130, sizey = 17, border = 1,
            color = color, fade = 1677721600, outline = -16777216,
        }
    end

    -- The misc rows' anchors and vertical offsets (all that differs).
    local MISC_LAYOUT = {
        name        = {anchor = 6, offy = 0.0},
        localTime   = {anchor = 3, offy = 17.0},
        serverTime  = {anchor = 3, offy = 33.8},
        ping        = {anchor = 4, offy = 52.0},
        fps         = {anchor = 4, offy = 71.5},
        direction   = {anchor = 2, offy = 90.0},
        location    = {anchor = 2, offy = 110.0},
        turf        = {anchor = 2, offy = 129.0},
        speed       = {anchor = 5, offy = 146.0},
        vehicleName = {anchor = 5, offy = 167.0},
        badge       = {anchor = 2, offy = 186.0},
    }

    local e = {
        health  = {max = 100,  extended = false, bar = barPart(120, 80, -65536),
                   text = textPart(1, 183, 82, 8, 'center', -1)},
        armor   = {max = 100,  stayOn = true,    bar = barPart(120, 60, -1),
                   text = textPart(1, 183, 62, 8, 'center', -1)},
        sprint  = {max = 100,  stayOn = false,   bar = barPart(120, 40, -1536),
                   text = textPart(1, 183, 42, 8, 'center', -1)},
        vehicle = {max = 1000, stayOn = true, bigVehicles = true,
                   bar = barPart(120, 20, -16711931),
                   text = textPart(1, 183, 22, 8, 'center', -1)},
        breath  = {max = 100,  stayOn = true,    bar = barPart(120, -0, -16711687),
                   text = textPart(1, 183, 2, 8, 'center', -1)},

        weapon  = {
            frame = true, splitAmmo = true,
            icon = {enabled = true, anchor = 1, offx = -1.5, offy = -8.5,
                    sizex = 115, sizey = 115, color = -1, frameColor = -16777216},
            ammo = textPart(1, 97, 73.5, 8, 'right', -1),
            name = textPart(1, 56.4, 101.5, 10, 'center', -1),
        },
        money = {
            dollar = true, comma = true,
            stars = {enabled = true, anchor = 1, offx = 115, offy = 118.8,
                     sizex = 22, sizey = 22, spacing = -3, color = -13568},
            text = textPart(1, 248.6, 95.7, 16, 'right', -14689241,
                            {bold = true, italics = false, border = true, shadow = true}),
        },
    }

    -- The vehicle bar recolours itself as the engine takes damage.
    e.vehicle.bar.damageMid = -1536
    e.vehicle.bar.damageLow = -65536
    -- The weapon icon's frame is drawn behind it in its own colour.

    for i = 1, #Spec.misc do
        local key = Spec.misc[i]
        local layout = MISC_LAYOUT[key]
        e[key] = {text = textPart(layout.anchor, 0, layout.offy, 10, 'right', -1)}
    end
    e.localTime.twelveHour = true
    e.ping.showLabel = true
    e.fps.showLabel = true
    e.direction.useCamera = true
    e.speed.mph = true

    return e
end

local hud = {}
local hud_defaultSettings = {
    version = SCHEMA_VERSION,

    toggle = true,
    defaultHud = false,

    -- Bar corner rounding in pixels.
    rounding = 3,

    -- The named anchors elements hang off.
    anchors = {
        {name = 'Hud',      x = 525, y = 234},
        {name = 'Radar',    x = 525, y = 234},
        {name = 'Time',     x = 525, y = 234},
        {name = 'FPS/Ping', x = 525, y = 234},
        {name = 'Vehicle',  x = 525, y = 234},
        {name = 'Name',     x = 525, y = 234},
    },

    elements = defaultElements(),

    -- The server textdraws this script repositions and recolours, one table
    -- per server (the same seven draws sit in different places). Which one is
    -- live follows akacross.rp (hud.server's SERVERS).
    hrp = {
        turf      = {enabled = false, x = 86,  y = 434},
        turfOwner = {enabled = false, x = 86,  y = 423, color = 4294967295},
        wristwatch = {enabled = false, x = 577, y = 24, color = 4294967295},
        logo      = {enabled = true, custom = false, text = 'akacross.net',
                     x = 562.0, y = 3.0, color = 4294967295},
        hpBar     = {enabled = false, color1 = 4278190080,
                     color2 = 4284091408, color3 = 4290058273},
        hpText    = {enabled = false, color = 4294967295},
        armorText = {enabled = false, color = 4294967295},
    },
    -- Unity's draws start where the server puts them, at its size and colour.
    urp = {
        turf      = {enabled = true, x = 95,  y = 306,  scale = 1, customColor = false, color = 4294967295},
        zone      = {enabled = true, x = 95,  y = 319,  scale = 1, customColor = false, color = 4294967295},
        clock     = {enabled = true, x = 577, y = 24,   scale = 1, customColor = false, color = 4294967295},
        armorText = {enabled = true, x = 577, y = 44.5, scale = 1, customColor = false, color = 4294967295},
        hpText    = {enabled = true, x = 577, y = 66.5, scale = 1, customColor = false, color = 4294967295},
        logo      = {enabled = true, x = 633, y = 2,    scale = 1, customColor = false, color = 4294967295,
                     custom = false, text = 'akacross.net', customBoxColor = false, boxColor = 4294967295},
    },
}

-- No v1 migration: v1 files were written as bare JSON, which cjc cannot read
-- (it merges only tagged values). The schema version is read from the raw file
-- before cjc touches it, and an older file is set aside (renamed), never
-- guessed at.

--[[
    Config persistence - akacross.config over carbJsonConfig. Two sets:

      settings.json      one file, always the same path
      configs/<file>     the HUD itself, and the FILE is chosen at runtime

    so the hud set is re-opened on a switch. Reset writes from
    hud_defaultSettings (cjc's snapshot would be the previous file's) and
    prunes keys the defaults no longer have. One table, not a dozen locals:
    the main chunk is one function with a 200-local limit.
]]
local Config = {}
local cfg   -- config/hud/: settings.json + keybinds.json (the HUD layout file is Config's hudSet)
do
    local okConfig, configM = pcall(require, 'akacross.config')
    if not (okConfig and type(configM) == 'table' and configM.open) then configM = nil end
    Config.available = configM ~= nil

    local hudSet

    local function deepCopy(value)
        if type(value) ~= 'table' then return value end
        local out = {}
        for k, v in pairs(value) do out[k] = deepCopy(v) end
        return out
    end

    -- Overwrite `target` from `defaults` and drop what the defaults lack. `keep`
    -- names top-level keys that survive a reset (the file being edited).
    local function applyDefaults(target, defaults, keep)
        for key in pairs(target) do
            if not (keep and keep[key]) and defaults[key] == nil then
                target[key] = nil
            end
        end
        for key, value in pairs(defaults) do
            if not (keep and keep[key]) then
                target[key] = deepCopy(value)
            end
        end
        return target
    end

    -- cjc merges, which is wrong for a list (a deleted anchor would come back):
    -- the hook empties `anchors` first - only when the file has one, or a
    -- fresh install would save the emptied list.
    local function clearHudLists(t, raw)
        if raw:find('"anchors"', 1, true) then t.anchors = {} end
    end

    local report = log.scope('config').line

    -- The schema gate is akacross.config's: a file below SCHEMA_VERSION is
    -- backed up as <name>.schema<N>.json and the defaults stand.
    -- pruneUnknown drops top-level keys the defaults lack (only the top level:
    -- deeper would eat user-grown lists).
    -- A server key rename (same rows, plain Lua by now): only fields the
    -- destination has are copied, and the source key is cleared.
    local SERVER_KEY_RENAMES = {hzg = 'hrp'}

    local function migrateServerKeys(target)
        local moved
        for old, new in pairs(SERVER_KEY_RENAMES) do
            local from, to = target[old], target[new]
            if type(from) == 'table' and type(to) == 'table' then
                for row, values in pairs(from) do
                    if type(values) == 'table' and type(to[row]) == 'table' then
                        for field, value in pairs(values) do
                            if to[row][field] ~= nil then to[row][field] = value end
                        end
                    end
                end
                target[old] = nil
                moved = moved or {}
                moved[#moved + 1] = old
            end
        end
        return moved
    end

    local function pruneUnknown(target, defaults)
        local dropped
        for key in pairs(target) do
            if defaults[key] == nil then
                target[key] = nil
                dropped = (dropped or 0) + 1
            end
        end
        return dropped
    end

    local hudDropped   -- stale keys the last load pruned, for loadHud to write out
    local function openHudSet()
        if not configM then return nil end
        hudSet = configM.open('hud', {dir = getPath('configs'), log = report})
        hudSet:register('hud', hud, {
            file = settings.JsonFile, clear = clearHudLists,
            schema = {version = SCHEMA_VERSION, inFile = 'version', wipeBelow = SCHEMA_VERSION, migrations = {},
                      reset = function(t) applyDefaults(t, hud_defaultSettings) end,
                      conform = function(t)
                          local renamed = migrateServerKeys(t)
                          if renamed then
                              report(('moved %s to the server-profile layout'):format(table.concat(renamed, ' and ')))
                          end
                          hudDropped = pruneUnknown(t, hud_defaultSettings)
                      end},
        })
        -- Autosaved only while "Auto-save" is on (Config.pollHud); Save writes
        -- either way.
        hudSet:autosave{quiet = 2000}
        return hudSet
    end

    --- settings.json, registered once.
    function Config.loadSettings()
        applyDefaults(settings, settings_defaultSettings)
        if not configM then return false end

        cfg = configM.open('hud', {log = report})
        cfg:register('settings', settings, {
            schema = {version = SCHEMA_VERSION, inFile = 'version', wipeBelow = SCHEMA_VERSION, migrations = {},
                      reset = function(t) applyDefaults(t, settings_defaultSettings) end,
                      conform = function(t) pruneUnknown(t, settings_defaultSettings) end},
        })
        -- A set of its own: the binds carry cdata, which applyDefaults and
        -- deepCopy would share by reference with the defaults. The clear hook
        -- replaces only the binds the file names.
        cfg:register('keybinds', Keybinds, {clear = hotkeysM.clearSaved, schema = {version = 1}})
        release:register(cfg)   -- config/hud/update.json
        cfg:autosave{quiet = 2000}
        cfg:load()
        return true
    end

    function Config.saveSettings()
        if not cfg then return end
        cfg:save('settings')
        cfg:save('keybinds')
    end

    --- Persist a keybind repair without writing a settings table mid-edit.
    function Config.saveKeybinds()
        if cfg then cfg:save('keybinds') end
    end

    --- The HUD config from the selected file (an older schema is set aside).
    function Config.loadHud()
        applyDefaults(hud, hud_defaultSettings)
        if not configM then return false end

        if not openHudSet() then return false end
        hudDropped = nil
        hudSet:load('hud')

        -- Stale keys (dropped by the schema's conform hook) go out now.
        if hudDropped then
            report(('dropped %d stale key(s) from %s'):format(hudDropped, tostring(settings.JsonFile)))
            hudSet:save('hud')
        end
        return true
    end

    function Config.saveHud()
        if hudSet then hudSet:save('hud') end
    end

    -- The HUD file is polled and flushed only while "Auto-save" is on.
    function Config.pollHud(now)
        if hudSet and settings.autosave then hudSet:poll(now) end
    end

    function Config.flushHud()
        if hudSet and settings.autosave then hudSet:flush() end
    end

    -- Write a config under another name without loading it (cjc merges into the
    -- table it loads into, and would attach its __call to the defaults): a deep
    -- copy straight to cjc. Used by the copy and new-file prompts.
    function Config.saveHudAs(file, source)
        if not cjc then return false end
        local ok, err = pcall(cjc.save, getPath('configs') .. file, deepCopy(source))
        if not ok then
            report(('failed to write %s: %s'):format(tostring(file), tostring(err)))
            return false
        end
        return true
    end

    --- Back to the shipped defaults, keeping which file the user is editing.
    function Config.resetHud()
        applyDefaults(hud, hud_defaultSettings)
        Config.saveHud()
    end

    Config.applyDefaults = applyDefaults
end

-- Value Data: hud.values' tables, written in place by its update() and
-- reset(); the renderers and the move code read them by these names.
local healthValues, armorValues = hudValuesM.healthValues, hudValuesM.armorValues
local sprintValues, vehicleValues = hudValuesM.sprintValues, hudValuesM.vehicleValues
local weaponValues, breathValues = hudValuesM.weaponValues, hudValuesM.breathValues
local moneyWantedValues, miscValues = hudValuesM.moneyWantedValues, hudValuesM.miscValues

-- Assets Configuration
local assets = {
    tempPos = {x = 0, y = 0},
    weapTextures = nil,
    weapAtlas = nil,    -- the DXT5 icon sheet, when the backend can sample it
    -- Vehicles whose health tops out at 2500 rather than 1000.
    maxVehHPIds = {427, 528, 601},
}

local cachedWeaponTextures = {}

-- Menu Configuration (the prompts are modals in this window: lib/hud/files.lua)
local menu = {
    settings = new.bool(false),
}

-- Other Configurations
local hudUpdateThread
local fps = 0
local fps_counter = 0

-- Game Data
local subZones = {
    GAN1 = 'Grove Street', GAN2 = "Apartments", IWD1 = 'Freeway', IWD2 = 'Drug Den', IWD3A = 'Gas Station', IWD3B = 'Maximus Club',
    IWD4 = 'Ghetto Area', IWD5 = 'Pizza', LMEX1A = "South", LMEX1B = "North", ELS1A = "Crack Lab", ELS1B = "Pig Pen", ELS2 = "Apartments", 
    ELS3A = "The Court", ELS3C = "Alleyway", ELS4 = "Carwash", ELCO1 = "Unity Station", ELCO2 = "Apartments", LIND1A = "West", LIND2A = "South", LIND2B = "South", LIND3 = "East"
}

local customZones = {
    ["Castille Island"] = {3138.7588, -2248.6106, -63.2630, 3530.0903, -1922.0083, 343.3367},
    ["ARES Garage"] = {2204.1096, 2411.6570, -13.5870, 2329.5793, 2512.3259, 0.4885},
    ["FBI Garage"] = {248.1156, -1549.7271, 22.9225, 370.9664, -1456.6969, 30.3469}
}

-- The server's own districts, registered with akacross.player (per mod).
playerM.setCustomZones(customZones)

--[[
    hud's own compass, in the game's heading order (counter-clockwise, so 23-67
    is north-WEST). Long names, which is what this HUD has always drawn.
]]
local directionData = {
    {min = 0, max = 22, name = "North"},
    {min = 23, max = 67, name = "Northwest"},
    {min = 68, max = 112, name = "West"},
    {min = 113, max = 157, name = "Southwest"},
    {min = 158, max = 202, name = "South"},
    {min = 203, max = 247, name = "Southeast"},
    {min = 248, max = 292, name = "East"},
    {min = 293, max = 329, name = "Northeast"},
    {min = 330, max = 360, name = "North"}
}
playerM.setCompass(directionData)

-- Whom the HUD follows (hud.values reads it; the spectate events write it).
local spectateData = hudValuesM.spectateData

-- Forward-declared: it reads the font slots built further down.
local renderReport

-- HUD Initialization
local function initializeHud()
    displayHud(hud.defaultHud)
    loadFonts()
    loadTextures()
    -- One sweep for all seven rows (hud.server's slot cache keeps re-applies cheap).
    hudServerM.apply()
end

--- Forward-declared: the pass's record rate, defined with the pass.
local hudRefresh

-- Update Thread
local function createUpdateThread()
    if not hudUpdateThread or coroutine.status(hudUpdateThread) == "dead" then
        hudUpdateThread = coroutine.create(function()
            local fpsUpdateTime = os.clock() + 1
            local valuesDue = 0
            while true do wait(5)
                playerM.feedSprint(isButtonPressed(h, gkeys.player.SPRINT))
                -- read as often as the pass records them, not every other frame
                local now = os.clock()
                if now >= valuesDue then
                    hudValuesM.update()
                    local hz = hudRefresh()
                    valuesDue = hz and now + 1 / hz or 0
                end
                if now >= fpsUpdateTime then
                    fps = fps_counter
                    fps_counter = 0
                    fpsUpdateTime = os.clock() + 1
                end
                coroutine.yield()
            end
        end)
    end
end

-- Resume Update Thread
local function resumeUpdateThread()
    if hudUpdateThread and coroutine.status(hudUpdateThread) == "suspended" then
        local success, errorMsg = coroutine.resume(hudUpdateThread)
        if not success then
            log.error("update thread: %s", tostring(errorMsg))
        end
    end
end

-- Server detection is akacross.rp's (rpM.tick() in main(); rpM.onProfile
-- switches hud.server's overrides).

--- Forward-declared: defined with the claim wiring further down.
local reconcileBadgeClaim

function main()
    local paths = getPath(nil)
    for _, dir in pairs({"config", "settings", "configs", "resource", "resources", "icons"}) do
        createDirectory(paths[dir])
    end

    -- Load Configs
    Config.loadSettings()
    Config.loadHud()

    -- The menu was built at load time; point it at the values just read.
    applyMenuSettings()

    -- config work above needs no SA-MP; nothing below runs without it
    if not isSampLoaded() then return end
    -- the SA-MP API is SAMPFUNCS' (and it needs CLEO for its opcodes)
    if not isSampfuncsLoaded() then log.error('SAMPFUNCS (with CLEO) is required - not starting') return end
    while not isSampAvailable() do wait(100) end

    -- the post-update notice, then the startup check when it is turned on
    release:start()

    -- Register Chat Commands
    cmdM.register("hud", function(params)
        local arg = params
        if release:command(arg) then return end   -- /hud update
        -- `/hud render` (what is drawing), `/hud log [level|area]` (what hud
        -- shows in chat), `/hud td [filter]` (the server's textdraws, in the
        -- SERVERS table's form); anything else opens the menu.
        local logArgs = params:match('^%s*[Ll][Oo][Gg]%f[%A]%s*(.-)%s*$')
        if logArgs then log.reply(logArgs, '/hud log') return end
        if arg and arg:lower():match('^%s*render%s*$') then
            renderReport()
            return
        end
        local tdFilter = arg and arg:match('^%s*td%s*(.-)%s*$')
        if tdFilter then
            hudServerM.report(tdFilter ~= '' and tdFilter or nil)
            return
        end
        menu.settings[0] = not menu.settings[0]
    end)

    log.info("ready - /hud, /hud render, /hud td, /hud log (menu: %s)", bindSet:label('Menu'))

    -- The weapon icons, then the HUD: with a release manifest synced by hash
    -- (deps.syncAssets, BOOT-5); a working copy fetches missing files.
    local synced = okDeps and deps.syncAssets and deps.syncAssets({
        mod = MOD_ID,
        log = log.scope('assets').line,
    }, function(ok, message, count)
        if not ok then log.warn("asset sync failed: %s", tostring(message)) end
        if (count or 0) > 0 then formattedAddChatMessage(("Updated %d HUD asset(s)."):format(count), -1) end
        initializeHud()
    end)
    if not synced then
        downloadFiles(generateIconUrls(), function(result)
            if result then
                formattedAddChatMessage("All files downloaded successfully!", -1)
            end
            initializeHud()
        end)
    end

    -- Create Update Thread
    createUpdateThread()

    -- a config file the schema had to reset was backed up first; say where
    for _, note in ipairs(cfg:notes()) do formattedAddChatMessage(note, clr_YELLOW) end

    -- Resume Update Thread
    while true do wait(0)
        cfg:poll(getGameTimer())
        Config.pollHud(getGameTimer())
        resumeUpdateThread()
        bindSet:poll(keyFunctions)
        rpM.tick()   -- server detection, once a second until a profile is known
        reconcileBadgeClaim()
    end
end

-- =========================================================================
-- Rendering
-- =========================================================================
-- Every drawn thing is a part with `enabled`, an `anchor` and `offx`/`offy`,
-- placed by one function.
-- The grab handle drawn at each anchor while the settings window is open.
local ANCHOR_HANDLE = 15

local function partPosition(part)
    local anchor = hud.anchors[part.anchor] or hud.anchors[1]
    return anchor.x + part.offx, anchor.y + part.offy
end

-- The live values, keyed by element (runtime state, not config).
local BAR_VALUES = {
    health = healthValues, armor = armorValues, sprint = sprintValues,
    vehicle = vehicleValues, breath = breathValues,
}
local MISC_INDEX = {}
for i = 1, #Spec.misc do MISC_INDEX[Spec.misc[i]] = i end

function renderBar(x, y, bar, value, maxValue)
    value = math.min(value, maxValue)
    local color = bar.color
    -- Only the vehicle bar carries damage colours.
    if bar.damageLow then
        color = (value < 400) and bar.damageLow
             or (value < 700) and bar.damageMid
             or color
    end
    -- The fill takes the inner radius, like boxBorder's fade, so the left edges
    -- agree; imgui clamps it as the fill empties. One rounding for every bar.
    local rounding = hud.rounding or 0
    local inner = rounding - bar.border
    if inner < 0 then inner = 0 end

    drawM.boxBorder(x, y, bar.sizex, bar.sizey, bar.fade, bar.border, bar.outline, rounding)
    drawM.box(x + bar.border, y + bar.border,
        (bar.sizex - 2 * bar.border) * value / maxValue,
        bar.sizey - 2 * bar.border, color, inner)
end

-- The weapon icon atlas: one 1024x1024 DXT5 sheet, 128px cells in weapon-id
-- order (19-21 skipped), power-of-two so D3D9 does not rescale it.
local ICON_CELL, ICON_COLS, ICON_SHEET = 128, 8, 1024

--- The cell for a weapon id, as UVs. nil for an id the sheet does not carry.
local function iconUV(id)
    if type(id) ~= 'number' or id < 0 or id > 48 or (id >= 19 and id <= 21) then return nil end
    local n = id < 19 and id or (id - 3)
    local x, y = (n % ICON_COLS) * ICON_CELL, math.floor(n / ICON_COLS) * ICON_CELL
    return x / ICON_SHEET, y / ICON_SHEET, (x + ICON_CELL) / ICON_SHEET, (y + ICON_CELL) / ICON_SHEET
end

--- One icon, from the atlas when there is one and the backend can sample it,
--- else from that icon's own texture.
local function drawIcon(id, x, y, w, h, color)
    if assets.weapAtlas then
        local u0, v0, u1, v1 = iconUV(id)
        if u0 and drawM.textureUV(assets.weapAtlas, x, y, w, h, 0, color, u0, v0, u1, v1) then
            return
        end
    end
    local textures = assets.weapTextures
    drawM.texture(textures and textures[id], x, y, w, h, 0, color)
end

function renderWeap(x, y, icon, weaponId, frame)
    if frame then
        drawIcon(47, x, y, icon.sizex, icon.sizey, icon.frameColor)
    end
    -- A missing icon draws nothing.
    drawIcon(weaponId, x, y, icon.sizex, icon.sizey, icon.color)
end

function renderStar(x, y, stars, count)
    for i = 1, count do
        drawIcon(48, x + (stars.sizex + stars.spacing) * i, y,
            stars.sizex, stars.sizey, stars.color)
    end
end

-- Placing the HUD: the settings window open, the layout edited (this mod's,
-- Edit all, /layout) or the text editor up. Every element then draws, with
-- demo values (hudValues), including hidden parts and a switched-off HUD.
local function placingHud()
    return menu.settings[0] or windowM.editing() or (textEditor ~= nil and textEditor:standalone())
end

--- Whether a part draws: when on, and while placing even when off (marked
--- hidden by the outlines and the editor).
local function partShown(part)
    return part.enabled or placingHud()
end

--- Draw a text part, if it is shown and has something to say.
local function drawTextPart(key, partName, part, value)
    if not partShown(part) or value == nil then return end
    local x, y = partPosition(part)
    renderFont(x, y, key, partName, value, part.color)
end

-- ---- one renderer per kind ----------------------------------------------
local RENDER = {}

function RENDER.bar(key, cfg)
    local value = BAR_VALUES[key][1]
    if value == nil then return end
    if partShown(cfg.bar) then
        local x, y = partPosition(cfg.bar)
        renderBar(x, y, cfg.bar, value, cfg.max)
    end
    drawTextPart(key, 'text', cfg.text, value)
end

function RENDER.weapon(key, cfg)
    local weaponId = weaponValues[1]
    if weaponId == nil then return end
    if partShown(cfg.icon) then
        local x, y = partPosition(cfg.icon)
        renderWeap(x, y, cfg.icon, weaponId, cfg.frame)
    end
    -- Fists have no ammo, so the ammo line is suppressed rather than reading 0.
    if weaponId ~= 0 then
        drawTextPart(key, 'ammo', cfg.ammo, weaponValues[2])
    end
    drawTextPart(key, 'name', cfg.name, weaponValues[3])
end

function RENDER.stars(key, cfg)
    local wanted = moneyWantedValues[1]
    if wanted ~= nil and partShown(cfg.stars) then
        local x, y = partPosition(cfg.stars)
        renderStar(x, y, cfg.stars, wanted)
    end
    drawTextPart(key, 'text', cfg.text, moneyWantedValues[2])
end

function RENDER.text(key, cfg)
    drawTextPart(key, 'text', cfg.text, miscValues[MISC_INDEX[key]])
end

--[[
    The badge claim: hud, badge.lua and autobind's FactionBadge all draw a
    faction badge, arbitrated through akacross.claims. hud claims at a higher
    priority (badge.lua stands down), and only while its Badge row is on, so
    switching the row off hands the badge back.
]]
local BADGE_CLAIM = 'badge.render'

-- The claim set (akacross.claims) at priority 10: hud outranks badge.lua (0)
-- and autobind (-10). badge.render follows the Badge row (reconcileBadgeClaim).
local BADGE_CLAIM_PRIORITY = 10
local claimSet = claimsM.join{script = scriptName, priority = BADGE_CLAIM_PRIORITY, log = log}

-- When an element shows at all: `stayOn` keeps it up when irrelevant, and
-- placing shows everything.
local VISIBLE = {
    -- Drawn while placing even when another script owns it.
    badge   = function(cfg) return placingHud() or claimSet:owns(BADGE_CLAIM) end,
    armor   = function(cfg) return placingHud() or (armorValues[1] or 0) > 0 or cfg.stayOn end,
    sprint  = function(cfg)
        return (playerM.isSprinting() and not isCharInAnyCar(ped)) or cfg.stayOn or placingHud()
    end,
    vehicle = function(cfg)
        return placingHud() or isCharInAnyCar(ped) or cfg.stayOn or spectateData.state
    end,
    breath  = function(cfg) return placingHud() or isCharInWater(ped) or cfg.stayOn end,
}

local function renderElements()
    -- either source of icons will do: the atlas, or the per-file textures
    if not (assets.weapAtlas or assets.weapTextures) then return end
    local list = Spec.list
    for i = 1, #list do
        local spec = list[i]
        local cfg = hud.elements[spec.key]
        if cfg then
            local visible = VISIBLE[spec.key]
            if not visible or visible(cfg) then
                RENDER[spec.kind](spec.key, cfg)
            end
        end
    end
end

--[[
    Who draws, and when: the state half (counting frames, clearing values
    when hidden) runs on every present; the draw half is handed to drawM
    once, and drawM.present() offers it this present (native draws here, the
    ImDrawList backend inside imgui's frame).
]]
local hudOn = false

--- Whether the HUD belongs on screen: a predicate over a value derived once per
--- present (mimgui polls it from a worker thread).
local function hudVisible() return hudOn end

-- The generation every font slot was last built at. See createFont.
local fontGeneration = -1

local function hudDrawPass()
    -- One comparison a frame: when the generation moves, loadFonts rebuilds
    -- the fonts that need it (all of them after a backend switch).
    local gen = drawM.generation()
    if gen ~= fontGeneration then
        fontGeneration = gen
        loadFonts()
    end

    renderElements()

    -- Elements and anchors move only while the layout is edited, never on a
    -- stray click with the menu open.
    if (windowM.editing() or anyAnchorMoving()) and not (textEditor and textEditor:standalone()) then
        if windowM.editing() then hudEditOutlines() end
        local anchors = hud.anchors
        for i = 1, #anchors do
            drawM.box(anchors[i].x, anchors[i].y, ANCHOR_HANDLE, ANCHOR_HANDLE, -1)
        end
        hudMove()
    end
end

drawM.central('hud:main', 100)
-- Recorded at 60 Hz: the pass only pictures values the update thread reads at
-- the same rate; the host repaints the last commands in between and hud's frame
-- is held. Every frame near a dragged element; at the monitor's rate
-- with Match refresh rate on (settings.matchRefresh).
local HUD_HZ = 60
function hudRefresh()
    if anyAnchorMoving() or (textEditor and textEditor:standalone()) then return nil end
    if windowM.editing() and hudEditBusy() then return nil end
    return settings.matchRefresh and windowM.displayHz() or HUD_HZ
end
drawM.attach(hudDrawPass, hudVisible, {refresh = hudRefresh})

-- OnD3DPresent
function onD3DPresent()
    fps_counter = fps_counter + 1

    -- placingHud: shown while it is placed even when switched off
    hudOn = (hud.toggle or placingHud()) and not (isPauseMenuActive() or sampIsScoreboardOpen()
        or sampGetChatDisplayMode() == 0 or isKeyDown(VK_F10))
    if not hudOn then hudValuesM.reset() end
    drawM.present()
end

-- onWindowMessage: the rebind editor's key capture (consumed, so binding J does
-- not also toggle the menu), then Escape.
function onWindowMessage(msg, wparam, lparam)
    -- An armed rebind takes the key first (Escape cancels it).
    if bindSet:message(msg, wparam, lparam) then return end
    -- Escape closes the focused menu instead of opening the pause screen.
    if windowM.escapeKey(msg, wparam, lparam) then return end
end

-- OnServerMessage
function sampev.onServerMessage(color, text)
	if text:find("turns off their wristwatch.") then
        clearGxtEntry("wwText")
	end

	if text:find("You have toggled off turfs on your radar/map.") then
        clearGxtEntry("turfText")
	end
end

-- OnTogglePlayerSpectating
function sampev.onTogglePlayerSpectating(state)
    spectateData.id = state and spectateData.id or -1
    spectateData.state = state
end

-- OnSendCommand
function sampev.onSendCommand(command)
    local cmd = command:match("^/spec (.-)$")
    if cmd then
        local res, id, _ = findPlayer(cmd)
        if res then
            spectateData.id = id
        end
    end
end

-- The server-side textdraw overrides live in hud.server: the per-server
-- profiles, the ShowTextDraw/SetString handlers, the pool sweep and /hud td.
-- Which server is live follows akacross.rp (rpM.onProfile below).
hudServerM.setup{hud = hud, placing = placingHud, log = log,
    say = function(...) return formattedAddChatMessage(...) end}

-- rp claims declined: this script only wants the server name, never /stats.
rpM.setup{script = scriptName, claims = false, log = log.scope('rp').line}


-- Claim the badge while the Badge row is on, release it while off (claiming
-- regardless would silence badge.lua for a player who switched hud's off).
function reconcileBadgeClaim()
    claimSet:tick()   -- re-reads the registry every 2 s
    local part = hud.elements and hud.elements.badge and hud.elements.badge.text
    claimSet:want(BADGE_CLAIM, part and part.enabled or false)
end

if rpM and rpM.onProfile then
    rpM.onProfile(hudServerM.adopt)
end

-- The server's own textdraws: hud.server repositions, recolours or hides
-- them for the live server (returns the RPC's replacement, or nil).
function sampev.onShowTextDraw(id, data) return hudServerM.onShowTextDraw(id, data) end
function sampev.onTextDrawSetString(id, text) return hudServerM.onTextDrawSetString(id, text) end
function sampev.onTextDrawHide(id) return hudServerM.onTextDrawHide(id) end

-- Another script came up (badge.lua, autobind): re-read the claims now.
function onScriptLoad() claimSet:loaded() end

function onScriptTerminate(scr, quitGame)
    if scr ~= thisScriptRef then return end
    -- Close the exit gate first: the renderer must not draw into a device being
    -- released while the rest of this runs.
    terminating = true
    pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits
    -- The placement is recorded when the window closes; a terminate with it open
    -- never fires that edge. (A function: the vector is a local further down.)
    pcall(saveMenuPlacement)
    pcall(Config.flushHud)
    pcall(function() cfg:flush() end)   -- file I/O, safe on quit too
    -- Hand the badge back.
    claimSet:shutdown()
end

-- =========================================================================
-- The settings window: tabs in lib/hud/settings.lua and lib/hud/files.lua;
-- the wiring stays here, where the config, fonts, renderer, anchors and
-- updater are all in scope.
-- =========================================================================

-- Forward-declared: created further down, used by OnInitialize's callback.
local settingsFrame
local windows
local app

-- Every glyph the menu draws: the atlas bakes exactly these (anything else is
-- ImGui's '?').
local MENU_ICONS = {
    -- window and tabs
    "GEAR", "LIST", "MAP_PIN", "DISPLAY", "SERVER", "FOLDER_OPEN",
    "KEYBOARD", "SLIDERS",
    -- element list
    "HEART", "SHIELD", "PERSON_RUNNING", "CAR", "MASK_SNORKEL", "GUN",
    -- on-screen text editor
    "ALIGN_LEFT", "ALIGN_CENTER", "ALIGN_RIGHT",
    -- header card and footer
    "CIRCLE_CHECK", "CIRCLE_XMARK", "FLOPPY_DISK", "ARROW_ROTATE_LEFT", "XMARK",
}

local function icon(name)
    return (fa and fa[name]) or '?'
end

-- Published for akacross.scale and akacross.window. Defaulted: the native can
-- return nil (the host tests, or before the device is up).
local sx, sy = getScreenResolution()
sx = tonumber(sx) or 1280
sy = tonumber(sy) or 720
screenRes = imgui.ImVec2(sx, sy)

-- ---------------------------------------------------------------------------
-- Keybinds
-- ---------------------------------------------------------------------------
-- Registered in a set of their own (cdata; see Config.loadSettings).
Keybinds = {
    Menu = {Toggle = new.bool(true), Keys = {VK_MENU, VK_J}, Types = {'KeyDown', 'KeyPressed'}},
    Toggle = {Toggle = new.bool(false), Keys = {}, Types = {}},
}

local KEYBIND_ROWS = {
    {key = 'Menu', label = 'Open Settings', trigger = 'KeyPressed',
     desc = 'Shows or hides this window. Defaults to ALT + J.'},
    {key = 'Toggle', label = 'Toggle HUD', trigger = 'KeyPressed',
     desc = 'Switches the whole HUD on and off. Unbound by default.'},
}

-- Made before the config loads, so it holds the shipped chords; `menu` is the
-- Menu bind's action (akacross.hotkeys).
bindSet = hotkeysM.set{binds = Keybinds, rows = KEYBIND_ROWS, menu = menu.settings, log = log}

-- ---------------------------------------------------------------------------
-- UI scale
-- ---------------------------------------------------------------------------
-- The menu scales with FontGlobalScale rather than a re-bake: draw_imgui owns
-- this state's atlas, append-only, so Fonts:Clear() is not available. It
-- leaves the HUD alone - draw_imgui draws with an explicit size, which
-- FontGlobalScale does not touch - so the Interface tab offers one scale.
local uiScale = new.float[1](1.0)

-- The shared UI half (akacross.app) with no atlas of its own (fonts = false).
-- The cursor is wired from OnInitialize (deferCursor): the host suite has no
-- lua_thread for akacross.cursor's worker.
app = appM.new{
    imgui = imgui, scale = scaleM, style = styleM, window = windowM, cursor = cursorM,
    notification = notification,
    name = scriptName, label = shortName:upper(), log = log,
    alive = function() return not terminating end,
    accent = ACCENT, accentDim = ACCENT_DIM, uiScale = uiScale,
    screenRes = screenRes,
    fonts = false,
    titleBar = function(name, title)
        local e = windows and windows:get(name)
        if not e then return end
        local h = e.titlebarHeight and e.titlebarHeight[0]
        styleM.titleBar{
            title = title,
            color = app.titlebarFill,
            -- the drag zone's height too
            scaledHeight = (h and h > 0) and h or nil,
            onClose = function() e.open[0] = false end,
            -- hud bakes the fAwesome6 range, so the real glyph.
            closeIcon = icon('XMARK'),
        }
    end,
    -- Merged into mimgui's face at that face's size (app:facePx), so they
    -- scale with the text.
    onInit = function(a) loadFontAwesome6Icons(MENU_ICONS, a:facePx(14)) end,
    onScale = function() settings.uiScale = uiScale[0] end,
    deferCursor = true,
    guards = {spawned = false, playing = false},
    cursorLog = log.scope('cursor').line,
    -- `input` lets ImGui receive input; `lock = false` keeps the player free.
    onWire = function()
        cursorM.register('hud:textEditor', {
            condition = function() return textEditor and textEditor:standalone() end,
            cursor = true, input = true, lock = false,
        })
    end,
}
windows = app.windows

-- ---------------------------------------------------------------------------
-- Module wiring
-- ---------------------------------------------------------------------------
-- Everything the tab modules need, handed over explicitly. `hud` and
-- `settings` are mutated in place by the config layer, never replaced, so the
-- references stay valid across a reload or reset.
local function enabledCount()
    local n = 0
    for key, cfg in pairs(hud.elements) do
        local spec = Spec.byKey[key]
        if spec then
            local parts = Spec.parts[spec.kind]
            for p = 1, #parts do
                local part = cfg[parts[p].name]
                if part and part.enabled then n = n + 1 end
            end
        end
    end
    return n
end

hudSettingsM.setup{
    editTextOnScreen = function() textEditor:open() end,
    Spec = Spec,
    hud = hud,
    settings = settings,
    drawM = drawM,
    icon = icon,
    uiScale = uiScale,
    createFont = function(element, part) return createFont(element, part) end,
    srvTextDraws = function(id) return hudServerM.apply(id) end,
    -- The Server tab edits any server's rows, defaulting to the detected one.
    servers = function() return hudServerM.ORDER end,
    activeServer = function() return hudServerM.activeId() end,
    displayHud = function(on) return displayHud(on) end,
    toggleAnchorMove = function(anchor) return toggleAnchorMove(anchor) end,
    isAnchorMoving = function(anchor) return isAnchorMoving(anchor) end,
    activeRenderer = function() return drawM.backend() end,
    enabledCount = enabledCount,
    onScaleChanged = function() app:requestScale() end,
}

hudFilesM.setup{
    settings = settings,
    configsDir = configsDir,
    scanConfigs = function() scanGameFolder(getPath("configs"), configsDir) end,
    matchConfigFiles = function(f) return matchConfigFiles(f) end,
    -- `fromCurrent`: these settings or the shipped defaults (never the defaults
    -- table itself, which cjc would attach __call to).
    saveHudAs = function(file, fromCurrent)
        Config.saveHudAs(file, fromCurrent and hud or hud_defaultSettings)
    end,
    openConfig = function(name)
        settings.JsonFile = name
        Config.loadHud()
        initializeHud()
        hudSettingsM.resetSelection()
    end,
    renameConfig = function(name)
        local dir = getPath("configs")
        os.rename(dir .. settings.JsonFile, dir .. name)
        settings.JsonFile = name
    end,
    deleteConfig = function()
        os.remove(getPath("configs") .. settings.JsonFile)
        settings.JsonFile = settings_defaultSettings.JsonFile
        Config.loadHud()
        initializeHud()
        hudSettingsM.resetSelection()
    end,
}

-- ---------------------------------------------------------------------------
-- The tab bar
-- ---------------------------------------------------------------------------
-- `pad = false`: the tab draws its own children (the Elements split; a
-- wrapping child would add a second scrollbar).
local TABS = {
    {id = 'elem',  label = 'Elements',  icon = 'LIST',        draw = hudSettingsM.renderElements, split = true},
    {id = 'anch',  label = 'Anchors',   icon = 'MAP_PIN',     draw = hudSettingsM.renderAnchors},
    {id = 'rend',  label = 'Renderer',  icon = 'DISPLAY',     draw = hudSettingsM.renderRenderer},
    {id = 'srv',   label = 'Server',    icon = 'SERVER',      draw = hudSettingsM.renderServer},
    {id = 'files', label = 'Files',     icon = 'FOLDER_OPEN', draw = hudFilesM.renderFiles},
    {id = 'keys',  label = 'Keybinds',  icon = 'KEYBOARD',
     draw = function() bindSet:render() end},
    {id = 'iface', label = 'Interface', icon = 'SLIDERS',  draw = hudSettingsM.renderInterface},
    {id = 'upd',   label = 'Updates',   icon = 'DOWNLOAD', draw = function() updateUiM.tab(release) end},
}

-- Built once.
for i = 1, #TABS do
    TABS[i].caption = ('%s %s'):format(icon(TABS[i].icon), TABS[i].label)
end

-- ---------------------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------------------
local SETTINGS_DESIGN = {w = 760, h = 600}
local MENU_TITLE = ('%s %s Settings%s###hudSettings'):format(
    icon('GEAR'), scriptName:upperFirst(),
    (scriptVersion and scriptVersion ~= '') and (' - v' .. scriptVersion) or '')

-- The title's ### id keeps the window's identity across versions; the drawn
-- bar gets a copy without it (it prints what it is given).
local MENU_DISPLAY = MENU_TITLE:gsub('###.*$', '')

-- Built once.
local FOOTER_SAVE   = ('%s Save'):format(icon('FLOPPY_DISK'))
local FOOTER_RELOAD = ('%s Reload'):format(icon('ARROW_ROTATE_LEFT'))
local FOOTER_RESET  = 'Reset to defaults'
local FOOTER_CLOSE  = ('%s Close'):format(icon('XMARK'))

--- Height for a tab body: measured (akacross.style).
local bodySize = styleM.tabBodySize

-- Window placement lives in settings.json: it must survive switching HUD files.
local settingsPos = imgui.ImVec2(sx / 2, sy / 2)

-- Record where the user left the window. Global: onScriptTerminate is above.
-- Without `force` (the close hook's) it does nothing for a window never opened,
-- keeping the -1 sentinel rather than a stale centred position.
function saveMenuPlacement(force)
    if not (force or menu.settings[0]) then return end
    settings.windowX, settings.windowY = settingsPos.x, settingsPos.y
end

local drawFails = 0

windows:add(MENU_TITLE, {
    open = menu.settings,
    pos = settingsPos,
    pivot = imgui.ImVec2(0.5, 0.5),
    size = imgui.ImVec2(SETTINGS_DESIGN.w, SETTINGS_DESIGN.h),
    -- NoTitleBar: the window takes the registry's drawn bar.
    flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse
        + imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
    title = function() return MENU_DISPLAY end,
    borderSize = new.float(1),
    dragging = new.bool(true),
    titlebarHeight = new.int(30),
    overlay = new.bool(false),
    role = windowM.ROLE_WINDOW,
    allowCursor = new.bool(true),
    -- Closing (from any of four places) records the placement and drops the
    -- prompts.
    onClose = function()
        saveMenuPlacement(true)
        -- Except a pending update: the background check raised it, and closing
        -- the window is not an answer to it.
    end,
    sizer = function(size)
        size.x = scaleM.i(SETTINGS_DESIGN.w)
        size.y = scaleM.i(SETTINGS_DESIGN.h)
        scaleM.clampToScreen(size, 0.92)
    end,
    draw = function()
        -- The body runs in a pcall inside Begin/End, so an error never skips
        -- the EndTabBar/EndChild that balance it; reports are bounded.
        local ok, err = pcall(function()
            hudSettingsM.renderHeader()
            updateUiM.banner(release)

            if imgui.BeginTabBar('##hudTabs') then
                for i = 1, #TABS do
                    local tab = TABS[i]
                    if imgui.BeginTabItem(tab.caption) then
                        -- The Elements tab gets the height directly (it draws
                        -- its own two children).
                        if tab.split then
                            tab.draw(bodySize())
                        else
                            if imgui.BeginChild('##hudBody_' .. tab.id, bodySize()) then
                                tab.draw()
                            end
                            imgui.EndChild()
                        end
                        imgui.EndTabItem()
                    end
                end
                imgui.EndTabBar()
            end
        end)
        if not ok then
            drawFails = drawFails + 1
            if drawFails <= 3 then
                log.error("settings window error: %s", tostring(err))
            end
        end

        -- Footer outside every child, so it cannot be scrolled away from.
        imgui.Separator()
        if imgui.Button(FOOTER_SAVE) then
            Config.saveHud()
            Config.saveSettings()
            notification.Notification(scriptName, 'Settings saved.', 'success', 5.0)
        end
        hudWidgetsM.tooltip('Write the HUD configuration and the settings file.')

        imgui.SameLine()
        if imgui.Button(FOOTER_RELOAD) then
            Config.loadHud()
            initializeHud()
            hudSettingsM.resetSelection()
            notification.Notification(scriptName, 'Configuration reloaded.', 'info', 5.0)
        end
        hudWidgetsM.tooltip('Re-read the configuration file, discarding unsaved changes.')

        imgui.SameLine()
        if imgui.Button(FOOTER_RESET) then
            Config.resetHud()
            initializeHud()
            bindSet:reset()   -- cjc cannot reset binds; the set restores its own
            hudSettingsM.resetSelection()
            hudSettingsM.resync()
            notification.Notification(scriptName, 'Configuration reset to defaults.', 'warn', 6.0)
        end
        hudWidgetsM.tooltip('Restore the shipped defaults. This does not save.')

        imgui.SameLine()
        if imgui.Button(FOOTER_CLOSE) then menu.settings[0] = false end

        -- The prompts, last and inside this window: a popup opened outside its
        -- window never appears.
        hudFilesM.renderModal()
    end,
})

windows:buildSizes()
scaleM.onRebuild(function() windows:buildSizes() end)

-- Seed the window from settings.json, from main() once the config is read
-- (this section runs at load, on defaults).
function applyMenuSettings()
    uiScale[0] = tonumber(settings.uiScale) or 1.0
    hudSettingsM.resync()

    local x, y = tonumber(settings.windowX), tonumber(settings.windowY)
    if x and y and x >= 0 and y >= 0 then
        settingsPos.x, settingsPos.y = x, y
    end
    -- Reclamps too, so a position saved at a larger resolution comes back.
    windows:buildSizes()

    -- A file in which every bind is empty (an early keybinds.json) gets the
    -- shipped chords back; one cleared by hand is left alone (akacross.hotkeys).
    bindSet:repair(cfg, 'keybinds')
end

-- Drawn while the menu, the text editor or a toast is up.
-- The release (akacross.updater): check, offer, /hud update, the update window
-- and the "updated from X" notice. Beta is a second channel; the icons ignore
-- it (see fetchUrls).
release = updaterM.release{
    label = 'HUD', mod = MOD_ID, repo = REPO_URL, version = scriptVersion,
    scriptPath = scriptPath, command = '/hud', channels = {'main', 'beta'},
    log = log, say = formattedAddChatMessage,
    toast = function(text, kind) notification.Notification(scriptName, text, kind or 'info', 8.0) end,
    reload = function() thisScriptRef:reload() end,
    -- What settings.json kept before update.json existed, read once.
    legacy = function()
        return updaterM.readLegacy(getFile('settings'),
            {beta = 'beta', updateInProgress = 'updateInProgress', lastVersion = 'lastVersion'})
    end,
}

updateUiM.attach(release, app)
settingsFrame = app:start{
    active = function()
        return menu.settings[0] or (textEditor and textEditor:standalone()) or notification.HasActiveNotifications()
    end,
    beforeFrame = function() hudFilesM.scanIfDue() end,
    afterWindows = function() if textEditor then textEditor:render() end end,
}

-- ---------------------------------------------------------------------------
-- Keybind polling
-- ---------------------------------------------------------------------------
keyFunctions = {
    Toggle = function()
        hud.toggle = not hud.toggle
        formattedAddChatMessage(('HUD: %s'):format(hud.toggle and 'on' or 'off'), -1)
    end,
}

-- One font per text part, keyed "<element>.<part>". Each record keeps the
-- handle, its line height and the last value measured, so an unchanged value
-- is not re-measured and a changed font forgets its old measurement.
local fontSlots = {}

local function fontKey(element, part) return element .. '.' .. part end

local function fontRecord(key)
    local rec = fontSlots[key]
    if not rec then
        rec = {font = nil, spec = nil, gen = -1, height = 0, value = nil, text = '', width = 0}
        fontSlots[key] = rec
    end
    return rec
end

-- (Re)build one part's font. render.swap acquires before releasing, so an edit
-- that changes nothing costs nothing (the menu calls this per keystroke).
function createFont(element, part)
    local cfg = hud.elements[element]
    local partCfg = cfg and cfg[part]
    if not partCfg or not partCfg.font then return nil end
    if not renderM then return nil end

    local flags = renderM.flags(partCfg.flags)
    local spec = partCfg.font .. '\0' .. tostring(partCfg.size) .. '\0' .. flags

    local rec = fontRecord(fontKey(element, part))
    -- The generation as well as the spec: an ImGui face gets its glyphs a frame
    -- or two after it is asked for, and the generation says so.
    local gen = drawM.generation()
    if rec.font and rec.spec == spec and rec.gen == gen then return rec.font end

    rec.font = drawM.swapFont(rec.font, partCfg.font, partCfg.size, flags)
    rec.spec = rec.font and spec or nil
    rec.gen = gen
    rec.height = drawM.height(rec.font)
    -- The width was measured in the old face.
    rec.value, rec.text, rec.width = nil, '', 0
    return rec.font
end

--- Every text part every element declares. createFont allocates only for a
--- changed spec.
function loadFonts()
    local list = Spec.list
    for i = 1, #list do
        local spec = list[i]
        local parts = Spec.parts[spec.kind]
        for p = 1, #parts do
            if parts[p].text then createFont(spec.key, parts[p].name) end
        end
    end
end

-- metrics(element, part, value) -> text, width, height, alignOffset. The string
-- form of `value` is cached with its width; alignment is read live.
local function fontMetrics(element, part, value)
    local rec = fontSlots[fontKey(element, part)]
    if not rec or not rec.font then return '', 0, 0, 0 end

    if rec.value ~= value then
        rec.value = value
        rec.text = type(value) == 'string' and value or tostring(value)
        -- The raw string: drawM.measure strips tags the way the backend draws.
        rec.width = drawM.measure(rec.font, rec.text)
    end

    local partCfg = hud.elements[element][part]
    local factor = renderM.ALIGN[partCfg.align] or 0
    return rec.text, rec.width, rec.height, rec.width * factor
end

function renderFont(x, y, element, part, value, color)
    local rec = fontSlots[fontKey(element, part)]
    if not rec or not rec.font then return end
    local text, _, _, offset = fontMetrics(element, part, value)
    drawM.text(rec.font, text, x - offset, y, color)
end

function loadTextures()
    -- the atlas first: with it, none of the per-file textures are needed
    if assets.weapAtlas == nil and drawM.can and drawM.can('atlas') then
        local ddsPath = getPath("resources") .. "weapons.dds"
        local pngPath = getPath("resources") .. "weapons.png"
        local atlasPath = doesFileExist(ddsPath) and ddsPath
            or (doesFileExist(pngPath) and pngPath or nil)
        if atlasPath then
            assets.weapAtlas = drawM.loadTexture(atlasPath)
            if assets.weapAtlas then return end
        end
    elseif assets.weapAtlas then
        return
    end

    -- No atlas: one texture per icon, the .dds preferred.
    assets.weapTextures = assets.weapTextures or {}
    for i = 0, 48 do
        if not assets.weapTextures[i] then
            local dds = string.format("%s%d.dds", getPath("icons"), i)
            local png = string.format("%s%d.png", getPath("icons"), i)
            local path = doesFileExist(dds) and dds or (doesFileExist(png) and png or nil)
            if path then assets.weapTextures[i] = drawM.loadTexture(path) end
        end
    end
end

-- /hud render: what is drawing and what it made of the configuration - detail
-- to moonloader.log, a summary to chat. A slot with no font is named beside
-- the family asked for.
function renderReport()
    local lines = drawM.report()

    local missing, total = 0, 0
    local list = Spec.list
    for i = 1, #list do
        local spec = list[i]
        local parts = Spec.parts[spec.kind]
        for p = 1, #parts do
            if parts[p].text then
                total = total + 1
                local cfg = hud.elements[spec.key]
                local partCfg = cfg and cfg[parts[p].name]
                local rec = fontSlots[fontKey(spec.key, parts[p].name)]
                local has = rec and rec.font ~= nil
                if not has then missing = missing + 1 end
                lines[#lines + 1] = ('  %-14s %-6s %-12s %2spx  %s'):format(
                    spec.key, parts[p].name,
                    partCfg and tostring(partCfg.font) or '?',
                    partCfg and tostring(partCfg.size) or '?',
                    has and ('h=' .. tostring(rec.height)) or 'NO FONT')
            end
        end
    end

    -- The same string measured per face: a width far off the config size is
    -- a substituted typeface.
    local SAMPLE = 'ABCabc0123'
    local seen = {}
    lines[#lines + 1] = ('metrics for %q:'):format(SAMPLE)
    for i = 1, #list do
        local spec = list[i]
        local parts = Spec.parts[spec.kind]
        for p = 1, #parts do
            if parts[p].text then
                local cfg = hud.elements[spec.key]
                local partCfg = cfg and cfg[parts[p].name]
                if partCfg and partCfg.font then
                    local flags = renderM.flags(partCfg.flags)
                    local key = partCfg.font .. '\0' .. tostring(partCfg.size) .. '\0' .. flags
                    if not seen[key] then
                        seen[key] = true

                        -- What is drawing now.
                        local live = drawM.acquireFont(partCfg.font, partCfg.size, flags)
                        local liveW = live and drawM.measure(live, SAMPLE) or 0
                        local liveH = live and drawM.height(live) or 0
                        if live then drawM.releaseFont(live) end

                        lines[#lines + 1] = ('  %-12s %2spx flags %-2d  %s %5.1fx%-5.1f')
                            :format(tostring(partCfg.font), tostring(partCfg.size), flags,
                                    drawM.backend(), liveW, liveH)
                    end
                end
            end
        end
    end

    print('---- hud render report ----')    -- print: /hud render's output, to moonloader.log
    for i = 1, #lines do print(lines[i]) end  -- print: /hud render's output
    print('---------------------------')    -- print: /hud render's output

    formattedAddChatMessage(('renderer: %s   rounding: %s')
        :format(drawM.backend(), tostring(hud.rounding or 0)), -1)
    if missing > 0 then
        formattedAddChatMessage(('%d of %d text parts have NO FONT - see moonloader.log')
            :format(missing, total), -1)
    else
        formattedAddChatMessage(('all %d text parts have a font; detail in moonloader.log')
            :format(total), -1)
    end
end

--- Hand every texture back and forget them, so loadTextures() rebuilds.
local function releaseTextures()
    if assets.weapAtlas then
        drawM.releaseTexture(assets.weapAtlas)
        assets.weapAtlas = nil
    end
    local textures = assets.weapTextures
    if not textures then return end
    for i = 0, 48 do
        if textures[i] then
            drawM.releaseTexture(textures[i])
            textures[i] = nil
        end
    end
    assets.weapTextures = nil
end

--- The same for the font slots. createFont() rebuilds each one on demand.
local function releaseFonts()
    for _, rec in pairs(fontSlots) do
        if rec.font then drawM.releaseFont(rec.font) end
        rec.font, rec.spec, rec.height = nil, nil, 0
        rec.value, rec.text, rec.width = nil, '', 0
    end
end

-- What the HUD shows - the value tables and their readers - is hud.values.
hudValuesM.setup{hud = hud, assets = assets, server = hudServerM, placing = placingHud,
    fps = function() return fps end, ped = ped}

-- Move Functions: one loop over the same part list the renderer walks; each
-- part's box is its own rectangle, and the drag writes back what was hit.
-- What each text part is showing, which its hit box has to measure.
local function textPartValue(key, cfg, partName)
    if partName == 'ammo' then return weaponValues[2] end
    if partName == 'name' and key == 'weapon' then return weaponValues[3] end
    if cfg.bar then return BAR_VALUES[key][1] end
    if key == 'money' then return moneyWantedValues[2] end
    return miscValues[MISC_INDEX[key]]
end

--- A part's screen rectangle, with the alignment offset folded into its left.
local function partHitBox(key, cfg, partName, isText)
    local part = cfg[partName]
    if not part then return nil end
    local x, y = partPosition(part)

    if isText then
        local _, width, height, align = fontMetrics(key, partName, textPartValue(key, cfg, partName) or "")
        if width <= 0 then return nil end
        return x - align, y, width, height, align
    end

    if partName == 'stars' then
        -- The stars grow with the wanted level, so the box does too.
        local count = moneyWantedValues[1] or 0
        return x, y, part.sizex + (part.sizex + part.spacing) * count, part.sizey, 0
    end
    return x, y, part.sizex, part.sizey, 0
end

-- The HUD's elements follow the layout edit (editable: every Interface tab
-- offers it, and the pointer stays up).
windowM.addEditable()
local dragging = nil        -- {apply = function(x, y)}
local movingAnchor = nil    -- an anchor following the cursor until the next click

local editorAccent = imgui.ImVec4(ACCENT[1], ACCENT[2], ACCENT[3], 1)
textEditor = hudEditorM.new{
    Spec = Spec, hud = hud, defaults = hud_defaultSettings,
    partPosition = partPosition, partHitBox = partHitBox, textPartValue = textPartValue,
    createFont = function(element, part) return createFont(element, part) end,
    settingsOpen = function() return menu.settings[0] end,
    setSettingsOpen = function(open) menu.settings[0] = open end,
    beforeOpen = function() dragging, movingAnchor = nil, nil end,
    accent = function() return editorAccent end,
    scale = scaleM.f,
    icon = function(name) local glyph = icon(name); return glyph ~= '?' and glyph or nil end,
    log = log.scope('textEditor').warn,
}
-- Registered after the Settings closer: the editor gets first refusal.
windowM.addEscape(function() return textEditor:escapeArmed() end,
                  function() textEditor:escape() end)
windowM.addContent(function() return textEditor:standalone() and windowM.LAYER_WINDOW or nil end)

--- Put an anchor into follow-the-cursor mode, or take it back out and undo.
function toggleAnchorMove(anchor)
    if movingAnchor and movingAnchor ~= anchor then return false end
    if movingAnchor == anchor then
        anchor.x, anchor.y = assets.tempPos.x, assets.tempPos.y
        movingAnchor = nil
        return false
    end
    assets.tempPos.x, assets.tempPos.y = anchor.x, anchor.y
    movingAnchor = anchor
    return true
end

function isAnchorMoving(anchor)
    return movingAnchor == anchor
end

-- For the draw pass above, which is defined before these locals exist.
function anyAnchorMoving()
    return movingAnchor ~= nil
end

-- While the layout is edited, enabled parts get the edit's amber outline.
local EDIT_LINE = 0xFFF2B82E
-- A switched-off part, drawn while placing, is outlined in grey.
local EDIT_LINE_HIDDEN = 0xA0B4B4BA
-- Every outline as last drawn: x, y, w, h in a row.
local editRects, editRectCount = {}, 0
function hudEditOutlines()
    local n = 0
    local list = Spec.list
    for i = 1, #list do
        local spec = list[i]
        local cfg = hud.elements[spec.key]
        local parts = Spec.parts[spec.kind]
        for p = 1, #parts do
            local partName, isText = parts[p].name, parts[p].text
            local part = cfg and cfg[partName]
            -- switched-off parts too: they are drawn while placing
            if part then
                local x, y, w, h = partHitBox(spec.key, cfg, partName, isText)
                if x and w and w > 0 and h and h > 0 then
                    local line = part.enabled and EDIT_LINE or EDIT_LINE_HIDDEN
                    drawM.box(x - 2, y - 2, w + 4, 2, line)
                    drawM.box(x - 2, y + h, w + 4, 2, line)
                    drawM.box(x - 2, y - 2, 2, h + 4, line)
                    drawM.box(x + w, y - 2, 2, h + 4, line)
                    editRects[n + 1], editRects[n + 2], editRects[n + 3], editRects[n + 4] = x, y, w, h
                    n = n + 4
                end
            end
        end
    end
    editRectCount = n
end

-- How near an outline or anchor (px) the pointer brings back every pass.
local EDIT_NEAR = 16
--- While the layout is edited: a drag, or the pointer by something it can grab.
function hudEditBusy()
    if dragging then return true end
    local mx, my = getCursorPos()
    for i = 1, editRectCount, 4 do
        local x, y = editRects[i], editRects[i + 1]
        if mx >= x - EDIT_NEAR and mx <= x + editRects[i + 2] + EDIT_NEAR
           and my >= y - EDIT_NEAR and my <= y + editRects[i + 3] + EDIT_NEAR then
            return true
        end
    end
    local anchors = hud.anchors
    for i = 1, #anchors do
        local a = anchors[i]
        if mx >= a.x - EDIT_NEAR and mx <= a.x + ANCHOR_HANDLE + EDIT_NEAR
           and my >= a.y - EDIT_NEAR and my <= a.y + ANCHOR_HANDLE + EDIT_NEAR then
            return true
        end
    end
    return false
end

function hudMove()
    local mx, my = getCursorPos()
    local pressed = isKeyJustPressed(VK_LBUTTON)

    -- An anchor in move mode (the Anchors tab's button) follows the cursor until
    -- a click drops it.
    if movingAnchor then
        if not menu.settings[0] then movingAnchor = nil; return end
        if pressed then
            movingAnchor = nil
        else
            movingAnchor.x, movingAnchor.y = mx, my
        end
        return
    end

    if not windowM.editing() then
        dragging = nil
        return
    end

    if dragging then
        if wasKeyReleased(VK_LBUTTON) then
            dragging = nil
        else
            dragging.apply(mx, my)
        end
        return
    end

    if not pressed then return end

    local function grab(boxX, boxY, apply)
        local dx, dy = mx - boxX, my - boxY
        dragging = {apply = function(px, py) apply(px - dx, py - dy) end}
    end

    -- The anchor handles are drawn on top of everything, so they are hit first.
    local anchors = hud.anchors
    for i = 1, #anchors do
        local anchor = anchors[i]
        if mx >= anchor.x and mx <= anchor.x + ANCHOR_HANDLE
           and my >= anchor.y and my <= anchor.y + ANCHOR_HANDLE then
            grab(anchor.x, anchor.y, function(x, y) anchor.x, anchor.y = x, y end)
            return
        end
    end

    -- Reverse draw order: the part on top is the one grabbed.
    local list = Spec.list
    for i = #list, 1, -1 do
        local spec = list[i]
        local cfg = hud.elements[spec.key]
        local parts = Spec.parts[spec.kind]
        for p = #parts, 1, -1 do
            local partName, isText = parts[p].name, parts[p].text
            local part = cfg and cfg[partName]
            -- A switched-off part is drawn while placing, so it can be grabbed.
            if part then
                local boxX, boxY, width, height, align = partHitBox(spec.key, cfg, partName, isText)
                if boxX and mx >= boxX and mx <= boxX + width
                   and my >= boxY and my <= boxY + height then
                    grab(boxX, boxY, function(x, y)
                        local anchor = hud.anchors[part.anchor] or hud.anchors[1]
                        part.offx = x + align - anchor.x
                        part.offy = y - anchor.y
                    end)
                    return
                end
            end
        end
    end
end

--- The asset fetcher (the batch downloader), under the name its callers use.
function downloadFiles(files, onComplete)
    return updaterM.fetch(files, onComplete)
end

-- Generate Icon Urls
function generateIconUrls()
    local files = {}
    for i = 0, 48 do
        if i < 19 or i > 21 then
            -- DXT5 first; the PNG is the fallback.
            local target = string.format("%s%d.dds", getPath("icons"), i)
            if doesFileExist(target) or doesFileExist(string.format("%s%d.png", getPath("icons"), i)) then
                target = nil
            end
            if target then
                table.insert(files, {
                    url = string.format("%s%d.dds", fetchUrls("icons"), i),
                    path = target,
                    replace = false
                })
            end
        end
    end
    return files
end

-- Utility Functions

function filesExist(tables, filePath, fileName)
    for _, entry in ipairs(tables) do
        if entry.Path == filePath and entry.File == fileName then
            return true
        end
    end
    return false
end

function scanGameFolder(path, tables)
    local existingFiles = {}
    for file in lfs.dir(path) do
        if file ~= "." and file ~= ".." then
            local file_extension = string.match(file, "([^\\%.]+)$")
            if file_extension then
                existingFiles[file] = true
                if not filesExist(tables, path, file) then
                    table.insert(tables, {Path = path, File = file})
                end
            end
        end
    end

    for i = #tables, 1, -1 do
        local entry = tables[i]
        if entry.Path == path and not existingFiles[entry.File] then
            table.remove(tables, i)
        end
    end
end

function matchConfigFiles(f)
    local ext = f:match("%.([^%.]+)$")
    return ext and configExtensions[ext:lower()] or false
end


function loadFontAwesome6Icons(iconList, fontSize)
    local config = imgui.ImFontConfig()
    config.MergeMode = true
    config.PixelSnapH = true
    config.GlyphMinAdvanceX = fontSize   -- one width for every icon, at the size they are baked
    local builder = imgui.ImFontGlyphRangesBuilder()
    
    for _, icon in ipairs(iconList) do
        builder:AddText(fa(icon))
    end
    
    local glyphRanges = imgui.ImVector_ImWchar()
    builder:BuildRanges(glyphRanges)
    imgui.GetIO().Fonts:AddFontFromMemoryCompressedBase85TTF(fa.get_font_data_base85("solid"), fontSize, config, glyphRanges[0].Data)
end
