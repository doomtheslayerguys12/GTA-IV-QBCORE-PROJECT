-- Inventory (client side): opens the inventory page (I), relays its requests to the server,
-- equips weapons, applies item effects (health / armour) and marks item piles on the ground.

local Cfg = QBCore.Config.Inventory
local MAX_PLAYERS = 32
local GRACE_TICKS = 4           -- ignore ammo readings for ~1 s after giving a weapon

local ui = nil
local isOpen = false
local drops = {}                -- { id, x, y, z, gz }  (gz = ground height for the marker)
local weapon, knownAmmo = 0, 0  -- weapon the inventory gave us, and how much ammo it has
local grace = 0
local wasDead = false

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function canUseKeys()
    if Chat.IsInputActive() then return false end
    if WebUI.GetFocus() ~= -1 then return false end
    return true
end

local function notify(text)
    if ui and isOpen then
        WebUI.CallEvent(ui, "notify", { text })
    else
        Game.PrintStringWithLiteralStringNow("STRING", text, 3000, 1)
    end
end

---------------------------------------------------------------------------
-- Open / close
---------------------------------------------------------------------------

local function openInventory()
    if not ui or isOpen then return end
    if Game.IsCharDead(myPed()) then return end
    isOpen = true
    WebUI.SetVisible(ui, true)
    WebUI.SetFocus(ui)
    WebUI.CallEvent(ui, "open", {})
    local x, y, z = Game.GetCharCoordinates(myPed())
    Events.CallRemote("qb-core:server:inventoryOpen", { x, y, z })
end

local function closeInventory()
    if not ui or not isOpen then return end
    isOpen = false
    WebUI.SetFocus(-1)
    WebUI.SetVisible(ui, false)
    WebUI.CallEvent(ui, "closed", {})
    Events.CallRemote("qb-core:server:inventoryClose", {})
end

---------------------------------------------------------------------------
-- Weapons
---------------------------------------------------------------------------

local function giveWeapon(w, ammo)
    local ped = myPed()
    Game.RemoveAllCharWeapons(ped)
    Game.GiveWeaponToChar(ped, w, ammo, true)
    weapon, knownAmmo, grace = w, ammo, GRACE_TICKS
end

-- Server ids of players within `range`, closest first
local function nearbyPlayers(range)
    local me = Game.GetPlayerId()
    local mx, my, mz = Game.GetCharCoordinates(Game.GetPlayerChar(me))
    local list = {}
    for i = 0, MAX_PLAYERS - 1 do
        if i ~= me and Game.IsNetworkPlayerActive(i) then
            local ped = Game.GetPlayerChar(i)
            local sid = Player.GetServerID(i)
            if sid and sid >= 0 and ped and Game.DoesCharExist(ped) then
                local x, y, z = Game.GetCharCoordinates(ped)
                local dx, dy, dz = x - mx, y - my, z - mz
                local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
                if dist <= range then list[#list + 1] = { id = sid, dist = dist } end
            end
        end
    end
    table.sort(list, function(a, b) return a.dist < b.dist end)
    local ids = {}
    for _, e in ipairs(list) do ids[#ids + 1] = e.id end
    return ids
end

local function closestPlayer(range)
    return nearbyPlayers(range)[1]
end

---------------------------------------------------------------------------
-- Start (after spawning)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:playerSpawned", function()
    if ui then return end
    ui = QBCore.CreateUI("resource://qb-core/html/inventory/index.html")
    WebUI.SetVisible(ui, false)
    WebUI.CallEvent(ui, "init", { JSON.Encode(QBCore.Config.Items) })
    Game.RemoveAllCharWeapons(myPed()) -- weapons only come from the inventory

    -- every frame: open key + markers on item piles
    Thread.Create(function()
        local nearId, tick = nil, 0
        while true do
            if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(Cfg.OpenKey) then
                openInventory()
            end

            if #drops > 0 then
                local x, y, z = Game.GetCharCoordinates(myPed())
                local closest = nil
                for _, d in ipairs(drops) do
                    local dx, dy, dz = d.x - x, d.y - y, d.z - z
                    local dist2 = dx * dx + dy * dy
                    if dist2 < 900 then -- 30 m
                        if not d.gz then
                            local found, gz = Game.GetGroundZFor3dCoord(d.x, d.y, d.z + 1.0)
                            d.gz = found and gz or (d.z - 1.0)
                        end
                        if not QBCore.CctvActive then Game.DrawColouredCylinder(d.x, d.y, d.gz, 0.35, 0.2, 255, 190, 40, 170) end -- (hidden on the CCTV view)
                        if dist2 + dz * dz <= Cfg.DropRange * Cfg.DropRange then closest = d.id end
                    end
                end
                -- hint once when walking up to a pile
                tick = tick + 1
                if tick >= 15 then
                    tick = 0
                    if closest ~= nearId then
                        nearId = closest
                        if closest and not isOpen then notify("Items on the ground - press I") end
                    end
                end
            end
            Thread.Pause(0)
        end
    end)

    -- every 250 ms: report ammo used, re-give the weapon after respawning
    Thread.Create(function()
        while true do
            Thread.Pause(250)
            local ped = myPed()
            if Game.IsCharDead(ped) then
                wasDead = true
            elseif wasDead then
                wasDead = false
                if weapon ~= 0 then giveWeapon(weapon, knownAmmo) end
            elseif weapon ~= 0 then
                if grace > 0 then
                    grace = grace - 1
                else
                    local ammo = Game.GetAmmoInCharWeapon(ped, weapon)
                    if type(ammo) == "number" and ammo >= 0 and ammo < knownAmmo then
                        knownAmmo = ammo
                        Events.CallRemote("qb-core:server:inventoryAmmo", { ammo })
                    end
                end
            end
        end
    end)
end)

---------------------------------------------------------------------------
-- From the inventory page
---------------------------------------------------------------------------

local function fromUI()
    return ui ~= nil and WebUI.GetEventSource() == ui
end

Events.Subscribe("qb-core:inventory:close", function()
    if fromUI() then closeInventory() end
end)

Events.Subscribe("qb-core:inventory:move", function(fromKind, fromSlot, toKind, toSlot, amount)
    if not fromUI() then return end
    local x, y, z = Game.GetCharCoordinates(myPed())
    Events.CallRemote("qb-core:server:inventoryMove", { fromKind, fromSlot, toKind, toSlot, amount, x, y, z })
end)

Events.Subscribe("qb-core:inventory:use", function(slot)
    if not fromUI() then return end
    if Game.IsCharDead(myPed()) then return end
    -- who is close (only used by items you show, like the ID card)
    Events.CallRemote("qb-core:server:inventoryUse", { slot, JSON.Encode(nearbyPlayers(Cfg.GiveRange)) })
end)

-- the page finished showing an ID card while the inventory is closed
Events.Subscribe("qb-core:inventory:cardDone", function()
    if fromUI() and not isOpen then WebUI.SetVisible(ui, false) end
end)

Events.Subscribe("qb-core:inventory:give", function(slot, amount)
    if not fromUI() then return end
    local target = closestPlayer(Cfg.GiveRange)
    if not target then return notify("No one close enough to give to") end
    Events.CallRemote("qb-core:server:inventoryGive", { slot, amount, target })
end)

---------------------------------------------------------------------------
-- From the server
---------------------------------------------------------------------------

-- How many of each item I carry ({ lockpick = 1, ... }) for other client scripts (e.g. the heist hints)
QBCore.MyItemCounts = {}

Events.Subscribe("qb-core:client:inventoryState", function(json)
    if ui then WebUI.CallEvent(ui, "state", { json }) end
    local ok, s = pcall(JSON.Decode, json)
    if ok and type(s) == "table" then
        local counts = {}
        for _, it in pairs(type(s.items) == "table" and s.items or {}) do
            if type(it) == "table" and it.name then counts[it.name] = (counts[it.name] or 0) + (tonumber(it.amount) or 0) end
        end
        QBCore.MyItemCounts = counts
    end
end, true)

-- the server opened a stash (safe deposit box...) for us: show the inventory without asking for the ground
Events.Subscribe("qb-core:client:inventoryOpenStash", function()
    if not ui or isOpen then return end
    isOpen = true
    WebUI.SetVisible(ui, true)
    WebUI.SetFocus(ui)
    WebUI.CallEvent(ui, "open", {})
end, true)

Events.Subscribe("qb-core:client:inventoryForceClose", function()
    closeInventory()
end, true)

-- an ID card shown by us (fromOther = false) or by a player next to us
Events.Subscribe("qb-core:client:showIdCard", function(json, fromOther)
    if not ui then return end
    if not isOpen then WebUI.SetVisible(ui, true) end -- visible without focus: the game keeps control
    WebUI.CallEvent(ui, "idcard", { json, fromOther == true })
end, true)

Events.Subscribe("qb-core:client:inventoryNotify", function(text)
    notify(text)
end, true)

Events.Subscribe("qb-core:client:inventoryDrops", function(json)
    local list = JSON.Decode(json) or {}
    local old = {}
    for _, d in ipairs(drops) do old[d.id] = d end
    drops = {}
    for _, d in ipairs(list) do
        d.gz = old[d.id] and old[d.id].gz or nil -- keep the ground height we already found
        drops[#drops + 1] = d
    end
end, true)

Events.Subscribe("qb-core:client:inventoryWeapon", function(w, ammo)
    w, ammo = math.floor(w), math.floor(ammo)
    if w == 0 then
        Game.RemoveAllCharWeapons(myPed())
        weapon, knownAmmo = 0, 0
    elseif w ~= weapon then
        giveWeapon(w, ammo)
    else
        Game.SetCharAmmo(myPed(), w, ammo)
        knownAmmo, grace = ammo, GRACE_TICKS
    end
end, true)

Events.Subscribe("qb-core:client:inventoryEffect", function(health, armour, full)
    local ped = myPed()
    if full or health > 0 then
        local hp = Game.GetCharHealth(ped)
        Game.SetCharHealth(ped, full and Cfg.MaxHealth or math.min(Cfg.MaxHealth, hp + health))
    end
    if armour > 0 then Game.AddArmourToChar(ped, armour) end
end, true)

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

Events.Subscribe("chatCommand", function(message)
    local cmd, a, b, c = message:match("^(/%S+)%s*(%S*)%s*(%S*)%s*(%S*)")
    if cmd == "/giveitem" then
        if a == "" then
            -- no < > here: the chat treats them as formatting and hides the text
            Chat.AddMessage("Usage: /giveitem itemname amount [server id]   (item names: shared/items.lua)")
            return
        end
        Events.CallRemote("qb-core:server:inventoryAdminGive", { a, tonumber(b) or 1, tonumber(c) or -1 })
    elseif cmd == "/setcountry" then
        Events.CallRemote("qb-core:server:setNationality", { message:match("^/%S+%s*(.*)$") or "" })
    elseif cmd == "/hp" then
        local ped = myPed()
        Chat.AddMessage(("Health: %d   Armour: %d"):format(Game.GetCharHealth(ped), Game.GetCharArmour(ped)))
    end
end)
