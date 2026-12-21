-- Bank heist (server side). The server owns the state; clients only ask.
--   Door 1 (lockpick, minigame) -> alarm to everyone -> vault door 1 (hacking laptop, minigame)
--   -> vault door 2 (thermite, burn timer) -> 6 lockers (hold E: cash, gold, silver, diamonds)
--   ResetMinutes after the alarm the bank locks up and the lockers refill.
-- The server can't read positions, so clients send theirs and we check they're at the right spot.

local Cfg = QBCore.Config.Heist
local Items = QBCore.Config.Items

local state = {
    doors = {},      -- [i] = "locked" | "burning" | "open"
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
    return JSON.Encode({
        doors = state.doors,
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
    for i = 1, #Cfg.Doors do state.doors[i] = "locked" end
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

-- reset when the time is up
Thread.Create(function()
    while true do
        Thread.Pause(5000)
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

    if d.game == "thermite" then
        QBCore.RemoveItem(src, d.tool, 1)
        state.doors[index] = "burning"
        startAlarm(p.username)
        broadcast()
        notify(src, ("Thermite placed - stand back! (%d seconds)"):format(Cfg.ThermiteSeconds or 20))
        Thread.Create(function()
            Thread.Pause((Cfg.ThermiteSeconds or 20) * 1000)
            if state.doors[index] == "burning" then
                state.doors[index] = "open"
                broadcast()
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
