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

---------------------------------------------------------------------------
-- Open / close
---------------------------------------------------------------------------

local function openPhone()
    if not ui or isOpen or cameraMode then return end
    isOpen = true
    WebUI.SetVisible(ui, true)
    WebUI.SetFocus(ui)
    WebUI.CallEvent(ui, "open", {})
end

local function closePhone()
    if not ui or not isOpen then return end
    isOpen = false
    WebUI.SetFocus(-1)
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
-- Camera mode: phone + HUD hidden, the player aims with the normal game camera
---------------------------------------------------------------------------

local function enterCamera()
    if not ui or cameraMode then return end
    cameraMode = true
    isOpen = false
    WebUI.SetFocus(-1)            -- give the mouse back to the game so the player can aim
    WebUI.SetVisible(ui, true)    -- the page shows only the camera hint overlay
    Game.DisplayHud(false)
    Game.DisplayRadar(false)
    if QBCore.SetVoiceHudVisible then QBCore.SetVoiceHudVisible(false) end
    if QBCore.SetMoneyHudVisible then QBCore.SetMoneyHudVisible(false) end
    WebUI.CallEvent(ui, "cameraOpen", {})
end

local function exitCamera()
    if not cameraMode then return end
    cameraMode = false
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
    ui = WebUI.Create("resource://qb-core/html/phone/index.html", 1920, 1080, true)
    WebUI.SetVisible(ui, false)

    Thread.Create(function()
        while true do
            if cameraMode then
                if Game.IsGameKeyboardKeyJustPressed(Cfg.CameraShootKey) then
                    WebUI.CallEvent(ui, "cameraShoot", {})
                elseif Game.IsGameKeyboardKeyJustPressed(Cfg.CameraExitKey) then
                    exitCamera()
                end
            elseif canUseKeys() and Game.IsGameKeyboardKeyJustPressed(Cfg.OpenKey) then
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
    if kind == "callStarted" then
        QBCore.VoiceCallPartner = data.partnerId
    elseif kind == "callEnded" then
        QBCore.VoiceCallPartner = nil
    end

    if kind == "message" or kind == "mail" or kind == "bank" then
        peek()
    end
    if ui then WebUI.CallEvent(ui, "push", { kind, json }) end

    -- someone is calling: bring the phone up on the call screen (name + answer / decline).
    -- Not while another menu has the keyboard or in camera mode: then only the banner shows.
    if kind == "incomingCall" then
        if WebUI.GetFocus() == -1 and not cameraMode and not Game.IsCharDead(Game.GetPlayerChar(Game.GetPlayerId())) then
            openPhone()
        else
            peek()
        end
    end
end, true)
