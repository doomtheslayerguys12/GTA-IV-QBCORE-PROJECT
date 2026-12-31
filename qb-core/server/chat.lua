-- Chat (server side) for our own chat box (client/chat.lua + html/chat). Open it with T.
-- Channels (the button left of the input):
--   Global  everyone on the server (username)
--   Bank    only bank staff - shown instead of Global for people with the bank job (click to switch)
-- Roleplay commands (typed in the chat box):
--   /me action        * John Smith opens the door.              (nearby)
--   /do description   * The door is locked. (( John Smith ))     (nearby)
--   /l text           John Smith says: text                      (nearby)    also /local
--   /s text           John Smith shouts: text!                   (further)   also /shout
--   /w text           John Smith whispers: text                  (very close) also /whisper
--   /b text           (( John Smith: text ))   local out of character         (nearby)
--   /ooc text         out of character to everyone                           also /o
--   /pm id text       private message to one player (server id: hold Tab)

local Cfg = QBConfig.Chat or {}
local RANGE = {
    me = Cfg.MeRange or 20.0,
    ["do"] = Cfg.MeRange or 20.0,
    l = Cfg.TalkRange or 15.0,
    s = Cfg.ShoutRange or 40.0,
    w = Cfg.WhisperRange or 3.0,
    b = Cfg.TalkRange or 15.0,
}
local MAX_LEN = 200
local lastSent = {} -- [src] = os.clock() of the last message (spam limit)

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

local function charName(p)
    local c = p.character
    if c then return c.firstname .. " " .. c.lastname end
    return p.username or "Someone"
end

-- one message to one player's chat box.
-- msg = { tag = "global"|"bank"|"local"|"action"|"ooc"|"pm"|"system", name = "...", text = "...", key = colour seed }
local function deliver(id, msg)
    if Player.IsConnected(id) then
        Events.CallRemote("qb-core:client:chatMsg", id, { JSON.Encode(msg) })
    end
end

local function system(id, text) deliver(id, { tag = "system", text = text }) end

-- everyone spawned within `range` metres of (x, y, z), the sender included
local function nearby(src, x, y, z, range)
    local list = { src }
    local positions = QBCore.PlayerPositions or {}
    for id, p in pairs(QBCore.Players) do
        local pos = positions[id]
        if id ~= src and p.spawned and pos and Player.IsConnected(id) then
            local dx, dy, dz = pos[1] - x, pos[2] - y, pos[3] - z
            if dx * dx + dy * dy + dz * dz <= range * range then list[#list + 1] = id end
        end
    end
    return list
end

local function isBankStaff(src)
    local job = QBCore.GetJob and QBCore.GetJob(src)
    return job == "bank"
end

-- spam limit: returns true if the player must wait
local function tooFast(src)
    local now = os.clock()
    if lastSent[src] and now - lastSent[src] < 0.7 then
        system(src, "Slow down - wait a moment before the next message")
        return true
    end
    lastSent[src] = now
    return false
end

-- which channels this player may use (the chat box shows the button for these)
local function sendChannels(src)
    if not Player.IsConnected(src) then return end
    local list = { "global" }
    if isBankStaff(src) then table.insert(list, 1, "bank") end -- bank first = the default
    Events.CallRemote("qb-core:client:chatChannels", src, { JSON.Encode(list) })
end

Events.Subscribe("qb-core:server:chatChannels", function()
    sendChannels(Events.GetSource())
end, true)

-- jobs change (hired / fired / quit): refresh everyone's channel button every few seconds
Thread.Create(function()
    local last = {}
    while true do
        Thread.Pause(3000)
        for id, p in pairs(QBCore.Players) do
            local staff = p.spawned and isBankStaff(id) or false
            if last[id] ~= staff then
                last[id] = staff
                if p.spawned then sendChannels(id) end
            end
        end
    end
end)

-- normal text typed in the chat box
Events.Subscribe("qb-core:server:chatSend", function(channel, text)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    text = trim(text)
    if text == "" then return end
    if #text > MAX_LEN then text = text:sub(1, MAX_LEN) end

    if channel == "bank" then
        if not isBankStaff(src) then return system(src, "Only bank staff can use the Bank channel") end
        if tooFast(src) then return end
        local role = select(2, QBCore.GetJob(src))
        local roleText = QBCore.JobRoleLabel and QBCore.JobRoleLabel("bank", role) or role
        local msg = { tag = "bank", name = charName(p) .. " (" .. tostring(roleText) .. ")", text = text, key = p.username }
        for id, pl in pairs(QBCore.Players) do
            if pl.spawned and isBankStaff(id) then deliver(id, msg) end
        end
        return
    end

    if tooFast(src) then return end
    local msg = { tag = "global", name = p.username or charName(p), text = text, key = p.username }
    for id, pl in pairs(QBCore.Players) do
        if pl.spawned then deliver(id, msg) end
    end
end, true)

-- roleplay commands
Events.Subscribe("qb-core:server:rpChat", function(cmd, text, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    if type(cmd) ~= "string" then return end
    text = trim(text)
    if #text > MAX_LEN then text = text:sub(1, MAX_LEN) end
    local name = charName(p)

    if cmd == "pm" then
        local target, msg = text:match("^(%d+)%s+(.+)$")
        target = tonumber(target)
        if not target or not msg then return system(src, "Usage: /pm id message   (ids: hold Tab)") end
        local tp = QBCore.Players[target]
        if not tp or not tp.spawned or not Player.IsConnected(target) then return system(src, "That player is not online") end
        if target == src then return system(src, "You can't message yourself") end
        if tooFast(src) then return end
        deliver(src, { tag = "pm", name = "to " .. (tp.username or "?") .. " [" .. target .. "]", text = msg, key = tp.username })
        deliver(target, { tag = "pm", name = "from " .. (p.username or "?") .. " [" .. src .. "]", text = msg, key = p.username })
        return
    end

    if text == "" then
        local usage = { me = "/me action", ["do"] = "/do description", l = "/l text", s = "/s text",
                        w = "/w text", b = "/b text", ooc = "/ooc text" }
        return system(src, "Usage: " .. (usage[cmd] or ("/" .. cmd .. " text")))
    end

    if cmd == "ooc" then
        if tooFast(src) then return end
        local msg = { tag = "ooc", name = p.username or name, text = text, key = p.username }
        for id, pl in pairs(QBCore.Players) do
            if pl.spawned then deliver(id, msg) end
        end
        return
    end

    local range = RANGE[cmd]
    if not range then return end
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        local pos = (QBCore.PlayerPositions or {})[src]
        if not pos then return end
        x, y, z = pos[1], pos[2], pos[3]
    end
    if tooFast(src) then return end

    local msg
    if cmd == "me" then
        msg = { tag = "action", text = "* " .. name .. " " .. text }
    elseif cmd == "do" then
        msg = { tag = "action", text = "* " .. text .. " (( " .. name .. " ))" }
    elseif cmd == "l" then
        msg = { tag = "local", name = name, text = text, key = p.username }
    elseif cmd == "s" then
        msg = { tag = "local", name = name .. " shouts", text = (text:gsub("[!%.]+$", "")) .. "!", key = p.username }
    elseif cmd == "w" then
        msg = { tag = "local", name = name .. " whispers", text = text, key = p.username }
    elseif cmd == "b" then
        msg = { tag = "local", name = "(( " .. name, text = text .. " ))", key = p.username }
    end
    for _, id in ipairs(nearby(src, x, y, z, range)) do deliver(id, msg) end
end, true)

Events.Subscribe("playerDisconnect", function(id)
    lastSent[id] = nil
end)
