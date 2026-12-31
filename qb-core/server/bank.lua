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
    local rows = Database.Select("SELECT bank, account_open FROM characters WHERE id = ?", { p.character.id })
    local bank = rows[1] and rows[1].bank
    if bank == nil then
        -- first time: start cash only. The bank account (and the start bank money) comes from an accountant.
        p.bank = 0
        p.account = false
        Database.Execute("UPDATE characters SET bank = 0, account_open = 0 WHERE id = ?", { p.character.id })
        if Cfg.StartCash > 0 then QBCore.AddItem(src, "cash", Cfg.StartCash) end
        notify(src, ("Welcome! You have %s cash. Open a bank account with an accountant at the Bank of Liberty")
            :format(money(Cfg.StartCash)))
    else
        p.bank = toInt(bank) or 0
        p.account = toInt(rows[1].account_open) ~= 0
    end
    sendMoney(src)
end)

local NO_ACCOUNT = "You don't have a bank account - an accountant at the Bank of Liberty can open one"
QBCore.NoAccountText = NO_ACCOUNT

function QBCore.HasAccount(src)
    local p = QBCore.Players[src]
    return p ~= nil and p.account == true
end

-- Accountant opens the account: start bank money is paid in
function QBCore.OpenAccount(src, by)
    local p = playerBySrc(src)
    if not p then return false, "Customer not ready" end
    if p.account then return false, "This customer already has an account" end
    p.account = true
    Database.Execute("UPDATE characters SET account_open = 1 WHERE id = ?", { p.character.id })
    setBank(src, p, p.bank + Cfg.StartBank, "start", Cfg.StartBank, "Account opened - welcome to the Bank of Liberty")
    QBCore.Log(("Bank: account opened for %s %s (%s) by %s"):format(p.character.firstname, p.character.lastname,
        p.character.citizenid, tostring(by)))
    return true, ("Account opened! Account number %s, %s welcome money added"):format(p.character.citizenid, money(Cfg.StartBank))
end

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
    if not p or not p.account or not amount or amount <= 0 then return false end
    setBank(src, p, p.bank + amount, "deposit", amount, description or "Deposit")
    return true
end

-- QBCore.RemoveBank(src, 100, "Car repair") -> true | false (not enough money)
function QBCore.RemoveBank(src, amount, description)
    local p = playerBySrc(src)
    amount = toInt(amount)
    if not p or not p.account or not amount or amount <= 0 or p.bank < amount then return false end
    setBank(src, p, p.bank - amount, "payment", -amount, description or "Payment")
    return true
end

---------------------------------------------------------------------------
-- Operations
---------------------------------------------------------------------------

-- limit: self-service (bank doors, ATMs, phone) uses Cfg.SelfServiceLimit; a cashier at the counter can go up to MaxTransaction
local function checkAmount(amount, limit)
    limit = math.min(limit or Cfg.MaxTransaction, Cfg.MaxTransaction)
    amount = toInt(amount)
    if not amount or amount < 1 then return nil, "Enter an amount" end
    if amount > limit then
        if limit < Cfg.MaxTransaction then
            return nil, "Max " .. money(limit) .. " here - see a cashier at the bank counter for more"
        end
        return nil, "Max " .. money(limit) .. " at once"
    end
    return amount
end

local function deposit(src, p, amount, limit)
    if not p.account then return false, NO_ACCOUNT end
    local err
    amount, err = checkAmount(amount, limit)
    if not amount then return false, err end
    if QBCore.GetCash(src) < amount then return false, "You don't have that much cash" end
    if not QBCore.RemoveCash(src, amount) then return false, "You don't have that much cash" end
    setBank(src, p, p.bank + amount, "deposit", amount, "Cash deposit")
    return true, "Deposited " .. money(amount)
end

local function withdraw(src, p, amount, limit)
    if not p.account then return false, NO_ACCOUNT end
    local err
    amount, err = checkAmount(amount, limit)
    if not amount then return false, err end
    if p.bank < amount then return false, "Not enough money in the bank" end
    local ok, why = QBCore.AddCash(src, amount)
    if not ok then return false, "Can't carry the cash (" .. tostring(why) .. ")" end
    setBank(src, p, p.bank - amount, "withdraw", -amount, "Cash withdrawal")
    return true, "Withdrew " .. money(amount)
end

-- to = citizen ID (shown on the ID card)
local function transfer(src, p, to, amount, note, limit)
    if not p.account then return false, NO_ACCOUNT end
    local err
    amount, err = checkAmount(amount, limit)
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
        if not tp.account then return false, "That citizen has no bank account" end
        targetName = tp.character.firstname .. " " .. tp.character.lastname
    else
        local rows = Database.Select("SELECT firstname, lastname, account_open FROM characters WHERE citizenid = ?", { to })
        if not rows[1] then return false, "No citizen with ID " .. to end
        if toInt(rows[1].account_open) == 0 then return false, "That citizen has no bank account" end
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

-- For the bank counter (server/bankwork.lua): same operations, served by a cashier, up to MaxTransaction
QBCore.BankCounter = {
    deposit = function(src, amount) local p = playerBySrc(src); if not p then return false, "Customer not ready" end
        return deposit(src, p, amount, Cfg.MaxTransaction) end,
    withdraw = function(src, amount) local p = playerBySrc(src); if not p then return false, "Customer not ready" end
        return withdraw(src, p, amount, Cfg.MaxTransaction) end,
    transfer = function(src, to, amount, note) local p = playerBySrc(src); if not p then return false, "Customer not ready" end
        return transfer(src, p, to, amount, note, Cfg.MaxTransaction) end,
    history = function(citizenid, limit) return history(citizenid, limit) end,
    money = money,
}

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

-- Empty table (fresh database): fill it with Config.Money.DefaultSpots
local function seedSpots()
    if not QBCore.DB.Connected then return end
    local rows = Database.Select("SELECT COUNT(*) AS n FROM money_spots", {})
    if (toInt(rows[1] and rows[1].n) or 0) > 0 then return end
    local added = 0
    for _, s in ipairs(Cfg.DefaultSpots or {}) do
        Database.Insert([[
            INSERT INTO money_spots (kind, label, x, y, z, created_by, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)
        ]], { s.kind == "atm" and "atm" or "bank", s.label, s.x, s.y, s.z, "config", os.time() })
        added = added + 1
    end
    if added > 0 then QBCore.Log("Bank: added " .. added .. " default banks / ATMs to the database") end
end
seedSpots()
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
-- backup: a client that got no list after spawning asks again
Events.Subscribe("qb-core:server:moneySpotsRequest", function()
    local src = Events.GetSource()
    if QBCore.Players[src] then sendSpots(src) end
end, true)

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

---------------------------------------------------------------------------
-- Debit cards (ATMs need one + the PIN). A card works for the account it belongs to,
-- whoever holds it - so a stolen card + PIN empties the owner's account.
---------------------------------------------------------------------------

local CardCfg = Cfg.Card or { Fee = 0, MaxPinTries = 3 }

local function maskCard(number) return "**** **** **** " .. tostring(number):sub(-4) end

local function cardsCarried(src)
    local list = {}
    for _, it in ipairs(QBCore.FindItems(src, "debit_card")) do
        if type(it.info) == "table" and type(it.info.card) == "string" then
            list[#list + 1] = { number = it.info.card, masked = maskCard(it.info.card), name = it.info.name or "" }
        end
    end
    return list
end

-- any account by citizen ID (online or offline)
local function accountInfo(citizenid)
    local id, op = onlineByCitizenId(citizenid)
    if op then return { name = op.character.firstname .. " " .. op.character.lastname, balance = op.bank, src = id } end
    local row = Database.Select("SELECT firstname, lastname, bank FROM characters WHERE citizenid = ?", { citizenid })[1]
    if not row then return nil end
    return { name = row.firstname .. " " .. row.lastname, balance = toInt(row.bank) or 0 }
end

local function changeAccount(citizenid, delta, kind, desc)
    local id, op = onlineByCitizenId(citizenid)
    if op then
        if op.bank + delta < 0 then return false end
        setBank(id, op, op.bank + delta, kind, delta, desc)
        return true
    end
    local row = Database.Select("SELECT bank FROM characters WHERE citizenid = ?", { citizenid })[1]
    local bal = row and toInt(row.bank)
    if not bal or bal + delta < 0 then return false end
    Database.Execute("UPDATE characters SET bank = ? WHERE citizenid = ?", { bal + delta, citizenid })
    logTransaction(citizenid, kind, delta, bal + delta, desc)
    return true
end

-- Counter: a new card with the customer's PIN. Older cards of this account stop working.
function QBCore.IssueCard(src, pin, by)
    local p = playerBySrc(src)
    if not p then return false, "Customer not ready" end
    if not p.account then return false, NO_ACCOUNT end
    if type(pin) ~= "string" or not pin:match("^%d%d%d%d$") then return false, "The PIN must be 4 digits" end
    local fee = toInt(CardCfg.Fee) or 0
    if fee > 0 and p.bank < fee then return false, "The card costs " .. money(fee) end

    local number
    repeat
        number = "4" .. tostring(math.random(100, 999))
        for _ = 1, 3 do number = number .. string.format("%04d", math.random(0, 9999)) end
    until not Database.Select("SELECT number FROM bank_cards WHERE number = ?", { number })[1]

    local own = p.character.citizenid
    Database.Execute("UPDATE bank_cards SET status = 'replaced' WHERE citizenid = ? AND status = 'active'", { own })
    local salt = QBCore.GenerateSalt(8)
    Database.Insert("INSERT INTO bank_cards (number, citizenid, pin_hash, salt, status, tries, created_at) VALUES (?, ?, ?, ?, 'active', 0, ?)",
        { number, own, QBCore.HashPassword(pin, salt), salt, os.time() })
    if fee > 0 then setBank(src, p, p.bank - fee, "payment", -fee, "Debit card fee") end

    -- the old card leaves the customer's pockets (a lost / stolen one is blocked anyway)
    QBCore.RemoveItemsWhere(src, "debit_card", function(info) return info.citizenid == own end)
    local ok = QBCore.AddItem(src, "debit_card", 1, {
        card = number, name = p.character.firstname .. " " .. p.character.lastname, citizenid = own,
    })
    QBCore.Log(("Bank: debit card %s issued to %s by %s"):format(maskCard(number), own, tostring(by)))
    if not ok then return true, "Card issued, but your pockets are full - drop something and ask again" end
    return true, ("Debit card %s issued. Use it at any ATM with your PIN. Older cards are blocked."):format(maskCard(number))
end

local function sendBankState(src, p, message, ok)
    local at = p.bankAt
    -- ATM before the PIN: only the card choice + PIN pad
    if at and at.kind == "atm" and at.needPin then
        Events.CallRemote("qb-core:client:bankState", src, { JSON.Encode({
            kind = "atm", label = at.label, needPin = true, cards = cardsCarried(src), message = message, ok = ok,
        }) })
        return
    end
    -- whose account: a card at the ATM, otherwise your own
    local citizenid = at and at.account or p.character.citizenid
    local name, balance = p.character.firstname .. " " .. p.character.lastname, p.bank
    if citizenid ~= p.character.citizenid then
        local info = accountInfo(citizenid)
        name, balance = info and info.name or "?", info and info.balance or 0
    end
    Events.CallRemote("qb-core:client:bankState", src, { JSON.Encode({
        kind = at and at.kind or "bank",
        label = at and at.label or "Bank",
        name = name,
        citizenid = citizenid,
        card = at and at.card and maskCard(at.card) or nil,
        balance = balance,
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
    -- bank counters need your own account; ATMs need a debit card (checked below)
    if kind == "bank" and not p.account then
        Events.CallRemote("qb-core:client:bankClose", src, {})
        return notify(src, NO_ACCOUNT)
    end
    index = toInt(index)
    setPos(p, x, y, z)
    local spot = index and nearSpot(p, kind, index)
    if not spot then
        Events.CallRemote("qb-core:client:bankClose", src, {})
        return notify(src, "You are not at a " .. (kind == "atm" and "ATM" or "bank"))
    end
    if kind == "atm" and #cardsCarried(src) == 0 then
        Events.CallRemote("qb-core:client:bankClose", src, {})
        return notify(src, "You need a debit card - a cashier at the Bank of Liberty can give you one")
    end
    p.bankAt = { kind = kind, index = index, label = spot.label, needPin = kind == "atm" }
    sendBankState(src, p)
end, true)

-- ATM: card + PIN
Events.Subscribe("qb-core:server:bankPin", function(card, pin, x, y, z)
    local src = Events.GetSource()
    local p = playerBySrc(src)
    if not p or not p.bankAt or p.bankAt.kind ~= "atm" or not p.bankAt.needPin then return end
    setPos(p, x, y, z)
    if not nearSpot(p, "atm", p.bankAt.index) then
        p.bankAt = nil
        Events.CallRemote("qb-core:client:bankClose", src, {})
        return notify(src, "You walked away from the ATM")
    end
    local carried = false
    for _, c in ipairs(cardsCarried(src)) do if c.number == card then carried = true end end
    if not carried then return sendBankState(src, p, "Insert a card", false) end

    local row = Database.Select("SELECT * FROM bank_cards WHERE number = ?", { card })[1]
    if not row or row.status ~= "active" then
        return sendBankState(src, p, row and row.status == "replaced" and "This card was replaced - it no longer works"
            or "This card is blocked - ask a cashier for a new one", false)
    end
    if type(pin) ~= "string" or QBCore.HashPassword(pin, row.salt) ~= row.pin_hash then
        local tries = (toInt(row.tries) or 0) + 1
        local blocked = tries >= (CardCfg.MaxPinTries or 3)
        Database.Execute("UPDATE bank_cards SET tries = ?, status = ? WHERE number = ?",
            { tries, blocked and "blocked" or "active", card })
        return sendBankState(src, p, blocked and "Wrong PIN - the card is now BLOCKED"
            or ("Wrong PIN (%d tries left)"):format((CardCfg.MaxPinTries or 3) - tries), false)
    end
    Database.Execute("UPDATE bank_cards SET tries = 0 WHERE number = ?", { card })
    p.bankAt.needPin = false
    p.bankAt.account = row.citizenid
    p.bankAt.card = card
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
    local at = p.bankAt
    if at.kind == "atm" and at.needPin then return sendBankState(src, p, "Enter your PIN first", false) end

    if at.kind == "atm" and at.account and at.account ~= p.character.citizenid then
        -- someone else's card (given or stolen): money moves on the card owner's account
        local err
        amount, err = checkAmount(amount, Cfg.SelfServiceLimit)
        if not amount then
            ok, msg = false, err
        elseif action == "withdraw" then
            local cardText = "ATM withdrawal (card " .. maskCard(at.card) .. ")"
            if not changeAccount(at.account, -amount, "withdraw", cardText) then
                ok, msg = false, "Not enough money on this account"
            elseif not QBCore.AddCash(src, amount) then
                changeAccount(at.account, amount, "deposit", "ATM withdrawal cancelled")
                ok, msg = false, "You can't carry the cash"
            else
                ok, msg = true, "Withdrew " .. money(amount)
            end
        elseif action == "deposit" then
            if not QBCore.RemoveCash(src, amount) then
                ok, msg = false, "You don't have that much cash"
            else
                changeAccount(at.account, amount, "deposit", "ATM cash deposit (card " .. maskCard(at.card) .. ")")
                ok, msg = true, "Deposited " .. money(amount)
            end
        else
            ok, msg = false, "Not available here"
        end
        return sendBankState(src, p, msg, ok)
    end

    if action == "deposit" then
        ok, msg = deposit(src, p, amount, Cfg.SelfServiceLimit)
    elseif action == "withdraw" then
        ok, msg = withdraw(src, p, amount, Cfg.SelfServiceLimit)
    elseif action == "transfer" and p.bankAt.kind == "bank" then
        ok, msg = transfer(src, p, to, amount, note, Cfg.SelfServiceLimit)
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
    if not player.account then return nil, NO_ACCOUNT end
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
    local ok, msg = transfer(src, player, data.to, data.amount, data.note, Cfg.SelfServiceLimit)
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
