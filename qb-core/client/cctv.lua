-- CCTV (client side): at the CCTV desk in the boss office, E shows the bank's security cameras full screen.
--   Left / Right  switch camera        E or Backspace   stop watching
-- Admin commands:
--   /cctvadd NAME   adds a camera that sees what your game camera sees now (stand / look, then type it)
--   /cctvlist       lists the cameras          /cctvdel NUMBER   removes one
-- Cameras: server/cctv.lua (world_settings "cctv_cameras"). Desk spot: QBConfig.BossOffice.CCTV.Station.

local Cfg = (QBConfig.BossOffice or {}).CCTV
if not Cfg then return end

local KEY_USE = 18 -- E
local K = { LEFT = 203, RIGHT = 205, BACK = 14 }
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
        Game.DoScreenFadeOut(200)
        QBCore.WaitFor(function() return Game.IsScreenFadedOut() end, 500)
        local cam = Game.CreateCam(14)
        local function show(i)
            local c = cameras[i]
            if not c then return end
            Game.RequestCollisionAtPosn(c.x, c.y, c.z)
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
        Game.DoScreenFadeIn(200)

        while watching do
            Thread.Pause(0)
            local c = cameras[index]
            if not c then break end
            local t = os.date("%d/%m/%Y  %H:%M:%S")
            hint(("CCTV  CAM %d/%d  %s      %s      REC     Left/Right: camera   E: stop"):format(index, #cameras, c.name or "", t), 100)
            if canUseKeys() then
                if Game.IsGameKeyboardKeyJustPressed(K.RIGHT) then index = index % #cameras + 1; show(index) end
                if Game.IsGameKeyboardKeyJustPressed(K.LEFT) then index = (index - 2) % #cameras + 1; show(index) end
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
        local sx, sy, sz = stationSpot()
        if sx then
            Game.RequestCollisionAtPosn(sx, sy, sz)
            pcall(Game.LoadScene, sx, sy, sz) -- back to the office
        end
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

-- admin commands (the server checks)
Events.Subscribe("chatCommand", function(message)
    local cmd, rest = message:match("^/(%S+)%s*(.*)$")
    if not cmd then return end
    cmd = cmd:lower()
    if cmd == "cctvadd" then
        -- what the game camera sees right now: its position, tilt and direction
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
        Events.CallRemote("qb-core:server:cctvAdd", { rest or "", x, y, z, rx or -15.0, rz or 0.0, fov or 60.0 })
    elseif cmd == "cctvdel" then
        Events.CallRemote("qb-core:server:cctvDel", { tonumber(rest) or 0 })
    elseif cmd == "cctvlist" then
        if #cameras == 0 then return Chat.AddMessage("No CCTV cameras yet (/cctvadd NAME)") end
        for i, c in ipairs(cameras) do
            Chat.AddMessage(("%d. %s  (%.1f, %.1f, %.1f)"):format(i, c.name or "", c.x, c.y, c.z))
        end
    end
end)
