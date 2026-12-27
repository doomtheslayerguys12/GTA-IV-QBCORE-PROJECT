-- Inventory (server side): slots + weight, use, drop / pick up (ground piles), give, weapons.
--
-- The server owns every inventory. The client only asks ("move pocket slot 3 to ground slot 1"),
-- the server checks it, changes it, saves it to SQLite (characters.inventory) and sends the new state back.
-- Saved as JSON: [{ "slot": 1, "name": "water", "amount": 2, "info": {} }, ...]
--
-- Ground piles live in memory only (they disappear on restart or after DropLifetime seconds).
-- The server can't read player positions, so the client sends its position with each request.

local Cfg = QBCore.Config.Inventory
local Items = QBCore.Config.Items

local drops = {}        -- [dropId] = { id, x, y, z, session, items = { [slot] = item }, created }
local nextDropId = 1
local openGround = {}   -- [src] = dropId shown on the right side of that player's inventory
local lastUse = {}      -- [src] = os.time() of the last item use

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function toInt(v)
    v = tonumber(v)
    if not v or v ~= v then return nil end
    return math.floor(v)
end

local function validCoord(v, limit)
    return type(v) == "number" and v == v and v >= -limit and v <= limit
end

local function notify(src, text)
    if Player.IsConnected(src) then
        Events.CallRemote("qb-core:client:inventoryNotify", src, { text })
    end
end

local function copyInfo(info)
    local out = {}
    for k, v in pairs(type(info) == "table" and info or {}) do out[k] = v end
    return out
end

local function newSerial()
    local chars = "ABCDEFGHJKLMNPQRSTUVWXYZ0123456789"
    local s = ""
    for _ = 1, 8 do
        local i = math.random(1, #chars)
        s = s .. chars:sub(i, i)
    end
    return s
end

local function slotWeight(item)
    local def = item and Items[item.name]
    return def and def.weight * item.amount or 0
end

local function totalWeight(items)
    local w = 0
    for _, it in pairs(items) do w = w + slotWeight(it) end
    return w
end

local function countItem(items, name)
    local n = 0
    for _, it in pairs(items) do
        if it.name == name then n = n + it.amount end
    end
    return n
end

-- Remove `amount` of `name`, spread over as many stacks as needed
local function removeAmount(items, name, amount)
    for slot, it in pairs(items) do
        if amount <= 0 then break end
        if it.name == name then
            local take = math.min(it.amount, amount)
            it.amount = it.amount - take
            amount = amount - take
            if it.amount <= 0 then items[slot] = nil end
        end
    end
end

-- slots table <-> JSON list
local function toList(items)
    local list = {}
    for slot, it in pairs(items) do
        list[#list + 1] = { slot = slot, name = it.name, amount = it.amount, info = it.info or {} }
    end
    table.sort(list, function(a, b) return a.slot < b.slot end)
    return list
end

local function fromList(list, maxSlots)
    local items = {}
    for _, e in ipairs(type(list) == "table" and list or {}) do
        local slot, amount = toInt(e.slot), toInt(e.amount)
        if slot and amount and slot >= 1 and slot <= maxSlots and amount > 0 and Items[e.name] and not items[slot] then
            items[slot] = { name = e.name, amount = amount, info = type(e.info) == "table" and e.info or {} }
        end
    end
    return items
end

---------------------------------------------------------------------------
-- Containers (pockets or a ground pile)
---------------------------------------------------------------------------

local function playerContainer(src)
    local p = QBCore.Players[src]
    if not p or not p.inventory then return nil end
    return { kind = "player", items = p.inventory, slots = Cfg.Slots, maxWeight = Cfg.MaxWeight }
end

local function dropContainer(drop)
    return { kind = "ground", drop = drop, items = drop.items, slots = Cfg.GroundSlots, maxWeight = math.huge }
end

-- Can `amount` of `name` be added? (stacks onto an existing stack, else needs free slots)
local function canCarry(container, name, amount)
    local def = Items[name]
    if not def then return false, "Unknown item" end
    if totalWeight(container.items) + def.weight * amount > container.maxWeight then return false, "Too heavy" end
    if not def.unique then
        for _, it in pairs(container.items) do
            if it.name == name then return true end
        end
    end
    local free = 0
    for s = 1, container.slots do
        if not container.items[s] then free = free + 1 end
    end
    if free < (def.unique and amount or 1) then return false, "No free slot" end
    return true
end

-- Add without checks (call canCarry first)
local function addTo(container, name, amount, info)
    local def = Items[name]
    if not def.unique then
        for _, it in pairs(container.items) do
            if it.name == name then
                it.amount = it.amount + amount
                return
            end
        end
    end
    local left = def.unique and amount or 1
    for s = 1, container.slots do
        if left == 0 then return end
        if not container.items[s] then
            local i = copyInfo(info)
            if def.weapon and def.unique and (not i.serial or amount > 1) then i.serial = newSerial() end
            container.items[s] = { name = name, amount = def.unique and 1 or amount, info = i }
            left = left - 1
        end
    end
end

---------------------------------------------------------------------------
-- Weapons
---------------------------------------------------------------------------

-- Slot + item of the equipped weapon (weapons are found by serial, so moving them keeps them equipped)
local function findEquipped(p)
    local e = p.equipped
    if not e then return nil end
    for slot, it in pairs(p.inventory) do
        if it.name == e.name and (e.serial == nil or (it.info and it.info.serial == e.serial)) then
            return slot, it
        end
    end
    return nil
end

local function weaponAmmo(p, def)
    if def.throwable then return countItem(p.inventory, p.equipped.name) end
    if def.ammo then return countItem(p.inventory, def.ammo) end
    return 1 -- melee
end

-- Make the ped's weapon match the inventory (gone -> removed, ammo changed -> updated)
local function syncWeapon(src)
    local p = QBCore.Players[src]
    if not p or not p.equipped then return end
    local slot, it = findEquipped(p)
    if not slot then
        p.equipped = nil
        Events.CallRemote("qb-core:client:inventoryWeapon", src, { 0, 0 })
        return
    end
    local def = Items[it.name]
    local ammo = weaponAmmo(p, def)
    if ammo ~= p.equipped.ammo then
        p.equipped.ammo = ammo
        Events.CallRemote("qb-core:client:inventoryWeapon", src, { def.weapon, ammo })
    end
end

---------------------------------------------------------------------------
-- Ground piles
---------------------------------------------------------------------------

local function dropList(session)
    local list = {}
    for _, d in pairs(drops) do
        if d.session == session then list[#list + 1] = { id = d.id, x = d.x, y = d.y, z = d.z } end
    end
    return JSON.Encode(list)
end

local function sendDrops(src)
    if Player.IsConnected(src) then
        Events.CallRemote("qb-core:client:inventoryDrops", src, { dropList(Player.GetSession(src)) })
    end
end

local function broadcastDrops()
    for id, p in pairs(QBCore.Players) do
        if p.spawned then sendDrops(id) end
    end
end

local function nearDrop(p, d, src)
    if not p.pos or d.session ~= Player.GetSession(src) then return false end
    local dx, dy, dz = d.x - p.pos.x, d.y - p.pos.y, d.z - p.pos.z
    return math.sqrt(dx * dx + dy * dy + dz * dz) <= Cfg.DropRange + 1.0 -- a little tolerance
end

local function nearestDrop(src)
    local p = QBCore.Players[src]
    if not p or not p.pos then return nil end
    local best, bestDist
    for _, d in pairs(drops) do
        if d.session == Player.GetSession(src) then
            local dx, dy, dz = d.x - p.pos.x, d.y - p.pos.y, d.z - p.pos.z
            local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            if dist <= Cfg.DropRange and (not bestDist or dist < bestDist) then best, bestDist = d, dist end
        end
    end
    return best
end

local function createDrop(src)
    local p = QBCore.Players[src]
    if not p or not p.pos then return nil end
    local d = {
        id = nextDropId, x = p.pos.x, y = p.pos.y, z = p.pos.z,
        session = Player.GetSession(src), items = {}, created = os.time(), new = true,
    }
    nextDropId = nextDropId + 1
    drops[d.id] = d
    openGround[src] = d.id
    return d
end

---------------------------------------------------------------------------
-- State -> client
---------------------------------------------------------------------------

-- Stashes: storage another script owns (a safe deposit box...) shown on the right side instead of the ground.
-- [src] = { id, label, items, slots, maxWeight, x, y, z, range, expires, onChange }
local openStash = {}

local function sendState(src)
    local p = QBCore.Players[src]
    if not p or not p.inventory or not Player.IsConnected(src) then return end
    local s = openStash[src]
    local d = not s and openGround[src] and drops[openGround[src]]
    local equippedSlot = findEquipped(p)
    Events.CallRemote("qb-core:client:inventoryState", src, { JSON.Encode({
        items = toList(p.inventory),
        slots = Cfg.Slots,
        maxWeight = Cfg.MaxWeight,
        ground = s and toList(s.items) or (d and toList(d.items) or {}),
        groundSlots = s and s.slots or Cfg.GroundSlots,
        groundTitle = s and s.label or nil,
        groundMax = s and s.maxWeight or nil,
        equipped = equippedSlot or 0,
    }) })
end

-- Item lists <-> the JSON list saved in the database (for other scripts' storage)
function QBCore.ItemsToList(items) return toList(items) end
function QBCore.ItemsFromList(list, maxSlots) return fromList(list, maxSlots) end

-- Show a stash next to the player's pockets (other scripts check access first).
-- stash = { id, label, items (shared table), slots, maxWeight, x, y, z, range, seconds, onChange = function() end }
function QBCore.OpenStash(src, stash)
    if not QBCore.Players[src] or not QBCore.Players[src].inventory then return false end
    stash.expires = os.time() + (stash.seconds or 300)
    openStash[src] = stash
    openGround[src] = nil
    sendState(src)
    Events.CallRemote("qb-core:client:inventoryOpenStash", src, {})
    return true
end

function QBCore.CloseStash(src)
    if openStash[src] then
        openStash[src] = nil
        if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryForceClose", src, {}) end
    end
end

-- refresh everyone looking at the same stash
local function stashChanged(s)
    if s.onChange then pcall(s.onChange) end
    for src, other in pairs(openStash) do
        if other.id == s.id then sendState(src) end
    end
end

local function savePlayer(src)
    local p = QBCore.Players[src]
    if not p or not p.character or not p.inventory then return end
    Database.Execute("UPDATE characters SET inventory = ? WHERE id = ?",
        { JSON.Encode(toList(p.inventory)), p.character.id })
end

-- After any change to a player's pockets
local function changed(src)
    savePlayer(src)
    syncWeapon(src)
    sendState(src)
    if QBCore.OnInventoryChanged then QBCore.OnInventoryChanged(src) end -- e.g. cash display (server/bank.lua)
end

-- After any change to a ground pile: remove it if empty, refresh everyone looking at it
local function dropChanged(d)
    if not next(d.items) then
        drops[d.id] = nil
        for src, id in pairs(openGround) do
            if id == d.id then openGround[src] = nil end
        end
        broadcastDrops()
    elseif d.new then
        d.new = nil
        broadcastDrops()
    end
    for src, id in pairs(openGround) do
        if id == d.id then sendState(src) end
    end
end

local function setPos(src, x, y, z)
    local p = QBCore.Players[src]
    if p and validCoord(x, 5000) and validCoord(y, 5000) and validCoord(z, 1500) then
        p.pos = { x = x, y = y, z = z }
    end
end

-- A loaded, spawned player (with an inventory)
local function getPlayer(src)
    local p = QBCore.Players[src]
    if p and p.spawned and p.inventory then return p end
    return nil
end

-- What is printed on a character's ID card
function QBCore.IdCardInfo(character)
    return {
        citizenid = character.citizenid,
        firstname = character.firstname,
        lastname = character.lastname,
        birthdate = character.birthdate,
        gender = character.gender,
        nationality = character.nationality or "Unknown",
    }
end

---------------------------------------------------------------------------
-- Load (when the character is loaded)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:characterLoaded", function(src, character)
    local p = QBCore.Players[src]
    if not p then return end
    local rows = Database.Select("SELECT inventory FROM characters WHERE id = ?", { character.id })
    local raw = rows[1] and rows[1].inventory
    p.equipped = nil
    if raw == nil then
        -- brand-new character: ID card + starter items
        p.inventory = {}
        local c = playerContainer(src)
        if character.nationality and canCarry(c, "id_card", 1) then
            addTo(c, "id_card", 1, QBCore.IdCardInfo(character))
        end
        for _, s in ipairs(Cfg.StarterItems or {}) do
            if Items[s.name] and canCarry(c, s.name, s.amount) then addTo(c, s.name, s.amount) end
        end
        savePlayer(src)
    else
        p.inventory = fromList(JSON.Decode(raw), Cfg.Slots)
    end
end)

Events.Subscribe("qb-core:server:playerSpawned", function(src)
    sendDrops(src)
    sendState(src) -- the client keeps a count of what it carries (heist hints etc.)
    -- characters made before nationality existed: ask them to set it (gives the ID card)
    local p = QBCore.Players[src]
    if p and p.character and not p.character.nationality then
        notify(src, "Set your nationality with /setcountry <country> to get your ID card")
    end
end)

---------------------------------------------------------------------------
-- Requests from the client
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:inventoryOpen", function(x, y, z)
    local src = Events.GetSource()
    if not getPlayer(src) then return end
    setPos(src, x, y, z)
    openStash[src] = nil -- pressing I shows the ground again
    local d = nearestDrop(src)
    openGround[src] = d and d.id or nil
    sendState(src)
end, true)

Events.Subscribe("qb-core:server:inventoryClose", function()
    local src = Events.GetSource()
    openGround[src] = nil
    openStash[src] = nil
end, true)

-- "player" = pockets, "ground" = the pile shown on the right (created when you drop onto an empty ground)
-- or the open stash (safe deposit box...)
local function resolve(src, kind, create)
    local p = QBCore.Players[src]
    if kind == "player" then return playerContainer(src) end
    if kind ~= "ground" then return nil end
    local s = openStash[src]
    if s then
        if os.time() > s.expires then return nil end
        if s.x and p.pos then
            local dx, dy, dz = s.x - p.pos.x, s.y - p.pos.y, s.z - p.pos.z
            if math.sqrt(dx * dx + dy * dy + dz * dz) > (s.range or 3.0) then return nil end
        end
        return { kind = "stash", stash = s, items = s.items, slots = s.slots, maxWeight = s.maxWeight }
    end
    local d = openGround[src] and drops[openGround[src]]
    if d and not nearDrop(p, d, src) then d = nil end
    if not d and create then d = createDrop(src) end
    return d and dropContainer(d) or nil
end

Events.Subscribe("qb-core:server:inventoryMove", function(fromKind, fromSlot, toKind, toSlot, amount, x, y, z)
    local src = Events.GetSource()
    if not getPlayer(src) then return end
    setPos(src, x, y, z)
    fromSlot, toSlot, amount = toInt(fromSlot), toInt(toSlot), toInt(amount) or 0
    if not fromSlot or not toSlot then return end

    local from = resolve(src, fromKind, false)
    local it = from and from.items[fromSlot]
    if not it then return sendState(src) end
    local to = resolve(src, toKind, true)
    if not to then
        notify(src, openStash[src] and "The box is closed - open it again" or "You can't drop items here")
        return sendState(src)
    end
    if toSlot < 1 or toSlot > to.slots then return sendState(src) end
    if from.items == to.items and fromSlot == toSlot then return end

    local def = Items[it.name]
    if amount <= 0 or amount > it.amount then amount = it.amount end
    local same = from.items == to.items
    local dst = to.items[toSlot]
    local err

    if dst == nil or (dst.name == it.name and not def.unique) then
        -- empty slot or same item: move / stack / split
        if not same and totalWeight(to.items) + def.weight * amount > to.maxWeight then
            err = "Too heavy"
        else
            if dst then
                dst.amount = dst.amount + amount
            else
                to.items[toSlot] = { name = it.name, amount = amount, info = copyInfo(it.info) }
            end
            it.amount = it.amount - amount
            if it.amount <= 0 then from.items[fromSlot] = nil end
        end
    else
        -- different item there: swap whole stacks
        if amount < it.amount then
            err = "That slot is taken"
        elseif not same and (totalWeight(to.items) - slotWeight(dst) + slotWeight(it) > to.maxWeight
            or totalWeight(from.items) - slotWeight(it) + slotWeight(dst) > from.maxWeight) then
            err = "Too heavy"
        else
            from.items[fromSlot], to.items[toSlot] = dst, it
        end
    end

    if err then notify(src, err) end
    if from.drop then dropChanged(from.drop) end
    if to.drop and to.drop ~= from.drop then dropChanged(to.drop) end
    if from.stash then stashChanged(from.stash) elseif to.stash then stashChanged(to.stash) end
    if from.kind == "player" or to.kind == "player" then
        changed(src)
    else
        sendState(src)
    end
end, true)

Events.Subscribe("qb-core:server:inventoryUse", function(slot, nearbyJson)
    local src = Events.GetSource()
    local p = getPlayer(src)
    slot = toInt(slot)
    local it = p and slot and p.inventory[slot]
    if not it then return end
    local def = Items[it.name]

    -- ID card: show it to yourself and the players next to you (the client sends who is close)
    if def.card then
        local json = JSON.Encode({ card = it.info or {}, by = p.character.firstname .. " " .. p.character.lastname })
        Events.CallRemote("qb-core:client:showIdCard", src, { json, false })
        local nearby = type(nearbyJson) == "string" and JSON.Decode(nearbyJson) or {}
        local shown = 0
        for _, id in ipairs(type(nearby) == "table" and nearby or {}) do
            id = toInt(id)
            if shown < 10 and id and id ~= src and getPlayer(id) and Player.GetSession(id) == Player.GetSession(src) then
                Events.CallRemote("qb-core:client:showIdCard", id, { json, true })
                shown = shown + 1
            end
        end
        return notify(src, shown > 0 and ("You showed your ID to %d %s"):format(shown, shown == 1 and "person" or "people")
            or "You look at your ID card")
    end

    if def.weapon then
        if p.equipped and findEquipped(p) == slot then
            p.equipped = nil
            Events.CallRemote("qb-core:client:inventoryWeapon", src, { 0, 0 })
            notify(src, "Holstered " .. def.label)
        else
            p.equipped = { name = it.name, serial = def.unique and it.info and it.info.serial or nil, ammo = -1 }
            syncWeapon(src)
            notify(src, "Equipped " .. def.label)
        end
        return sendState(src)
    end

    if not def.use then return notify(src, "You can't use " .. def.label) end
    local now = os.time()
    if lastUse[src] and now - lastUse[src] < Cfg.UseCooldown then return end
    lastUse[src] = now

    it.amount = it.amount - 1
    if it.amount <= 0 then p.inventory[slot] = nil end
    Events.CallRemote("qb-core:client:inventoryEffect", src,
        { def.use.health or 0, def.use.armour or 0, def.use.fullHealth == true })
    notify(src, "Used " .. def.label)
    changed(src)
end, true)

-- Ammo report from the client (it can only go down: shots fired / grenade thrown)
Events.Subscribe("qb-core:server:inventoryAmmo", function(left)
    local src = Events.GetSource()
    local p = getPlayer(src)
    left = toInt(left)
    if not p or not p.equipped or not left or left < 0 then return end
    local slot, it = findEquipped(p)
    if not slot then return end
    local def = Items[it.name]
    if not def.ammo and not def.throwable then return end -- melee
    local used = p.equipped.ammo - left
    if used <= 0 then return end
    removeAmount(p.inventory, def.throwable and it.name or def.ammo, used)
    p.equipped.ammo = left
    changed(src)
end, true)

Events.Subscribe("qb-core:server:inventoryGive", function(slot, amount, target)
    local src = Events.GetSource()
    local p = getPlayer(src)
    slot, amount, target = toInt(slot), toInt(amount) or 0, toInt(target)
    local it = p and slot and p.inventory[slot]
    if not it or not target or target == src then return end

    local tp = getPlayer(target)
    if not tp or Player.GetSession(target) ~= Player.GetSession(src) then
        return notify(src, "That player can't receive items right now")
    end
    if amount <= 0 or amount > it.amount then amount = it.amount end

    local def = Items[it.name]
    local ok, why = canCarry(playerContainer(target), it.name, amount)
    if not ok then return notify(src, "They can't carry that (" .. why .. ")") end

    local info = copyInfo(it.info)
    it.amount = it.amount - amount
    if it.amount <= 0 then p.inventory[slot] = nil end
    addTo(playerContainer(target), it.name, amount, info)

    local fromName = p.character.firstname .. " " .. p.character.lastname
    local toName = tp.character.firstname .. " " .. tp.character.lastname
    notify(src, ("You gave %dx %s to %s"):format(amount, def.label, toName))
    notify(target, ("%s gave you %dx %s"):format(fromName, amount, def.label))
    QBCore.Log(("%s gave %dx %s to %s"):format(fromName, amount, it.name, toName))
    changed(src)
    changed(target)
end, true)

-- Admin = login username listed in Config.Inventory.Admins (any letter case)
function QBCore.IsAdmin(src)
    local p = QBCore.Players[src]
    if not p or not p.username then return false end
    for _, u in ipairs(Cfg.Admins or {}) do
        if type(u) == "string" and u:lower() == p.username:lower() then return true end
    end
    return false
end

-- /giveitem <item> <amount> [server id]  (admins only)
Events.Subscribe("qb-core:server:inventoryAdminGive", function(name, amount, target)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "You are not allowed to use /giveitem") end

    amount = toInt(amount) or 1
    target = toInt(target) or -1
    if target < 0 then target = src end
    if not Items[name] then return notify(src, "Unknown item: " .. tostring(name)) end
    if amount < 1 or amount > 10000 then return notify(src, "Amount must be 1-10000") end
    if not getPlayer(target) then return notify(src, "Player " .. target .. " is not spawned") end

    local ok, why = QBCore.AddItem(target, name, amount)
    if ok then
        notify(src, ("Gave %dx %s to id %d"):format(amount, Items[name].label, target))
        QBCore.Log(p.username .. " used /giveitem " .. name .. " " .. amount .. " -> id " .. target)
    else
        notify(src, "Could not give: " .. why)
    end
end, true)

-- /setcountry <country>: one time only, for characters created before nationality existed.
-- Accepts the full name or the start of it ("ind" -> India) if only one country matches.
Events.Subscribe("qb-core:server:setNationality", function(text)
    local src = Events.GetSource()
    local p = getPlayer(src)
    if not p or type(text) ~= "string" then return end
    if p.character.nationality then return notify(src, "Your nationality is already set: " .. p.character.nationality) end

    text = text:lower():gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return notify(src, "Usage: /setcountry <country>") end
    local matches = {}
    for _, c in ipairs(QBCore.Config.Characters.Nationalities or {}) do
        if c:lower() == text then
            matches = { c }
            break
        end
        if c:lower():sub(1, #text) == text then matches[#matches + 1] = c end
    end
    if #matches == 0 then return notify(src, "Unknown country: " .. text) end
    if #matches > 1 then return notify(src, "Which one? " .. table.concat(matches, ", ", 1, math.min(#matches, 6))) end

    local country = matches[1]
    p.character.nationality = country
    Database.Execute("UPDATE characters SET nationality = ? WHERE id = ?", { country, p.character.id })
    notify(src, "Nationality set to " .. country)
    local ok, why = QBCore.AddItem(src, "id_card", 1, QBCore.IdCardInfo(p.character))
    if ok then
        notify(src, "You received your Citizen ID Card")
    else
        notify(src, "No room for your ID card (" .. why .. ")")
    end
end, true)

-- stashes close by themselves after their time is up
Thread.Create(function()
    while true do
        Thread.Pause(5000)
        local now = os.time()
        for src, s in pairs(openStash) do
            if now > s.expires then
                QBCore.CloseStash(src)
                notify(src, (s.label or "Storage") .. " closed")
            end
        end
    end
end)

Events.Subscribe("playerDisconnect", function(id)
    openGround[id] = nil
    openStash[id] = nil
    lastUse[id] = nil
end)

-- Old piles disappear
Thread.Create(function()
    while true do
        Thread.Pause(30000)
        if (Cfg.DropLifetime or 0) > 0 then
            local now, removed = os.time(), false
            for id, d in pairs(drops) do
                if now - d.created >= Cfg.DropLifetime then
                    drops[id] = nil
                    removed = true
                    for src, open in pairs(openGround) do
                        if open == id then
                            openGround[src] = nil
                            sendState(src)
                        end
                    end
                end
            end
            if removed then broadcastDrops() end
        end
    end
end)

---------------------------------------------------------------------------
-- API for other scripts (server side)
---------------------------------------------------------------------------

-- QBCore.AddItem(src, "water", 2) -> true | false, reason
function QBCore.AddItem(src, name, amount, info)
    amount = toInt(amount) or 1
    local c = playerContainer(src)
    if not c then return false, "Player not loaded" end
    local ok, why = canCarry(c, name, amount)
    if not ok then return false, why end
    -- an ID card without details gets the receiver's own details
    if Items[name] and Items[name].card and not (type(info) == "table" and info.citizenid) then
        info = QBCore.IdCardInfo(QBCore.Players[src].character)
    end
    addTo(c, name, amount, info)
    changed(src)
    return true
end

-- QBCore.RemoveItem(src, "water", 1) -> true | false
function QBCore.RemoveItem(src, name, amount)
    amount = toInt(amount) or 1
    local c = playerContainer(src)
    if not c or countItem(c.items, name) < amount then return false end
    removeAmount(c.items, name, amount)
    changed(src)
    return true
end

-- Every stack of an item with its details: { { slot, amount, info }, ... }
function QBCore.FindItems(src, name)
    local c = playerContainer(src)
    local list = {}
    if not c then return list end
    for slot, it in pairs(c.items) do
        if it.name == name then list[#list + 1] = { slot = slot, amount = it.amount, info = it.info } end
    end
    return list
end

-- Removes every stack of an item whose details match: QBCore.RemoveItemsWhere(src, "company_id", function(info) ... end)
function QBCore.RemoveItemsWhere(src, name, match)
    local c = playerContainer(src)
    if not c then return 0 end
    local removed = 0
    for slot, it in pairs(c.items) do
        if it.name == name and match(type(it.info) == "table" and it.info or {}) then
            removed = removed + it.amount
            c.items[slot] = nil
        end
    end
    if removed > 0 then changed(src) end
    return removed
end

function QBCore.GetItemCount(src, name)
    local c = playerContainer(src)
    return c and countItem(c.items, name) or 0
end

function QBCore.HasItem(src, name, amount)
    return QBCore.GetItemCount(src, name) >= (amount or 1)
end
