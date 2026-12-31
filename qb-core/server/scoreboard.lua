-- Scoreboard (server side): hold Tab in game to see the online players.
-- Columns: ID (server id, e.g. for /hire), username (account), ping, job, level.
-- Level = 1 + hours played with that character (minutes counted while spawned, saved in characters.playtime).

local Cfg = QBConfig.Scoreboard or {}
local PER_LEVEL = math.max(1, tonumber(Cfg.MinutesPerLevel) or 60)

local playtime = {} -- [src] = minutes played by the loaded character

Events.Subscribe("qb-core:server:characterLoaded", function(src, character)
    local row = Database.Select("SELECT playtime FROM characters WHERE citizenid = ?", { character.citizenid })[1]
    playtime[src] = row and tonumber(row.playtime) or 0
end)

Events.Subscribe("playerDisconnect", function(id)
    playtime[id] = nil
end)

-- one minute more for everyone who is spawned
Thread.Create(function()
    while true do
        Thread.Pause(60000)
        for src, p in pairs(QBCore.Players) do
            if p.spawned and p.character and playtime[src] and Player.IsConnected(src) then
                playtime[src] = playtime[src] + 1
                Database.Execute("UPDATE characters SET playtime = playtime + 1 WHERE citizenid = ?",
                    { p.character.citizenid })
            end
        end
    end
end)

local function jobText(src)
    local job, role, branch = QBCore.GetJob(src)
    if not job then return "Unemployed" end
    local roleText = QBCore.JobRoleLabel and QBCore.JobRoleLabel(job, role) or tostring(role)
    local place = QBCore.JobPlaceLabel and QBCore.JobPlaceLabel(job, branch) or tostring(job)
    return roleText .. " - " .. place
end

Events.Subscribe("qb-core:server:scoreboard", function()
    local src = Events.GetSource()
    if not QBCore.Players[src] then return end
    local list = {}
    for id, p in pairs(QBCore.Players) do
        if p.spawned and Player.IsConnected(id) then
            local okPing, ping = pcall(Player.GetPing, id)
            list[#list + 1] = {
                id = id,
                username = p.username or "?",
                ping = okPing and tonumber(ping) or -1,
                job = jobText(id),
                level = 1 + math.floor((playtime[id] or 0) / PER_LEVEL),
                me = id == src,
            }
        end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    Events.CallRemote("qb-core:client:scoreboard", src, { JSON.Encode(list) })
end, true)
