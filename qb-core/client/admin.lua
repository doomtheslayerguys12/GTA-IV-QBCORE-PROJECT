-- Admin tools (client side). Each command asks the server first; it only runs for usernames in the Admins list.
--   /tp x y z      teleport. Also takes the /pos output pasted as is, or just "x y" (finds the ground)
--   /noclip        fly through walls and doors (type again to stop)
--     W / S  forward / back      A / D  left / right
--     Space  up    Left Ctrl  down    Left Shift  fast    Left Alt  slow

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
-- Commands (server says OK first)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:adminAllowed", function(cmd, args)
    if cmd == "noclip" then
        setNoclip(not noclip)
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
    if cmd == "tp" or cmd == "noclip" then
        Events.CallRemote("qb-core:server:adminRequest", { cmd, rest or "" })
    end
end)
