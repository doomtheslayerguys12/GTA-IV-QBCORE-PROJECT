-- Custom rooms (server side): the interview room (QBConfig.Interview) and the boss office (QBConfig.BossOffice).
-- For each room: who may go in, its placement (/roomedit) and its furniture (/furnedit), both saved in
-- world_settings ("<room>_room" / "<room>_furniture") and sent to every player. Client side: client/rooms.lua.
--
-- Who may go in (per room config):
--   Job + Branch        staff of that job at that branch
--   Roles               only these roles of it (e.g. { boss = true }); nil = every role
--   AllowInvited        applicants whose application is "invited" (Work app -> Applications -> Interview)
--   admins always

local function num(v, lo, hi, default)
    v = tonumber(v)
    if not v or v ~= v then return default end
    return math.max(lo, math.min(hi, v))
end

local function notify(src, text)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function saveSetting(key, value, username)
    Database.Execute([[
        INSERT INTO world_settings (key, data, updated_by, updated_at) VALUES (?, ?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET data = excluded.data, updated_by = excluded.updated_by, updated_at = excluded.updated_at
    ]], { key, JSON.Encode(value), username, os.time() })
end

local function loadSetting(key)
    local row = Database.Select("SELECT data FROM world_settings WHERE key = ?", { key })[1]
    local d = row and JSON.Decode(row.data)
    return type(d) == "table" and d or nil
end

local function setupRoom(ROOM, Cfg)
    if not Cfg then return end
    local EV = "qb-core:server:room:" .. ROOM .. ":"
    local CL = "qb-core:client:room:" .. ROOM .. ":"
    local label = Cfg.Label or ROOM

    local function allowed(src, p)
        if QBCore.IsAdmin and QBCore.IsAdmin(src) then return true end
        local job, role, branch = QBCore.GetJob(src)
        if job == Cfg.Job and (branch or 0) == (Cfg.Branch or 0) and (not Cfg.Roles or Cfg.Roles[role]) then return true end
        if Cfg.AllowInvited and p.character then
            local row = Database.Select([[
                SELECT 1 FROM job_applications WHERE citizenid = ? AND job = ? AND branch = ? AND status = 'invited' LIMIT 1]],
                { p.character.citizenid, Cfg.Job, Cfg.Branch or 0 })[1]
            if row then return true end
        end
        return false
    end

    Events.Subscribe(EV .. "enter", function()
        local src = Events.GetSource()
        local p = QBCore.Players[src]
        if not p or not p.spawned then return end
        if allowed(src, p) then
            Events.CallRemote(CL .. "enter", src, { true, "" })
        else
            Events.CallRemote(CL .. "enter", src, { false, Cfg.DeniedText or "You can't go in there" })
        end
    end, true)

    -- placement (/roomedit)
    local PLACE_KEY = ROOM .. "_room"
    local placement = loadSetting(PLACE_KEY)

    local function sendPlacement(src)
        if placement and Player.IsConnected(src) then
            Events.CallRemote(CL .. "place", src, { JSON.Encode(placement) })
        end
    end

    Events.Subscribe(EV .. "placeSave", function(json)
        local src = Events.GetSource()
        local p = QBCore.Players[src]
        if not p then return end
        if not QBCore.IsAdmin(src) then return notify(src, "Only admins can move the " .. label) end
        if type(json) ~= "string" or #json > 1024 then return end
        local d = JSON.Decode(json)
        if type(d) ~= "table" then return end
        local R = Cfg.Room
        placement = {
            x = num(d.x, R.x - 300, R.x + 300, R.x),
            y = num(d.y, R.y - 300, R.y + 300, R.y),
            z = num(d.z, -90, 1000, R.z),
            heading = num(d.heading, -360, 360, 0),
            width = num(d.width, 3, 16, R.width),
            length = num(d.length, 3, 16, R.length),
            height = num(d.height, 2.5, 8, R.height),
            doorY = num(d.doorY, -8, 8, Cfg.InnerDoor.y),
        }
        saveSetting(PLACE_KEY, placement, p.username)
        QBCore.Log(("%s moved the %s to %.2f, %.2f, %.2f"):format(p.username, label, placement.x, placement.y, placement.z))
        notify(src, label .. " saved")
        for id, pl in pairs(QBCore.Players) do
            if pl.spawned then sendPlacement(id) end
        end
    end, true)

    -- furniture (/furnedit): a list of { model, x, y, z, h } relative to the room centre / floor
    local FURN_KEY = ROOM .. "_furniture"
    local furniture = loadSetting(FURN_KEY)

    local function sendFurniture(src)
        if furniture and Player.IsConnected(src) then
            Events.CallRemote(CL .. "furniture", src, { JSON.Encode(furniture) })
        end
    end

    Events.Subscribe(EV .. "furnitureSave", function(json)
        local src = Events.GetSource()
        local p = QBCore.Players[src]
        if not p then return end
        if not QBCore.IsAdmin(src) then return notify(src, "Only admins can arrange the furniture") end
        if type(json) ~= "string" or #json > 16000 then return end
        local d = JSON.Decode(json)
        if type(d) ~= "table" then return end
        local list = {}
        for _, it in ipairs(d) do
            if type(it) == "table" and type(it.model) == "string" and #it.model <= 40 and it.model:match("^[%w_]+$") and #list < 60 then
                list[#list + 1] = {
                    model = it.model,
                    x = num(it.x, -10, 10, 0), y = num(it.y, -10, 10, 0), z = num(it.z, -1, 6, 0),
                    h = num(it.h, -360, 360, 0),
                }
            end
        end
        furniture = list
        saveSetting(FURN_KEY, furniture, p.username)
        QBCore.Log(("%s saved the %s furniture (%d items)"):format(p.username, label, #list))
        notify(src, ("Furniture saved (%d items)"):format(#list))
        for id, pl in pairs(QBCore.Players) do
            if pl.spawned then sendFurniture(id) end
        end
    end, true)

    Events.Subscribe("qb-core:server:playerSpawned", function(src)
        sendPlacement(src)
        sendFurniture(src)
    end)
end

setupRoom("interview", QBConfig.Interview)
setupRoom("boss", QBConfig.BossOffice)
