-- Proximity voice (server side): relays WebRTC connection messages between players
-- and shares each player's voice range. No audio passes through the server.

local Cfg = QBCore.Config.Voice
local MAX_SIGNAL_LENGTH = 16000 -- an SDP offer is a few KB
local MAX_SIGNALS_PER_SECOND = 60

local ranges = {}   -- [serverID] = index in Cfg.Ranges
local rate = {}     -- [serverID] = { second = os.time(), count = n }

local function isSpawned(id)
    local p = QBCore.Players[id]
    return p ~= nil and p.spawned == true
end

local function allowSignal(src)
    local now = os.time()
    local r = rate[src]
    if not r or r.second ~= now then
        rate[src] = { second = now, count = 1 }
        return true
    end
    r.count = r.count + 1
    return r.count <= MAX_SIGNALS_PER_SECOND
end

-- Client A -> server -> client B (offer / answer / ICE candidate)
Events.Subscribe("qb-core:server:voiceSignal", function(target, data)
    local src = Events.GetSource()
    if not Cfg.Enabled then return end
    target = math.floor(tonumber(target) or -1)
    if type(data) ~= "string" or #data > MAX_SIGNAL_LENGTH then return end
    if target == src or not allowSignal(src) then return end
    if not isSpawned(src) or not isSpawned(target) then return end
    if Player.GetSession(src) ~= Player.GetSession(target) then return end

    Events.CallRemote("qb-core:client:voiceSignal", target, { src, data })
end, true)

-- A player changed whisper / normal / shout
Events.Subscribe("qb-core:server:voiceRange", function(index)
    local src = Events.GetSource()
    index = math.floor(tonumber(index) or 0)
    if not isSpawned(src) or not Cfg.Ranges[index] then return end
    ranges[src] = index
    Events.BroadcastRemote("qb-core:client:voiceRange", { src, index })
end, true)

-- Newly spawned player: send everyone's current range
Events.Subscribe("qb-core:server:playerSpawned", function(src)
    local list = {}
    for id, index in pairs(ranges) do
        list[#list + 1] = { id = id, range = index }
    end
    Events.CallRemote("qb-core:client:voiceRanges", src, { JSON.Encode(list) })
end)

Events.Subscribe("playerDisconnect", function(id)
    ranges[id] = nil
    rate[id] = nil
end)
