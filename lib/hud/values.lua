-- SPDX-License-Identifier: GPL-3.0-or-later
--[[
    hud.values - what the HUD shows, read once per update-thread tick: the
    player's (or the spectated player's) health, armour, sprint, breath,
    weapon, money and wanted level, the vehicle, and the text rows (name,
    time, ping, FPS, direction, zone, turf, speed, vehicle name, badge) - or
    sample values while the HUD is being placed. The value tables are made
    once and only written in place, so the entry aliases them.

        setup{hud, assets, server, placing, fps, ped}
            hud      the entry's live config table (mutated, never replaced)
            assets   the entry's asset table (maxVehHPIds)
            server   hud.server (health pool, turf colour, re-apply)
            placing  -> whether the HUD is being placed
            fps      -> the update thread's frame count
            ped      the player's ped
        update() -> bool    one tick; whether anything changed
        reset()             every value back to nil (the HUD switched off)
        healthValues, armorValues, sprintValues, vehicleValues, weaponValues,
        breathValues, moneyWantedValues, miscValues, spectateData
        updatePlayerInfo, updateBadgeTextAndColor   (host-test seams)
]]

local M = { _VERSION = '0.1.0' }

local playerM = require('akacross.player')
local badgesM = require('akacross.badges')
local colorsM = require('akacross.colors')
local weapons = require('game.weapons')
local formatNumber = require('akacross.functions').formatNumber
local okR, rpM = pcall(require, 'akacross.rp')
if not okR then rpM = nil end

local ctx = {placing = function() return false end, fps = function() return 0 end}
local hud, assets

function M.setup(o)
    hud = assert(o.hud, 'hud.values.setup: hud is required')
    assets = assert(o.assets, 'hud.values.setup: assets is required')
    ctx.server = assert(o.server, 'hud.values.setup: server (hud.server) is required')
    ctx.placing = o.placing or ctx.placing
    ctx.fps = o.fps or ctx.fps
    ctx.ped = o.ped
    return M
end

-- The value tables the renderers draw from: one table each, written in place.
local healthValues = {nil}
local armorValues = {nil}
local sprintValues = {nil}
local vehicleValues = {nil}
local weaponValues = {nil, nil, nil}
local breathValues = {nil}
local moneyWantedValues = {nil, nil}
local miscValues = {nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil}
M.healthValues, M.armorValues, M.sprintValues, M.vehicleValues = healthValues, armorValues, sprintValues, vehicleValues
M.weaponValues, M.breathValues, M.moneyWantedValues, M.miscValues = weaponValues, breathValues, moneyWantedValues, miscValues

-- Whom the HUD follows: the spectate events write these two fields.
local spectateData = {
    id = -1,
    state = false
}
M.spectateData = spectateData

--- table.contains, local: this module must not depend on akacross.functions
--- being loaded into its environment first.
local function contains(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

local function formatedMoney(n)
    return string.format("%s%s", hud.elements.money.dollar and '$' or '', hud.elements.money.comma and formatNumber(n) or n)
end

local function formatedAmmo(ammo, clip)
    return string.format("%s", hud.elements.weapon.splitAmmo and (string.format("%d-%d", ammo - clip, clip)) or clip)
end

local function formatedFps(fps)
    return string.format("%s%d", hud.elements.fps.showLabel and 'FPS: ' or '', fps)
end

local function formatedPing(ping)
    return string.format("%s%d", hud.elements.ping.showLabel and 'Ping: ' or '', ping)
end

local function formatedLocalTime()
    return os.date(hud.elements.localTime.twelveHour and '%I:%M:%S' or '%H:%M:%S')
end

local function formatedZone(handle)
    local zoneName, subZoneName = playerM.zoneOf(handle)
    return subZoneName and string.format("%s (%s)", zoneName, subZoneName) or zoneName
end

local function formatedTurf()
    return getActiveInterior() == 0 and getGxtText("turfText") or nil
end

local function formatedNickName(id)
    return string.format("%s (%d)", sampGetPlayerNickname(id), id)
end

local function updateValue(table, index, newValue)
    if table[index] ~= newValue or (newValue == nil and table[index] ~= nil) then
        table[index] = newValue
        return true
    end
    return false
end

local function updateVehicleInfo(id)
    local updated = false
    if isCharInAnyCar(id) then
        local vehid = storeCarCharIsInNoSave(id)
        local model = getCarModel(vehid)
        local vehhp = getCarHealth(vehid)
        local carName = getVehicleName(model)
        local speed = string.format("%d %s", playerM.convertSpeed(getCarSpeed(vehid), hud.elements.speed.mph), hud.elements.speed.mph and "MPH" or "KMH")
        local maxvalue = (contains(assets.maxVehHPIds, model) and hud.elements.vehicle.bigVehicles) and 2500 or 1000

        updated = updateValue(vehicleValues, 1, vehhp) or updated
        updated = updateValue(miscValues, 9, speed) or updated
        updated = updateValue(miscValues, 10, carName) or updated

        if hud.elements.vehicle.max ~= maxvalue then
            hud.elements.vehicle.max = maxvalue
            updated = true
        end
    else
        updated = updateValue(vehicleValues, 1, hud.elements.vehicle.stayOn and 0 or nil) or updated
        updated = updateValue(miscValues, 9, nil) or updated
        updated = updateValue(miscValues, 10, nil) or updated
    end
    return updated
end


-- The faction badge from the player's colour, through akacross.badges for the
-- live server: an unknown server (or Unity, uncaptured) draws none rather than
-- a confident wrong one. The text takes the matched entry's canonical colour.
local function updateBadgeTextAndColor(color)
    local profile = rpM and rpM.profileId and rpM.profileId() or nil
    local label, rgb = badgesM.lookup(profile, color)
    if not label then
        return updateValue(miscValues, 11, nil)
    end

    -- Config ARGB from the map's RGB: changeAlpha takes a packed colour and
    -- returns the signed 32-bit form the config holds.
    local argb = colorsM.changeAlpha(rgb, 255, 'ARGB')
    if hud.elements.badge.text.color ~= argb or miscValues[11] ~= label then
        hud.elements.badge.text.color = argb
        updateValue(miscValues, 11, label)
        return true
    end
    return false
end


local function updatePlayerInfo(id, handle, isSpec)
    local hp = sampGetPlayerHealth(id)
    -- Not while spectating: another player's health arrives already reduced.
    if not isSpec then
        hp = ctx.server.health(hp)
    end

    local updated = false
    updated = updateValue(healthValues, 1, hp) or updated
    updated = updateValue(armorValues, 1, sampGetPlayerArmor(id)) or updated

    if isSpec then
        updated = updateValue(sprintValues, 1, nil) or updated
        updated = updateValue(breathValues, 1, nil) or updated
    else
        updated = updateValue(sprintValues, 1, playerM.sprintLevel()) or updated
        updated = updateValue(breathValues, 1, playerM.waterLevel()) or updated
    end

    local weap = getCurrentCharWeapon(handle)
    updated = updateValue(weaponValues, 1, weap) or updated
    updated = updateValue(weaponValues, 2, formatedAmmo(getAmmoInCharWeapon(handle, weap), playerM.ammoInClip(handle, weap))) or updated
    updated = updateValue(weaponValues, 3, weapons.get_name(weap)) or updated

    if isSpec then
        updated = updateValue(moneyWantedValues, 1, nil) or updated
        updated = updateValue(moneyWantedValues, 2, nil) or updated
    else
        updated = updateValue(moneyWantedValues, 1, playerM.wantedLevel()) or updated
        updated = updateValue(moneyWantedValues, 2, formatedMoney(getPlayerMoney())) or updated
    end

    local angle = playerM.direction(isSpec and getCharHeading(handle)
        or hud.elements.direction.useCamera and playerM.cameraHeading()
        or getCharHeading(handle))
    updated = updateValue(miscValues, 1, formatedNickName(id)) or updated
    updated = updateValue(miscValues, 2, formatedLocalTime()) or updated
    updated = updateValue(miscValues, 3, getGxtText("wwText")) or updated
    updated = updateValue(miscValues, 4, formatedPing(sampGetPlayerPing(id))) or updated
    updated = updateValue(miscValues, 5, formatedFps(ctx.fps())) or updated
    updated = updateValue(miscValues, 6, angle) or updated
    updated = updateValue(miscValues, 7, formatedZone(handle)) or updated
    updated = updateValue(miscValues, 8, formatedTurf()) or updated

    return updated
end

local function updateDemoValues(id)
    local demoValues = {
        healthValues = {50},
        armorValues = {50},
        sprintValues = {100},
        vehicleValues = {1000},
        breathValues = {100},
        weaponValues = {24, formatedAmmo(50000, 7), 'Desert Eagle'},
        moneyWantedValues = {6, formatedMoney(1000000)},
        miscValues = {
            'Player_Name',
            'Local-Time',
            'Server-Time',
            formatedPing(sampGetPlayerPing(id)),
            formatedFps(ctx.fps()),
            'Direction',
            'Location',
            'Turf',
            'Vehicle Speed',
            'Vehicle Name',
            'Badge'
        }
    }
    local updated = false
    for tableName, values in pairs(demoValues) do
        for i, value in ipairs(values) do
            if tableName == "healthValues" then
                updated = updateValue(healthValues, i, value) or updated
            elseif tableName == "armorValues" then
                updated = updateValue(armorValues, i, value) or updated
            elseif tableName == "sprintValues" then
                updated = updateValue(sprintValues, i, value) or updated
            elseif tableName == "vehicleValues" then
                updated = updateValue(vehicleValues, i, value) or updated
            elseif tableName == "breathValues" then
                updated = updateValue(breathValues, i, value) or updated
            elseif tableName == "weaponValues" then
                updated = updateValue(weaponValues, i, value) or updated
            elseif tableName == "moneyWantedValues" then
                updated = updateValue(moneyWantedValues, i, value) or updated
            elseif tableName == "miscValues" then
                updated = updateValue(miscValues, i, value) or updated
            end
        end
    end
    return updated
end

-- Whether the HUD was placed at the last tick: the server rows re-apply when it
-- changes (hud.server's rowShown).
local srvPlacing = false

--- One update-thread tick: read everything the HUD shows. -> changed anything?
function M.update()
    local ped = ctx.ped
    local res, id = sampGetPlayerIdByCharHandle(ped)
    if not res then
        return
    end

    local placing = ctx.placing() and true or false
    if placing ~= srvPlacing then
        srvPlacing = placing
        ctx.server.apply()
    end

    if ctx.placing() then
        return updateDemoValues(id)
    end

    local updated = false
    updated = ctx.server.updateTurfColor() or updated

    if spectateData.state and spectateData.id ~= -1 and sampIsPlayerConnected(spectateData.id) then
        local res, handle = sampGetCharHandleBySampPlayerId(spectateData.id)
        if res then
            updated = updatePlayerInfo(spectateData.id, handle, spectateData.state) or updated
            updated = updateVehicleInfo(handle) or updated
            updated = updateBadgeTextAndColor(sampGetPlayerColor(spectateData.id)) or updated
        end
    else
        updated = updatePlayerInfo(id, ped, false) or updated
        updated = updateVehicleInfo(ped) or updated
        updated = updateBadgeTextAndColor(sampGetPlayerColor(id)) or updated
    end

    return updated
end

--- Every value back to nil: the HUD was switched off.
function M.reset()
    for i = 1, #healthValues do
        healthValues[i] = nil
    end

    for i = 1, #armorValues do
        armorValues[i] = nil
    end

    for i = 1, #sprintValues do
        sprintValues[i] = nil
    end

    for i = 1, #vehicleValues do
        vehicleValues[i] = nil
    end

    for i = 1, #weaponValues do
        weaponValues[i] = nil
    end

    for i = 1, #breathValues do
        breathValues[i] = nil
    end

    for i = 1, #moneyWantedValues do
        moneyWantedValues[i] = nil
    end

    for i = 1, #miscValues do
        miscValues[i] = nil
    end
end

M.updatePlayerInfo = updatePlayerInfo
M.updateBadgeTextAndColor = updateBadgeTextAndColor

return M
