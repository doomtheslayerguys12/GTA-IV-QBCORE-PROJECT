-- Bank + money (server side).
--   Cash  = the "cash" inventory item (1 item = $1), so it can be dropped, given and picked up.
--   Bank  = characters.bank, every change logged in bank_transactions.
-- Banks: deposit / withdraw / transfer / history. ATMs: deposit / withdraw. Phone app: balance / transfer / history.
-- The server can't read positions, so the client sends its position and we check it's at a bank / ATM.

local Cfg = QBCore.Config.Money

local function toInt(v)
    v = tonumber(v)
    if not v or v ~= v then return nil end
    return math.floor(v)
end

local function notify(src, text)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function money(n)
    local s = tostring(math.floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return "$" .. out:gsub("^,", "")
end

local function playerBySrc(src)
    local p = QBCore.Players[src]
    if p and p.spawned and p.character and p.bank then return p end
    return nil
end

local function onlineByCitizenId(citizenid)
    for id, p in pairs(QBCore.Players) do
        if p.character and p.character.citizenid == citizenid and p.bank then return id, p end
    end
    return nil
end

---------------------------------------------------------------------------
-- Balance + history
---------------------------------------------------------------------------

local function sendMoney(src)
    local p = QBCore.Players[src]
    if not p or not p.bank or not Player.IsConnected(src) then return end
    Events.CallRemote("qb-core:client:money", src, { QBCore.GetItemCount(src, "cash"), p.bank })
end
QBCore.OnInventoryChanged = sendMoney -- cash is an item: refresh the display whenever the inventory changes

local function logTransaction(citizenid, kind, amount, balance, description)
    Database.Insert([[
        INSERT INTO bank_transactions (citizenid, kind, amount, balance, description, created_at)
        VALUES (?, ?, ?, ?, ?, ?)
    ]], { citizenid, kind, amount, balance, description, os.time() })
end

local function setBank(src, p, newBalance, kind, amount, description)
    p.bank = newBalance
    Database.Execute("UPDATE characters SET bank = ? WHERE id = ?", { newBalance, p.character.id })
    logTransaction(p.character.citizenid, kind, amount, newBalance, description)
    sendMoney(src)
end

local function history(citizenid, limit)
    return Database.Select([[
        SELECT kind, amount, balance, description, created_at FROM bank_transactions
        WHERE citizenid = ? ORDER BY id DESC LIMIT ?
    ]], { citizenid, limit })
end

---------------------------------------------------------------------------
-- Setup on spawn (start money once)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:playerSpawned", function(src)
    local p = QBCore.Players[src]
    if not p or not p.character then return end
    local rows = Database.Select("SELECT bank FROM characters WHERE id = ?", { p.character.id })
    local bank = rows[1] and rows[1].bank
    if bank == nil then
        -- first time: start money
        p.bank = 0
        setBank(src, p, Cfg.StartBank, "start", Cfg.StartBank, "Welcome to Liberty City")
        if Cfg.StartCash > 0 then QBCore.AddItem(src, "cash", Cfg.StartCash) end
        notify(src, ("Welcome! You have %s cash and %s in the bank"):format(money(Cfg.StartCash), money(Cfg.StartBank)))
    else
        p.bank = toInt(bank) or 0
    end
    sendMoney(src)
end)

---------------------------------------------------------------------------
-- API for other scripts (jobs, shops...)
---------------------------------------------------------------------------

function QBCore.GetCash(src) return QBCore.GetItemCount(src, "cash") end
function QBCore.AddCash(src, amount) return QBCore.AddItem(src, "cash", amount) end
function QBCore.RemoveCash(src, amount) return QBCore.RemoveItem(src, "cash", amount) end

function QBCore.GetBank(src)
    local p = QBCore.Players[src]
    return p and p.bank or 0
end

-- QBCore.AddBank(src, 250, "Paycheck") -> true | false
function QBCore.AddBank(src, amount, description)
    local p = playerBySrc(src)
    amount = toInt(amount)
    if not p or not amount or amount <= 0 then return false end
    setBank(src, p, p.bank + amount, "deposit", amount, description or "Deposit")
    return true
end

-- QBCore.RemoveBank(src, 100, "Car repair") -> true | false (not enough money)
function QBCore.RemoveBank(src, amount, description)
    local p = playerBySrc(src)
    amount = toInt(amount)
    if not p or not amount or amount <= 0 or p.bank < amount then return false end
    setBank(src, p, p.bank - amount, "payment", -amount, description or "Payment")
    return true
end

---------------------------------------------------------------------------
-- Operations
---------------------------------------------------------------------------

local function checkAmount(amount)
    amount = toInt(amount)
    if not amount or amount < 1 then return nil, "Enter an amount" end
    if amount > Cfg.MaxTransaction then return nil, "Max " .. money(Cfg.MaxTransaction) .. " at once" end
    return amount
end

local function deposit(src, p, amount)
    local err
    amount, err = checkAmount(amount)
    if not amount then return false, err end
    if QBCore.GetCash(src) < amount then return false, "You don't have that much cash" end
    if not QBCore.RemoveCash(src, amount) then return false, "You don't have that much cash" end
    setBank(src, p, p.bank + amount, "deposit", amount, "Cash deposit")
    return true, "Deposited " .. money(amount)
end

local function withdraw(src, p, amount)
    local err
    amount, err = checkAmount(amount)
    if not amount then return false, err end
    if p.bank < amount then return false, "Not enough money in the bank" end
    local ok, why = QBCore.AddCash(src, amount)
    if not ok then return false, "Can't carry the cash (" .. tostring(why) .. ")" end
    setBank(src, p, p.bank - amount, "withdraw", -amount, "Cash withdrawal")
    return true, "Withdrew " .. money(amount)
end

-- to = citizen ID (shown on the ID card)
local function transfer(src, p, to, amount, note)
    local err
    amount, err = checkAmount(amount)
    if not amount then return false, err end
    if type(to) ~= "string" then return false, "Enter a citizen ID" end
    to = to:upper():gsub("%s", "")
    if not to:match("^[A-Z]+%d+$") then return false, "Citizen IDs look like ABC12345" end
    if to == p.character.citizenid then return false, "You can't send money to yourself" end
    if p.bank < amount then return false, "Not enough money in the bank" end
    note = type(note) == "string" and note:gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 60) or ""

    local myName = p.character.firstname .. " " .. p.character.lastname
    local targetSrc, tp = onlineByCitizenId(to)
    local targetName
    if tp then
        targetName = tp.character.firstname .. " " .. tp.character.lastname
    else
        local rows = Database.Select("SELECT firstname, lastname FROM characters WHERE citizenid = ?", { to })
        if not rows[1] then return false, "No citizen with ID " .. to end
        targetName = rows[1].firstname .. " " .. rows[1].lastname
    end

    local suffix = note ~= "" and (" - " .. note) or ""
    setBank(src, p, p.bank - amount, "transfer", -amount, "To " .. targetName .. " (" .. to .. ")" .. suffix)

    local inDesc = "From " .. myName .. " (" .. p.character.citizenid .. ")" .. suffix
    if tp then
        setBank(targetSrc, tp, tp.bank + amount, "transfer", amount, inDesc)
        notify(targetSrc, myName .. " sent you " .. money(amount))
        if QBCore.PhonePush then QBCore.PhonePush(targetSrc, "bank", { amount = amount, from = myName }) end
    else
        -- offline: add to their saved balance (start balance if they never had one yet)
        Database.Execute("UPDATE characters SET bank = COALESCE(bank, ?) + ? WHERE citizenid = ?",
            { Cfg.StartBank, amount, to })
        local row = Database.Select("SELECT bank FROM characters WHERE citizenid = ?", { to })[1]
        logTransaction(to, "transfer", amount, row and row.bank or amount, inDesc)
    end
    QBCore.Log(("Bank: %s sent %s to %s (%s)"):format(myName, money(amount), targetName, to))
    return true, "Sent " .. money(amount) .. " to " .. targetName
end

---------------------------------------------------------------------------
-- Bank / ATM screen
---------------------------------------------------------------------------

---------------------------------------------------------------------------
-- Bank doors + ATMs (money_spots table, placed in game with /addbank /addatm)
---------------------------------------------------------------------------

local spots = {} -- [id] = { id, kind, label, x, y, z }

local function loadSpots()
    spots = {}
    if not QBCore.DB.Connected then return end
    for _, r in ipairs(Database.Select("SELECT id, kind, label, x, y, z FROM money_spots", {})) do
        local id = toInt(r.id)
        spots[id] = { id = id, kind = r.kind == "atm" and "atm" or "bank", label = r.label,
                      x = tonumber(r.x), y = tonumber(r.y), z = tonumber(r.z) }
    end
end
loadSpots()

local function spotsJson()
    local list = {}
    for _, s in pairs(spots) do list[#list + 1] = s end
    return JSON.Encode(list)
end

local function sendSpots(src)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:moneySpots", src, { spotsJson() }) end
end

local function broadcastSpots()
    for id, p in pairs(QBCore.Players) do
        if p.spawned then sendSpots(id) end
    end
end

Events.Subscribe("qb-core:server:playerSpawned", function(src) sendSpots(src) end)

local function isPos(x, y, z)
    return type(x) == "number" and type(y) == "number" and type(z) == "number" and x == x and y == y and z == z
end

local function distance(s, x, y, z)
    local dx, dy, dz = s.x - x, s.y - y, s.z - z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function nearSpot(p, kind, id)
    local spot = spots[id]
    if not spot or spot.kind ~= kind or not p.moneyPos then return nil end
    if distance(spot, p.moneyPos.x, p.moneyPos.y, p.moneyPos.z) > Cfg.UseRange + 2.0 then return nil end -- some tolerance
    return spot
end

local function setPos(p, x, y, z)
    if isPos(x, y, z) then p.moneyPos = { x = x, y = y, z = z } end
end

-- /addbank <name>, /addatm <name>: a new spot where the admin is standing
Events.Subscribe("qb-core:server:moneySpotAdd", function(kind, name, x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "You are not allowed to place banks / ATMs") end
    if not isPos(x, y, z) then return end
    kind = kind == "atm" and "atm" or "bank"

    name = type(name) == "string" and name:gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 32) or ""
    if name == "" then name = "Liberty City" end
    local label = (kind == "atm" and "ATM - " or "Bank of Liberty - ") .. name

    for _, s in pairs(spots) do
        if distance(s, x, y, z) < 2.0 then
            return notify(src, "Too close to " .. s.label .. " (use /delatm to remove it first)")
        end
    end

    local id = Database.Insert([[
        INSERT INTO money_spots (kind, label, x, y, z, created_by, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)
    ]], { kind, label, x, y, z, p.username, os.time() })
    loadSpots()
    broadcastSpots()
    notify(src, "Added " .. label .. " (#" .. tostring(id) .. ")")
    QBCore.Log(("%s added %s at %.2f, %.2f, %.2f"):format(p.username, label, x, y, z))
end, true)

-- /delatm (or /delbank): removes the nearest bank / ATM within 5 m
Events.Subscribe("qb-core:server:moneySpotDelete", function(x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p then return end
    if not QBCore.IsAdmin(src) then return notify(src, "You are not allowed to remove banks / ATMs") end
    if not isPos(x, y, z) then return end

    local best, bestD = nil, 5.0
    for _, s in pairs(spots) do
        local d = distance(s, x, y, z)
        if d < bestD then best, bestD = s, d end
    end
    if not best then return notify(src, "No bank or ATM within 5 m") end

    Database.Execute("DELETE FROM money_spots WHERE id = ?", { best.id })
    loadSpots()
    broadcastSpots()
    notify(src, "Removed " .. best.label)
    QBCore.Log(p.username .. " removed " .. best.label .. " (#" .. best.id .. ")")
end, true)

-- /atms: how many are placed
Events.Subscribe("qb-core:server:moneySpotCount", function()
    local src = Events.GetSource()
    local banks, atms = 0, 0
    for _, s in pairs(spots) do
        if s.kind == "atm" then atms = atms + 1 else banks = banks + 1 end
    end
    notify(src, ("Placed: %d banks, %d ATMs"):format(banks, atms))
end, true)

local function sendBankState(src, p, message, ok)
    local at = p.bankAt
    Events.CallRemote("qb-core:client:bankState", src, { JSON.Encode({
        kind = at and at.kind or "bank",
        label = at and at.label or "Bank",
        name = p.character.firstname .. " " .. p.character.lastname,
        citizenid = p.character.citizenid,
        balance = p.bank,
        cash = QBCore.GetCash(src),
        history = (at and at.kind == "bank") and history(p.character.citizenid, 25) or {},
        message = message,
        ok = ok,
    }) })
end

Events.Subscribe("qb-core:server:bankOpen", function(kind, index, x, y, z)
    local src = Events.GetSource()
    local p = playerBySrc(src)
    if not p then return end
    kind = kind == "atm" and "atm" or "bank"
    index = toInt(index)
    setPos(p, x, y, z)
    local spot = index and nearSpot(p, kind, index)
    if not spot then
        Events.CallRemote("qb-core:client:bankClose", src, {})
        return notify(src, "You are not at a " .. (kind == "atm" and "ATM" or "bank"))
    end
    p.bankAt = { kind = kind, index = index, label = spot.label }
    sendBankState(src, p)
end, true)

Events.Subscribe("qb-core:server:bankClose", function()
    local p = QBCore.Players[Events.GetSource()]
    if p then p.bankAt = nil end
end, true)

Events.Subscribe("qb-core:server:bankAction", function(action, amount, to, note, x, y, z)
    local src = Events.GetSource()
    local p = playerBySrc(src)
    if not p or not p.bankAt then return end
    setPos(p, x, y, z)
    if not nearSpot(p, p.bankAt.kind, p.bankAt.index) then
        local what = p.bankAt.kind == "atm" and "ATM" or "bank"
        p.bankAt = nil
        Events.CallRemote("qb-core:client:bankClose", src, {})
        return notify(src, "You walked away from the " .. what)
    end

    local ok, msg
    if action == "deposit" then
        ok, msg = deposit(src, p, amount)
    elseif action == "withdraw" then
        ok, msg = withdraw(src, p, amount)
    elseif action == "transfer" and p.bankAt.kind == "bank" then
        ok, msg = transfer(src, p, to, amount, note)
    else
        ok, msg = false, "Not available here"
    end
    sendBankState(src, p, msg, ok)
end, true)

---------------------------------------------------------------------------
-- Phone bank app
---------------------------------------------------------------------------

local phone = QBCore.PhoneHandlers or {}

phone.bankInfo = function(src, player)
    if not player.bank then return nil, "Bank not ready" end
    return {
        balance = player.bank,
        cash = QBCore.GetCash(src),
        citizenid = player.character.citizenid,
        name = player.character.firstname .. " " .. player.character.lastname,
        history = history(player.character.citizenid, 30),
    }
end

phone.bankTransfer = function(src, player, data)
    if not player.bank then return nil, "Bank not ready" end
    local ok, msg = transfer(src, player, data.to, data.amount, data.note)
    if not ok then return nil, msg end
    return { message = msg, balance = player.bank }
end

---------------------------------------------------------------------------
-- /cash, /bank (quick look in chat)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:moneyInfo", function()
    local src = Events.GetSource()
    local p = playerBySrc(src)
    if not p then return end
    notify(src, ("Cash: %s   Bank: %s"):format(money(QBCore.GetCash(src)), money(p.bank)))
end, true)
