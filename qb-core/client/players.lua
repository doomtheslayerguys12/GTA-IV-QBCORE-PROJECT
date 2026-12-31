-- Map blips for the other players (client side).
-- Sends our position to the server and draws a blip for every other spawned player.
-- Players inside a bank interior show at that bank's street door.

local Cfg = (QBConfig.Players or {}).Blips or {}
if Cfg.enabled == false then return end

local blips = {}   -- [serverID] = { blip, x, y, z, name }
local mySid = nil

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

-- the map spot for a position: inside a bank branch -> its street door
local function mapSpot(x, y, z)
    local b = QBCore.BranchAt and QBCore.BranchAt(x, y, z)
    if b and b.door then return b.door.x, b.door.y, b.door.z end
    return x, y, z
end

local function removeBlip(sid)
    local e = blips[sid]
    if e and e.blip then pcall(Game.RemoveBlip, e.blip) end
    blips[sid] = nil
end

local function makeBlip(x, y, z, name)
    local blip = Game.AddBlipForCoord(x, y, z)
    if not blip then return nil end
    if Cfg.sprite then pcall(Game.ChangeBlipSprite, blip, Cfg.sprite) end
    if Cfg.colour then pcall(Game.ChangeBlipColour, blip, Cfg.colour) end
    if Cfg.scale then pcall(Game.ChangeBlipScale, blip, Cfg.scale) end
    pcall(Game.ChangeBlipNameFromAscii, blip, name)
    return blip
end

Events.Subscribe("qb-core:client:playerBlips", function(list)
    if type(list) ~= "table" then return end
    if not mySid then
        local ok, sid = pcall(Player.GetServerID, Game.GetPlayerId())
        if ok then mySid = sid end
    end
    local seen = {}
    for _, e in ipairs(list) do
        local sid, name, x, y, z = e[1], tostring(e[2] or "Player"), e[3], e[4], e[5]
        if sid ~= mySid and type(x) == "number" then
            seen[sid] = true
            local b = blips[sid]
            if b and b.name ~= name then removeBlip(sid); b = nil end
            if not b then
                local bx, by, bz = mapSpot(x, y, z)
                b = { blip = makeBlip(bx, by, bz, name), name = name }
                blips[sid] = b
            end
            b.x, b.y, b.z = x, y, z
        end
    end
    for sid in pairs(blips) do
        if not seen[sid] then removeBlip(sid) end
    end
end, true)

-- send our position
Thread.Create(function()
    while true do
        Thread.Pause(Cfg.interval or 2000)
        local ped = myPed()
        if ped and Game.DoesCharExist(ped) then
            local x, y, z = Game.GetCharCoordinates(ped)
            Events.CallRemote("qb-core:server:myPos", { x, y, z })
        end
    end
end)

-- move the blips: smoothly for players loaded nearby, otherwise to the last position the server sent
Thread.Create(function()
    while true do
        Thread.Pause(250)
        for sid, b in pairs(blips) do
            if b.blip then
                local x, y, z = b.x, b.y, b.z
                local ok, id = pcall(Player.GetIDFromServerID, sid)
                if ok and id and id >= 0 and Game.IsNetworkPlayerActive(id) then
                    local ped = Game.GetPlayerChar(id)
                    if ped and Game.DoesCharExist(ped) then x, y, z = Game.GetCharCoordinates(ped) end
                end
                x, y, z = mapSpot(x, y, z)
                pcall(Game.SetBlipCoordinates, b.blip, x, y, z)
            end
        end
    end
end)
