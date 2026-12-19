-- Proximity voice (client side).
-- The WebUI page (html/voice) records the mic and talks to other players over WebRTC.
-- This script tells the page who is near and how far away, and relays connection messages.

local Cfg = QBCore.Config.Voice
local MAX_PLAYERS = 32 -- GTA IV network player indexes are 0..31

local hud = nil
local started = false
local myRange = Cfg.DefaultRange
local remoteRanges = {} -- [serverID] = index in Cfg.Ranges
local muted = false
local pttHeld = false
local PhoneCfg = QBCore.Config.Phone or {}
local lastCallPartner = nil
local updateMic -- defined further down (used by update())

local function rangeDistance(index)
    local r = Cfg.Ranges[index] or Cfg.Ranges[Cfg.DefaultRange]
    return r.distance
end

local function maxRange()
    local m = 0
    for _, r in ipairs(Cfg.Ranges) do m = math.max(m, r.distance) end
    return m
end

-- Every 200 ms: nearby players + distances -> page
local function update()
    if not hud then return end
    local me = Game.GetPlayerId()
    local mx, my, mz = Game.GetCharCoordinates(Game.GetPlayerChar(me))
    local peers = {}

    for i = 0, MAX_PLAYERS - 1 do
        if i ~= me and Game.IsNetworkPlayerActive(i) then
            local sid = Player.GetServerID(i)
            local ped = Game.GetPlayerChar(i)
            if sid and sid >= 0 and ped and Game.DoesCharExist(ped) then
                local x, y, z = Game.GetCharCoordinates(ped)
                local dx, dy, dz = x - mx, y - my, z - mz
                peers[#peers + 1] = {
                    id = sid,
                    name = Game.GetPlayerName(i),
                    distance = math.sqrt(dx * dx + dy * dy + dz * dz),
                    range = rangeDistance(remoteRanges[sid] or Cfg.DefaultRange),
                }
            end
        end
    end
    -- phone call partner: always connected, full volume, any distance (client/phone.lua)
    local partner = QBCore.VoiceCallPartner
    if partner ~= lastCallPartner then
        lastCallPartner = partner
        -- private call: the page sends our mic only to the partner while the call lasts
        WebUI.CallEvent(hud, "callPartner", { partner or -1, PhoneCfg.PrivateCalls == true })
        updateMic()
    end
    if partner then
        for i = #peers, 1, -1 do
            if peers[i].id == partner then table.remove(peers, i) end
        end
        peers[#peers + 1] = { id = partner, name = "Phone call", distance = 0, range = 1, call = true }
    end

    WebUI.CallEvent(hud, "peers", { JSON.Encode(peers) })
end

-- Hide the voice indicator (e.g. while taking a photo)
function QBCore.SetVoiceHudVisible(visible)
    if hud then WebUI.SetVisible(hud, visible) end
end

local function setRange(index)
    myRange = index
    Events.CallRemote("qb-core:server:voiceRange", { index })
    if hud then
        local r = Cfg.Ranges[index]
        WebUI.CallEvent(hud, "range", { r.name, r.distance })
    end
end

-- Tell the page whether the mic should send audio right now
function updateMic()
    if not hud then return end
    local inCall = QBCore.VoiceCallPartner ~= nil
    local transmitting = not muted
        and (not Cfg.PushToTalk or pttHeld or (inCall and PhoneCfg.OpenMicDuringCalls == true))
    WebUI.CallEvent(hud, "micState", { muted, Cfg.PushToTalk == true, transmitting })
end

local function setMuted(value)
    muted = value
    updateMic()
end

local function cycleRange()
    local nextIndex = myRange % #Cfg.Ranges + 1
    setRange(nextIndex)
end

-- Keys are ignored while typing in chat or while a menu (focused WebUI) is open
local function canUseKeys()
    if Chat.IsInputActive() then return false end
    if WebUI.GetFocus() ~= -1 then return false end
    return true
end

local function keyLoop()
    local keys = Cfg.Keys
    Thread.Create(function()
        while true do
            if canUseKeys() then
                if Game.IsGameKeyboardKeyJustPressed(keys.CycleRange) then cycleRange() end
                if Game.IsGameKeyboardKeyJustPressed(keys.ToggleMute) then setMuted(not muted) end
                if Cfg.PushToTalk then
                    local held = Game.IsGameKeyboardKeyPressed(keys.PushToTalk)
                    if held ~= pttHeld then
                        pttHeld = held
                        updateMic()
                    end
                end
            elseif pttHeld then
                pttHeld = false -- opened chat/menu while holding push-to-talk
                updateMic()
            end
            Thread.Pause(0)
        end
    end)
end

local function startVoice()
    if started or not Cfg.Enabled then return end
    started = true

    hud = WebUI.Create("resource://qb-core/html/voice/index.html", 1920, 1080, true)
    -- no SetFocus: the overlay must never take the mouse/keyboard
    WebUI.CallEvent(hud, "init", { JSON.Encode({
        myId = Player.GetServerID(Game.GetPlayerId()),
        iceServers = Cfg.IceServers,
        maxRange = maxRange(),
        showHud = Cfg.ShowHud,
    }) })
    setRange(Cfg.DefaultRange)
    updateMic()
    Timer.SetInterval(200, update, 0)
    keyLoop()
end

Events.Subscribe("qb-core:client:playerSpawned", function()
    startVoice()
end)

---------------------------------------------------------------------------
-- Page <-> server relay
---------------------------------------------------------------------------

-- page -> server (offer / answer / ICE candidate for another player)
Events.Subscribe("qb-core:voice:signal", function(target, data)
    if not hud or WebUI.GetEventSource() ~= hud then return end
    Events.CallRemote("qb-core:server:voiceSignal", { math.floor(tonumber(target) or -1), data })
end)

-- page -> console (status / errors, useful for debugging)
Events.Subscribe("qb-core:voice:log", function(text)
    if not hud or WebUI.GetEventSource() ~= hud then return end
    QBCore.Log("Voice: " .. tostring(text))
end)

-- server -> page
Events.Subscribe("qb-core:client:voiceSignal", function(from, data)
    if hud then WebUI.CallEvent(hud, "signal", { from, data }) end
end, true)

Events.Subscribe("qb-core:client:voiceRange", function(id, index)
    remoteRanges[id] = index
end, true)

Events.Subscribe("qb-core:client:voiceRanges", function(json)
    for _, entry in ipairs(JSON.Decode(json) or {}) do
        remoteRanges[entry.id] = entry.range
    end
end, true)

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

Events.Subscribe("chatCommand", function(message)
    local cmd, arg = message:match("^(/%S+)%s*(%S*)")
    if cmd == "/voice" then
        if not started then
            Chat.AddMessage("Voice starts after you spawn.")
            return
        end
        if arg == "" then
            local r = Cfg.Ranges[myRange]
            Chat.AddMessage(("Voice range: %s (%.0fm). Use /voice whisper|normal|shout, /mutemic to mute.")
                :format(r.name, r.distance))
            return
        end
        for i, r in ipairs(Cfg.Ranges) do
            if r.name:lower() == arg:lower() then
                setRange(i)
                Chat.AddMessage(("Voice range: %s (%.0fm)"):format(r.name, r.distance))
                return
            end
        end
        Chat.AddMessage("Unknown range. Use /voice whisper|normal|shout")

    elseif cmd == "/mutemic" then
        setMuted(not muted)
    end
end)
