-- Admin tools (client side). Each command asks the server first; it only runs for usernames in the Admins list.
--   /tp x y z      teleport. Also takes the /pos output pasted as is, or just "x y" (finds the ground)
--   /noclip        fly through walls and doors (type again to stop)
--     W / S  forward / back      A / D  left / right
--     Space  up    Left Ctrl  down    Left Shift  fast    Left Alt  slow
--   /car name      spawn a test vehicle (e.g. /car pcj, /car maverick, /car jetmax)
--   /dv            delete the vehicle you spawned (or the one you drive)

local KEY = { W = 17, S = 31, A = 30, D = 32, SPACE = 57, LCTRL = 29, LSHIFT = 42, LALT = 56 }

local noclip = false
local pos = nil -- noclip position, kept here so it doesn't drift

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function say(text)
    Game.PrintStringWithLiteralStringNow("STRING", text, 3000, 1)
    Chat.AddMessage(text)
end

-- these game functions are not confirmed in HappinessMP yet, so a failure must not break the script
local function try(fn, ...)
    if type(fn) ~= "function" then return false end
    return pcall(fn, ...)
end

-- The direction the camera looks (degrees, same as a heading); falls back to where the character faces
local function lookHeading(ped)
    local ok, cam = try(Game.GetGameCam)
    if ok and cam then
        local ok2, _, _, rz = try(Game.GetCamRot, cam)
        if ok2 and type(rz) == "number" and rz == rz then return rz, true end
    end
    return Game.GetCharHeading(ped), false
end

---------------------------------------------------------------------------
-- /noclip
---------------------------------------------------------------------------

local function setNoclip(on)
    local ped = myPed()
    if on == noclip then return end
    noclip = on
    QBCore.NoclipActive = on -- the heist walls let admins through while flying
    if on then
        local x, y, z = Game.GetCharCoordinates(ped)
        pos = { x = x, y = y, z = z }
        Game.FreezeCharPosition(ped, true)
        Game.SetCharInvincible(ped, true)
        try(Game.SetCharCollision, ped, false)
        say("Noclip ON - W/S/A/D move, Space up, Ctrl down, Shift fast, Alt slow. /noclip to stop")
    else
        try(Game.SetCharCollision, ped, true)
        Game.SetCharInvincible(ped, false)
        Game.FreezeCharPosition(ped, false)
        pos = nil
        say("Noclip OFF")
    end
end

Thread.Create(function()
    local tick = 0
    while true do
        if noclip and pos then
            local ped = myPed()
            if not Game.DoesCharExist(ped) or Game.IsCharDead(ped) then
                setNoclip(false)
            else
                local typing = Chat.IsInputActive() or WebUI.GetFocus() ~= -1
                local speed = 0.25
                if not typing then
                    if Game.IsGameKeyboardKeyPressed(KEY.LSHIFT) then speed = 1.0 end
                    if Game.IsGameKeyboardKeyPressed(KEY.LALT) then speed = 0.05 end
                end

                local heading, fromCamera = lookHeading(ped)
                local fwd, side, up = 0, 0, 0
                if not typing then
                    if Game.IsGameKeyboardKeyPressed(KEY.W) then fwd = fwd + 1 end
                    if Game.IsGameKeyboardKeyPressed(KEY.S) then fwd = fwd - 1 end
                    if Game.IsGameKeyboardKeyPressed(KEY.SPACE) then up = up + 1 end
                    if Game.IsGameKeyboardKeyPressed(KEY.LCTRL) then up = up - 1 end
                    local a, d = Game.IsGameKeyboardKeyPressed(KEY.A), Game.IsGameKeyboardKeyPressed(KEY.D)
                    if fromCamera then
                        if a then side = side - 1 end
                        if d then side = side + 1 end
                    else
                        -- no camera direction available: A / D turn instead
                        if a then heading = heading + 3.0 end
                        if d then heading = heading - 3.0 end
                    end
                end

                -- GTA heading: 0 = north (+y), counting up turns left
                local r = math.rad(heading)
                local fx, fy = -math.sin(r), math.cos(r)  -- forward
                local rx, ry = fy, -fx                      -- right
                pos.x = pos.x + (fx * fwd + rx * side) * speed
                pos.y = pos.y + (fy * fwd + ry * side) * speed
                pos.z = pos.z + up * speed

                Game.SetCharCoordinates(ped, pos.x, pos.y, pos.z)
                Game.SetCharHeading(ped, heading)

                tick = tick - 1
                if tick <= 0 then
                    tick = 30
                    Game.RequestCollisionAtPosn(pos.x, pos.y, pos.z)
                    -- show the real position (same numbers as /pos)
                    local cx, cy, cz = Game.GetCharCoordinates(ped)
                    Game.PrintStringWithLiteralStringNow("STRING",
                        ("NOCLIP  x = %.2f, y = %.2f, z = %.2f"):format(cx, cy, cz), 600, 1)
                end
            end
        end
        Thread.Pause(0)
    end
end)

---------------------------------------------------------------------------
-- /tp
---------------------------------------------------------------------------

local function teleport(x, y, z)
    local ped = myPed()
    local findGround = (z == nil)
    z = z or 100.0

    Game.FreezeCharPosition(ped, true)
    Game.RequestCollisionAtPosn(x, y, z)
    Game.LoadScene(x, y, z)
    Game.SetCharCoordinates(ped, x, y, z)

    Thread.Create(function()
        -- give the world a moment to load so we don't fall through it
        for _ = 1, 60 do
            Game.RequestCollisionAtPosn(x, y, z)
            if findGround then
                local found, gz = Game.GetGroundZFor3dCoord(x, y, 1000.0)
                if found then
                    z = gz + 1.0
                    findGround = false
                    Game.SetCharCoordinates(ped, x, y, z)
                end
            end
            Thread.Pause(0)
        end
        if noclip and pos then
            pos.x, pos.y, pos.z = x, y, z
        else
            Game.FreezeCharPosition(ped, false)
        end
        say(("Teleported to %.2f, %.2f, %.2f"):format(x, y, z))
    end)
end

---------------------------------------------------------------------------
-- /car name  and  /dv  (test vehicles)
---------------------------------------------------------------------------

local spawnedCar = nil -- the last vehicle we spawned (removed when we spawn the next one)

local function deleteVehicle(car)
    if car and Game.DoesVehicleExist(car) then
        Game.DeleteCar(car)
        return true
    end
    return false
end

local function spawnVehicle(name)
    name = tostring(name or ""):match("^%s*(%S+)")
    if not name then
        say("Usage: /car name   e.g. /car pcj (bike), /car maverick (helicopter), /car jetmax (boat)")
        return
    end
    local model = Game.GetHashKey(name)
    if not Game.IsModelInCdimage(model) then
        say("Unknown vehicle: " .. name)
        return
    end

    Thread.Create(function()
        Game.RequestModel(model)
        local waited = 0
        while not Game.HasModelLoaded(model) and waited < 5000 do
            Thread.Pause(10)
            waited = waited + 10
        end
        if not Game.HasModelLoaded(model) then
            say("Could not load " .. name)
            return
        end

        deleteVehicle(spawnedCar)
        local ped = myPed()
        local x, y, z = Game.GetCharCoordinates(ped)
        local heading = Game.GetCharHeading(ped)
        local car = Game.CreateCar(model, x, y, z, true) -- true = every player sees it
        Game.SetCarHeading(car, heading)
        Game.SetCarOnGroundProperly(car)
        Game.WarpCharIntoCar(ped, car)
        Game.MarkModelAsNoLongerNeeded(model)
        spawnedCar = car

        local okP, seats = pcall(Game.GetMaximumNumberOfPassengers, car)
        say(("Spawned %s (%s passenger seats). /dv removes it"):format(
            Game.GetDisplayNameFromVehicleModel(model), okP and tostring(seats) or "?"))
    end)
end

local function deleteCommand()
    local ped = myPed()
    if Game.IsCharInAnyCar(ped) then
        local car = Game.GetCarCharIsUsing(ped)
        if Game.GetDriverOfCar(car) == ped then
            if car == spawnedCar then spawnedCar = nil end
            Game.DeleteCar(car)
            say("Vehicle removed")
            return
        end
    end
    if deleteVehicle(spawnedCar) then
        spawnedCar = nil
        say("Vehicle removed")
    else
        say("No vehicle to remove (sit in it as the driver, or spawn one with /car)")
    end
end

---------------------------------------------------------------------------
-- Commands (server says OK first)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:adminAllowed", function(cmd, args)
    if cmd == "noclip" then
        setNoclip(not noclip)
    elseif cmd == "car" then
        spawnVehicle(args)
    elseif cmd == "dv" then
        deleteCommand()
    elseif cmd == "tp" then
        local n = {}
        for num in tostring(args):gmatch("-?%d+%.?%d*") do n[#n + 1] = tonumber(num) end
        if #n >= 3 then
            teleport(n[1], n[2], n[3])
        elseif #n == 2 then
            teleport(n[1], n[2], nil)
        else
            say("Usage: /tp x y z   (or paste the /pos output)")
        end
    end
end, true)

Events.Subscribe("chatCommand", function(message)
    local cmd, rest = message:match("^/(%S+)%s*(.*)$")
    if not cmd then return end
    cmd = cmd:lower()
    if cmd == "tp" or cmd == "noclip" or cmd == "car" or cmd == "dv" then
        Events.CallRemote("qb-core:server:adminRequest", { cmd, rest or "" })
    end
end)
