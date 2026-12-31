-- Smartphone (client side): opens/closes the phone, relays requests between the phone page
-- and the server (split into parts for big data like photos), notifications, camera mode.

local Cfg = QBCore.Config.Phone
local CHUNK = 8000

local ui = nil
local isOpen = false
local cameraMode = false
local replies = {} -- [reqId] = { total = n, parts = {}, count = n }

QBCore.VoiceCallPartner = nil -- server id of the player we are in a call with (used by client/voice.lua)

local function canUseKeys()
    if Chat.IsInputActive() then return false end
    if WebUI.GetFocus() ~= -1 then return false end
    return true
end

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

---------------------------------------------------------------------------
-- Phone in the hand: take it out (cellphone_in), hold it (cellphone_text), put it away (cellphone_out).
-- Animations from the game's anim.img (cellphone.wad); the phone is the game's CJ_MOBILE_HAND_1.
---------------------------------------------------------------------------

local HA = Cfg.HandAnim or {}
local holding = false   -- phone is out (or coming out)
local handProp = nil

local function loadAnims(dict)
    pcall(Game.RequestAnims, dict)
    for _ = 1, 100 do
        local ok, loaded = pcall(Game.HaveAnimsLoaded, dict)
        if ok and loaded then return true end
        Thread.Pause(20)
    end
    return false
end

-- upper body only, so you can still walk (e.g. talking on a call with the phone screen closed).
-- loop: plays until replaced. playMs: a one-off animation, stopped after that many ms.
local function playAnim(name, loop, playMs)
    if not HA.dict or not name then return end
    local fn = HA.upperBody == false and Game.TaskPlayAnim or Game.TaskPlayAnimSecondaryUpperBody
    local looped = loop == true
    local time = looped and -1 or (playMs or 1000)
    -- holdLast only for the loops; one-offs end and let go
    local ok = pcall(fn, myPed(), name, HA.dict, 8.0, looped, false, false, looped, time)
    if not ok and fn ~= Game.TaskPlayAnim then
        pcall(Game.TaskPlayAnim, myPed(), name, HA.dict, 8.0, looped, false, false, looped, time)
    end
end

-- is any phone animation still playing on our ped?
local function phoneAnimPlaying()
    local ped = myPed()
    for _, n in ipairs({ HA.takeOut, HA.hold, HA.toEar, HA.talk, HA.putAway }) do
        local ok, playing = pcall(Game.IsCharPlayingAnim, ped, HA.dict, n)
        if ok and playing then return true end
    end
    return false
end

-- stop every phone animation on our ped
local function stopPhoneAnims()
    local ped = myPed()
    pcall(Game.ClearCharSecondaryTask, ped)
    if phoneAnimPlaying() then pcall(Game.ClearCharTasks, ped) end
end

local function removeHandProp()
    if handProp then
        pcall(Game.DetachObject, handProp, false)
        pcall(Game.DeleteObject, handProp)
        handProp = nil
    end
end

local function addHandProp()
    if handProp or not HA.prop then return end
    local hash = Game.GetHashKey(HA.prop)
    Game.RequestModel(hash)
    for _ = 1, 100 do
        if Game.HasModelLoaded(hash) then break end
        Thread.Pause(20)
        Game.RequestModel(hash)
    end
    if not Game.HasModelLoaded(hash) then return end
    local ped = myPed()
    local x, y, z = Game.GetCharCoordinates(ped)
    local ok, obj = pcall(Game.CreateObjectNoOffset, hash, x, y, z, false)
    if not ok or not obj then return end
    pcall(Game.SetObjectCollision, obj, false)
    -- inside a building the phone must be in the same room as you, or it isn't drawn
    local okKey, key = pcall(Game.GetKeyForCharInRoom, ped)
    if okKey and key and key ~= 0 then pcall(Game.AddObjectToInteriorRoomByKey, obj, key) end
    local o, r = HA.offset or {}, HA.rotation or {}
    pcall(Game.AttachObjectToPed, obj, ped, HA.bone or 1232, o.x or 0.0, o.y or 0.0, o.z or 0.0,
        r.x or 0.0, r.y or 0.0, r.z or 0.0, false)
    Game.MarkModelAsNoLongerNeeded(hash)
    handProp = obj
end

local function canAnimate()
    if HA.enabled == false or not HA.dict then return false end
    local ped = myPed()
    if Game.IsCharDead(ped) then return false end
    local ok, inCar = pcall(Game.IsCharInAnyCar, ped)
    return not (ok and inCar) -- no hand animation while driving / sitting in a car
end

-- What the hands should be doing:
--   "text"  phone open (texting / browsing / camera)  -> cellphone_in, then cellphone_text
--   "talk"  in a call (phone open or not)              -> cell_text_to_ear, then cellphone_talk
--   "away"  phone closed, no call                      -> cellphone_out
local handState = "away"
local sentHandState = "away" -- last state sent to the server (for the other players)
local lastHeal = 0 -- last time an interrupted phone animation was restarted (at most once a second)
local dialing = false -- we called a number that exists and it is ringing (set by the "callDialing" push)

local function wantedState()
    if QBCore.VoiceCallPartner or dialing then return "talk" end
    if isOpen or cameraMode then return "text" end
    return "away"
end

-- cellphone_text holds the whole texting sequence (frames, from OpenIV):
--   0 .. textIn          take the phone out
--   textIn .. textOut    hold it and text   (looped while the phone is open)
--   textOut .. textEnd   put it away
local function phase(frame) return frame / (HA.textEnd or 87) end
local P_IN, P_OUT = phase(HA.textIn or 11), phase(HA.textOut or 72)

local function animTime(name)
    local ok, t = pcall(Game.GetCharAnimCurrentTime, myPed(), HA.dict, name)
    if ok and type(t) == "number" then return t end
    return nil
end

local function setAnimTime(name, t)
    pcall(Game.SetCharAnimCurrentTime, myPed(), HA.dict, name, t)
end

local function loopFor(state)
    if state == "talk" then
        playAnim(HA.talk, true)
    elseif state == "text" then
        playAnim(HA.hold, true) -- straight into the texting part
        Thread.Pause(50)
        setAnimTime(HA.hold, P_IN)
    end
end

-- one transition; runs in the hand thread and waits for the animation
local function goTo(state)
    local from = handState
    handState = state
    holding = state ~= "away"

    if state == "away" then
        if from == "text" and animTime(HA.hold) then
            -- the end of cellphone_text: jump to the put-away part and let it play out
            if (animTime(HA.hold) or 0) < P_OUT then setAnimTime(HA.hold, P_OUT) end
            local last = P_OUT
            for _ = 1, 100 do -- at most ~3 s
                Thread.Pause(30)
                local t = animTime(HA.hold)
                if not t or t >= 0.98 or t < last then break end -- ended / wrapped around
                last = t
                if t >= P_OUT + (1 - P_OUT) * 0.5 then removeHandProp() end
            end
        else
            -- from a call: cellphone_out
            local outMs = (HA.propHideMs or 600) + (HA.putAwayMs or 400)
            playAnim(HA.putAway, false, outMs)
            Thread.Pause(HA.propHideMs or 600)
            removeHandProp()
            Thread.Pause(HA.putAwayMs or 400)
        end
        removeHandProp()
        if wantedState() == "away" then stopPhoneAnims() end
        return
    end

    if state == "text" then
        if from == "away" then
            -- the start of cellphone_text: take the phone out, then the texting part loops
            playAnim(HA.hold, true)
            Thread.Pause(50)
            setAnimTime(HA.hold, 0.0)
            Thread.Pause(HA.propDelay or 300)
            addHandProp()
        else
            loopFor("text") -- back from a call
        end
        return
    end

    -- talk
    if from == "away" then
        -- call while the phone was away: take it out first (start of cellphone_text)
        playAnim(HA.hold, true)
        Thread.Pause(50)
        setAnimTime(HA.hold, 0.0)
        for _ = 1, 60 do
            Thread.Pause(30)
            local t = animTime(HA.hold)
            if not t or t >= P_IN then break end
        end
        addHandProp()
    end
    if HA.toEar then
        playAnim(HA.toEar, false, HA.toEarMs or 700)
        Thread.Pause(HA.toEarMs or 700)
    end
    loopFor("talk")
end

-- while texting: keep cellphone_text inside its texting part (textIn .. textOut)
local function keepTexting()
    local t = animTime(HA.hold)
    if t and t >= P_OUT then setAnimTime(HA.hold, P_IN) end
end

Thread.Create(function()
    while true do
        Thread.Pause(30)
        if not canAnimate() then
            -- dead / in a car: no animation, and no phone left floating
            if handState ~= "away" then handState = "away"; holding = false end
            removeHandProp()
        else
            local want = wantedState()
            QBCore.PhoneHandState = handState -- client/bag.lua waits while the phone is in the hands
            if want ~= handState and loadAnims(HA.dict) then
                local ok, err = pcall(goTo, want)
                if not ok then QBCore.Log("phone anim: " .. tostring(err)) end
            elseif want == "text" and handState == "text" then
                -- something interrupted it (e.g. the game took a mouse click on the phone as a punch):
                -- straight back into the texting part, without taking the phone out again
                local okH, holdOn = pcall(Game.IsCharPlayingAnim, myPed(), HA.dict, HA.hold)
                if not (okH and holdOn) then
                    if Game.GetGameTimer() - lastHeal > 1000 then lastHeal = Game.GetGameTimer(); loopFor("text") end
                else keepTexting() end
            elseif want == "talk" and handState == "talk" then
                local okT, talking = pcall(Game.IsCharPlayingAnim, myPed(), HA.dict, HA.talk)
                local okE, toEar = pcall(Game.IsCharPlayingAnim, myPed(), HA.dict, HA.toEar or "")
                if not (okT and talking) and not (okE and toEar) and Game.GetGameTimer() - lastHeal > 1000 then
                    lastHeal = Game.GetGameTimer(); loopFor("talk")
                end
            elseif want == "away" and handState == "away" and phoneAnimPlaying() then
                stopPhoneAnims() -- phone is put away: nothing of it may keep playing
            end
        end
        -- tell the others (server/phone.lua), so they see the phone in our hands too
        if handState ~= sentHandState then
            sentHandState = handState
            Events.CallRemote("qb-core:server:phoneHand", { handState })
            if QBCore.PhoneDebug then Chat.AddMessage("[phone] sent my state to the server: " .. handState) end
        end
    end
end)

---------------------------------------------------------------------------
-- Open / close
---------------------------------------------------------------------------

-- With the phone out you can still walk and stop as you like: the game keeps the keyboard
-- (WASD) while the phone is open. Only while typing in a text box does the phone take every key.
-- Clicking the phone must not punch / turn the camera: combat and mouse-look are switched off
-- while it is open (SetPlayerControlAdvanced's three switches are not documented; we assume
-- movement, look around, combat).
local typing = false
local overPhone = false -- mouse pointer is over the phone: clicks must not reach the game (it punches)
local ringing = false   -- incoming call on the screen: the phone takes the mouse (cursor for answer / decline)

local function limitControls(on)
    local pid = Game.GetPlayerId()
    if on then
        pcall(Game.SetPlayerControlAdvanced, pid, true, false, false) -- walk yes, look no, fight no
        pcall(Game.SetGameCameraControlsActive, false)
    else
        pcall(Game.SetPlayerControlAdvanced, pid, true, true, true)
        pcall(Game.SetGameCameraControlsActive, true)
    end
end

-- While the phone has the keyboard, the game never sees you let go of W, so you would keep
-- walking. Switch the controls off then (you stand still), and back on afterwards.
local frozenByPhone = false
local function setFrozen(on)
    if on == frozenByPhone then return end
    frozenByPhone = on
    if on then
        -- not in a vehicle: switching the controls off there makes the car brake and stop
        local okC, inVeh = pcall(Game.IsCharInAnyCar, myPed())
        if not (okC and inVeh) then Game.SetPlayerControl(Game.GetPlayerId(), false) end
    else
        Game.SetPlayerControl(Game.GetPlayerId(), true)
        limitControls(true) -- phone still open: walking yes, punching / mouse-look no
    end
end

-- Only change the focus when it really changes: every SetFocus call can make the game hitch,
-- and the pointer crossing the phone's edge / text boxes gaining focus happen often.
local focusBlocked = nil -- nil = not applied yet
local function applyFocus()
    if not ui or not isOpen or cameraMode then return end
    -- the game keeps the keys (walking) unless you type, point at the phone or a call is ringing
    -- (ringing: the phone takes the mouse so the cursor is there for answer / decline)
    local block = (typing or overPhone or ringing) and true or false
    if block == focusBlocked then return end
    focusBlocked = block
    WebUI.SetFocus(ui, not block)
    setFrozen(block)
end

local function openPhone()
    if not ui or isOpen or cameraMode then return end
    isOpen = true
    typing, overPhone = false, false
    focusBlocked = nil
    WebUI.SetVisible(ui, true)
    limitControls(true) -- first, so freezing below (typing / pointer / ringing) wins over it
    applyFocus()
    WebUI.CallEvent(ui, "open", {})
end

local function closePhone()
    if not ui or not isOpen then return end
    isOpen = false
    typing, overPhone, ringing = false, false, false
    setFrozen(false)
    focusBlocked = nil
    WebUI.SetFocus(-1)
    limitControls(false)
    WebUI.SetVisible(ui, false)
    WebUI.CallEvent(ui, "closed", {})
end

-- Show the page without focus so it can display a notification banner
local function peek()
    if ui and not isOpen and not cameraMode then
        WebUI.SetVisible(ui, true)
    end
end

---------------------------------------------------------------------------
-- Camera mode: phone + HUD hidden, a scripted camera at the phone.
--   Back camera  : looks out from the phone in front of your face (mouse / arrows turn you and tilt).
--   Front camera : selfie - the phone at arm's length looking back at you (mouse / arrows move it around).
--   F flips, mouse wheel / PgUp / PgDn zoom.
---------------------------------------------------------------------------

local CamCfg = Cfg.Camera or {}
local cam = nil
local selfie = false
local camYaw, camPitch, camFov = 0.0, 0.0, 50.0 -- back: pitch; selfie: orbit yaw/pitch around the face

local KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN, KEY_PGUP, KEY_PGDN = 203, 205, 200, 208, 201, 209

local function inCar(ped)
    local ok, v = pcall(Game.IsCharInAnyCar, ped)
    return ok and v
end

local HEAD_BONE = 1205 -- BONE_HEAD

local function headPos(ped)
    if inCar(ped) then
        -- seated: the ped's root is low in the seat, so use the real head position
        local ok, bx, by, bz = pcall(Game.GetPedBonePosition, ped, HEAD_BONE, 0.0, 0.0, 0.0)
        if ok and type(bx) == "number" and (bx ~= 0 or by ~= 0) then
            return bx, by, bz + (CamCfg.CarEyeOffset or 0.08)
        end
        local x, y, z = Game.GetCharCoordinates(ped)
        return x, y, z + (CamCfg.CarHeadHeight or 0.75)
    end
    local x, y, z = Game.GetCharCoordinates(ped)
    return x, y, z + (CamCfg.HeadHeight or 0.62)
end

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- forward direction for a heading (degrees) + pitch (degrees up)
local function dir(heading, pitch)
    local h, p = math.rad(heading), math.rad(pitch)
    return -math.sin(h) * math.cos(p), math.cos(h) * math.cos(p), math.sin(p)
end

local function placeCam()
    if not cam then return end
    local ped = myPed()
    local hx, hy, hz = headPos(ped)
    local heading = Game.GetCharHeading(ped)
    if selfie then
        -- phone in front of you, moved around your face by yaw/pitch, looking back at you
        local dist = inCar(ped) and (CamCfg.CarSelfieDistance or 0.45) or (CamCfg.SelfieDistance or 0.75)
        local fx, fy, fz = dir(heading + camYaw, camPitch)
        Game.SetCamPos(cam, hx + fx * dist, hy + fy * dist, hz + fz * dist + 0.05)
        Game.PointCamAtCoord(cam, hx, hy, hz)
    else
        -- phone just in front of your face, looking where you face.
        -- In a car you can't turn your body, so the camera turns on its own (camYaw)
        -- and stays close to the head so it doesn't go into the dashboard.
        local car = inCar(ped)
        local yaw = heading + (car and camYaw or 0)
        local reach = car and (CamCfg.CarReach or 0.12) or 0.3
        local fx, fy = dir(yaw, 0)
        local px, py, pz = hx + fx * reach, hy + fy * reach, hz
        local lx, ly, lz = dir(yaw, camPitch)
        Game.SetCamPos(cam, px, py, pz)
        Game.PointCamAtCoord(cam, px + lx * 10.0, py + ly * 10.0, pz + lz * 10.0)
    end
    Game.SetCamFov(cam, camFov)
end

local function playPhoneAnim()
    local a = selfie and CamCfg.SelfieAnim or CamCfg.BackAnim
    if not a or not a.dict or not a.anim then return end
    Thread.Create(function()
        pcall(Game.RequestAnims, a.dict)
        for _ = 1, 100 do
            local ok, loaded = pcall(Game.HaveAnimsLoaded, a.dict)
            if ok and loaded then break end
            Thread.Pause(20)
        end
        if cameraMode then pcall(Game.TaskPlayAnim, myPed(), a.anim, a.dict, 8.0, true, false, false, true, -1) end
    end)
end

local function stopPhoneAnim()
    if not (CamCfg.BackAnim or CamCfg.SelfieAnim) then return end -- no camera pose was played
    pcall(Game.ClearCharTasks, myPed())
    loopFor(handState) -- back to holding the phone
end

local function flipCamera()
    selfie = not selfie
    camYaw, camPitch = 0.0, selfie and 5.0 or 0.0
    playPhoneAnim()
    WebUI.CallEvent(ui, "cameraSide", { selfie and "front" or "back" })
end

-- mouse + keys while the camera is up (runs every frame)
local function cameraControls()
    local mx, my = 0, 0
    local ok, x, y = pcall(Game.GetMouseInput)
    if ok and type(x) == "number" then mx, my = x, y or 0 end
    local sens = CamCfg.MouseSensitivity or 0.15
    local keyStep = 1.5
    local dx, dy = mx * sens, -my * sens
    if Game.IsGameKeyboardKeyPressed(KEY_LEFT) then dx = dx - keyStep end
    if Game.IsGameKeyboardKeyPressed(KEY_RIGHT) then dx = dx + keyStep end
    if Game.IsGameKeyboardKeyPressed(KEY_UP) then dy = dy + keyStep end
    if Game.IsGameKeyboardKeyPressed(KEY_DOWN) then dy = dy - keyStep end

    local ped = myPed()
    if selfie then
        camYaw = clamp(camYaw + dx, -70, 70)
        camPitch = clamp(camPitch + dy, -30, 45)
    elseif inCar(ped) then
        camYaw = clamp(camYaw - dx, -160, 160) -- look around inside the car (side windows, back)
        camPitch = clamp(camPitch + dy, -60, 60)
    else
        if dx ~= 0 then Game.SetCharHeading(ped, Game.GetCharHeading(ped) - dx) end
        camPitch = clamp(camPitch + dy, -60, 60)
    end

    local zoom = 0
    local okw, wheel = pcall(Game.GetMouseWheel)
    if okw and type(wheel) == "number" then zoom = -wheel * 3 end
    if Game.IsGameKeyboardKeyPressed(KEY_PGUP) then zoom = zoom - 0.6 end
    if Game.IsGameKeyboardKeyPressed(KEY_PGDN) then zoom = zoom + 0.6 end
    camFov = clamp(camFov + zoom, 20, 70)
    placeCam()
end

local function enterCamera()
    if not ui or cameraMode then return end
    cameraMode = true
    isOpen = false
    WebUI.SetFocus(-1)            -- the game gets the mouse + keys again
    limitControls(false)          -- the camera has its own controls
    frozenByPhone = false         -- (the camera switches the controls off itself, just below)
    WebUI.SetVisible(ui, true)    -- the page shows only the camera hint overlay
    Game.DisplayHud(false)
    Game.DisplayRadar(false)
    if QBCore.SetVoiceHudVisible then QBCore.SetVoiceHudVisible(false) end
    if QBCore.SetMoneyHudVisible then QBCore.SetMoneyHudVisible(false) end

    selfie = false
    camYaw, camPitch, camFov = 0.0, 0.0, CamCfg.Fov or 50.0
    Game.SetPlayerControl(Game.GetPlayerId(), false) -- stand still while taking photos
    cam = Game.CreateCam(14)
    placeCam()
    Game.SetCamActive(cam, true)
    Game.SetCamPropagate(cam, true)
    Game.ActivateScriptedCams(true, true)
    playPhoneAnim()

    WebUI.CallEvent(ui, "cameraOpen", {})
    WebUI.CallEvent(ui, "cameraSide", { "back" })
end

local function exitCamera()
    if not cameraMode then return end
    cameraMode = false
    if cam then
        Game.SetCamActive(cam, false)
        Game.SetCamPropagate(cam, false)
        Game.ActivateScriptedCams(false, false)
        Game.DestroyCam(cam)
        cam = nil
    end
    stopPhoneAnim()
    Game.SetPlayerControl(Game.GetPlayerId(), true)
    Game.DisplayHud(true)
    Game.DisplayRadar(true)
    if QBCore.SetVoiceHudVisible then QBCore.SetVoiceHudVisible(true) end
    if QBCore.SetMoneyHudVisible then QBCore.SetMoneyHudVisible(true) end
    WebUI.CallEvent(ui, "cameraClosed", {})
    openPhone()
end

---------------------------------------------------------------------------
-- Start (after spawning)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:playerSpawned", function()
    if ui then return end
    ui = QBCore.CreateUI("resource://qb-core/html/phone/index.html")
    WebUI.SetVisible(ui, false)

    Thread.Create(function()
        while true do
            if cameraMode then
                cameraControls()
                if Game.IsCharDead(myPed()) then
                    exitCamera()
                elseif Game.IsGameKeyboardKeyJustPressed(Cfg.CameraFlipKey or 33) then
                    flipCamera()
                elseif Game.IsGameKeyboardKeyJustPressed(Cfg.CameraShootKey) then
                    WebUI.CallEvent(ui, "cameraShoot", {})
                elseif Game.IsGameKeyboardKeyJustPressed(Cfg.CameraExitKey) then
                    exitCamera()
                end
            elseif canUseKeys() and not QBCore.BagEditing and Game.IsGameKeyboardKeyJustPressed(Cfg.OpenKey) then
                openPhone()
            end
            Thread.Pause(0)
        end
    end)
end)

---------------------------------------------------------------------------
-- From the phone page
---------------------------------------------------------------------------

local function fromUI()
    return ui ~= nil and WebUI.GetEventSource() == ui
end

Events.Subscribe("qb-core:phone:close", function()
    if fromUI() then
        if QBCore.SetPushToTalkHeld then QBCore.SetPushToTalkHeld(false) end
        closePhone()
    end
end)

-- the page: mouse pointer moved onto / off the phone
Events.Subscribe("qb-core:phone:pointer", function(isOver)
    if not fromUI() then return end
    overPhone = isOver == true
    applyFocus()
end)

-- the page: a text box got / lost the keyboard (while typing, keys must not walk the character)
Events.Subscribe("qb-core:phone:typing", function(isTyping)
    if not fromUI() then return end
    typing = isTyping == true
    applyFocus()
end)

-- N held inside the phone (the game doesn't see keys while the phone has the keyboard)
Events.Subscribe("qb-core:phone:ptt", function(held)
    if fromUI() and QBCore.SetPushToTalkHeld then QBCore.SetPushToTalkHeld(held == true) end
end)

Events.Subscribe("qb-core:phone:camera", function()
    if fromUI() then enterCamera() end
end)

-- page finished showing a notification while the phone is closed
Events.Subscribe("qb-core:phone:peekDone", function()
    if fromUI() and not isOpen and not cameraMode then
        WebUI.SetVisible(ui, false)
    end
end)

-- page -> server request (split into parts)
Events.Subscribe("qb-core:phone:request", function(reqId, action, json)
    if not fromUI() or type(json) ~= "string" then return end
    local total = math.max(1, math.ceil(#json / CHUNK))
    for i = 1, total do
        Events.CallRemote("qb-core:server:phoneRequest",
            { reqId, action, i, total, json:sub((i - 1) * CHUNK + 1, i * CHUNK) })
    end
end)

---------------------------------------------------------------------------
-- From the server
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:phoneReply", function(reqId, ok, index, total, part)
    local r = replies[reqId]
    if not r then
        r = { total = total, parts = {}, count = 0 }
        replies[reqId] = r
    end
    if r.parts[index] == nil then
        r.parts[index] = part
        r.count = r.count + 1
    end
    if r.count < r.total then return end
    replies[reqId] = nil
    if ui then WebUI.CallEvent(ui, "reply", { reqId, ok, table.concat(r.parts) }) end
end, true)

Events.Subscribe("qb-core:client:phonePush", function(kind, json)
    local data = JSON.Decode(json) or {}

    -- calls: tell the voice system who to connect to
    if kind == "callDialing" then
        dialing = true -- valid number, ringing: phone goes to the ear
    elseif kind == "callStarted" then
        ringing = false -- answered: the game gets the keys again (walk while talking)
        dialing = false
        QBCore.VoiceCallPartner = data.partnerId
    elseif kind == "callEnded" then
        ringing = false
        dialing = false
        QBCore.VoiceCallPartner = nil
    end

    if kind == "message" or kind == "mail" or kind == "workMail" or kind == "bank" then
        peek()
    end
    if kind == "callStarted" or kind == "callEnded" then applyFocus() end
    -- call answered while in a vehicle: put the phone screen away so you can drive on
    -- (the call keeps going with the phone closed; press Up to open it again, e.g. to hang up)
    if kind == "callStarted" and isOpen and not cameraMode then
        local okC, inVeh = pcall(Game.IsCharInAnyCar, myPed())
        if okC and inVeh then
            if ui then WebUI.CallEvent(ui, "push", { kind, json }) end -- the page notes the call first
            closePhone()
            return
        end
    end
    if ui then WebUI.CallEvent(ui, "push", { kind, json }) end

    -- someone is calling: bring the phone up on the call screen (name + answer / decline).
    -- Not while another menu has the keyboard or in camera mode: then only the banner shows.
    if kind == "incomingCall" then
        local focus = WebUI.GetFocus()
        if (focus == -1 or focus == ui) and not cameraMode and not Game.IsCharDead(Game.GetPlayerChar(Game.GetPlayerId())) then
            ringing = true -- the phone takes the mouse: cursor for answer / decline
            openPhone()
            applyFocus() -- (also when the phone was already open)
        else
            peek()
        end
    end
end, true)

---------------------------------------------------------------------------
-- Other players' phones: the server sends who has the phone out ("text") or is on a
-- call ("talk"), and we play the same animation on their character in our game.
---------------------------------------------------------------------------

local remoteHands = {} -- [serverID] = { state = "text"/"talk"/"away", playing = state now on the ped, ped }
local mySid = nil

local function otherPed(sid)
    local ok, id = pcall(Player.GetIDFromServerID, sid)
    if not ok or not id or id < 0 then return nil end
    local okA, active = pcall(Game.IsNetworkPlayerActive, id)
    if not okA or not active then return nil end
    local ped = Game.GetPlayerChar(id)
    if ped and Game.DoesCharExist(ped) then return ped end
    return nil
end

-- /phonedebug : print what happens with the other players' phones (to find why one is not shown)
local phoneDebug = false
local pdbgSeen = {} -- line -> last time shown
local function pdbg(text)
    if not phoneDebug then return end
    local now = Game.GetGameTimer()
    if pdbgSeen[text] and now - pdbgSeen[text] < 2000 then return end
    pdbgSeen[text] = now
    Chat.AddMessage("[phone] " .. text)
end
Events.Subscribe("chatCommand", function(message)
    if message == "/phonedebug" then
        phoneDebug = not phoneDebug
        QBCore.PhoneDebug = phoneDebug
        Chat.AddMessage("Phone debug " .. (phoneDebug and "ON" or "OFF"))
    end
end)

-- Another player's character is a network "clone" in our game. The test showed the normal
-- upper-body animation call is accepted but nothing plays on it, so we try these one after the
-- other (each gets ~0.6 s to start) and keep the first one that works.
local REMOTE_METHODS = {
    "TaskPlayAnimOnClone",            -- made for network clones
    "TaskPlayAnimSecondaryUpperBody", -- what we use on our own character
    "TaskPlayAnimUpperBody",
    "TaskPlayAnimSecondary",
    "TaskPlayAnim",
}
local methodIdx = 1
local methodLocked = false -- a method was seen working: stop trying others
local TRY_MS = 600

local function playOn(ped, name, loop, playMs)
    local looped = loop == true
    local method = REMOTE_METHODS[methodIdx]
    local fn = Game[method]
    local ok, err = false, "no such function"
    if type(fn) == "function" then
        ok, err = pcall(fn, ped, name, HA.dict, 8.0, looped, false, false, looped, looped and -1 or (playMs or 1000))
    end
    pdbg(("play %s on ped %s with %s: call ok=%s %s"):format(name, tostring(ped), method, tostring(ok),
        ok and "" or tostring(err)))
    return Game.GetGameTimer()
end

-- the animation did not start in time: next method (until one is seen working)
local function nextMethod()
    if methodLocked then return end
    if methodIdx < #REMOTE_METHODS then
        pdbg(REMOTE_METHODS[methodIdx] .. " did not play anything - trying " .. REMOTE_METHODS[methodIdx + 1])
        methodIdx = methodIdx + 1
    else
        pdbg("no animation method worked on the other player's character")
        methodLocked = true -- stop retrying (keep the last one)
    end
end

local function sawPlaying(name)
    if not methodLocked then
        methodLocked = true
        pdbg(("%s WORKS - %s is playing on the other player"):format(REMOTE_METHODS[methodIdx], name))
    end
end

local function remoteTime(ped, name)
    local ok, t = pcall(Game.GetCharAnimCurrentTime, ped, HA.dict, name)
    if ok and type(t) == "number" then return t end
    return nil
end

local function remotePlaying(ped, name)
    local ok, playing = pcall(Game.IsCharPlayingAnim, ped, HA.dict, name)
    return ok and playing
end

-- start the animation for a new state on someone else's character
local function remoteStart(r, ped)
    local state = r.state
    pdbg(("player %s: start '%s' on ped %s"):format(tostring(r.sid), state, tostring(ped)))
    if state == "text" then
        r.startedAt = playOn(ped, HA.hold, true)
    elseif state == "talk" then
        if r.playing == "text" and HA.toEar then
            playOn(ped, HA.toEar, false, HA.toEarMs or 700)
            r.talkAt = Game.GetGameTimer() + (HA.toEarMs or 700)
        else
            r.startedAt = playOn(ped, HA.talk, true)
            r.talkAt = nil
        end
    else -- away
        if r.playing == "text" and remoteTime(ped, HA.hold) then
            pcall(Game.SetCharAnimCurrentTime, ped, HA.dict, HA.hold, P_OUT) -- the put-away part
            r.clearAt = Game.GetGameTimer() + 600
        else
            playOn(ped, HA.putAway, false, (HA.propHideMs or 600) + (HA.putAwayMs or 400))
            r.clearAt = Game.GetGameTimer() + (HA.propHideMs or 600) + (HA.putAwayMs or 400)
        end
    end
    r.playing = state
    r.ped = ped
end

-- keep it going (every ~50 ms): loops, the texting part of cellphone_text, the end of put-away
local function remoteKeep(r, ped)
    local now = Game.GetGameTimer()
    if r.state == "text" then
        local t = remoteTime(ped, HA.hold)
        if t then
            sawPlaying(HA.hold)
            if t >= P_OUT then pcall(Game.SetCharAnimCurrentTime, ped, HA.dict, HA.hold, P_IN) end
        elseif now - (r.startedAt or 0) > TRY_MS then
            nextMethod() -- not playing: try the next way, or start again if it was replaced
            r.startedAt = playOn(ped, HA.hold, true)
        end
    elseif r.state == "talk" then
        if r.talkAt then
            if now >= r.talkAt then r.startedAt = playOn(ped, HA.talk, true); r.talkAt = nil end
        elseif remotePlaying(ped, HA.talk) then
            sawPlaying(HA.talk)
        elseif now - (r.startedAt or 0) > TRY_MS then
            nextMethod()
            r.startedAt = playOn(ped, HA.talk, true)
        end
    elseif r.clearAt and now >= r.clearAt then
        pcall(Game.ClearCharSecondaryTask, ped)
        if not REMOTE_METHODS[methodIdx]:find("Secondary") then pcall(Game.ClearCharTasks, ped) end -- full-body methods
        r.clearAt = nil
        return true -- finished: forget this player
    end
end

Events.Subscribe("qb-core:client:phoneHands", function(json)
    pdbg("server list: " .. tostring(json))
    local list = JSON.Decode(json)
    if type(list) ~= "table" then return end
    if not mySid then
        local ok, sid = pcall(Player.GetServerID, Game.GetPlayerId())
        if ok then mySid = sid end
    end
    local seen = {}
    for _, e in ipairs(list) do
        local sid, state = e[1], e[2]
        if sid ~= mySid and (state == "text" or state == "talk") then
            seen[sid] = true
            remoteHands[sid] = remoteHands[sid] or { playing = "away", sid = sid }
            remoteHands[sid].state = state
        end
    end
    for sid, r in pairs(remoteHands) do
        if not seen[sid] then r.state = "away" end -- put the phone away on their character
    end
end, true)

Thread.Create(function()
    while true do
        Thread.Pause(50)
        if next(remoteHands) and HA.dict and HA.enabled ~= false then
            loadAnims(HA.dict)
            for sid, r in pairs(remoteHands) do
                local ped = otherPed(sid)
                local busy = ped and (Game.IsCharDead(ped) or select(2, pcall(Game.IsCharInAnyCar, ped)) == true)
                if not ped or busy then
                    -- not streamed in / dead / in a car: nothing to show; start fresh next time
                    pdbg(("player %s: %s"):format(tostring(sid), not ped and "character not found (not streamed in?)" or "dead or in a vehicle"))
                    if r.state == "away" then remoteHands[sid] = nil else r.playing, r.ped = "away", nil end
                elseif r.playing ~= r.state or r.ped ~= ped then
                    if r.state == "away" and r.ped ~= ped then
                        remoteHands[sid] = nil -- never showed it on this ped: nothing to put away
                    else
                        remoteStart(r, ped)
                    end
                elseif remoteKeep(r, ped) then
                    remoteHands[sid] = nil
                end
            end
        end
    end
end)
