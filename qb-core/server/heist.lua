-- Bank heist (server side). The server owns the state; clients only ask.
--   Door 1 (lockpick, minigame) -> alarm to everyone -> vault door 1 (hacking laptop, minigame)
--   -> vault door 2 (C4: fuse, then the door is blown) -> 6 lockers (hold E: cash, gold, silver, diamonds)
--   Vault doors 1 and 2 also open for employees with their passcodes (/vaultcode, /vaultcode2).
--   ResetMinutes after the alarm the bank locks up and the lockers refill.
-- The server can't read positions, so clients send theirs and we check they're at the right spot.

local Cfg = QBCore.Config.Heist
local Items = QBCore.Config.Items

local state = {
    doors = {},      -- [i] = "locked" | "armed" (C4 ticking) | "open"
    blown = {},      -- [i] = true when the door was blown open with C4
    staffOpen = {},  -- [i] = os.time() when a passcode door opened by staff closes again
    lockers = {},    -- [i] = true when emptied
    alarm = false,
    resetAt = 0,
}
local busy = {}      -- ["door1"] / ["locker3"] = src doing it right now
local tasks = {}     -- [src] = { kind = "door"|"locker", index, at = os.time() }

local function notify(src, text)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function toInt(v)
    v = tonumber(v)
    if not v or v ~= v then return nil end
    return math.floor(v)
end

local function spawnedPlayers()
    local list = {}
    for id, p in pairs(QBCore.Players) do
        if p.spawned and p.character and Player.IsConnected(id) then list[#list + 1] = id end
    end
    return list
end

local function isPos(x, y, z)
    return type(x) == "number" and type(y) == "number" and type(z) == "number" and x == x and y == y and z == z
end

local function dist(a, x, y, z)
    local dx, dy, dz = a.x - x, a.y - y, a.z - z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- where you stand to use a door's tool (the spot moved along the heading by door.use metres)
local function usePoint(d)
    local r = math.rad(d.heading)
    return { x = d.x - math.sin(r) * (d.use or 0), y = d.y + math.cos(r) * (d.use or 0), z = d.z }
end

local function near(point, x, y, z)
    return isPos(x, y, z) and dist(point, x, y, z) <= (Cfg.UseRange or 1.5) + 2.0 -- some tolerance
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local function stateJson()
    local now, open = os.time(), {}
    for i = 1, #Cfg.Doors do open[i] = (state.staffOpen[i] or 0) > now end
    return JSON.Encode({
        doors = state.doors,
        blown = state.blown,
        staffOpen = open,
        lockers = state.lockers,
        alarm = state.alarm,
        resetIn = state.alarm and math.max(0, state.resetAt - os.time()) or 0,
    })
end

local function sendState(src)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:heistState", src, { stateJson() }) end
end

local function broadcast()
    local json = stateJson()
    for _, id in ipairs(spawnedPlayers()) do
        Events.CallRemote("qb-core:client:heistState", id, { json })
    end
end

local function reset()
    for i = 1, #Cfg.Doors do state.doors[i] = "locked"; state.blown[i] = false end
    state.staffOpen = {}
    for i = 1, #Cfg.Lockers do state.lockers[i] = false end
    state.alarm = false
    state.resetAt = 0
    busy, tasks = {}, {}
end
reset()

Events.Subscribe("qb-core:server:playerSpawned", function(src) sendState(src) end)

Events.Subscribe("playerDisconnect", function(id)
    local t = tasks[id]
    if t then busy[t.kind .. t.index] = nil end
    tasks[id] = nil
end)

local function startAlarm(by)
    if state.alarm then return end
    state.alarm = true
    state.resetAt = os.time() + (Cfg.ResetMinutes or 60) * 60
    for _, id in ipairs(spawnedPlayers()) do
        notify(id, "ALARM: The " .. Cfg.Name .. " is being robbed!")
        Events.CallRemote("qb-core:client:heistAlarm", id, {})
    end
    QBCore.Log("Heist: alarm at the " .. Cfg.Name .. " (started by " .. tostring(by) .. ")")
end

-- reset when the time is up; passcode doors close again when their time runs out
Thread.Create(function()
    while true do
        Thread.Pause(1000)
        local now, changed = os.time(), false
        for i, t in pairs(state.staffOpen) do
            if t <= now then state.staffOpen[i] = nil; changed = true end
        end
        if changed then broadcast() end
        if state.alarm and os.time() >= state.resetAt then
            reset()
            broadcast()
            for _, id in ipairs(spawnedPlayers()) do
                notify(id, "The " .. Cfg.Name .. " has been secured again")
                Events.CallRemote("qb-core:client:heistReset", id, {})
            end
            QBCore.Log("Heist: the " .. Cfg.Name .. " has reset")
        end
    end
end)

---------------------------------------------------------------------------
-- Doors
---------------------------------------------------------------------------

local function finishTask(src)
    local t = tasks[src]
    if t then busy[t.kind .. t.index] = nil end
    tasks[src] = nil
    return t
end

Events.Subscribe("qb-core:server:heistDoor", function(index, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d then return end

    if tasks[src] then return notify(src, "You are already busy") end
    if state.doors[index] ~= "locked" then return notify(src, d.label .. " is already open") end
    if index > 1 and state.doors[index - 1] ~= "open" then return notify(src, "Get through the previous door first") end
    if busy["door" .. index] then return notify(src, "Someone is already working on it") end
    if not near(usePoint(d), x, y, z) then return notify(src, "Get closer to the " .. d.label:lower()) end
    if index == 1 and not state.alarm and #spawnedPlayers() < (Cfg.MinPlayers or 1) then
        return notify(src, ("At least %d players must be in the city to rob the bank"):format(Cfg.MinPlayers))
    end
    if not QBCore.HasItem(src, d.tool) then
        local item = Items[d.tool]
        return notify(src, "You need a " .. (item and item.label or d.tool))
    end

    if d.game == "c4" then
        local fuse = (Cfg.C4 and Cfg.C4.Seconds) or 15
        QBCore.RemoveItem(src, d.tool, 1)
        state.doors[index] = "armed"
        state.staffOpen[index] = nil
        startAlarm(p.username)
        broadcast()
        notify(src, ("C4 planted - get back! (%d seconds)"):format(fuse))
        QBCore.Log(("Heist: %s planted C4 on %s"):format(p.username, d.label))
        Thread.Create(function()
            Thread.Pause(fuse * 1000)
            if state.doors[index] == "armed" then
                state.doors[index] = "open"
                state.blown[index] = true
                broadcast()
                for _, id in ipairs(spawnedPlayers()) do
                    Events.CallRemote("qb-core:client:heistBlast", id, { index })
                end
            end
        end)
        return
    end

    busy["door" .. index] = src
    tasks[src] = { kind = "door", index = index, at = os.time() }
    Events.CallRemote("qb-core:client:heistGame", src, { d.game, index })
end, true)

Events.Subscribe("qb-core:server:heistGameResult", function(ok)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    local t = tasks[src]
    if not p or not t or t.kind ~= "door" then return end
    finishTask(src)
    local d = Cfg.Doors[t.index]
    if state.doors[t.index] ~= "locked" then return end

    if ok == true and os.time() - t.at >= 2 then
        QBCore.RemoveItem(src, d.tool, 1) -- the tool is used up
        state.doors[t.index] = "open"
        notify(src, d.label .. " is open!")
        QBCore.Log(("Heist: %s opened %s"):format(p.username, d.label))
        if t.index == 1 then startAlarm(p.username) end
        broadcast()
    elseif ok == "cancel" then
        notify(src, "Stopped")
    else
        if d.game == "lockpick" then
            QBCore.RemoveItem(src, d.tool, 1)
            notify(src, "The lockpick broke!")
        else
            notify(src, "Hack failed - try again")
        end
    end
end, true)

---------------------------------------------------------------------------
-- Passcode doors (vault doors 1 and 2): employees type the numeric code, robbers hack / blow them
---------------------------------------------------------------------------

local KP = Cfg.Keypad or {}
local kpTries = {}     -- ["citizenid:key"] = { count, lockedUntil }
local codes = {}       -- [settings key] = { salt, hash }

-- which door uses which code, and the command that sets it
local CODE_DOORS = {}  -- [key] = door index
for i, d in ipairs(Cfg.Doors) do
    if type(d.passcode) == "string" then CODE_DOORS[d.passcode] = i end
end

local function loadCode(key)
    local row = Database.Select("SELECT value FROM server_settings WHERE key = ?", { key })[1]
    if not row then return nil end
    local salt, hash = tostring(row.value):match("^(%x+):(%x+)$")
    return salt and { salt = salt, hash = hash } or nil
end
for key in pairs(CODE_DOORS) do codes[key] = loadCode(key) end

local function codeMatches(key, code)
    local c = codes[key]
    return c ~= nil and QBCore.SHA256(c.salt .. code) == c.hash
end

local function isStaff(src, d)
    local job, role = QBCore.GetJob(src)
    return d.staffJob ~= nil and job == d.staffJob, role
end

local function openFor(index, seconds)
    state.staffOpen[index] = os.time() + seconds
    broadcast()
end

-- /vaultcode 1234 (door 1) and /vaultcode2 1234 (door 2), bank boss only
Events.Subscribe("qb-core:server:vaultSetCode", function(code, which)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.character then return end
    which = toInt(which) or 1
    local key = which == 2 and "vault2_passcode" or "vault_passcode"
    local index = CODE_DOORS[key]
    local d = index and Cfg.Doors[index]
    if not d then return notify(src, "That vault door has no passcode") end
    local cmd = which == 2 and "/vaultcode2" or "/vaultcode"

    local job, role = QBCore.GetJob(src)
    if job ~= d.staffJob or not (KP.SetterRoles or {})[role] then
        return notify(src, "Only the bank boss can change the vault passcodes")
    end
    code = tostring(code or "")
    local minL, maxL = KP.MinLength or 4, KP.MaxLength or 8
    if not code:match("^%d+$") or #code < minL or #code > maxL then
        return notify(src, ("Usage: %s <%d-%d digits>"):format(cmd, minL, maxL))
    end
    local salt = QBCore.GenerateSalt(8)
    local hash = QBCore.SHA256(salt .. code)
    Database.Execute([[
        INSERT OR REPLACE INTO server_settings (key, value, updated_by, updated_at) VALUES (?, ?, ?, ?)
    ]], { key, salt .. ":" .. hash, p.character.citizenid, os.time() })
    codes[key] = { salt = salt, hash = hash }
    for k in pairs(kpTries) do if k:sub(-#key - 1) == ":" .. key then kpTries[k] = nil end end
    notify(src, ("Passcode for the %s changed. Tell it only to the employees who need it."):format(d.label:lower()))
    QBCore.Log(("Heist: %s changed the passcode of %s"):format(p.username, d.label))
end, true)

-- an employee typed a code on the keypad
Events.Subscribe("qb-core:server:vaultKeypad", function(index, code, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned or not p.character then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d or type(d.passcode) ~= "string" then return end
    local key = d.passcode
    if not isStaff(src, d) then return notify(src, "Only bank employees can use this keypad") end
    if not near(usePoint(d), x, y, z) then return notify(src, "Get closer to the keypad") end
    if state.doors[index] ~= "locked" then return notify(src, d.label .. " can't be opened right now") end
    if not codes[key] then
        return notify(src, ("No passcode set for the %s yet - the bank boss sets one with %s"):format(
            d.label:lower(), key == "vault2_passcode" and "/vaultcode2" or "/vaultcode"))
    end

    local tkey = p.character.citizenid .. ":" .. key
    local t = kpTries[tkey] or { count = 0, lockedUntil = 0 }
    kpTries[tkey] = t
    if t.lockedUntil > os.time() then
        return notify(src, ("Keypad locked - try again in %d seconds"):format(t.lockedUntil - os.time()))
    end

    code = tostring(code or "")
    if code:match("^%d+$") and codeMatches(key, code) then
        t.count = 0
        openFor(index, KP.OpenSeconds or 60)
        notify(src, ("Code accepted - the %s opens (closes in %d seconds)"):format(d.label:lower(), KP.OpenSeconds or 60))
        QBCore.Log(("Heist: %s opened %s with the passcode"):format(p.username, d.label))
    else
        t.count = t.count + 1
        if t.count >= (KP.MaxTries or 3) then
            t.count = 0
            t.lockedUntil = os.time() + (KP.LockoutSeconds or 60)
            notify(src, ("Wrong code - keypad locked for %d seconds"):format(KP.LockoutSeconds or 60))
            QBCore.Log(("Heist: %s got the passcode of %s wrong too often"):format(p.username, d.label))
        else
            notify(src, ("Wrong code (%d/%d)"):format(t.count, KP.MaxTries or 3))
        end
    end
end, true)

-- an employee closes the door again before its time is up
Events.Subscribe("qb-core:server:vaultClose", function(index, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d or not (d.passcode or d.badge) or not state.staffOpen[index] then return end
    if not isStaff(src, d) then return notify(src, "Only bank employees can close the vault") end
    if not isPos(x, y, z) or dist(d, x, y, z) > 4.0 then return notify(src, "Get closer to the door") end
    state.staffOpen[index] = nil
    broadcast()
    notify(src, d.label .. " closed")
end, true)

-- a badge door (back office): an employee presses E at it, it opens for a few seconds
Events.Subscribe("qb-core:server:doorBadge", function(index, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d or not d.badge then return end
    if not isStaff(src, d) then return notify(src, "Only employees with a Company ID can open this door") end
    if not isPos(x, y, z) or dist(d, x, y, z) > 4.0 then return notify(src, "Get closer to the door") end
    if state.doors[index] ~= "locked" then return end
    openFor(index, d.badgeSeconds or 8)
end, true)

-- anyone inside the vault can open the door from the inside so nobody gets locked in
Events.Subscribe("qb-core:server:vaultExit", function(index, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d or not (d.passcode or d.badge) or not isPos(x, y, z) then return end
    if dist(d, x, y, z) > 4.0 then return end
    local r = math.rad(d.heading)
    local s = (x - d.x) * -math.sin(r) + (y - d.y) * math.cos(r) -- metres past the door, into the vault
    if s < (d.badge and 0.3 or (d.barrier or 0)) then return notify(src, "Open it from the outside") end
    openFor(index, d.badge and (d.badgeSeconds or 8) or (KP.ExitSeconds or 15))
end, true)

---------------------------------------------------------------------------
-- Lockers
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:heistLocker", function(index, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local l = index and Cfg.Lockers[index]
    if not l then return end

    if tasks[src] then return notify(src, "You are already busy") end
    if state.doors[#Cfg.Doors] ~= "open" then return notify(src, "The vault is still sealed") end
    if state.lockers[index] then return notify(src, "This locker is empty") end
    if busy["locker" .. index] then return notify(src, "Someone is already emptying it") end
    if not near(l, x, y, z) then return notify(src, "Get closer to the locker") end

    busy["locker" .. index] = src
    tasks[src] = { kind = "locker", index = index, at = os.time() }
    Events.CallRemote("qb-core:client:heistLooting", src, { index, Cfg.LootSeconds or 8 })
end, true)

Events.Subscribe("qb-core:server:heistLockerDone", function(x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    local t = tasks[src]
    if not p or not t or t.kind ~= "locker" then return end
    finishTask(src)
    local l = Cfg.Lockers[t.index]
    if state.lockers[t.index] then return end
    if os.time() - t.at < (Cfg.LootSeconds or 8) - 1 then return end
    if not near(l, x, y, z) then return notify(src, "You walked away from the locker") end

    state.lockers[t.index] = true
    broadcast()

    local got, lost = {}, false
    for _, entry in ipairs(Cfg.Loot or {}) do
        local amount = math.random(entry.min, entry.max)
        if amount > 0 then
            if QBCore.AddItem(src, entry.item, amount) then
                local item = Items[entry.item]
                if entry.item == "cash" then
                    got[#got + 1] = "$" .. amount
                else
                    got[#got + 1] = amount .. "x " .. (item and item.label or entry.item)
                end
            else
                lost = true
            end
        end
    end
    notify(src, "You took: " .. (#got > 0 and table.concat(got, ", ") or "nothing")
        .. (lost and " (some loot was too heavy to carry)" or ""))
    QBCore.Log(("Heist: %s emptied locker %d: %s"):format(p.username, t.index, table.concat(got, ", ")))
end, true)

Events.Subscribe("qb-core:server:heistCancel", function()
    local src = Events.GetSource()
    finishTask(src)
end, true)

---------------------------------------------------------------------------
-- Admin: /heistreset, /heiststatus
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:heistAdmin", function(cmd)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "You are not allowed to do that") end
    if cmd == "reset" then
        reset()
        broadcast()
        for _, id in ipairs(spawnedPlayers()) do Events.CallRemote("qb-core:client:heistReset", id, {}) end
        notify(src, "Heist reset: all doors locked, lockers full")
        QBCore.Log(p.username .. " reset the heist")
    else
        local open, emptied = 0, 0
        for _, s in pairs(state.doors) do if s == "open" then open = open + 1 end end
        for _, e in pairs(state.lockers) do if e then emptied = emptied + 1 end end
        notify(src, ("Heist: alarm %s, %d/%d doors open, %d/%d lockers emptied%s"):format(
            state.alarm and "ON" or "off", open, #Cfg.Doors, emptied, #Cfg.Lockers,
            state.alarm and (", reset in " .. math.ceil((state.resetAt - os.time()) / 60) .. " min") or ""))
    end
end, true)

---------------------------------------------------------------------------
-- Placed doors: admins line a door up in game (/vaultdoor adjust); saved per door, sent to everyone
---------------------------------------------------------------------------

local swingPlace = {}  -- [door index] = { x, y, z, turn } (hinge offset in the frame's axes + extra turn)

for i in ipairs(Cfg.Doors) do
    local row = Database.Select("SELECT value FROM server_settings WHERE key = ?", { "swing_place_" .. i })[1]
    if row then
        local n = {}
        for v in tostring(row.value):gmatch("[^,]+") do n[#n + 1] = tonumber(v) end
        if n[1] and n[2] and n[3] and n[4] then swingPlace[i] = { x = n[1], y = n[2], z = n[3], turn = n[4] } end
    end
end

local function swingPlaceJson()
    local list = {}
    for i, v in pairs(swingPlace) do list[tostring(i)] = v end
    return JSON.Encode(list)
end

Events.Subscribe("qb-core:server:playerSpawned", function(src)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:swingPlace", src, { swingPlaceJson() }) end
end)

Events.Subscribe("qb-core:server:swingPlaceSave", function(index, hx, hy, hz, turn)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not QBCore.IsAdmin(src) then return end
    index = toInt(index)
    hx, hy, hz, turn = tonumber(hx), tonumber(hy), tonumber(hz), tonumber(turn)
    if not index or not Cfg.Doors[index] or not Cfg.Doors[index].swing or not hx or not hy or not hz or not turn then return end
    local function clamp(v) return math.max(-3, math.min(3, v)) end
    hx, hy, hz, turn = clamp(hx), clamp(hy), clamp(hz), turn % 360
    swingPlace[index] = { x = hx, y = hy, z = hz, turn = turn }
    Database.Execute([[
        INSERT OR REPLACE INTO server_settings (key, value, updated_by, updated_at) VALUES (?, ?, ?, ?)
    ]], { "swing_place_" .. index, ("%.3f,%.3f,%.3f,%.2f"):format(hx, hy, hz, turn), p.username, os.time() })
    local json = swingPlaceJson()
    for _, id in ipairs(spawnedPlayers()) do Events.CallRemote("qb-core:client:swingPlace", id, { json }) end
    notify(src, Cfg.Doors[index].label .. " position saved")
    QBCore.Log(("Heist: %s placed %s: hinge %.2f %.2f %.2f turn %.1f"):format(p.username, Cfg.Doors[index].label, hx, hy, hz, turn))
end, true)
