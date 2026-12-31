-- CCTV (client side): at the CCTV desk in the boss office, E shows the bank's security cameras full screen.
--   Left / Right  switch camera        E or Backspace   stop watching
-- Admin commands:
--   /cctvadd NAME   adds a camera that sees what your game camera sees now (stand / look, then type it)
--   /cctvscan       adds the bank's own 20 security cameras (from the game data, works anywhere)
--   /cctvlist       lists the cameras          /cctvdel NUMBER   removes one  (/cctvdel all = every one)
--   /cctvshow       shows every camera in the world (red = view, yellow dots = direction)
--   /cctvset NUMBER that camera takes your current view (look where it should look first)
-- While watching: A/D turn, W/S tilt, Z/X zoom, Enter saves that view (admins)
-- Cameras: server/cctv.lua (world_settings "cctv_cameras"). Desk spot: QBConfig.BossOffice.CCTV.Station.

local Cfg = (QBConfig.BossOffice or {}).CCTV
if not Cfg then return end

local KEY_USE = 18 -- E
local K = { LEFT = 203, RIGHT = 205, UP = 200, DOWN = 208, PGUP = 201, PGDN = 209, BACK = 14, ENTER = 28,
            A = 30, D = 32, W = 17, S = 31, Z = 44, X = 45 }
local cameras = {}
local watching = false

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end
local function canUseKeys() return not Chat.IsInputActive() and WebUI.GetFocus() == -1 end
local function hint(text, ms) Game.PrintStringWithLiteralStringNow("STRING", text, ms or 1100, 1) end

Events.Subscribe("qb-core:client:cctvCameras", function(json)
    local d = JSON.Decode(json)
    cameras = type(d) == "table" and d or {}
end, true)

-- where the desk spot is now (the boss office can be moved with /roomedit boss)
local function stationSpot()
    local room = QBCore.Rooms and QBCore.Rooms.boss
    if not room then return nil end
    local x, y = room.toWorld(Cfg.Station.x or 0, Cfg.Station.y or 0)
    return x, y, room.standZ()
end

local function watch()
    if watching then return end
    if #cameras == 0 then return hint("No cameras yet - an admin adds them with /cctvadd NAME", 3000) end
    watching = true
    QBCore.BagEditing = true -- the phone ignores the arrow keys meanwhile
    Thread.Create(function()
        local ped = myPed()
        local index = 1
        Game.FreezeCharPosition(ped, true)
        -- the game only fully loads an interior while YOUR character is inside it (from outside the
        -- camera saw missing walls). So while watching, the character waits invisibly next to the
        -- camera being watched, and comes back to this spot afterwards.
        local homeX, homeY, homeZ = Game.GetCharCoordinates(ped)
        local homeH = Game.GetCharHeading(ped)
        pcall(Game.SetCharVisible, ped, false)
        -- the bank's staff-only walls let a noclip admin through; the invisible watcher must pass too
        local hadNoclip = QBCore.NoclipActive
        QBCore.NoclipActive = true
        QBCore.CctvActive = true -- other scripts hide their markers meanwhile
        Game.DoScreenFadeOut(200)
        QBCore.WaitFor(function() return Game.IsScreenFadedOut() end, 500)
        local cam = Game.CreateCam(14)
        local function show(i)
            local c = cameras[i]
            if not c then return end
            Game.RequestCollisionAtPosn(c.x, c.y, c.z)
            -- (frozen, invisible) 1 m in front of the camera = inside the room it films, so that room loads
            local fr = math.rad(c.rz or 0)
            Game.SetCharCoordinates(ped, c.x - math.sin(fr) * 1.0, c.y + math.cos(fr) * 1.0, c.z - 1.6)
            pcall(Game.LoadScene, c.x, c.y, c.z) -- load what the camera sees
            Game.SetCamPos(cam, c.x, c.y, c.z)
            Game.SetCamRot(cam, c.rx or -20.0, 0.0, c.rz or 0.0)
            pcall(Game.SetCamFov, cam, c.fov or 60.0)
        end
        show(index)
        Game.SetCamActive(cam, true)
        Game.SetCamPropagate(cam, true)
        Game.ActivateScriptedCams(true, true)
        Game.DisplayHud(false)
        Game.DisplayRadar(false)
        if QBCore.SetMoneyHudVisible then QBCore.SetMoneyHudVisible(false) end
        if QBCore.SetVoiceHudVisible then QBCore.SetVoiceHudVisible(false) end
        Game.DoScreenFadeIn(200)

        local last = Game.GetGameTimer()
        while watching do
            Thread.Pause(0)
            local c = cameras[index]
            if not c then break end
            local now = Game.GetGameTimer()
            local dt = math.min(0.1, (now - last) / 1000)
            last = now
            local t = os.date("%d/%m/%Y  %H:%M:%S")
            hint(("CCTV  CAM %d/%d  %s   %s   REC    Left/Right camera  A/D W/S aim  Z/X zoom  Up/Down PgUp/PgDn move  Enter save  E stop")
                :format(index, #cameras, c.name or "", t), 100)
            if canUseKeys() then
                if Game.IsGameKeyboardKeyJustPressed(K.RIGHT) then index = index % #cameras + 1; show(index) end
                if Game.IsGameKeyboardKeyJustPressed(K.LEFT) then index = (index - 2) % #cameras + 1; show(index) end
                -- aim the camera (A/D turn, W/S tilt, Z/X zoom); Enter saves it for everyone (admins)
                local changed = false
                if Game.IsGameKeyboardKeyPressed(K.A) then c.rz = (c.rz or 0) + 40 * dt; changed = true end
                if Game.IsGameKeyboardKeyPressed(K.D) then c.rz = (c.rz or 0) - 40 * dt; changed = true end
                if Game.IsGameKeyboardKeyPressed(K.W) then c.rx = math.min(30, (c.rx or -20) + 30 * dt); changed = true end
                if Game.IsGameKeyboardKeyPressed(K.S) then c.rx = math.max(-89, (c.rx or -20) - 30 * dt); changed = true end
                if Game.IsGameKeyboardKeyPressed(K.Z) then c.fov = math.max(20, (c.fov or 60) - 25 * dt); changed = true end
                if Game.IsGameKeyboardKeyPressed(K.X) then c.fov = math.min(100, (c.fov or 60) + 25 * dt); changed = true end
                -- move the view (Up/Down = forward/back along the view, PgUp/PgDn = up/down): out of the camera body
                local step = 0.6 * dt
                local rad = math.rad(c.rz or 0)
                if Game.IsGameKeyboardKeyPressed(K.UP) then c.x = c.x - math.sin(rad) * step; c.y = c.y + math.cos(rad) * step; changed = true end
                if Game.IsGameKeyboardKeyPressed(K.DOWN) then c.x = c.x + math.sin(rad) * step; c.y = c.y - math.cos(rad) * step; changed = true end
                if Game.IsGameKeyboardKeyPressed(K.PGUP) then c.z = c.z + step; changed = true end
                if Game.IsGameKeyboardKeyPressed(K.PGDN) then c.z = c.z - step; changed = true end
                if changed then
                    Game.SetCamPos(cam, c.x, c.y, c.z)
                    Game.SetCamRot(cam, c.rx, 0.0, c.rz)
                    pcall(Game.SetCamFov, cam, c.fov)
                end
                if Game.IsGameKeyboardKeyJustPressed(K.ENTER) then
                    Events.CallRemote("qb-core:server:cctvUpdate", { index, c.rx, c.rz, c.fov, c.x, c.y, c.z })
                end
                if Game.IsGameKeyboardKeyJustPressed(KEY_USE) or Game.IsGameKeyboardKeyJustPressed(K.BACK) then
                    watching = false
                end
            end
            if Game.IsCharDead(ped) then watching = false end
        end

        Game.DoScreenFadeOut(200)
        QBCore.WaitFor(function() return Game.IsScreenFadedOut() end, 500)
        Game.SetCamActive(cam, false)
        Game.SetCamPropagate(cam, false)
        Game.ActivateScriptedCams(false, false)
        Game.DestroyCam(cam)
        Game.DisplayHud(true)
        Game.DisplayRadar(true)
        if QBCore.SetMoneyHudVisible then QBCore.SetMoneyHudVisible(true) end
        if QBCore.SetVoiceHudVisible then QBCore.SetVoiceHudVisible(true) end
        local sx, sy, sz = stationSpot()
        if sx then
            Game.RequestCollisionAtPosn(sx, sy, sz)
            pcall(Game.LoadScene, sx, sy, sz) -- back to the office
        end
        Game.SetCharCoordinates(ped, homeX, homeY, homeZ) -- back to the CCTV desk
        Game.SetCharHeading(ped, homeH)
        Thread.Pause(300) -- (the office floor is a spawned prop: let it be there before letting go)
        pcall(Game.SetCharVisible, ped, true)
        QBCore.NoclipActive = hadNoclip
        QBCore.CctvActive = false
        Game.FreezeCharPosition(ped, false)
        Game.DoScreenFadeIn(200)
        watching = false
        QBCore.BagEditing = false
    end)
end

-- the desk: marker + E
Thread.Create(function()
    while true do
        local sx, sy, sz = stationSpot()
        local ped = myPed()
        local x, y, z = Game.GetCharCoordinates(ped)
        if sx and not watching and (x - sx) ^ 2 + (y - sy) ^ 2 < 15 * 15 and math.abs(z - sz) < 3 then
            Thread.Pause(0)
            Game.DrawColouredCylinder(sx, sy, sz - 1.0, 0.4, 0.1, 220, 60, 60, 140)
            if (x - sx) ^ 2 + (y - sy) ^ 2 < 1.2 * 1.2 then
                hint("E: watch CCTV")
                if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(KEY_USE) then watch() end
            end
        else
            Thread.Pause(500)
        end
    end
end)

-- what the game camera sees right now: position, tilt, direction, zoom
local function gameView()
    local okC, gcam = pcall(Game.GetGameCam)
    local x, y, z, rx, rz, fov
    if okC and gcam then
        local okP, px, py, pz = pcall(Game.GetCamPos, gcam)
        local okR, ax, _, az = pcall(Game.GetCamRot, gcam)
        local okF, f = pcall(Game.GetCamFov, gcam)
        if okP then x, y, z = px, py, pz end
        if okR then rx, rz = ax, az end
        if okF and type(f) == "number" then fov = f end
    end
    if not x then -- fallback: from the character, looking ahead and a bit down
        local px, py, pz = Game.GetCharCoordinates(myPed())
        x, y, z, rx, rz = px, py, pz + 1.5, -15.0, Game.GetCharHeading(myPed())
    end
    return x, y, z, rx or -15.0, rz or 0.0, fov or 60.0
end

-- /cctvshow: every camera drawn in the world (red = where the view is, yellow dots = where it looks)
local showing = false
Thread.Create(function()
    while true do
        if showing and #cameras > 0 then
            Thread.Pause(0)
            for i, c in ipairs(cameras) do
                Game.DrawColouredCylinder(c.x, c.y, c.z - 0.15, 0.15, 0.3, 230, 40, 40, 200)
                local rz, rx = math.rad(c.rz or 0), math.rad(c.rx or 0)
                local dx, dy, dz = -math.sin(rz) * math.cos(rx), math.cos(rz) * math.cos(rx), math.sin(rx)
                for d = 1, 4 do
                    local t = d * 0.6
                    Game.DrawColouredCylinder(c.x + dx * t, c.y + dy * t, c.z + dz * t - 0.05, 0.06, 0.1, 255, 210, 40, 200)
                end
            end
        else
            Thread.Pause(300)
        end
    end
end)

-- admin commands (the server checks)
Events.Subscribe("chatCommand", function(message)
    local cmd, rest = message:match("^/(%S+)%s*(.*)$")
    if not cmd then return end
    cmd = cmd:lower()
    if cmd == "cctvadd" then
        local x, y, z, rx, rz, fov = gameView()
        Events.CallRemote("qb-core:server:cctvAdd", { rest or "", x, y, z, rx, rz, fov })
    elseif cmd == "cctvset" then
        local n = tonumber(rest)
        if not n then return Chat.AddMessage("Usage: /cctvset NUMBER  - look where that camera should look first (/cctvlist)") end
        local x, y, z, rx, rz, fov = gameView()
        Events.CallRemote("qb-core:server:cctvSet", { n, x, y, z, rx, rz, fov })
    elseif cmd == "cctvshow" then
        showing = not showing
        Chat.AddMessage(showing and "CCTV cameras shown: red = the view, yellow dots = where it looks. /cctvshow hides them"
            or "CCTV cameras hidden")
    elseif cmd == "cctvdel" then
        Events.CallRemote("qb-core:server:cctvDel", { rest == "all" and "all" or (tonumber(rest) or 0) })
    elseif cmd == "cctvscan" then
        -- the bank's 20 security cameras, worked out from the game's own data (no need to be there):
        -- each one's offset inside the bank interior (public_2.ide, interior "Bank3") + where the interior
        -- stands in the world (manhat01_strbig0.wpl: -13.012, -469.463, 14.407, not turned)
        local O = { x = -13.0122, y = -469.4634, z = 14.4072 }
        local BANK_CAMS = { -- { x, y, z, quaternion z, quaternion w } inside the interior
            { -3.9541, -6.69077, 4.38513, -1, 0 },          { 8.09766, 14.5548, 4.42576, 0, -1 },
            { -10.4839, 9.62551, 4.44554, -0.707107, -0.707107 }, { 0.681152, 13.9286, 5.68012, 0, -1 },
            { -8.17603, -7.5903, 5.66569, -0.906308, -0.422618 }, { 12.0977, -7.97232, 5.62917, 0.819152, -0.573576 },
            { 14.2144, 7.49646, 3.95678, 0.707107, -0.707107 },   { 14.1663, 11.283, 5.6237, 0.573577, -0.819152 },
            { 13.9221, 2.78434, 5.63624, 0.707107, -0.707107 },   { -12.5566, 1.67372, 6.47654, 0, -1 },
            { -12.9517, 10.9838, 3.03591, 0, -1 },          { -12.9517, -4.88326, 3.03591, -1, 0 },
            { 20.2998, 1.78093, 3.65448, 0.707107, -0.707107 },   { 15.619, 6.23063, 3.52569, 0, -1 },
            { 17.0857, -5.78682, -1.11281, -1, 0 },         { 11.0967, -6.25459, -2.55214, -0.843391, -0.5373 },
            { -1.44653, -5.6147, -1.93418, -0.843391, -0.5373 },  { -8.78491, -8.01509, -3.0409, -0.707107, -0.707107 },
            { -3.30798, -2.47799, -3.0409, 0.70696, -0.707253 },  { 10.3458, -2.97286, -3.0409, 0.706959, -0.707254 },
        }
        local found = {}
        local counts = { Lobby = 0, Hall = 0, Vault = 0 }
        for _, c in ipairs(BANK_CAMS) do
            local x, y, z = O.x + c[1], O.y + c[2], O.z + c[3]
            local dup = false
            for _, e in ipairs(cameras) do
                if (e.x - x) ^ 2 + (e.y - y) ^ 2 + (e.z - z) ^ 2 < 1.5 * 1.5 then dup = true end
            end
            if not dup then
                local atan2 = math.atan2 or math.atan -- (Lua 5.1 / 5.3+)
                local heading = math.deg(2 * atan2(c[4], c[5])) % 360 -- the camera's turn
                local area = c[3] < 0 and "Vault" or (c[3] < 4.2 and "Hall" or "Lobby")
                counts[area] = counts[area] + 1
                local rad = math.rad(heading)
                found[#found + 1] = {
                    name = area .. " " .. counts[area],
                    -- the view starts just in front of / below the camera body
                    x = x - math.sin(rad) * 0.2, y = y + math.cos(rad) * 0.2, z = z - 0.2,
                    rx = -25.0, rz = heading, fov = 70.0,
                }
            end
        end
        if #found == 0 then return Chat.AddMessage("CCTV: all bank cameras are already added (/cctvlist)") end
        Events.CallRemote("qb-core:server:cctvAddMany", { JSON.Encode(found) })
        Chat.AddMessage(("CCTV: %d bank cameras added - watch them at the CCTV desk and aim each with A/D W/S Z/X, Enter saves"):format(#found))
    elseif cmd == "cctvlist" then
        if #cameras == 0 then return Chat.AddMessage("No CCTV cameras yet (/cctvadd NAME)") end
        for i, c in ipairs(cameras) do
            Chat.AddMessage(("%d. %s  (%.1f, %.1f, %.1f)"):format(i, c.name or "", c.x, c.y, c.z))
        end
    end
end)
