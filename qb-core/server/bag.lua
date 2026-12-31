-- Bag positions (server side): where each bag model sits on the character.
-- Set in game by an admin with /bagedit, saved in the table bag_positions and sent to everyone.

local positions = {} -- [model] = { bone, x, y, z, rx, ry, rz }

local function notify(src, text)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function load()
    if not QBCore.DB.Connected then return end
    for _, r in ipairs(Database.Select("SELECT model, data FROM bag_positions", {}) or {}) do
        local d = JSON.Decode(r.data)
        if type(d) == "table" then positions[r.model] = d end
    end
end
load()

local function send(src)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:bagPositions", src, { JSON.Encode(positions) }) end
end

Events.Subscribe("qb-core:server:playerSpawned", function(src) send(src) end)

Events.Subscribe("qb-core:server:bagSave", function(model, json)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "Only admins can save bag positions") end
    if type(model) ~= "string" or #model > 64 or type(json) ~= "string" or #json > 512 then return end
    local d = JSON.Decode(json)
    if type(d) ~= "table" then return end
    local clean = { bone = math.floor(tonumber(d.bone) or 1232) }
    for _, k in ipairs({ "x", "y", "z", "rx", "ry", "rz" }) do
        local v = tonumber(d[k]) or 0
        if v ~= v then v = 0 end -- NaN
        clean[k] = math.max(-360, math.min(360, v))
    end
    positions[model] = clean
    Database.Execute([[
        INSERT INTO bag_positions (model, data, updated_by, updated_at) VALUES (?, ?, ?, ?)
        ON CONFLICT(model) DO UPDATE SET data = excluded.data, updated_by = excluded.updated_by, updated_at = excluded.updated_at
    ]], { model, JSON.Encode(clean), p.username, os.time() })
    QBCore.Log(("%s saved the bag position for %s"):format(p.username, model))
    notify(src, "Bag position saved for " .. model)
    for id, pl in pairs(QBCore.Players) do
        if pl.spawned then send(id) end
    end
end, true)

---------------------------------------------------------------------------
-- Who is holding which bag, so every player sees everyone's bag
---------------------------------------------------------------------------

local holding = {} -- [src] = model

local function broadcastHolding()
    local list = {}
    for src, model in pairs(holding) do list[#list + 1] = { src, model } end
    local json = JSON.Encode(list)
    for id, pl in pairs(QBCore.Players) do
        if pl.spawned and Player.IsConnected(id) then
            Events.CallRemote("qb-core:client:bagHolders", id, { json })
        end
    end
end

Events.Subscribe("qb-core:server:bagSet", function(model)
    local src = Events.GetSource()
    if not QBCore.Players[src] then return end
    if type(model) ~= "string" or model == "" or #model > 64 then model = nil end
    if holding[src] == model then return end
    holding[src] = model
    broadcastHolding()
end, true)

Events.Subscribe("qb-core:server:playerSpawned", function(src)
    holding[src] = nil
    broadcastHolding()
end)

Events.Subscribe("playerDisconnect", function(id)
    if holding[id] then
        holding[id] = nil
        broadcastHolding()
    end
end)
