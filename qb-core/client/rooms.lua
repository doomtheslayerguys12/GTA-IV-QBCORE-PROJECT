-- Custom rooms (client side): the interview room (QBConfig.Interview) and the boss office (QBConfig.BossOffice).
-- Each room is a Blender model (addons/interview-room) standing on a flat game prop (the floor), with walls
-- kept by this script, game props as furniture and lights. Server side: server/rooms.lua.
--   Outside: marker at the room's Entrance, E = go in (the server checks who may)
--   Inside:  marker at the door, E = back out. The walls keep you inside the room.
-- Admin commands (the room name is optional; without it the nearest room is used):
--   /roomedit [interview|boss] [here]    place the room          /furnedit [room]   arrange the furniture
--   /furnadd MODEL [room]                add a prop               /basetest [model]  test a floor prop

local ROOMS = {} -- [name] = function() -> squared distance from us to that room (for the commands)

-- which room a command means: "/cmd boss ..." -> boss; otherwise the nearest one
local function pickRoom(word)
    if word and ROOMS[word] then return word, true end
    local best, bestD = nil, math.huge
    for name, dist2 in pairs(ROOMS) do
        local d = dist2()
        if d < bestD then best, bestD = name, d end
    end
    return best, false
end

local function setupRoom(ROOM, Cfg)
if not Cfg then return end
local LABEL = Cfg.Label or ROOM
local CL = "qb-core:client:room:" .. ROOM .. ":"
local SV = "qb-core:server:room:" .. ROOM .. ":"
-- the room's placement: from the config, replaced by the one an admin saved with /roomedit
local R = {
    x = Cfg.Room.x, y = Cfg.Room.y, z = Cfg.Room.z, heading = Cfg.Room.heading or 0.0,
    width = Cfg.Room.width, length = Cfg.Room.length, height = Cfg.Room.height or 3.8,
    doorY = Cfg.InnerDoor.y,
}
local KEY = Cfg.UseKey or 18
local MARGIN = 0.35 -- how close you can get to a wall (metres)

local inRoom = false
local waiting = false

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end
local function hint(text) Game.PrintStringWithLiteralStringNow("STRING", text, 1100, 1) end
local function canUseKeys() return not Chat.IsInputActive() and WebUI.GetFocus() == -1 end

-- room space (x = across, y = along, both from the centre) <-> world, using the room's turn
local cosH, sinH = 1.0, 0.0
local function toWorld(lx, ly) return R.x + lx * cosH - ly * sinH, R.y + lx * sinH + ly * cosH end
local function toLocal(x, y)
    local dx, dy = x - R.x, y - R.y
    return dx * cosH + dy * sinH, -dx * sinH + dy * cosH
end

local doorX, doorY = 0.0, 0.0
local function roomChanged()
    local rad = math.rad(R.heading or 0.0)
    cosH, sinH = math.cos(rad), math.sin(rad)
    doorX, doorY = toWorld(Cfg.InnerDoor.x or 0.0, R.doorY)
end
roomChanged()
-- other scripts (client/cctv.lua) find a room's spots through this: QBCore.Rooms.boss.toWorld(x, y)
QBCore.Rooms = QBCore.Rooms or {}
QBCore.Rooms[ROOM] = { label = LABEL, toWorld = function(lx, ly) return toWorld(lx, ly) end,
    floorZ = function() return R.z - ((Cfg.Base or {}).drop or 1.0) end, standZ = function() return R.z end }
ROOMS[ROOM] = function()
    local x, y, z = Game.GetCharCoordinates(Game.GetPlayerChar(Game.GetPlayerId()))
    return (x - R.x) ^ 2 + (y - R.y) ^ 2 + ((z - R.z) * 3) ^ 2
end

---------------------------------------------------------------------------
-- The base: inside the building there is no floor, so a flat game prop with collision is spawned
-- (frozen, only in our game) with its top surface where the feet go. The room model covers it.
---------------------------------------------------------------------------

local function loadModel(hash)
    Game.RequestModel(hash)
    for _ = 1, 200 do
        if Game.HasModelLoaded(hash) then return true end
        Thread.Pause(10)
        Game.RequestModel(hash)
    end
    return false
end

-- spawn `model` frozen so its TOP is at height topZ. Returns the object or nil + reason.
local function spawnFlat(model, x, y, topZ, heading, visible)
    local hash = Game.GetHashKey(model)
    if not Game.IsModelInCdimage(hash) then return nil, "unknown model " .. model end
    if not loadModel(hash) then return nil, "could not load " .. model end
    local top = 0.0
    local okD, _, _, _, _, _, maxZ = pcall(Game.GetModelDimensions, hash) -- min x y z, max x y z
    if okD and type(maxZ) == "number" then top = maxZ end
    local ok, obj = pcall(Game.CreateObjectNoOffset, hash, x, y, topZ - top, false)
    Game.MarkModelAsNoLongerNeeded(hash)
    if not ok or not obj or obj == 0 then return nil, "could not create " .. model end
    pcall(Game.SetObjectHeading, obj, heading or 0.0)
    pcall(Game.FreezeObjectPosition, obj, true)
    pcall(Game.SetObjectCollision, obj, true)
    if visible == false then pcall(Game.SetObjectVisible, obj, false) end
    return obj, top
end

local function deleteObj(obj)
    if obj and Game.DoesObjectExist(obj) then pcall(Game.DeleteObject, obj) end
end

local base = nil
local baseTop = 0.0 -- height of the base model's top above its origin
local B = Cfg.Base or {}
local function feetZ() return R.z - (B.drop or 1.0) end

-- the room model (Blender): its origin is OFFSET away from the room centre (see obj2odr.ps1)
local roomObj = nil
local afterRoomMove = function() end -- (set further down: moves the furniture along)
local M = Cfg.Model or {}
local function modelSpot()
    local o = M.offset or { x = 0, y = 0, z = 0 }
    local x, y = toWorld(-(o.x or 0), -(o.y or 0))
    return x, y, feetZ() - (o.z or 0)
end

-- put the base and the room model where the room is (after it moved)
local function placeBase()
    if base and Game.DoesObjectExist(base) then
        pcall(Game.SetObjectCoordinates, base, R.x, R.y, feetZ() - baseTop)
        pcall(Game.SetObjectHeading, base, (R.heading or 0.0) + (B.heading or 0.0))
    end
    if roomObj and Game.DoesObjectExist(roomObj) then
        local x, y, z = modelSpot()
        pcall(Game.SetObjectCoordinates, roomObj, x, y, z)
        pcall(Game.SetObjectHeading, roomObj, R.heading or 0.0)
    end
    afterRoomMove()
end

local function spawnRoomModel()
    if not M.name then return end
    local hash = Game.GetHashKey(M.name)
    if not Game.IsModelInCdimage(hash) or not loadModel(hash) then
        QBCore.Log(LABEL .. ": model " .. M.name .. " not found")
        return
    end
    local x, y, z = modelSpot()
    local ok, obj = pcall(Game.CreateObjectNoOffset, hash, x, y, z, false)
    Game.MarkModelAsNoLongerNeeded(hash)
    if not ok or not obj or obj == 0 then return end
    pcall(Game.SetObjectHeading, obj, R.heading or 0.0)
    pcall(Game.FreezeObjectPosition, obj, true)
    roomObj = obj
end

-- the server sends the placement saved with /roomedit
Events.Subscribe(CL .. "place", function(json)
    local d = JSON.Decode(json)
    if type(d) ~= "table" then return end
    for _, k in ipairs({ "x", "y", "z", "heading", "width", "length", "height", "doorY" }) do
        if tonumber(d[k]) then R[k] = tonumber(d[k]) end
    end
    roomChanged()
    placeBase()
end, true)

---------------------------------------------------------------------------
-- Furniture: game props, frozen, only in our own game, placed relative to the room
-- (QBConfig.Interview.Furniture, or the list an admin saved with /furnedit)
---------------------------------------------------------------------------

local furnList = {}
for i, it in ipairs(Cfg.Furniture or {}) do
    furnList[i] = { model = it.model, x = it.x or 0, y = it.y or 0, z = it.z or 0, h = it.h or 0 }
end
local furnObjs = {}  -- [index] = object
local bottomOf = {}  -- [model] = how far below its origin the model's lowest point is (so it stands on the floor)

local function placeItem(i)
    local it, obj = furnList[i], furnObjs[i]
    if not it or not obj or not Game.DoesObjectExist(obj) then return end
    local x, y = toWorld(it.x, it.y)
    pcall(Game.SetObjectCoordinates, obj, x, y, feetZ() + it.z - (bottomOf[it.model] or 0))
    pcall(Game.SetObjectHeading, obj, (R.heading or 0.0) + it.h)
end

local function placeAllFurniture()
    for i in pairs(furnObjs) do placeItem(i) end
end

local function spawnItem(i)
    local it = furnList[i]
    local hash = Game.GetHashKey(it.model)
    if not Game.IsModelInCdimage(hash) then
        QBCore.Log(LABEL .. " furniture: unknown model " .. it.model)
        furnObjs[i] = false -- don't try again
        return
    end
    if not loadModel(hash) then return end
    if bottomOf[it.model] == nil then
        local okD, _, _, minZ = pcall(Game.GetModelDimensions, hash)
        bottomOf[it.model] = (okD and type(minZ) == "number") and minZ or 0
    end
    local x, y = toWorld(it.x, it.y)
    local ok, obj = pcall(Game.CreateObjectNoOffset, hash, x, y, feetZ() + it.z - bottomOf[it.model], false)
    Game.MarkModelAsNoLongerNeeded(hash)
    if not ok or not obj or obj == 0 then return end
    pcall(Game.FreezeObjectPosition, obj, true)
    furnObjs[i] = obj
    placeItem(i)
end

-- Must run inside a Thread. One at a time (two at once could spawn an item twice).
local furnSpawning = false
local function spawnFurniture()
    if furnSpawning then return end
    furnSpawning = true
    for i in ipairs(furnList) do
        local obj = furnObjs[i]
        if obj ~= false and not (obj and Game.DoesObjectExist(obj)) then spawnItem(i) end
    end
    furnSpawning = false
end

local function deleteFurniture()
    for i, obj in pairs(furnObjs) do
        if obj then deleteObj(obj) end
        furnObjs[i] = nil
    end
end

afterRoomMove = placeAllFurniture

-- the server sends the list saved with /furnedit
Events.Subscribe(CL .. "furniture", function(json)
    local d = JSON.Decode(json)
    if type(d) ~= "table" then return end
    deleteFurniture()
    furnList = {}
    for i, it in ipairs(d) do
        furnList[i] = { model = tostring(it.model), x = tonumber(it.x) or 0, y = tonumber(it.y) or 0,
                        z = tonumber(it.z) or 0, h = tonumber(it.h) or 0 }
    end
    -- (they are spawned again by the loop below while we are near the room)
end, true)

-- spawn the base and the room model if they are missing (also called right before teleporting in,
-- so the floor is there before you land). Must run inside a Thread.
local spawning = false
local function ensureRoomObjects()
    if spawning then
        while spawning do Thread.Pause(20) end
        return
    end
    spawning = true
    if B.model and not (base and Game.DoesObjectExist(base)) then
        local obj, topOrErr = spawnFlat(B.model, R.x, R.y, feetZ(), (R.heading or 0.0) + (B.heading or 0.0), B.visible)
        base = obj
        if obj then baseTop = topOrErr or 0.0 else QBCore.Log(LABEL .. " base: " .. tostring(topOrErr)) end
    end
    if not (roomObj and Game.DoesObjectExist(roomObj)) then spawnRoomModel() end
    spawnFurniture()
    spawning = false
end

-- keep them there while we are near the room (they only exist in our own game)
Thread.Create(function()
    while true do
        Thread.Pause(500)
        local x, y, z = Game.GetCharCoordinates(myPed())
        -- start loading early (100 m), so the room is ready when you get there
        local close = (x - R.x) ^ 2 + (y - R.y) ^ 2 < 100 * 100 and math.abs(z - R.z) < 60
        if close then
            ensureRoomObjects()
            if not base or not roomObj then Thread.Pause(3000) end
        else
            if base then deleteObj(base); base = nil end
            if roomObj then deleteObj(roomObj); roomObj = nil end
            deleteFurniture()
        end
    end
end)

-- /basetest [model]  : spawn a flat prop at your feet to check you can stand on it
-- /basetest off      : remove it.   Without a model it uses QBConfig.Interview.Base.model
local testObj = nil
Events.Subscribe("chatCommand", function(message)
    local cmd, arg = message:match("^/(%S+)%s*(%S*)")
    if not cmd or cmd:lower() ~= "basetest" or ROOM ~= "interview" then return end
    deleteObj(testObj)
    testObj = nil
    if arg == "off" then return Chat.AddMessage("Base test removed") end
    local model = arg ~= "" and arg or B.model
    Thread.Create(function()
        local ped = myPed()
        local x, y, z = Game.GetCharCoordinates(ped)
        local h = Game.GetCharHeading(ped)
        -- 5 m in front of you, top at your feet: walk onto it
        local fx, fy = x - math.sin(math.rad(h)) * 5.0, y + math.cos(math.rad(h)) * 5.0
        local obj, err = spawnFlat(model, fx, fy, z - 1.0, h, true)
        if not obj then return Chat.AddMessage("Base test: " .. tostring(err)) end
        testObj = obj
        Chat.AddMessage("Base test: " .. model .. " spawned 5 m in front of you - walk onto it. /basetest off removes it")
    end)
end)

local function marker(x, y, z)
    if QBCore.CctvActive then return end -- (hidden on the CCTV view)
    Game.DrawColouredCylinder(x, y, z - 1.0, 0.5, 0.15, 47, 125, 225, 150)
end

local function near(x, y, z, ax, ay, az, d)
    local dx, dy, dz = x - ax, y - ay, z - az
    return dx * dx + dy * dy + dz * dz <= d * d
end

-- move there and wait until the floor has loaded, so nobody falls through
local function teleport(x, y, z, heading, intoRoom)
    local ped = myPed()
    Game.DoScreenFadeOut(250)
    QBCore.WaitFor(function() return Game.IsScreenFadedOut() end, 600)
    Game.FreezeCharPosition(ped, true)
    Game.RequestCollisionAtPosn(x, y, z)
    Game.LoadScene(x, y, z)
    Game.SetCharCoordinates(ped, x, y, z) -- (z as /pos gives it, like the spawn points)
    Game.SetCharHeading(ped, heading or 0.0)
    if intoRoom then
        -- the floor of the room is a spawned prop: it must exist before we let go, or we fall
        ensureRoomObjects()
        QBCore.WaitFor(function() return base ~= nil and Game.DoesObjectExist(base) end, 5000)
        Game.SetCharCoordinates(ped, x, y, z) -- once more, now standing on it
    end
    Thread.Pause(400)
    Game.FreezeCharPosition(ped, false)
    Game.DoScreenFadeIn(250)
end

Events.Subscribe(CL .. "enter", function(ok, message)
    waiting = false
    if not ok then return hint(message) end
    Thread.Create(function()
        -- a step inside the door, facing into the room
        local ix, iy = toWorld(Cfg.InnerDoor.x or 0.0, R.doorY + 1.2)
        teleport(ix, iy, R.z, (R.heading or 0.0), true)
        inRoom = true
    end)
end, true)

-- the walls: inside the room you can't walk out through them
local function keepInside(ped)
    if QBCore.NoclipActive then return end -- admins flying with /noclip pass through (e.g. to edit)
    local x, y, z = Game.GetCharCoordinates(ped)
    if math.abs(z - R.z) > (R.height or 3.8) + 2.0 then inRoom = false; return end -- left some other way
    local lx, ly = toLocal(x, y)
    local hx, hy = R.width / 2 - MARGIN, R.length / 2 - MARGIN
    if math.abs(lx) <= hx and math.abs(ly) <= hy then return end -- inside: nothing to do
    if math.abs(lx) > hx + 6 or math.abs(ly) > hy + 6 then inRoom = false; return end -- far away: not in the room
    -- past a wall: back a few cm INSIDE the line (exactly on it, rounding kept you "outside" every
    -- frame and the constant moving back froze you against the wall)
    local IN = 0.06
    local cx = math.max(-(hx - IN), math.min(hx - IN, lx))
    local cy = math.max(-(hy - IN), math.min(hy - IN, ly))
    if math.abs(lx) <= hx then cx = lx end -- only correct the direction that is past the wall
    if math.abs(ly) <= hy then cy = ly end
    local wx, wy = toWorld(cx, cy)
    Game.SetCharCoordinatesNoOffset(ped, wx, wy, z)
end

Thread.Create(function()
    while true do
        Thread.Pause(0)
        local ped = myPed()
        if not Game.IsCharDead(ped) and not Game.IsCharInAnyCar(ped) then
            local x, y, z = Game.GetCharCoordinates(ped)
            local E = Cfg.Entrance

            -- in front of the bank
            if E and near(x, y, z, E.x, E.y, E.z, 25.0) then
                marker(E.x, E.y, E.z)
                if near(x, y, z, E.x, E.y, E.z, 1.3) then
                    hint("E: " .. LABEL)
                    if canUseKeys() and not waiting and Game.IsGameKeyboardKeyJustPressed(KEY) then
                        waiting = true
                        Events.CallRemote(SV .. "enter", {})
                    end
                end
            end

            -- in the room
            -- inside the room however you got there (marker, /noclip, /roomedit...): the walls hold you
            if not inRoom and not QBCore.NoclipActive and z > R.z - 1.5 and z < R.z + (R.height or 3.8) then
                local lx, ly = toLocal(x, y)
                if math.abs(lx) <= R.width / 2 and math.abs(ly) <= R.length / 2 then inRoom = true end
            end

            if inRoom then
                keepInside(ped)
                marker(doorX, doorY, R.z)
                if near(x, y, z, doorX, doorY, R.z, 1.3) then
                    hint("E: leave the " .. LABEL)
                    if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(KEY) then
                        inRoom = false
                        Thread.Create(function()
                            local X = Cfg.Exit or Cfg.Entrance
                            if not X then return Chat.AddMessage("This room has no exit set (Exit / Entrance in the config)") end
                            teleport(X.x, X.y, X.z, X.heading or 0.0)
                        end)
                    end
                end
            end
        end
    end
end)

---------------------------------------------------------------------------
-- /roomedit [room] : place the room in game (admins save it; everyone gets it)
--   /roomedit here   first moves the room to where you stand
--   Arrows      move (along the room)       PgUp / PgDn   up / down
--   Z / X       turn                        [ / ]         narrower / wider
--   ; / '       shorter / longer            9 / 0         door further in / out (along the room)
--   hold Shift  slow and exact              Enter         save      Backspace   cancel
-- The base, the walls (shown as posts at the corners) and the door move together.
---------------------------------------------------------------------------

local K = { UP = 200, DOWN = 208, LEFT = 203, RIGHT = 205, PGUP = 201, PGDN = 209, Z = 44, X = 45,
            LBR = 26, RBR = 27, SEMI = 39, APOS = 40, N9 = 10, N0 = 11, SHIFT = 42, ENTER = 28, BACK = 14 }
local editing = false

local function post(lx, ly, r, g, b)
    local x, y = toWorld(lx, ly)
    Game.DrawColouredCylinder(x, y, feetZ(), 0.12, R.height or 3.8, r, g, b, 160)
end

local function down(k) return Game.IsGameKeyboardKeyPressed(k) end

local function startEdit(here)
    if editing then return end
    if here then
        local x, y, z = Game.GetCharCoordinates(myPed())
        R.x, R.y, R.z = x, y, z
        roomChanged()
        placeBase()
    end
    local backup = {}
    for k, v in pairs(R) do backup[k] = v end
    editing = true
    QBCore.BagEditing = true -- (the phone ignores the arrow keys meanwhile)
    Thread.Create(function()
        local last = Game.GetGameTimer()
        while editing do
            Thread.Pause(0)
            local now = Game.GetGameTimer()
            local dt = math.min(0.1, (now - last) / 1000)
            last = now
            local slow = down(K.SHIFT)
            local move = (slow and 0.3 or 2.0) * dt   -- metres per second
            local turn = (slow and 5 or 35) * dt      -- degrees per second
            local changed = false
            local mx, my = 0, 0
            if down(K.LEFT) then mx = mx - move end
            if down(K.RIGHT) then mx = mx + move end
            if down(K.UP) then my = my + move end
            if down(K.DOWN) then my = my - move end
            if mx ~= 0 or my ~= 0 then
                R.x = R.x + mx * cosH - my * sinH
                R.y = R.y + mx * sinH + my * cosH
                changed = true
            end
            if down(K.PGUP) then R.z = R.z + move; changed = true end
            if down(K.PGDN) then R.z = R.z - move; changed = true end
            if down(K.Z) then R.heading = (R.heading - turn) % 360; changed = true end
            if down(K.X) then R.heading = (R.heading + turn) % 360; changed = true end
            if down(K.LBR) then R.width = math.max(3, R.width - move); changed = true end
            if down(K.RBR) then R.width = math.min(14, R.width + move); changed = true end
            if down(K.SEMI) then R.length = math.max(3, R.length - move); changed = true end
            if down(K.APOS) then R.length = math.min(14, R.length + move); changed = true end
            if down(K.N9) then R.doorY = R.doorY + move; changed = true end
            if down(K.N0) then R.doorY = R.doorY - move; changed = true end
            if changed then roomChanged(); placeBase() end

            -- show it: posts at the 4 corners (blue), the door (green)
            local hw, hl = R.width / 2, R.length / 2
            post(-hw, -hl, 47, 125, 225); post(hw, -hl, 47, 125, 225)
            post(-hw, hl, 47, 125, 225); post(hw, hl, 47, 125, 225)
            post(Cfg.InnerDoor.x or 0.0, R.doorY, 60, 200, 90)
            Game.PrintStringWithLiteralStringNow("STRING", ("ROOM EDIT  %.2f %.2f %.2f  turn %.0f  size %.1f x %.1f  door %.1f   Enter save  Backspace cancel")
                :format(R.x, R.y, R.z, R.heading, R.width, R.length, R.doorY), 100, 1)

            if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(K.ENTER) then
                Events.CallRemote(SV .. "placeSave", { JSON.Encode(R) })
                editing = false
            elseif canUseKeys() and Game.IsGameKeyboardKeyJustPressed(K.BACK) then
                for k, v in pairs(backup) do R[k] = v end
                roomChanged(); placeBase()
                Chat.AddMessage("Room edit cancelled")
                editing = false
            end
        end
        QBCore.BagEditing = false
    end)
    Chat.AddMessage("Room edit: arrows move, PgUp/PgDn height, Z/X turn, [ ] width, ; ' length, 9/0 door, Shift slow, Enter save, Backspace cancel")
end

Events.Subscribe("chatCommand", function(message)
    local w = {}
    for word in message:gmatch("%S+") do w[#w + 1] = word end
    if (w[1] or ""):lower() ~= "/roomedit" then return end
    local room, named = pickRoom(w[2])
    if room ~= ROOM then return end
    startEdit((named and w[3] or w[2]) == "here")
    Chat.AddMessage("Editing: " .. LABEL)
end)

---------------------------------------------------------------------------
-- /furnedit : arrange the furniture in game (admins save; everyone gets it)
--   N / M       previous / next item (the selected one has a yellow ring)
--   Arrows      move (along the room)       PgUp / PgDn   up / down
--   Z / X       turn                        hold Shift    slow and exact
--   Delete      remove the item             Enter save    Backspace cancel
-- /furnadd MODEL  adds a prop where you stand (e.g. /furnadd GB_armchair_1) and selects it
---------------------------------------------------------------------------

local FK = { N = 49, M = 50, DEL = 211 }
local furnEditing = false
local furnSel = 1

local function copyList(list)
    local out = {}
    for i, it in ipairs(list) do out[i] = { model = it.model, x = it.x, y = it.y, z = it.z, h = it.h } end
    return out
end

local function startFurnEdit()
    if furnEditing then return end
    if editing then return Chat.AddMessage("Finish /roomedit first") end
    local backup = copyList(furnList)
    furnEditing = true
    furnSel = math.max(1, math.min(furnSel, #furnList))
    QBCore.BagEditing = true -- (the phone ignores the arrow keys meanwhile)
    Thread.Create(function()
        local last = Game.GetGameTimer()
        while furnEditing do
            Thread.Pause(0)
            local now = Game.GetGameTimer()
            local dt = math.min(0.1, (now - last) / 1000)
            last = now
            local keys = canUseKeys()
            if keys and Game.IsGameKeyboardKeyJustPressed(FK.N) and #furnList > 0 then furnSel = (furnSel - 2) % #furnList + 1 end
            if keys and Game.IsGameKeyboardKeyJustPressed(FK.M) and #furnList > 0 then furnSel = furnSel % #furnList + 1 end

            local it = furnList[furnSel]
            if it and keys then
                local slow = down(K.SHIFT)
                local move = (slow and 0.15 or 1.0) * dt
                local turn = (slow and 10 or 60) * dt
                local changed = false
                if down(K.LEFT) then it.x = it.x - move; changed = true end
                if down(K.RIGHT) then it.x = it.x + move; changed = true end
                if down(K.UP) then it.y = it.y + move; changed = true end
                if down(K.DOWN) then it.y = it.y - move; changed = true end
                if down(K.PGUP) then it.z = it.z + move; changed = true end
                if down(K.PGDN) then it.z = it.z - move; changed = true end
                if down(K.Z) then it.h = (it.h - turn) % 360; changed = true end
                if down(K.X) then it.h = (it.h + turn) % 360; changed = true end
                if changed then placeItem(furnSel) end

                if Game.IsGameKeyboardKeyJustPressed(FK.DEL) then
                    -- remove it: delete all objects, the list shrinks, the loop spawns them again
                    table.remove(furnList, furnSel)
                    deleteFurniture()
                    furnSel = math.max(1, math.min(furnSel, #furnList))
                    Thread.Create(spawnFurniture)
                end
            end

            it = furnList[furnSel]
            if it then
                local x, y = toWorld(it.x, it.y)
                Game.DrawColouredCylinder(x, y, feetZ() + it.z, 0.45, 0.04, 255, 210, 40, 170)
                Game.PrintStringWithLiteralStringNow("STRING", ("FURNITURE %d/%d  %s  x %.2f y %.2f z %.2f turn %.0f   N/M select  Del remove  Enter save  Backspace cancel")
                    :format(furnSel, #furnList, it.model, it.x, it.y, it.z, it.h), 100, 1)
            else
                Game.PrintStringWithLiteralStringNow("STRING", "No furniture - add some with /furnadd MODEL.  Enter save  Backspace cancel", 100, 1)
            end

            if keys and Game.IsGameKeyboardKeyJustPressed(K.ENTER) then
                Events.CallRemote(SV .. "furnitureSave", { JSON.Encode(furnList) })
                furnEditing = false
            elseif keys and Game.IsGameKeyboardKeyJustPressed(K.BACK) then
                deleteFurniture()
                furnList = backup
                Thread.Create(spawnFurniture)
                Chat.AddMessage("Furniture edit cancelled")
                furnEditing = false
            end
        end
        QBCore.BagEditing = false
    end)
    Chat.AddMessage("Furniture edit: N/M select, arrows move, PgUp/PgDn height, Z/X turn, Shift slow, Del remove, Enter save, Backspace cancel")
end

Events.Subscribe("chatCommand", function(message)
    local w = {}
    for word in message:gmatch("%S+") do w[#w + 1] = word end
    local cmd = (w[1] or ""):lower()
    if cmd == "/furnedit" then
        if pickRoom(w[2]) ~= ROOM then return end
        startFurnEdit()
        Chat.AddMessage("Arranging: " .. LABEL)
    elseif cmd == "/furnadd" then
        local model = w[2]
        if pickRoom(w[3]) ~= ROOM then return end
        if not model then return Chat.AddMessage("Usage: /furnadd MODEL [room]   (e.g. /furnadd GB_armchair_1)") end
        if not Game.IsModelInCdimage(Game.GetHashKey(model)) then return Chat.AddMessage("Unknown model: " .. model) end
        local x, y = Game.GetCharCoordinates(myPed())
        local lx, ly = toLocal(x, y)
        furnList[#furnList + 1] = { model = model, x = lx, y = ly, z = 0, h = 0 }
        furnSel = #furnList
        Thread.Create(spawnFurniture)
        startFurnEdit()
        Chat.AddMessage("Added " .. model .. " to the " .. LABEL .. " - place it, then Enter to save")
    end
end)

---------------------------------------------------------------------------
-- Lights (QBConfig.Interview.Lights): drawn every frame while we are near the room.
-- Point lights light the whole room; "spot" lights shine down in a cone (spot = cone angle).
---------------------------------------------------------------------------

Thread.Create(function()
    local lights = Cfg.Lights or {}
    if #lights == 0 then return end
    while true do
        local x, y, z = Game.GetCharCoordinates(myPed())
        if (x - R.x) ^ 2 + (y - R.y) ^ 2 < 35 * 35 and math.abs(z - R.z) < 12 then
            Thread.Pause(0)
            local floor = feetZ()
            for _, L in ipairs(lights) do
                local lx, ly = toWorld(L.x or 0, L.y or 0)
                local lz = floor + (L.z or 3.0)
                if L.spot then
                    pcall(Game.DrawSpotLight, lx, ly, lz, 0.0, 0.0, -1.0, L.r or 255, L.g or 240, L.b or 220,
                        L.range or 6.0, L.intensity or 1.5, (L.spot or 50) * 0.6, L.spot or 50)
                else
                    pcall(Game.DrawLightWithRange, lx, ly, lz, L.r or 255, L.g or 240, L.b or 220,
                        L.range or 8.0, L.intensity or 1.5)
                end
                -- the glowing lamp itself, just under the ceiling
                pcall(Game.DrawCoronaWithIntensity, lx, ly, lz + 0.2, 60.0, L.r or 255, L.g or 240, L.b or 220, 1.5)
            end
        else
            Thread.Pause(500)
        end
    end
end)
end

setupRoom("interview", QBConfig.Interview)
setupRoom("boss", QBConfig.BossOffice)
