-- CCTV (server side): the bank's security cameras, watched from the CCTV desk in the boss office
-- (client/cctv.lua). Admins add cameras in game with /cctvadd NAME (saved in world_settings "cctv_cameras").
-- Each camera: { name, x, y, z, rx, rz, fov } = position, tilt (rx) and direction (rz) of the view.

local KEY = "cctv_cameras"
local cameras = {}

do
    local row = Database.Select("SELECT data FROM world_settings WHERE key = ?", { KEY })[1]
    local d = row and JSON.Decode(row.data)
    if type(d) == "table" then cameras = d end
end

local function num(v, lo, hi, default)
    v = tonumber(v)
    if not v or v ~= v then return default end
    return math.max(lo, math.min(hi, v))
end

local function send(src)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:cctvCameras", src, { JSON.Encode(cameras) }) end
end

local function sendAll()
    for id, p in pairs(QBCore.Players) do
        if p.spawned then send(id) end
    end
end

local function save(username)
    Database.Execute([[
        INSERT INTO world_settings (key, data, updated_by, updated_at) VALUES (?, ?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET data = excluded.data, updated_by = excluded.updated_by, updated_at = excluded.updated_at
    ]], { KEY, JSON.Encode(cameras), username, os.time() })
end

local function notify(src, text)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

Events.Subscribe("qb-core:server:playerSpawned", function(src) send(src) end)

-- /cctvadd NAME  (the client sends where its camera is looking)
Events.Subscribe("qb-core:server:cctvAdd", function(name, x, y, z, rx, rz, fov)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "Only admins can add CCTV cameras") end
    if #cameras >= 24 then return notify(src, "24 cameras at most - remove one with /cctvdel") end
    name = tostring(name or ""):gsub("[^%w%s%-_]", ""):sub(1, 24)
    if name == "" then name = "Camera " .. (#cameras + 1) end
    cameras[#cameras + 1] = {
        name = name,
        x = num(x, -5000, 5000, 0), y = num(y, -5000, 5000, 0), z = num(z, -200, 2000, 0),
        rx = num(rx, -89, 89, -20), rz = num(rz, -360, 360, 0), fov = num(fov, 20, 100, 60),
    }
    save(p.username)
    QBCore.Log(("%s added CCTV camera %d (%s)"):format(p.username, #cameras, name))
    notify(src, ("CCTV camera %d added: %s"):format(#cameras, name))
    sendAll()
end, true)

-- /cctvdel NUMBER
Events.Subscribe("qb-core:server:cctvDel", function(index)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "Only admins can remove CCTV cameras") end
    if index == "all" then
        cameras = {}
        save(p.username)
        notify(src, "All CCTV cameras removed")
        return sendAll()
    end
    index = math.floor(tonumber(index) or 0)
    if not cameras[index] then return notify(src, "No camera " .. index .. " (see /cctvlist)") end
    local removed = table.remove(cameras, index)
    save(p.username)
    notify(src, "CCTV camera removed: " .. removed.name)
    sendAll()
end, true)

-- /cctvscan: the client found the bank's own camera models and sends them all at once
Events.Subscribe("qb-core:server:cctvAddMany", function(json)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "Only admins can add CCTV cameras") end
    if type(json) ~= "string" or #json > 8000 then return end
    local list = JSON.Decode(json)
    if type(list) ~= "table" then return end
    local added = 0
    for _, c in ipairs(list) do
        if #cameras >= 24 then break end
        if type(c) == "table" then
            cameras[#cameras + 1] = {
                name = tostring(c.name or ("Camera " .. (#cameras + 1))):gsub("[^%w%s%-_]", ""):sub(1, 24),
                x = num(c.x, -5000, 5000, 0), y = num(c.y, -5000, 5000, 0), z = num(c.z, -200, 2000, 0),
                rx = num(c.rx, -89, 89, -25), rz = num(c.rz, -360, 360, 0), fov = num(c.fov, 20, 100, 70),
            }
            added = added + 1
        end
    end
    save(p.username)
    QBCore.Log(("%s added %d CCTV cameras with /cctvscan"):format(p.username, added))
    notify(src, ("%d CCTV cameras added (%d in total)"):format(added, #cameras))
    sendAll()
end, true)

-- the view of one camera was adjusted in the viewer (turn / tilt / zoom) and saved
Events.Subscribe("qb-core:server:cctvUpdate", function(index, rx, rz, fov, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "Only admins can save camera views") end
    local c = cameras[math.floor(tonumber(index) or 0)]
    if not c then return end
    c.rx = num(rx, -89, 89, c.rx)
    c.rz = num(rz, -360, 360, c.rz)
    c.fov = num(fov, 20, 100, c.fov)
    -- moved a little (out of the camera body): at most 3 m from where it was
    if tonumber(x) and math.abs(x - c.x) <= 3 then c.x = x end
    if tonumber(y) and math.abs(y - c.y) <= 3 then c.y = y end
    if tonumber(z) and math.abs(z - c.z) <= 3 then c.z = z end
    save(p.username)
    notify(src, "Camera view saved: " .. c.name)
    sendAll()
end, true)

-- /cctvset NUMBER: that camera takes the view the admin's game camera has now (re-place one camera)
Events.Subscribe("qb-core:server:cctvSet", function(index, x, y, z, rx, rz, fov)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "Only admins can move CCTV cameras") end
    local c = cameras[math.floor(tonumber(index) or 0)]
    if not c then return notify(src, "No camera " .. tostring(index) .. " (see /cctvlist)") end
    c.x = num(x, -5000, 5000, c.x); c.y = num(y, -5000, 5000, c.y); c.z = num(z, -200, 2000, c.z)
    c.rx = num(rx, -89, 89, c.rx); c.rz = num(rz, -360, 360, c.rz); c.fov = num(fov, 20, 100, c.fov)
    save(p.username)
    notify(src, ("Camera %d (%s) now sees what you see"):format(index, c.name))
    sendAll()
end, true)
