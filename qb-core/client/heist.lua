-- Bank heist (client side): markers, "press E", invisible walls at locked doors,
-- the minigame page, the alarm blip, and unlocking the bank's front doors.

local Cfg = QBCore.Config.Heist

local page = nil
local state = { doors = {}, blown = {}, staffOpen = {}, lockers = {}, alarm = false }
local inGame = false        -- a minigame or the keypad is open
local keypadDoor = nil      -- door index while the passcode keypad is open
local looting = nil         -- { index, endsAt }
-- (C4 countdowns: burnAt, per branch)
-- (alarm blips: alarmBlips, one per branch)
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

-- Every bank branch has its own heist state; `state` is always the one of the branch you're in
-- (switched every frame in the main loop). curDz = that branch's height offset.
local branchStates = {}   -- [branch id] = parsed state
local burnAt = {}         -- [branch id] = { [door] = game timer when the C4 goes off }
local alarmBlips = {}     -- [branch id] = blip
local curBranch, curDz = 0, 0

local function emptyState()
    local s = { doors = {}, blown = {}, staffOpen = {}, lockers = {}, alarm = false }
    for i = 1, #Cfg.Doors do s.doors[i] = "locked"; s.blown[i] = false; s.staffOpen[i] = false end
    for i = 1, #Cfg.Lockers do s.lockers[i] = false end
    return s
end

-- where the alarm blip goes: the branch's street door (branch 0: the Algonquin bank itself)
local function setAlarmBlip(b, on)
    if on and not alarmBlips[b] then
        local br = QBCore.Branch(b)
        local p = (b ~= 0 and br.door) or Cfg.Lobby
        local blip = Game.AddBlipForCoord(p.x, p.y, p.z)
        if blip then
            Game.ChangeBlipColour(blip, 1) -- red
            Game.ChangeBlipScale(blip, 1.2)
            Game.ChangeBlipNameFromAscii(blip, "Bank robbery")
            Game.FlashBlip(blip, true)
            alarmBlips[b] = blip
        end
    elseif not on and alarmBlips[b] then
        Game.RemoveBlip(alarmBlips[b])
        alarmBlips[b] = nil
    end
end

local function parseState(s, old, b)
    local st = emptyState()
    burnAt[b] = burnAt[b] or {}
    for i = 1, #Cfg.Doors do
        local v = type(s.doors) == "table" and (s.doors[i] or s.doors[tostring(i)]) or "locked"
        st.doors[i] = v
        if v == "armed" and (not old or old.doors[i] ~= "armed") then
            burnAt[b][i] = now() + ((Cfg.C4 and Cfg.C4.Seconds) or 15) * 1000
        end
        st.blown[i] = type(s.blown) == "table" and (s.blown[i] or s.blown[tostring(i)]) == true
        st.staffOpen[i] = type(s.staffOpen) == "table" and (s.staffOpen[i] or s.staffOpen[tostring(i)]) == true
    end
    for i = 1, #Cfg.Lockers do
        st.lockers[i] = type(s.lockers) == "table" and (s.lockers[i] or s.lockers[tostring(i)]) == true
    end
    st.alarm = s.alarm == true
    return st
end

Events.Subscribe("qb-core:client:heistState", function(json)
    local data = JSON.Decode(json)
    if type(data) ~= "table" or type(data.branches) ~= "table" then return end
    for k, s in pairs(data.branches) do
        local b = tonumber(k)
        if b and type(s) == "table" then
            branchStates[b] = parseState(s, branchStates[b], b)
            setAlarmBlip(b, branchStates[b].alarm)
        end
    end
    state = branchStates[curBranch] or emptyState()
end, true)

Events.Subscribe("qb-core:client:heistAlarm", function(b)
    local name = QBCore.Branch(tonumber(b) or 0).name or Cfg.Name
    Game.PrintStringWithLiteralStringNow("STRING", "~r~ALARM: The " .. name .. " is being robbed!", 8000, 1)
end, true)

-- After a reset: anyone in that branch still downstairs or behind the doors goes back to its lobby
Events.Subscribe("qb-core:client:heistReset", function(b)
    b = tonumber(b) or 0
    local ped = myPed()
    local x, y, z = Game.GetCharCoordinates(ped)
    local here = QBCore.BranchAt(x, y, z)
    if not here or here.id ~= b then return end
    local vz = z - here.dz
    local downstairs = vz < Cfg.Lobby.z - 3.0
    local d2 = doors[2]
    local nearVault = d2 and ((x - d2.cfg.x) ^ 2 + (y - d2.cfg.y) ^ 2) < 8 * 8 and math.abs(vz - d2.cfg.z) < 3
    if downstairs or nearVault then
        Game.SetCharCoordinates(ped, Cfg.Lobby.x, Cfg.Lobby.y, Cfg.Lobby.z + here.dz - 1.0)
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

-- passcode keypad (vault door 1, employees)
local function openKeypad(index)
    if not page then return end
    inGame = true
    keypadDoor = index
    Game.FreezeCharPosition(myPed(), true)
    WebUI.SetVisible(page, true)
    WebUI.SetFocus(page)
    local kp = Cfg.Keypad or {}
    WebUI.CallEvent(page, "keypad", { Cfg.Doors[index].label, kp.MinLength or 4, kp.MaxLength or 8 })
end

Events.Subscribe("qb-core:heist:keypad", function(code)
    if not page or WebUI.GetEventSource() ~= page or not keypadDoor then return end
    local index = keypadDoor
    keypadDoor = nil
    inGame = false
    WebUI.SetFocus(-1)
    Game.FreezeCharPosition(myPed(), false)
    if type(code) == "string" and code ~= "" then
        local x, y, z = Game.GetCharCoordinates(myPed())
        Events.CallRemote("qb-core:server:vaultKeypad", { index, code, x, y, z })
    end
end)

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
            -- the game may also hold mission doors frozen in place: let them swing
            pcall(Game.FreezePositionOfClosestObjectOfType, p.x, p.y, p.z, 3.0, m.hash, false)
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

-- /findmodel [name] (admin): is an object with this model next to me? Without a name it tries
-- a list of guesses for the vault door. Prints whether it's there and whether the game treats it as a door.
-- the vault models from the game's object list (pc/data/maps/interiors/.../office.ide)
local VAULT_GUESSES = { "CJ_VAULT_DOOR", "CJ_VAULT_DOOR_DAM", "CJ_VAULT_GATE", "CJ_VAULT_SURROUND" }

local function findModel(name)
    local x, y, z = Game.GetCharCoordinates(Game.GetPlayerChar(Game.GetPlayerId()))
    -- /findmodel scan: every bank / door model from the game files, within 2.5 m of me
    local scan = name and name:lower() == "scan"
    local list = scan and (QBCore.ScanModels or {}) or ((name and name ~= "") and { name } or VAULT_GUESSES)
    local range = scan and 2.5 or 8.0
    local found = 0
    for _, n in ipairs(list) do
        local hash = Game.GetHashKey(n)
        local okE, exists = pcall(Game.DoesObjectOfTypeExistAtCoords, x, y, z, range, hash)
        if okE and exists then
            local okS, lockState, ratio = pcall(Game.GetStateOfClosestDoorOfType, hash, x, y, z)
            Chat.AddMessage(("FOUND %s: door state=%s open=%.2f"):format(n, okS and tostring(lockState) or "?",
                (okS and tonumber(ratio)) or 0))
            QBCore.Log(("/findmodel FOUND %s at %.2f, %.2f, %.2f"):format(n, x, y, z))
            found = found + 1
        elseif #list == 1 then
            Chat.AddMessage(n .. ": not within 8 m")
        end
    end
    if #list > 1 then Chat.AddMessage(("Tried %d names, found %d"):format(#list, found)) end
end

---------------------------------------------------------------------------
-- Swinging vault doors
-- The vault frames have no working door, so we place our own steel door in each one
-- (each player's game places its own copy) and turn it a little every frame.
-- Vault door 2: the map's blown door is hidden; after the C4 our door becomes that damaged model.
---------------------------------------------------------------------------

local swings = {}           -- [door index] = state for that door
local swingForce = nil      -- /vaultdoor open|shut: "open" / "shut" for 2 minutes while testing
local swingForceUntil = 0
local frameShown = false    -- /vaultdoor hide: show the map's frame again for a look
for i, d in ipairs(Cfg.Doors) do
    if d.swing then
        local c = d.swing
        swings[i] = {
            cfg = c, door = d, index = i,
            model = Game.GetHashKey(c.model), frameHash = c.frame and Game.GetHashKey(c.frame) or nil,
            blownHash = c.blownModel and Game.GetHashKey(c.blownModel) or nil,
            mapDoorHash = c.mapDoor and Game.GetHashKey(c.mapDoor) or nil,
            hinge = { x = c.hinge.x, y = c.hinge.y, z = c.hinge.z },
            turn = c.turn or 0.0,
            -- exact frame position once found { x, y, z }; a door with a fixed spot (no frame in the map) has it now
            frame = c.fixedFrame and { x = c.fixedFrame.x, y = c.fixedFrame.y, z = c.fixedFrame.z } or nil,
            mapDoorPos = nil,   -- exact spot of the map's own door (to hide it), once found
            locating = false, nextTry = 0,
            obj = nil, objModel = nil, p = 0, applied = nil,
            snap = true,        -- the next door placed starts where it should be (no swing when you arrive)
        }
    end
end

-- rotate (x, y) by a GTA heading (degrees, counter-clockwise)
local function rot(x, y, h)
    local r = math.rad(h)
    local c, s = math.cos(r), math.sin(r)
    return x * c - y * s, x * s + y * c
end

local function objHere(hash, x, y, z, r)
    local ok, yes = pcall(Game.DoesObjectOfTypeExistAtCoords, x, y, z, r, hash)
    return ok and yes == true
end

-- Find an object's exact spot: test a grid of points around a guess, keep the middle of the hits,
-- and repeat with a finer grid. Call from a thread (it pauses between rounds).
local function locateObject(hash, gx, gy, gz, startRadius)
    if not objHere(hash, gx, gy, gz, startRadius * 4) then return nil end
    local cx, cy, cz = gx, gy, gz
    local r = startRadius
    while r >= 0.008 do
        local step = r * 0.5
        local sx, sy, sz, n = 0, 0, 0, 0
        for i = -3, 3 do
            for j = -3, 3 do
                for k = -3, 3 do
                    local x, y, z = cx + i * step, cy + j * step, cz + k * step
                    if objHere(hash, x, y, z, r) then sx, sy, sz, n = sx + x, sy + y, sz + z, n + 1 end
                end
            end
        end
        if n > 0 then cx, cy, cz = sx / n, sy / n, sz / n end
        r = r * 0.5
        Thread.Pause(0)
    end
    return { x = cx, y = cy, z = cz }
end

-- where the hinge is in the world, and the shut heading
local function hingeWorld(s)
    local fh = s.cfg.frameHeading
    local ox, oy = rot(s.hinge.x, s.hinge.y, fh)
    return s.frame.x + ox, s.frame.y + oy, s.frame.z + s.hinge.z + curDz, (fh + s.turn) % 360
end

-- a point in the frame's own axes (x along, y through: negative = outside, z up from the frame's middle)
local function framePoint(s, lx, ly, lz)
    local ox, oy = rot(lx, ly, s.cfg.frameHeading)
    return s.frame.x + ox, s.frame.y + oy, s.frame.z + lz + curDz
end

local function locateSwing(s)
    if s.locating then return end
    s.locating = true
    Thread.Create(function()
        -- search in the branch you are in; keep the result as the spot in branch 0 (same for every branch)
        local dz0 = curDz
        local g = s.cfg.frameGuess
        local f = locateObject(s.frameHash, g.x, g.y, g.z + dz0, 1.0)
        if not f then
            s.locating = false
            s.nextTry = now() + 3000 -- not streamed in yet: try again shortly
            return
        end
        f.z = f.z - dz0
        s.frame = f
        QBCore.Log(("vault frame %d found at %.3f, %.3f, %.3f"):format(s.index, f.x, f.y, f.z))
        if s.mapDoorHash then
            local hx, hy, hz = hingeWorld(s)
            s.mapDoorPos = locateObject(s.mapDoorHash, hx, hy, hz, 0.5)
            if s.mapDoorPos then s.mapDoorPos.z = s.mapDoorPos.z - dz0 end
            if s.mapDoorPos then
                QBCore.Log(("map door %d found at %.3f, %.3f, %.3f"):format(s.index,
                    s.mapDoorPos.x, s.mapDoorPos.y, s.mapDoorPos.z))
            end
        end
        s.locating = false
    end)
end

local function removeSwingDoor(s)
    if s.obj then
        pcall(Game.DeleteObject, s.obj)
        s.obj = nil
    end
    s.objModel = nil
    s.applied = nil
end

-- Objects made inside a building only show up in the room they're added to. Our doors sit between
-- two rooms (lobby / vault, stairs / basement), so they follow the player: whenever the room you're
-- in changes, the object is moved into it. Returns the room key used.
local function putInRoom(obj, lastKey)
    local okK, key = pcall(Game.GetKeyForCharInRoom, myPed())
    if okK and key and key ~= 0 and key ~= lastKey then
        pcall(Game.AddObjectToInteriorRoomByKey, obj, key)
        return key
    end
    return lastKey
end

local function swingTarget(s)
    if swingForce and now() < swingForceUntil then return swingForce == "open" and 1 or 0 end
    swingForce = nil
    return (state.doors[s.index] == "open" or state.staffOpen[s.index]) and 1 or 0
end

local function placeSwingDoor(s, model)
    if not Game.HasModelLoaded(model) then
        Game.RequestModel(model)
        return -- try again next frame
    end
    local x, y, z, h = hingeWorld(s)
    -- the damaged door sits a few cm lower so it never shares a spot with the hidden map copy
    if model == s.blownHash then z = z - 0.05 end
    local ok, obj = pcall(Game.CreateObjectNoOffset, model, x, y, z, false)
    if not ok or not obj then return end
    s.obj, s.objModel = obj, model
    Game.SetObjectHeading(obj, h)
    Game.FreezeObjectPosition(obj, true)
    s.room = putInRoom(obj, nil)
    s.applied = nil
    if s.snap then s.p = swingTarget(s) else s.p = 0 end
    s.snap = true
end

-- keep the map's own blown door (and, if asked, the frame) hidden; re-applied every second
-- because the bank streams in and out
local function hideMapPieces(s)
    if now() < (s.hideAt or 0) then return end
    s.hideAt = now() + 1000
    if s.cfg.hideFrame and not frameShown then
        local f = s.frame
        pcall(Game.SetVisibilityOfClosestObjectOfType, f.x, f.y, f.z + curDz, 1.0, s.frameHash, false)
        if s.cfg.frameCollision == false then
            pcall(Game.SetUsesCollisionOfClosestObjectOfType, f.x, f.y, f.z + curDz, 1.0, s.frameHash, false)
        end
    end
    local m = s.mapDoorPos
    if m then
        -- tiny radius: only the map's copy, never our own damaged door 5 cm away
        pcall(Game.SetVisibilityOfClosestObjectOfType, m.x, m.y, m.z + curDz, 0.02, s.mapDoorHash, false)
        pcall(Game.SetUsesCollisionOfClosestObjectOfType, m.x, m.y, m.z + curDz, 0.02, s.mapDoorHash, false)
    end
end

-- called every frame; dt in seconds, near = close to the bank
local function updateSwings(dt, near)
    for i, s in pairs(swings) do
        -- moved to another branch: the door is placed again at that branch's height
        if s.dz ~= curDz then
            removeSwingDoor(s)
            s.dz = curDz
            s.snap = true
            s.hideAt = 0
        end
        if not near then
            removeSwingDoor(s)
        elseif not s.frame then
            if not s.locating and now() >= s.nextTry then locateSwing(s) end
        elseif not s.locating then
            hideMapPieces(s)
            local blown = s.blownHash and state.blown[i]
            local model = blown and s.blownHash or s.model
            if s.obj and (not Game.DoesObjectExist(s.obj) or s.objModel ~= model) then removeSwingDoor(s) end
            if not s.obj then placeSwingDoor(s, model) end
            if s.obj then
                s.room = putInRoom(s.obj, s.room)
                local want = swingTarget(s)
                local secs = blown and (s.cfg.blownSeconds or 1.2) or (s.cfg.seconds or 4.0)
                local step = dt / math.max(0.1, secs)
                if s.p < want then s.p = math.min(want, s.p + step)
                elseif s.p > want then s.p = math.max(want, s.p - step) end
                local e
                if blown then
                    e = 1 - (1 - s.p) ^ 3                -- thrown open by the blast, slowing down
                else
                    e = s.p * s.p * (3 - 2 * s.p)        -- heavy door: starts and stops softly
                end
                local _, _, _, shut = hingeWorld(s)
                local angle = blown and (s.cfg.blownAngle or -110) or (s.cfg.openAngle or -90)
                local heading = (shut + angle * e) % 360
                if s.applied == nil or math.abs(s.applied - heading) > 0.02 then
                    Game.SetObjectHeading(s.obj, heading)
                    s.applied = heading
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- C4 on a vault door: the bomb prop while it ticks, then the blast
---------------------------------------------------------------------------

local C4 = Cfg.C4 or {}
local c4Hash = Game.GetHashKey(C4.Prop or "EC_BOMB")
local bombs = {}   -- [door index] = object
local bombRooms = {}

-- where the charge sits: on the floor in front of the middle of the door
local function bombSpot(s)
    local x, y = framePoint(s, -0.05, -0.55, 0)
    return x, y, s.frame.z - 1.5 + curDz
end

local bombDz = {}
local function updateBombs(near)
    for i, s in pairs(swings) do
        -- a bomb from the branch you just left goes away
        if bombs[i] and bombDz[i] ~= curDz then pcall(Game.DeleteObject, bombs[i]); bombs[i] = nil; bombRooms[i] = nil end
        local want = near and s.frame and state.doors[i] == "armed"
        if want and not bombs[i] then
            if Game.HasModelLoaded(c4Hash) then
                local x, y, z = bombSpot(s)
                local ok, obj = pcall(Game.CreateObjectNoOffset, c4Hash, x, y, z, false)
                if ok and obj then
                    Game.SetObjectHeading(obj, s.cfg.frameHeading)
                    Game.FreezeObjectPosition(obj, true)
                    bombs[i] = obj
                    bombDz[i] = curDz
                    bombRooms[i] = putInRoom(obj, nil)
                end
            else
                Game.RequestModel(c4Hash)
            end
        elseif want and bombs[i] then
            bombRooms[i] = putInRoom(bombs[i], bombRooms[i])
        elseif not want and bombs[i] then
            pcall(Game.DeleteObject, bombs[i])
            bombs[i] = nil
            bombRooms[i] = nil
        end
    end
end

Events.Subscribe("qb-core:client:heistBlast", function(index, b)
    index = tonumber(index)
    local s = index and swings[index]
    if not s or not s.frame then return end
    if (tonumber(b) or 0) ~= curBranch then return end -- another branch blew up
    if bombs[index] then pcall(Game.DeleteObject, bombs[index]); bombs[index] = nil end
    local x, y, z = bombSpot(s)
    local px, py, pz = Game.GetCharCoordinates(myPed())
    if (px - x) ^ 2 + (py - y) ^ 2 + (pz - z) ^ 2 > 80 * 80 then return end
    -- a real explosion: it hurts anyone standing too close
    pcall(Game.AddExplosion, x, y, z + 0.4, C4.ExplosionType or 0, C4.ExplosionSize or 1.0, true, false, 1.0)
    s.snap = false -- the damaged door swings open from shut instead of appearing already open
end, true)

-- Placed doors can be lined up in game and saved on the server (per door), so nobody copies numbers.
local swingAdjusting = nil   -- { s, saved = { x, y, z, turn } } while lining a door up

local function applySwingPlace(s)
    if not s.obj then return end
    local x, y, z = hingeWorld(s)
    if s.objModel == s.blownHash then z = z - 0.05 end
    pcall(Game.SetObjectCoordinates, s.obj, x, y, z)
    s.applied = nil -- the heading is set again on the next frame
end

Events.Subscribe("qb-core:client:swingPlace", function(json)
    local data = JSON.Decode(json)
    if type(data) ~= "table" then return end
    for k, v in pairs(data) do
        local s = swings[tonumber(k)]
        if s and type(v) == "table" and not (swingAdjusting and swingAdjusting.s == s) then
            s.hinge = { x = tonumber(v.x) or s.hinge.x, y = tonumber(v.y) or s.hinge.y, z = tonumber(v.z) or s.hinge.z }
            s.turn = tonumber(v.turn) or s.turn
            applySwingPlace(s)
        end
    end
end, true)

-- /vaultdoor adjust (admin): line up the door nearest you with the keys
--   Arrows: along / through the doorway   PgUp/PgDn: up / down   Home/End: turn   Shift: faster
--   O: show it open / shut   Enter: save   Backspace: cancel
local AKEY = { up = 200, down = 208, left = 203, right = 205, pgup = 201, pgdn = 209, home = 199, ["end"] = 207,
               o = 24, enter = 28, back = 14, shift = 42 }

local function startSwingAdjust(s)
    if swingAdjusting then return end
    if not s.frame then Chat.AddMessage("Stand near the door first (it isn't placed yet)"); return end
    swingAdjusting = { s = s, saved = { x = s.hinge.x, y = s.hinge.y, z = s.hinge.z, turn = s.turn } }
    Thread.Create(function()
        local last = now()
        local hintAt = 0
        while swingAdjusting and swingAdjusting.s == s do
            local t = now()
            local dt = math.min(0.1, (t - last) / 1000)
            last = t
            local fast = Game.IsGameKeyboardKeyPressed(AKEY.shift)
            local step = (fast and 0.6 or 0.12) * dt
            local turn = (fast and 90 or 25) * dt
            local function key(k) return Game.IsGameKeyboardKeyPressed(k) end
            local moved = false
            if key(AKEY.right) then s.hinge.x = s.hinge.x + step; moved = true end
            if key(AKEY.left) then s.hinge.x = s.hinge.x - step; moved = true end
            if key(AKEY.up) then s.hinge.y = s.hinge.y + step; moved = true end
            if key(AKEY.down) then s.hinge.y = s.hinge.y - step; moved = true end
            if key(AKEY.pgup) then s.hinge.z = s.hinge.z + step; moved = true end
            if key(AKEY.pgdn) then s.hinge.z = s.hinge.z - step; moved = true end
            if key(AKEY.home) then s.turn = s.turn + turn; moved = true end
            if key(AKEY["end"]) then s.turn = s.turn - turn; moved = true end
            if moved then applySwingPlace(s) end
            if Game.IsGameKeyboardKeyJustPressed(AKEY.o) then
                swingForce = (swingForce == "open") and "shut" or "open"
                swingForceUntil = now() + 120000
            end
            if t >= hintAt then
                hintAt = t + 500
                Game.PrintStringWithLiteralStringNow("STRING",
                    ("%s: Arrows/PgUp/PgDn move  Home/End turn  O open/shut  Enter save~n~hinge %.2f %.2f %.2f  turn %.1f")
                        :format(s.door.label, s.hinge.x, s.hinge.y, s.hinge.z, s.turn), 600, 1)
            end
            if Game.IsGameKeyboardKeyJustPressed(AKEY.enter) then
                Events.CallRemote("qb-core:server:swingPlaceSave", { s.index, s.hinge.x, s.hinge.y, s.hinge.z, s.turn })
                swingAdjusting = nil
                swingForce = nil
                Game.PrintStringWithLiteralStringNow("STRING", "Door position saved", 2000, 1)
            elseif Game.IsGameKeyboardKeyJustPressed(AKEY.back) then
                local sv = swingAdjusting.saved
                s.hinge = { x = sv.x, y = sv.y, z = sv.z }
                s.turn = sv.turn
                applySwingPlace(s)
                swingAdjusting = nil
                swingForce = nil
                Game.PrintStringWithLiteralStringNow("STRING", "Cancelled", 2000, 1)
            end
            Thread.Pause(0)
        end
    end)
end

-- /vaultdoor                     where the frame and door are (the vault door nearest you)
-- /vaultdoor adjust              line the door up with the keys, Enter saves (see above)
-- /vaultdoor open | shut         swing it to test (2 minutes)
-- /vaultdoor move x y z          shift the door (metres: x along the frame, y through it, z up)
-- /vaultdoor turn degrees        turn the shut door a bit
-- /vaultdoor hide                show / hide the map's frame
local function vaultDoorTool(args)
    local px, py, pz = Game.GetCharCoordinates(myPed())
    local s, best = nil, nil
    for _, v in pairs(swings) do
        local g = v.frame or v.cfg.frameGuess
        local d2 = (g.x - px) ^ 2 + (g.y - py) ^ 2 + (g.z - (pz - curDz)) ^ 2
        if not best or d2 < best then s, best = v, d2 end
    end
    if not s then Chat.AddMessage("No swinging door in the config"); return end
    local words = {}
    for w in (args or ""):gmatch("%S+") do words[#words + 1] = w end
    local cmd = (words[1] or ""):lower()

    if cmd == "open" or cmd == "shut" or cmd == "close" then
        swingForce = cmd == "open" and "open" or "shut"
        swingForceUntil = now() + 120000
        Chat.AddMessage("Vault doors: " .. swingForce .. " (test, 2 minutes)")
    elseif cmd == "move" then
        s.hinge.x = s.hinge.x + (tonumber(words[2]) or 0)
        s.hinge.y = s.hinge.y + (tonumber(words[3]) or 0)
        s.hinge.z = s.hinge.z + (tonumber(words[4]) or 0)
        removeSwingDoor(s)
    elseif cmd == "turn" then
        s.turn = s.turn + (tonumber(words[2]) or 0)
        s.applied = nil
    elseif cmd == "hide" then
        if not s.frameHash then Chat.AddMessage("This door has no map frame"); return end
        frameShown = not frameShown
        s.hideAt = 0
        local f = s.frame or s.cfg.frameGuess
        pcall(Game.SetVisibilityOfClosestObjectOfType, f.x, f.y, f.z, 3.0, s.frameHash, frameShown)
        Chat.AddMessage(frameShown and "Map frame shown (/vaultdoor hide to hide it again)" or "Map frame hidden")
        return
    elseif cmd == "adjust" then
        startSwingAdjust(s)
        return
    end

    Chat.AddMessage(("%s: frame %s, door %s, map door %s"):format(s.door.label,
        s.frame and ("at %.2f, %.2f, %.2f"):format(s.frame.x, s.frame.y, s.frame.z) or "not found yet",
        s.obj and "placed" or "not placed",
        s.mapDoorHash and (s.mapDoorPos and "found + hidden" or "not found") or "-"))
    local line = ("hinge = { x = %.2f, y = %.2f, z = %.2f }, turn = %.1f"):format(s.hinge.x, s.hinge.y, s.hinge.z, s.turn)
    Chat.AddMessage(line)
    QBCore.Log("/vaultdoor " .. s.door.label .. " " .. line)
end

-- /hidemodel name   hide (or show again) the nearest map object with this model, up to 40 m away
local hiddenModels = {}
local function hideModel(name)
    if not name or name == "" then Chat.AddMessage("Use: /hidemodel modelname"); return end
    local x, y, z = Game.GetCharCoordinates(myPed())
    local hash = Game.GetHashKey(name)
    local ok, exists = pcall(Game.DoesObjectOfTypeExistAtCoords, x, y, z, 40.0, hash)
    if not (ok and exists) then Chat.AddMessage(name .. ": not within 40 m"); return end
    local key = name:lower()
    hiddenModels[key] = not hiddenModels[key]
    pcall(Game.SetVisibilityOfClosestObjectOfType, x, y, z, 40.0, hash, not hiddenModels[key])
    Chat.AddMessage(name .. (hiddenModels[key] and ": HIDDEN (type it again to show it)" or ": shown"))
end

Events.Subscribe("qb-core:client:adminAllowed", function(cmd, args)
    if cmd == "hidemodel" then hideModel(args)
    elseif cmd == "bankdoor" then bankDoorTest()
    elseif cmd == "findmodel" then findModel(args)
    elseif cmd == "vaultdoor" then vaultDoorTool(args) end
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
    if QBCore.CctvActive then return end -- (hidden on the CCTV view)
    Game.DrawColouredCylinder(x, y, gz, 0.5, 0.2, r, g, b, 150)
end

Events.Subscribe("qb-core:client:playerSpawned", function()
    if page then return end
    page = QBCore.CreateUI("resource://qb-core/html/heist/index.html")

    Thread.Create(function()
        local prev = nil
        local hintTick, doorTick = 0, 0
        local lastFrame = nil
        while true do
            local ped = myPed()
            local x, y, z = Game.GetCharCoordinates(ped)
            -- which branch am I in: its state, and its height offset (vz = my height as if in branch 0)
            local here = QBCore.BranchAt(x, y, z)
            curBranch, curDz = here and here.id or 0, here and here.dz or 0
            state = branchStates[curBranch] or emptyState()
            local vz = z - curDz
            local lx, ly = x - Cfg.Lobby.x, y - Cfg.Lobby.y
            local nearBank = lx * lx + ly * ly < 80 * 80

            local t = now()
            local dt = lastFrame and math.min(0.25, (t - lastFrame) / 1000) or 0
            lastFrame = t

            updateSwings(dt, nearBank)
            updateBombs(nearBank)

            if nearBank then
                -- keep the front doors unlocked
                doorTick = doorTick - 1
                if doorTick <= 0 then
                    doorTick = 60
                    unlockFrontDoors()
                    -- no NPCs inside the bank: stop new ones appearing, remove any that are there
                    local b = Cfg.NoNpcArea
                    if b then
                        Game.SetPedNonCreationArea(b.min.x, b.min.y, b.min.z + curDz, b.max.x, b.max.y, b.max.z + curDz)
                        Game.ClearAreaOfChars(b.centre.x, b.centre.y, b.centre.z + curDz, b.radius)
                    end
                end

                -- invisible walls at locked doors: you can walk out, not in
                if prev and not QBCore.NoclipActive and not Game.IsCharInAnyCar(ped) then
                    for i, d in ipairs(doors) do
                        -- staff with a Company ID pass; a passcode door needs the code (or the hack) for everyone,
                        -- and while it stands open anyone can walk through
                        local staff = d.cfg.staffJob and QBCore.HasStaffAccessHere and QBCore.HasStaffAccessHere(d.cfg.staffJob)
                        local isOpen = state.doors[i] == "open" or state.staffOpen[i]
                        local bypass = staff and not d.cfg.passcode
                        if not isOpen and not bypass and math.abs(vz - d.cfg.z) < 2.5 then
                            local px, py = x - d.bx, y - d.by
                            local side = px * d.rx + py * d.ry
                            if math.abs(side) <= (d.cfg.width or 3.0) / 2 then
                                local s = px * d.fx + py * d.fy
                                local ps = (prev.x - d.bx) * d.fx + (prev.y - d.by) * d.fy
                                -- a customer walking next to a badge holder passes too (escort)
                                local escorted = s >= 0 and ps < 0 and d.cfg.staffJob and not d.cfg.passcode
                                    and QBCore.IsEscorted and QBCore.IsEscorted(d.cfg.staffJob, 3.0)
                                if s >= 0 and ps < 0 and not escorted then
                                    Game.SetCharCoordinatesNoOffset(ped, prev.x - d.fx * 0.3, prev.y - d.fy * 0.3, prev.z)
                                    x, y, z = Game.GetCharCoordinates(ped)
                                    hint(d.cfg.passcode and (d.cfg.label .. " is locked - an employee must open it with the passcode")
                                        or d.cfg.staffJob and "Only employees can enter - an employee must let you in"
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
                    -- The break-in marker + "Press E" only show to someone carrying the tool (a robber).
                    -- Employees walk through with their badge and see nothing; customers get the staff-only note.
                    local staffHere = d.cfg.staffJob and QBCore.HasStaffAccessHere and QBCore.HasStaffAccessHere(d.cfg.staffJob)
                    local hasTool = QBCore.MyItemCounts and (QBCore.MyItemCounts[d.cfg.tool] or 0) > 0
                    -- passcode / badge door: keypad or badge for employees, close button, and an inside release
                    local pcAction = nil
                    if (d.cfg.passcode or d.cfg.badge) and st == "locked" and math.abs(vz - d.cfg.z) < 2.5 then
                        local ddx, ddy = x - d.cfg.x, y - d.cfg.y
                        local nearDoor = ddx * ddx + ddy * ddy <= 3.0 * 3.0
                        -- inside = past the door (badge door: its doorway; vault: its barrier)
                        local inside = d.cfg.badge and ((x - d.cfg.x) * d.fx + (y - d.cfg.y) * d.fy) > 0.3
                            or (not d.cfg.badge and ((x - d.bx) * d.fx + (y - d.by) * d.fy) > 0)
                        local dx, dy, dz = d.ux - x, d.uy - y, d.uz - vz
                        local close = dx * dx + dy * dy + dz * dz <= Cfg.UseRange * Cfg.UseRange
                        if state.staffOpen[i] then
                            if staffHere and nearDoor then
                                pcAction = { kind = "vaultClose", index = i, text = "Press E to close the " .. d.cfg.label:lower() }
                            end
                        elseif inside and nearDoor then
                            pcAction = { kind = "vaultExit", index = i, text = "Press E to open the door from the inside" }
                        elseif staffHere and close then
                            if d.cfg.badge then
                                pcAction = { kind = "badge", index = i, text = "Press E to open the door with your Company ID" }
                            else
                                pcAction = { kind = "keypad", index = i, text = "Press E to enter the vault passcode" }
                            end
                        end
                    end
                    if pcAction then
                        action = pcAction
                    elseif (d.cfg.passcode or d.cfg.badge) and st == "locked" and state.staffOpen[i] then
                        -- standing open for staff: nothing to do here
                    elseif st == "locked" and prevOpen and (not staffHere or d.cfg.passcode) then
                        local dx, dy, dz = d.ux - x, d.uy - y, d.uz - vz
                        local close = dx * dx + dy * dy + dz * dz <= Cfg.UseRange * Cfg.UseRange
                        if hasTool then
                            drawSpot(d.ux, d.uy, d.uz + curDz, 231, 76, 60)
                            if close then
                                local item = QBCore.Config.Items[d.cfg.tool]
                                action = { kind = "door", index = i,
                                           text = "Press E to use a " .. (item and item.label or d.cfg.tool) .. " on the " .. d.cfg.label:lower() }
                            end
                        elseif close and d.cfg.passcode then
                            action = { kind = "info", index = i, text = "Locked - only employees with the passcode can open it" }
                        elseif close and d.cfg.staffJob and not (QBCore.IsEscorted and QBCore.IsEscorted(d.cfg.staffJob, 3.0)) then
                            action = { kind = "info", index = i, text = "Only employees can enter - an employee must let you in" }
                        end
                    elseif st == "armed" then
                        local left = math.max(0, math.ceil((((burnAt[curBranch] or {})[i] or 0) - now()) / 1000))
                        local dx, dy = d.cfg.x - x, d.cfg.y - y
                        if dx * dx + dy * dy < 20 * 20 and hintTick <= 0 then
                            hint("~r~C4 armed - get back! " .. left .. "s")
                            hintTick = 15
                        end
                    end
                end
                if state.doors[#doors] == "open" then
                    for i, l in ipairs(Cfg.Lockers) do
                        if not state.lockers[i] then
                            drawSpot(l.x, l.y, l.z + curDz, 241, 196, 15)
                            local dx, dy, dz = l.x - x, l.y - y, l.z - vz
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
                        elseif action.kind == "badge" then
                            Events.CallRemote("qb-core:server:doorBadge", { action.index, x, y, z })
                        elseif action.kind == "keypad" then
                            openKeypad(action.index)
                        elseif action.kind == "vaultClose" then
                            Events.CallRemote("qb-core:server:vaultClose", { action.index, x, y, z })
                        elseif action.kind == "vaultExit" then
                            Events.CallRemote("qb-core:server:vaultExit", { action.index, x, y, z })
                        elseif action.kind == "locker" then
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
    elseif cmd == "findmodel" then
        Events.CallRemote("qb-core:server:adminRequest", { "findmodel", message:match("^/%S+%s+(%S+)") or "" })
    elseif cmd == "hidemodel" then
        Events.CallRemote("qb-core:server:adminRequest", { "hidemodel", message:match("^/%S+%s+(%S+)") or "" })
    elseif cmd == "vaultdoor" then
        Events.CallRemote("qb-core:server:adminRequest", { "vaultdoor", message:match("^/%S+%s+(.+)$") or "" })
    elseif cmd == "vaultcode" then
        Events.CallRemote("qb-core:server:vaultSetCode", { message:match("^/%S+%s+(%S+)") or "", 1 })
    elseif cmd == "vaultcode2" then
        Events.CallRemote("qb-core:server:vaultSetCode", { message:match("^/%S+%s+(%S+)") or "", 2 })
    elseif cmd == "heistreset" then
        do local x, y, z = Game.GetCharCoordinates(myPed()); Events.CallRemote("qb-core:server:heistAdmin", { "reset", x, y, z }) end
    elseif cmd == "heiststatus" then
        do local x, y, z = Game.GetCharCoordinates(myPed()); Events.CallRemote("qb-core:server:heistAdmin", { "status", x, y, z }) end
    end
end)
