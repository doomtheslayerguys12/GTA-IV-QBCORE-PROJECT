-- Bank heist (server side). The server owns the state; clients only ask.
--   Door 1 (lockpick, minigame) -> alarm to everyone -> vault door 1 (hacking laptop, minigame)
--   -> vault door 2 (C4: fuse, then the door is blown) -> 6 lockers (hold E: cash, gold, silver, diamonds)
--   Vault doors 1 and 2 also open for employees with their passcodes (/vaultcode, /vaultcode2).
--   ResetMinutes after the alarm the bank locks up and the lockers refill.
-- Every bank branch (QBConfig.Money.Branches, copies of the interior below the original) has its own
-- heist state, passcodes and doors. Clients send their real position; the server works out the branch
-- from it and checks the spot as if it were in branch 0 (same x/y, height minus the branch's dz).

local Cfg = QBCore.Config.Heist
local Items = QBCore.Config.Items

local states = {}    -- [branch id] = { doors, blown, staffOpen, lockers, alarm, resetAt }
local busy = {}      -- ["2:door1"] / ["0:locker3"] = src doing it right now
local tasks = {}     -- [src] = { kind = "door"|"locker", index, branch, at = os.time() }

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

-- real position -> branch id + the same spot in branch 0
local function where(x, y, z)
    if not isPos(x, y, z) then return 0, x, y, z end
    local b, vz = QBCore.ToVirtual(x, y, z)
    return b, x, y, vz
end

local function branchName(b) return QBCore.Branch(b).name or Cfg.Name end

-- where you stand to use a door's tool (the spot moved along the heading by door.use metres)
local function usePoint(d)
    local r = math.rad(d.heading)
    return { x = d.x - math.sin(r) * (d.use or 0), y = d.y + math.cos(r) * (d.use or 0), z = d.z }
end

local function near(point, x, y, z)
    return isPos(x, y, z) and dist(point, x, y, z) <= (Cfg.UseRange or 1.5) + 2.0 -- some tolerance
end

---------------------------------------------------------------------------
-- State (one per branch)
---------------------------------------------------------------------------

local function freshState()
    local s = { doors = {}, blown = {}, staffOpen = {}, lockers = {}, alarm = false, resetAt = 0 }
    for i = 1, #Cfg.Doors do s.doors[i] = "locked"; s.blown[i] = false end
    for i = 1, #Cfg.Lockers do s.lockers[i] = false end
    return s
end

local function stateOf(b)
    b = b or 0
    if not states[b] then states[b] = freshState() end
    return states[b]
end
for _, br in ipairs(QBConfig.Money.Branches or { { id = 0 } }) do stateOf(br.id) end

local function stateJson()
    local now, all = os.time(), {}
    for b, s in pairs(states) do
        local open = {}
        for i = 1, #Cfg.Doors do open[i] = (s.staffOpen[i] or 0) > now end
        all[tostring(b)] = {
            doors = s.doors, blown = s.blown, staffOpen = open, lockers = s.lockers, alarm = s.alarm,
            resetIn = s.alarm and math.max(0, s.resetAt - now) or 0,
        }
    end
    return JSON.Encode({ branches = all })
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

local function reset(b)
    states[b] = freshState()
    local prefix = tostring(b) .. ":"
    for k in pairs(busy) do if k:sub(1, #prefix) == prefix then busy[k] = nil end end
    for src, t in pairs(tasks) do if t.branch == b then tasks[src] = nil end end
end

Events.Subscribe("qb-core:server:playerSpawned", function(src) sendState(src) end)

Events.Subscribe("playerDisconnect", function(id)
    local t = tasks[id]
    if t then busy[t.branch .. ":" .. t.kind .. t.index] = nil end
    tasks[id] = nil
end)

local function startAlarm(b, by)
    local s = stateOf(b)
    if s.alarm then return end
    s.alarm = true
    s.resetAt = os.time() + (Cfg.ResetMinutes or 60) * 60
    for _, id in ipairs(spawnedPlayers()) do
        notify(id, "ALARM: The " .. branchName(b) .. " is being robbed!")
        Events.CallRemote("qb-core:client:heistAlarm", id, { b })
    end
    QBCore.Log(("Heist: alarm at the %s (started by %s)"):format(branchName(b), tostring(by)))
end

local function announceReset(b)
    for _, id in ipairs(spawnedPlayers()) do
        Events.CallRemote("qb-core:client:heistReset", id, { b })
    end
end

-- reset when the time is up; staff-opened doors close again when their time runs out
Thread.Create(function()
    while true do
        Thread.Pause(1000)
        local now, changed = os.time(), false
        for b, s in pairs(states) do
            for i, t in pairs(s.staffOpen) do
                if t <= now then s.staffOpen[i] = nil; changed = true end
            end
            if s.alarm and now >= s.resetAt then
                reset(b)
                changed = true
                for _, id in ipairs(spawnedPlayers()) do notify(id, "The " .. branchName(b) .. " has been secured again") end
                announceReset(b)
                QBCore.Log("Heist: the " .. branchName(b) .. " has reset")
            end
        end
        if changed then broadcast() end
    end
end)

---------------------------------------------------------------------------
-- Doors
---------------------------------------------------------------------------

local function finishTask(src)
    local t = tasks[src]
    if t then busy[t.branch .. ":" .. t.kind .. t.index] = nil end
    tasks[src] = nil
    return t
end

Events.Subscribe("qb-core:server:heistDoor", function(index, rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d then return end
    local b, x, y, z = where(rx, ry, rz)
    local state = stateOf(b)
    local key = b .. ":door" .. index

    if tasks[src] then return notify(src, "You are already busy") end
    if state.doors[index] ~= "locked" then return notify(src, d.label .. " is already open") end
    if index > 1 and state.doors[index - 1] ~= "open" then return notify(src, "Get through the previous door first") end
    if busy[key] then return notify(src, "Someone is already working on it") end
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
        startAlarm(b, p.username)
        broadcast()
        notify(src, ("C4 planted - get back! (%d seconds)"):format(fuse))
        QBCore.Log(("Heist: %s planted C4 on %s (%s)"):format(p.username, d.label, branchName(b)))
        Thread.Create(function()
            Thread.Pause(fuse * 1000)
            local s = stateOf(b)
            if s.doors[index] == "armed" then
                s.doors[index] = "open"
                s.blown[index] = true
                broadcast()
                for _, id in ipairs(spawnedPlayers()) do
                    Events.CallRemote("qb-core:client:heistBlast", id, { index, b })
                end
            end
        end)
        return
    end

    busy[key] = src
    tasks[src] = { kind = "door", index = index, branch = b, at = os.time() }
    Events.CallRemote("qb-core:client:heistGame", src, { d.game, index })
end, true)

Events.Subscribe("qb-core:server:heistGameResult", function(ok)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    local t = tasks[src]
    if not p or not t or t.kind ~= "door" then return end
    finishTask(src)
    local d = Cfg.Doors[t.index]
    local state = stateOf(t.branch)
    if state.doors[t.index] ~= "locked" then return end

    if ok == true and os.time() - t.at >= 2 then
        QBCore.RemoveItem(src, d.tool, 1) -- the tool is used up
        state.doors[t.index] = "open"
        notify(src, d.label .. " is open!")
        QBCore.Log(("Heist: %s opened %s (%s)"):format(p.username, d.label, branchName(t.branch)))
        if t.index == 1 then startAlarm(t.branch, p.username) end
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
-- Passcode / badge doors: employees of the branch type the code (or show the badge), robbers break in
---------------------------------------------------------------------------

local KP = Cfg.Keypad or {}
local kpTries = {}     -- ["citizenid:key"] = { count, lockedUntil }
local codes = {}       -- [settings key] = { salt, hash }

-- the settings key of a door's code in a branch (branch 0 keeps the original names)
local function codeKey(d, b)
    if b == 0 then return d.passcode end
    return d.passcode .. "_b" .. b
end

local function loadCode(key)
    local row = Database.Select("SELECT value FROM server_settings WHERE key = ?", { key })[1]
    if not row then return nil end
    local salt, hash = tostring(row.value):match("^(%x+):(%x+)$")
    return salt and { salt = salt, hash = hash } or nil
end

local function codeFor(key)
    if codes[key] == nil then codes[key] = loadCode(key) or false end
    return codes[key] or nil
end

local function codeMatches(key, code)
    local c = codeFor(key)
    return c ~= nil and QBCore.SHA256(c.salt .. code) == c.hash
end

-- does this player work at this branch's bank?
local function isStaff(src, d, b)
    local job, role, branch = QBCore.GetJob(src)
    return d.staffJob ~= nil and job == d.staffJob and (branch or 0) == b, role
end

local function openFor(b, index, seconds)
    stateOf(b).staffOpen[index] = os.time() + seconds
    broadcast()
end

-- /vaultcode 1234 (door 1) and /vaultcode2 1234 (door 2): the boss sets the codes of their own branch
Events.Subscribe("qb-core:server:vaultSetCode", function(code, which)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.character then return end
    which = toInt(which) or 1
    local want = which == 2 and "vault2_passcode" or "vault_passcode"
    local d
    for _, door in ipairs(Cfg.Doors) do if door.passcode == want then d = door end end
    if not d then return notify(src, "That vault door has no passcode") end
    local cmd = which == 2 and "/vaultcode2" or "/vaultcode"

    local job, role, branch = QBCore.GetJob(src)
    if job ~= d.staffJob or not (KP.SetterRoles or {})[role] then
        return notify(src, "Only the bank boss can change the vault passcodes")
    end
    code = tostring(code or "")
    local minL, maxL = KP.MinLength or 4, KP.MaxLength or 8
    if not code:match("^%d+$") or #code < minL or #code > maxL then
        return notify(src, ("Usage: %s <%d-%d digits>"):format(cmd, minL, maxL))
    end
    local key = codeKey(d, branch or 0)
    local salt = QBCore.GenerateSalt(8)
    local hash = QBCore.SHA256(salt .. code)
    Database.Execute([[
        INSERT OR REPLACE INTO server_settings (key, value, updated_by, updated_at) VALUES (?, ?, ?, ?)
    ]], { key, salt .. ":" .. hash, p.character.citizenid, os.time() })
    codes[key] = { salt = salt, hash = hash }
    for k in pairs(kpTries) do if k:sub(-#key - 1) == ":" .. key then kpTries[k] = nil end end
    notify(src, ("Passcode for the %s at the %s changed. Tell it only to the employees who need it."):format(
        d.label:lower(), branchName(branch or 0)))
    QBCore.Log(("Heist: %s changed the passcode of %s (%s)"):format(p.username, d.label, branchName(branch or 0)))
end, true)

-- an employee typed a code on the keypad
Events.Subscribe("qb-core:server:vaultKeypad", function(index, code, rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned or not p.character then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d or type(d.passcode) ~= "string" then return end
    local b, x, y, z = where(rx, ry, rz)
    local state = stateOf(b)
    local key = codeKey(d, b)
    if not isStaff(src, d, b) then return notify(src, "Only employees of this branch can use this keypad") end
    if not near(usePoint(d), x, y, z) then return notify(src, "Get closer to the keypad") end
    if state.doors[index] ~= "locked" then return notify(src, d.label .. " can't be opened right now") end
    if not codeFor(key) then
        return notify(src, ("No passcode set for the %s yet - the boss sets one with %s"):format(
            d.label:lower(), d.passcode == "vault2_passcode" and "/vaultcode2" or "/vaultcode"))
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
        openFor(b, index, KP.OpenSeconds or 60)
        notify(src, ("Code accepted - the %s opens (closes in %d seconds)"):format(d.label:lower(), KP.OpenSeconds or 60))
        QBCore.Log(("Heist: %s opened %s with the passcode (%s)"):format(p.username, d.label, branchName(b)))
    else
        t.count = t.count + 1
        if t.count >= (KP.MaxTries or 3) then
            t.count = 0
            t.lockedUntil = os.time() + (KP.LockoutSeconds or 60)
            notify(src, ("Wrong code - keypad locked for %d seconds"):format(KP.LockoutSeconds or 60))
            QBCore.Log(("Heist: %s got the passcode of %s wrong too often (%s)"):format(p.username, d.label, branchName(b)))
        else
            notify(src, ("Wrong code (%d/%d)"):format(t.count, KP.MaxTries or 3))
        end
    end
end, true)

-- an employee closes the door again before its time is up
Events.Subscribe("qb-core:server:vaultClose", function(index, rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    local b, x, y, z = where(rx, ry, rz)
    local state = stateOf(b)
    if not d or not (d.passcode or d.badge) or not state.staffOpen[index] then return end
    if not isStaff(src, d, b) then return notify(src, "Only employees of this branch can close it") end
    if not isPos(x, y, z) or dist(d, x, y, z) > 4.0 then return notify(src, "Get closer to the door") end
    state.staffOpen[index] = nil
    broadcast()
    notify(src, d.label .. " closed")
end, true)

-- a badge door (back office): an employee of the branch presses E at it, it opens for a few seconds
Events.Subscribe("qb-core:server:doorBadge", function(index, rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d or not d.badge then return end
    local b, x, y, z = where(rx, ry, rz)
    if not isStaff(src, d, b) then return notify(src, "Only employees of this branch can open this door") end
    if not isPos(x, y, z) or dist(d, x, y, z) > 4.0 then return notify(src, "Get closer to the door") end
    if stateOf(b).doors[index] ~= "locked" then return end
    openFor(b, index, d.badgeSeconds or 8)
end, true)

-- anyone inside can open the door from the inside so nobody gets locked in
Events.Subscribe("qb-core:server:vaultExit", function(index, rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local d = index and Cfg.Doors[index]
    if not d or not (d.passcode or d.badge) or not isPos(rx, ry, rz) then return end
    local b, x, y, z = where(rx, ry, rz)
    if dist(d, x, y, z) > 4.0 then return end
    local r = math.rad(d.heading)
    local s = (x - d.x) * -math.sin(r) + (y - d.y) * math.cos(r) -- metres past the door, into the room
    if s < (d.badge and 0.3 or (d.barrier or 0)) then return notify(src, "Open it from the outside") end
    openFor(b, index, d.badge and (d.badgeSeconds or 8) or (KP.ExitSeconds or 15))
end, true)

---------------------------------------------------------------------------
-- Lockers
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:heistLocker", function(index, rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned then return end
    index = toInt(index)
    local l = index and Cfg.Lockers[index]
    if not l then return end
    local b, x, y, z = where(rx, ry, rz)
    local state = stateOf(b)
    local key = b .. ":locker" .. index

    if tasks[src] then return notify(src, "You are already busy") end
    if state.doors[#Cfg.Doors] ~= "open" then return notify(src, "The vault is still sealed") end
    if state.lockers[index] then return notify(src, "This locker is empty") end
    if busy[key] then return notify(src, "Someone is already emptying it") end
    if not near(l, x, y, z) then return notify(src, "Get closer to the locker") end

    busy[key] = src
    tasks[src] = { kind = "locker", index = index, branch = b, at = os.time() }
    Events.CallRemote("qb-core:client:heistLooting", src, { index, Cfg.LootSeconds or 8 })
end, true)

Events.Subscribe("qb-core:server:heistLockerDone", function(rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    local t = tasks[src]
    if not p or not t or t.kind ~= "locker" then return end
    finishTask(src)
    local l = Cfg.Lockers[t.index]
    local state = stateOf(t.branch)
    if state.lockers[t.index] then return end
    if os.time() - t.at < (Cfg.LootSeconds or 8) - 1 then return end
    local b, x, y, z = where(rx, ry, rz)
    if b ~= t.branch or not near(l, x, y, z) then return notify(src, "You walked away from the locker") end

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
    QBCore.Log(("Heist: %s emptied locker %d at the %s: %s"):format(p.username, t.index, branchName(t.branch),
        table.concat(got, ", ")))
end, true)

Events.Subscribe("qb-core:server:heistCancel", function()
    local src = Events.GetSource()
    finishTask(src)
end, true)

---------------------------------------------------------------------------
-- Admin: /heistreset, /heiststatus  (the branch you stand in; /heistreset outside a bank = all branches)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:heistAdmin", function(cmd, rx, ry, rz)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "You are not allowed to do that") end
    local here = isPos(rx, ry, rz) and QBCore.BranchAt(rx, ry, rz) or nil
    if cmd == "reset" then
        local list = {}
        if here then list = { here.id } else for b in pairs(states) do list[#list + 1] = b end end
        for _, b in ipairs(list) do reset(b); announceReset(b) end
        broadcast()
        notify(src, here and ("Heist reset at the " .. branchName(here.id)) or "Heist reset in every branch")
        QBCore.Log(p.username .. " reset the heist " .. (here and ("at " .. branchName(here.id)) or "in every branch"))
    else
        local b = here and here.id or 0
        local state = stateOf(b)
        local open, emptied = 0, 0
        for _, s in pairs(state.doors) do if s == "open" then open = open + 1 end end
        for _, e in pairs(state.lockers) do if e then emptied = emptied + 1 end end
        notify(src, ("%s: alarm %s, %d/%d doors open, %d/%d lockers emptied%s"):format(branchName(b),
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
