-- Bank heist (client side): markers, "press E", invisible walls at locked doors,
-- the minigame page, the alarm blip, and unlocking the bank's front doors.

local Cfg = QBCore.Config.Heist

local page = nil
local state = { doors = {}, lockers = {}, alarm = false }
local inGame = false        -- a minigame is open
local looting = nil         -- { index, endsAt }
local burnUntil = {}        -- [door index] = game timer when the thermite finishes (for the countdown)
local alarmBlip = nil
local extraDoors = {}       -- front door spots added this session with /bankdoor

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end
local function now() return Game.GetGameTimer() end

local function canUseKeys()
    if Chat.IsInputActive() then return false end
    if WebUI.GetFocus() ~= -1 then return false end
    return true
end

local function hint(text)
    Game.PrintStringWithLiteralStringNow("STRING", text, 1100, 1)
end

-- Forward / right direction for a GTA heading (0 = north, counting up turns left)
local function dirs(heading)
    local r = math.rad(heading)
    local fx, fy = -math.sin(r), math.cos(r)
    return fx, fy, fy, -fx
end

-- precompute where to stand + where the wall is for each door
local doors = {}
for i, d in ipairs(Cfg.Doors) do
    local fx, fy, rx, ry = dirs(d.heading)
    doors[i] = {
        cfg = d,
        fx = fx, fy = fy, rx = rx, ry = ry,
        ux = d.x + fx * (d.use or 0), uy = d.y + fy * (d.use or 0), uz = d.z,
        bx = d.x + fx * (d.barrier or 0), by = d.y + fy * (d.barrier or 0),
    }
end

---------------------------------------------------------------------------
-- State from the server
---------------------------------------------------------------------------

local function setAlarmBlip(on)
    if on and not alarmBlip then
        local blip = Game.AddBlipForCoord(Cfg.Lobby.x, Cfg.Lobby.y, Cfg.Lobby.z)
        if blip then
            Game.ChangeBlipColour(blip, 1) -- red
            Game.ChangeBlipScale(blip, 1.2)
            Game.ChangeBlipNameFromAscii(blip, "Bank robbery")
            Game.FlashBlip(blip, true)
            alarmBlip = blip
        end
    elseif not on and alarmBlip then
        Game.RemoveBlip(alarmBlip)
        alarmBlip = nil
    end
end

Events.Subscribe("qb-core:client:heistState", function(json)
    local s = JSON.Decode(json)
    if type(s) ~= "table" then return end
    local old = state.doors
    state.doors = {}
    for i = 1, #Cfg.Doors do
        local v = type(s.doors) == "table" and (s.doors[i] or s.doors[tostring(i)]) or "locked"
        state.doors[i] = v
        if v == "burning" and old[i] ~= "burning" then
            burnUntil[i] = now() + (Cfg.ThermiteSeconds or 20) * 1000
        end
    end
    state.lockers = {}
    for i = 1, #Cfg.Lockers do
        state.lockers[i] = type(s.lockers) == "table" and (s.lockers[i] or s.lockers[tostring(i)]) == true
    end
    state.alarm = s.alarm == true
    setAlarmBlip(state.alarm)
end, true)

Events.Subscribe("qb-core:client:heistAlarm", function()
    Game.PrintStringWithLiteralStringNow("STRING", "~r~ALARM: The " .. Cfg.Name .. " is being robbed!", 8000, 1)
end, true)

-- After a reset: anyone still downstairs or behind the doors goes back to the lobby
Events.Subscribe("qb-core:client:heistReset", function()
    local ped = myPed()
    local x, y, z = Game.GetCharCoordinates(ped)
    local dx, dy = x - Cfg.Lobby.x, y - Cfg.Lobby.y
    local inBank = dx * dx + dy * dy < 40 * 40
    local downstairs = z < Cfg.Lobby.z - 3.0
    local d2 = doors[2]
    local nearVault = d2 and ((x - d2.cfg.x) ^ 2 + (y - d2.cfg.y) ^ 2) < 8 * 8 and math.abs(z - d2.cfg.z) < 3
    if inBank and (downstairs or nearVault) then
        Game.SetCharCoordinates(ped, Cfg.Lobby.x, Cfg.Lobby.y, Cfg.Lobby.z - 1.0)
    end
end, true)

---------------------------------------------------------------------------
-- Minigames + looting
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:heistGame", function(game, index)
    if not page then return end
    inGame = true
    Game.FreezeCharPosition(myPed(), true)
    WebUI.SetVisible(page, true)
    WebUI.SetFocus(page)
    WebUI.CallEvent(page, "game", { game })
end, true)

Events.Subscribe("qb-core:heist:result", function(result)
    if not page or WebUI.GetEventSource() ~= page or not inGame then return end
    inGame = false
    WebUI.SetFocus(-1)
    Game.FreezeCharPosition(myPed(), false)
    if result ~= true and result ~= false then result = "cancel" end
    Events.CallRemote("qb-core:server:heistGameResult", { result })
end)

Events.Subscribe("qb-core:client:heistLooting", function(index, seconds)
    local l = Cfg.Lockers[index]
    if not l or not page then return end
    local ped = myPed()
    Game.SetCharHeading(ped, l.heading)
    Game.FreezeCharPosition(ped, true)
    looting = { index = index, endsAt = now() + seconds * 1000 }
    WebUI.CallEvent(page, "progress", { "Emptying the locker...", seconds })
end, true)

local function stopLooting(sendCancel)
    if not looting then return end
    looting = nil
    Game.FreezeCharPosition(myPed(), false)
    if page then WebUI.CallEvent(page, "hideProgress", {}) end
    if sendCancel then Events.CallRemote("qb-core:server:heistCancel", {}) end
end

---------------------------------------------------------------------------
-- Front doors
---------------------------------------------------------------------------

local doorHashes = {}
for _, name in ipairs(Cfg.FrontDoor and Cfg.FrontDoor.Models or {}) do
    doorHashes[#doorHashes + 1] = { name = name, hash = Game.GetHashKey(name) }
end

local function unlockFrontDoors()
    local list = {}
    for _, p in ipairs(Cfg.FrontDoor and Cfg.FrontDoor.Positions or {}) do list[#list + 1] = p end
    for _, p in ipairs(extraDoors) do list[#list + 1] = p end
    for _, p in ipairs(list) do
        for _, m in ipairs(doorHashes) do
            pcall(Game.SetStateOfClosestDoorOfType, m.hash, p.x, p.y, p.z, false, 0.0)
        end
    end
end

-- /bankdoor (admin): stand at a front door; tests the door models here and tries to unlock them
local function bankDoorTest()
    local x, y, z = Game.GetCharCoordinates(myPed())
    local found = false
    for _, m in ipairs(doorHashes) do
        local okE, exists = pcall(Game.DoesObjectOfTypeExistAtCoords, x, y, z, 6.0, m.hash)
        local okS, lockState, ratio = pcall(Game.GetStateOfClosestDoorOfType, m.hash, x, y, z)
        pcall(Game.SetStateOfClosestDoorOfType, m.hash, x, y, z, false, 0.0)
        local okA, lockAfter = pcall(Game.GetStateOfClosestDoorOfType, m.hash, x, y, z)
        Chat.AddMessage(("%s: here=%s  lock before=%s (open %.2f)  after=%s"):format(
            m.name, okE and tostring(exists) or "error",
            okS and tostring(lockState) or "error", (okS and tonumber(ratio)) or 0,
            okA and tostring(lockAfter) or "error"))
        if okE and exists then found = true end
    end
    extraDoors[#extraDoors + 1] = { x = x, y = y, z = z }
    local line = ("{ x = %.2f, y = %.2f, z = %.2f },"):format(x, y, z)
    Chat.AddMessage("Door spot: " .. line .. (found and "  (door model found!)" or "  (no bank door model within 6 m)"))
    QBCore.Log("/bankdoor " .. line .. " found=" .. tostring(found))
end

Events.Subscribe("qb-core:client:adminAllowed", function(cmd)
    if cmd == "bankdoor" then bankDoorTest() end
end, true)

---------------------------------------------------------------------------
-- Every frame
---------------------------------------------------------------------------

local function drawSpot(x, y, z, r, g, b)
    if not doors.groundCache then doors.groundCache = {} end
    local key = ("%.1f,%.1f,%.1f"):format(x, y, z)
    local gz = doors.groundCache[key]
    if not gz then
        local found, ground = Game.GetGroundZFor3dCoord(x, y, z + 0.5)
        gz = (found and ground and ground < z + 0.5 and ground > z - 3) and ground or (z - 1.0)
        doors.groundCache[key] = gz
    end
    Game.DrawColouredCylinder(x, y, gz, 0.5, 0.2, r, g, b, 150)
end

Events.Subscribe("qb-core:client:playerSpawned", function()
    if page then return end
    page = WebUI.Create("resource://qb-core/html/heist/index.html", 1920, 1080, true)

    Thread.Create(function()
        local prev = nil
        local hintTick, doorTick = 0, 0
        while true do
            local ped = myPed()
            local x, y, z = Game.GetCharCoordinates(ped)
            local lx, ly = x - Cfg.Lobby.x, y - Cfg.Lobby.y
            local nearBank = lx * lx + ly * ly < 80 * 80

            if nearBank then
                -- keep the front doors unlocked
                doorTick = doorTick - 1
                if doorTick <= 0 then
                    doorTick = 60
                    unlockFrontDoors()
                    -- no NPCs inside the bank: stop new ones appearing, remove any that are there
                    local b = Cfg.NoNpcArea
                    if b then
                        Game.SetPedNonCreationArea(b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
                        Game.ClearAreaOfChars(b.centre.x, b.centre.y, b.centre.z, b.radius)
                    end
                end

                -- invisible walls at locked doors: you can walk out, not in
                if prev and not QBCore.NoclipActive and not Game.IsCharInAnyCar(ped) then
                    for i, d in ipairs(doors) do
                        -- staff with a Company ID pass
                        local staff = d.cfg.staffJob and QBCore.StaffAccess and QBCore.StaffAccess[d.cfg.staffJob]
                        if state.doors[i] ~= "open" and not staff and math.abs(z - d.cfg.z) < 2.5 then
                            local px, py = x - d.bx, y - d.by
                            local side = px * d.rx + py * d.ry
                            if math.abs(side) <= (d.cfg.width or 3.0) / 2 then
                                local s = px * d.fx + py * d.fy
                                local ps = (prev.x - d.bx) * d.fx + (prev.y - d.by) * d.fy
                                -- a customer walking next to a badge holder passes too (escort)
                                local escorted = s >= 0 and ps < 0 and d.cfg.staffJob and QBCore.IsEscorted
                                    and QBCore.IsEscorted(d.cfg.staffJob, 3.0)
                                if s >= 0 and ps < 0 and not escorted then
                                    Game.SetCharCoordinatesNoOffset(ped, prev.x - d.fx * 0.3, prev.y - d.fy * 0.3, prev.z)
                                    x, y, z = Game.GetCharCoordinates(ped)
                                    hint(d.cfg.staffJob and (d.cfg.label .. " - staff only (Company ID needed)")
                                        or (d.cfg.label .. " is locked"))
                                    hintTick = 60
                                end
                            end
                        end
                    end
                end

                -- markers + E
                local action = nil
                for i, d in ipairs(doors) do
                    local st = state.doors[i]
                    local prevOpen = (i == 1) or state.doors[i - 1] == "open"
                    if st == "locked" and prevOpen then
                        drawSpot(d.ux, d.uy, d.uz, 231, 76, 60)
                        local dx, dy, dz = d.ux - x, d.uy - y, d.uz - z
                        if dx * dx + dy * dy + dz * dz <= Cfg.UseRange * Cfg.UseRange then
                            local item = QBCore.Config.Items[d.cfg.tool]
                            action = { kind = "door", index = i,
                                       text = "Press E to use a " .. (item and item.label or d.cfg.tool) .. " on the " .. d.cfg.label:lower() }
                        end
                    elseif st == "burning" then
                        local left = math.max(0, math.ceil(((burnUntil[i] or 0) - now()) / 1000))
                        local dx, dy = d.cfg.x - x, d.cfg.y - y
                        if dx * dx + dy * dy < 15 * 15 and hintTick <= 0 then
                            hint("~o~Thermite burning... " .. left .. "s")
                            hintTick = 30
                        end
                    end
                end
                if state.doors[#doors] == "open" then
                    for i, l in ipairs(Cfg.Lockers) do
                        if not state.lockers[i] then
                            drawSpot(l.x, l.y, l.z, 241, 196, 15)
                            local dx, dy, dz = l.x - x, l.y - y, l.z - z
                            if dx * dx + dy * dy + dz * dz <= 1.0 then
                                action = { kind = "locker", index = i, text = "Press E to empty the locker" }
                            end
                        end
                    end
                end

                -- the safe deposit keypads share the locker spots: they stay quiet while looting is possible here
                QBCore.HeistActionHere = action ~= nil and action.kind == "locker"

                if action and not inGame and not looting then
                    hintTick = hintTick - 1
                    if hintTick <= 0 then
                        hintTick = 60
                        hint(action.text)
                    end
                    if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(Cfg.UseKey) then
                        if action.kind == "door" then
                            Events.CallRemote("qb-core:server:heistDoor", { action.index, x, y, z })
                        else
                            Events.CallRemote("qb-core:server:heistLocker", { action.index, x, y, z })
                        end
                    end
                else
                    hintTick = hintTick - 1
                end
            end

            -- looting finished / interrupted
            if looting then
                if Game.IsCharDead(ped) then
                    stopLooting(true)
                elseif now() >= looting.endsAt then
                    stopLooting(false)
                    Events.CallRemote("qb-core:server:heistLockerDone", { x, y, z })
                end
            end

            prev = { x = x, y = y, z = z }
            Thread.Pause(0)
        end
    end)
end)

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

Events.Subscribe("chatCommand", function(message)
    local cmd = message:match("^/(%S+)")
    if not cmd then return end
    cmd = cmd:lower()
    if cmd == "bankdoor" then
        Events.CallRemote("qb-core:server:adminRequest", { "bankdoor", "" })
    elseif cmd == "heistreset" then
        Events.CallRemote("qb-core:server:heistAdmin", { "reset" })
    elseif cmd == "heiststatus" then
        Events.CallRemote("qb-core:server:heistAdmin", { "status" })
    end
end)
