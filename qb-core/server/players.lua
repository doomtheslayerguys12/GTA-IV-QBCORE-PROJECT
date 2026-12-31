-- Player names + map blips (server side).
-- After login the player's name becomes their account username (chat + name over the head).
-- Every spawned player reports their position; the server sends the list to everyone so the
-- map shows all players, also the ones too far away to be loaded by the game.

local Cfg = QBConfig.Players or {}
local BlipCfg = Cfg.Blips or {}
local positions = {} -- [serverID] = { x, y, z }
QBCore.PlayerPositions = positions -- (server/chat.lua: who is close enough to hear local chat)

Events.Subscribe("qb-core:server:playerLoggedIn", function(src, userId, username)
    if Cfg.UseUsername ~= false and type(username) == "string" and username ~= "" then
        Player.SetName(src, username)
    end
end)

Events.Subscribe("qb-core:server:myPos", function(x, y, z)
    local src = Events.GetSource()
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
    positions[src] = { x, y, z }
end, true)

Events.Subscribe("playerDisconnect", function(id)
    positions[id] = nil
end)

if BlipCfg.enabled ~= false then
    Timer.SetInterval(BlipCfg.interval or 2000, function()
        local list = {}
        for src, p in pairs(QBCore.Players) do
            local pos = positions[src]
            if pos and p.spawned and Player.IsConnected(src) then
                list[#list + 1] = { src, p.username or Player.GetName(src), pos[1], pos[2], pos[3] }
            end
        end
        for src, p in pairs(QBCore.Players) do
            if p.spawned and Player.IsConnected(src) then
                Events.CallRemote("qb-core:client:playerBlips", src, { list })
            end
        end
    end)
end
