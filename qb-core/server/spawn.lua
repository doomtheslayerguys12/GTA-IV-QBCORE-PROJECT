-- Private sessions + spawning (server side)

local Sessions = QBCore.Config.Sessions

function QBCore.PrivateSession(src)
    return Sessions.PrivateBase + src
end

-- Must run inside a Thread. Sets the session and waits (max 15 s) until the player is in it.
function QBCore.MovePlayerToSession(src, sessionId)
    if Player.GetSession(src) ~= sessionId then
        Player.SetSession(src, sessionId)
    end
    local waited = 0
    while Player.IsConnected(src) and not Player.IsSessionActive(src) and waited < 15000 do
        Thread.Pause(50)
        waited = waited + 50
    end
    return Player.IsConnected(src) and Player.IsSessionActive(src)
end

-- Sent by the client as soon as its scripts are loaded: hide it from everyone right away
Events.Subscribe("qb-core:server:playerJoined", function()
    local src = Events.GetSource()
    if QBCore.Players[src] and QBCore.Players[src].spawned then return end
    Player.SetSession(src, QBCore.PrivateSession(src))
    QBCore.Debug("Server id " .. src .. " moved to private session " .. QBCore.PrivateSession(src))
end, true)

-- The client chose a spawn point and has already moved its ped there (checked for land + no water)
Events.Subscribe("qb-core:server:spawn", function(index)
    local src = Events.GetSource()
    local player = QBCore.Players[src]
    if not player or not player.character or player.spawned then return end

    index = math.floor(tonumber(index) or -1)
    local location
    if index == 0 then
        -- 0 = last location
        location = player.character.lastLocation and { label = "Last Location" }
    else
        location = QBCore.Config.SpawnLocations[index]
    end
    if not location then return end

    player.spawned = true
    Thread.Create(function()
        QBCore.MovePlayerToSession(src, Sessions.Main)
        if not Player.IsConnected(src) then return end
        QBCore.Log(player.character.firstname .. " " .. player.character.lastname .. " spawned at " .. location.label)
        Events.CallRemote("qb-core:client:spawnComplete", src, { index })
        Events.Call("qb-core:server:playerSpawned", { src, index })
    end)
end, true)

-- Position reports from spawned players (every ~15 s) -> saved for "Last Location"
local lastSave = {} -- [serverID] = os.time() of the last accepted save

local function validCoord(v, limit)
    return type(v) == "number" and v == v and v >= -limit and v <= limit -- (v == v filters NaN)
end

Events.Subscribe("qb-core:server:savePosition", function(x, y, z, heading)
    local src = Events.GetSource()
    local player = QBCore.Players[src]
    if not player or not player.character or not player.spawned then return end

    local now = os.time()
    if lastSave[src] and now - lastSave[src] < 5 then return end -- ignore spam

    if not (validCoord(x, 5000) and validCoord(y, 5000) and validCoord(z, 1500) and validCoord(heading, 720)) then
        return
    end
    lastSave[src] = now

    player.character.lastLocation = { x = x, y = y, z = z, heading = heading }
    Database.Execute(
        "UPDATE characters SET last_x = ?, last_y = ?, last_z = ?, last_heading = ? WHERE id = ?",
        { x, y, z, heading, player.character.id }
    )
end, true)

Events.Subscribe("playerDisconnect", function(id)
    lastSave[id] = nil
end)
