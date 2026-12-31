-- Bank workstations (server side).
--   Staff sit at a computer (seat), log in with their own Company ID (goes on duty) and work by role:
--     counter seats: the customer at the window asks; cashier/boss approve deposits, withdrawals, transfers
--                    (no self-service limit); helper/accountant answer problem tickets (chat)
--     office seats:  transactions search, customer lookup, safe deposit box list
--   Safe deposit boxes: keypads at the vault lockers. Rent a box (number given, own password),
--   open it with number + password -> inventory screen for a few minutes. Monthly rent from the bank.

local Cfg = QBCore.Config.BankWork
local Box = Cfg.SafeDeposit
local Keypads = QBCore.Config.Heist.Lockers
local Bank = QBCore.BankCounter

-- Seats are "branch seats": branch * 100 + seat number (seat 3 in branch 2 = 203), so every branch
-- has its own desks, windows and requests. Clients send the seat number + their real position.
local function seatIdx(k) return k % 100 end
local function seatBranch(k) return math.floor(k / 100) end

local seats = {}       -- [branch seat] = { src, logged = bool }
local seatOf = {}      -- [src] = seat
local requests = {}    -- [seat] = { customer = src, kind, amount, to, note, messages = {}, created }
local customerAt = {}  -- [customer src] = seat
local wrongTries = {}  -- [src] = { count, until }
local boxes = {}       -- [box id] = { id, owner, size, items, paid_until, pass_hash, salt }

local function notify(src, text)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function toInt(v)
    v = tonumber(v)
    if not v or v ~= v then return nil end
    return math.floor(v)
end

local function spawned(src)
    local p = QBCore.Players[src]
    if p and p.spawned and p.character and Player.IsConnected(src) then return p end
    return nil
end

local function fullName(p) return p.character.firstname .. " " .. p.character.lastname end

local function near(point, x, y, z, range)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return false end
    local dx, dy, dz = point.x - x, point.y - y, point.z - z
    return math.sqrt(dx * dx + dy * dy + dz * dz) <= range + 1.5 -- some tolerance
end

local function decode(json)
    local ok, data = pcall(JSON.Decode, json)
    return ok and type(data) == "table" and data or {}
end

local function roleOf(src)
    local p = QBCore.Players[src]
    return p and p.job and p.job.name == Cfg.Job and p.job.role or nil
end

local function roleLabel(role)
    local j = QBCore.Config.Jobs.List[Cfg.Job]
    return j and j.roles[role] and j.roles[role].label or tostring(role)
end

-- what this employee can do for this customer
local function servicesFor(role, customer)
    local list = {}
    local has = QBCore.HasAccount(customer)
    local p = QBCore.Players[customer]
    local hasLoan = has and p and p.character and QBCore.Loans and #QBCore.Loans.Active(p.character.citizenid) > 0
    if (role == "cashier" or role == "boss") and has then
        for _, k in ipairs({ "deposit", "withdraw", "transfer" }) do list[#list + 1] = k end
    end
    if has and (role == "cashier" or role == "accountant" or role == "boss") then list[#list + 1] = "card" end
    if role == "accountant" or role == "boss" then
        if not has then
            list[#list + 1] = "account"
        else
            list[#list + 1] = "loan"
            list[#list + 1] = "invest"
            if QBCore.Invest and p and p.character and #QBCore.Invest.List(p.character.citizenid) > 0 then
                list[#list + 1] = "cashout"
            end
        end
    end
    if hasLoan and (role == "cashier" or role == "accountant" or role == "boss") then list[#list + 1] = "repay" end
    if role == "helper" or role == "accountant" or role == "boss" then list[#list + 1] = "help" end
    return list
end

---------------------------------------------------------------------------
-- Sending screens
---------------------------------------------------------------------------

local function customerInfo(src)
    local p = QBCore.Players[src]
    if not p or not p.character then return nil end
    return {
        name = fullName(p),
        citizenid = p.character.citizenid,
        bank = QBCore.GetBank(src),
        cash = QBCore.GetCash(src),
        history = Bank.history(p.character.citizenid, 10),
    }
end

-- the employee's terminal
local function sendTerminal(seat, message)
    local s = seats[seat]
    if not s or not Player.IsConnected(s.src) then return end
    local p = QBCore.Players[s.src]
    local cfg = Cfg.Seats[seatIdx(seat)]
    local r = requests[seat]
    Events.CallRemote("qb-core:client:bwTerminal", s.src, { JSON.Encode({
        seat = seatIdx(seat),
        kind = cfg.kind,
        logged = s.logged == true,
        name = p and p.character and fullName(p) or "",
        role = roleOf(s.src) or "",
        roleLabel = roleLabel(roleOf(s.src)),
        request = r and {
            kind = r.kind, amount = r.amount, to = r.to, note = r.note, messages = r.messages,
            mode = r.mode, purpose = r.purpose, offer = r.offer,
            product = r.product, days = r.days, investment = r.investment,
            customer = customerInfo(r.customer),
            assets = r.kind == "loan" and QBCore.Loans and QBCore.Loans.Assets(r.customer) or nil,
        } or nil,
        limits = QBCore.Config.BankWork.Loans,
        message = message,
    }) })
end

-- the customer's counter screen
local function sendCounter(customer, message, ok)
    local seat = customerAt[customer]
    if not seat or not Player.IsConnected(customer) then return end
    local s = seats[seat]
    local staffP = s and s.logged and QBCore.Players[s.src]
    local r = requests[seat]
    local mine = r and r.customer == customer and r or nil
    Events.CallRemote("qb-core:client:bwCounter", customer, { JSON.Encode({
        seat = seatIdx(seat),
        staff = staffP and staffP.character and fullName(staffP) or nil,
        role = staffP and roleLabel(roleOf(s.src)) or nil,
        services = staffP and servicesFor(roleOf(s.src), customer) or {},
        account = QBCore.HasAccount(customer),
        investments = QBCore.Invest and QBCore.HasAccount(customer) and QBCore.Players[customer].character
            and QBCore.Invest.List(QBCore.Players[customer].character.citizenid) or {},
        products = QBCore.Invest and QBCore.Invest.Products() or nil,
        busy = r ~= nil and r.customer ~= customer,
        request = mine and { kind = mine.kind, amount = mine.amount, to = mine.to, messages = mine.messages,
                             mode = mine.mode, offer = mine.offer } or nil,
        bank = QBCore.GetBank(customer),
        cash = QBCore.GetCash(customer),
        message = message,
        ok = ok,
    }) })
end

local function endRequest(seat, why)
    local r = requests[seat]
    if not r then return end
    requests[seat] = nil
    if why and Player.IsConnected(r.customer) then sendCounter(r.customer, why, false) end
    sendTerminal(seat)
end

---------------------------------------------------------------------------
-- Seats + login
---------------------------------------------------------------------------

local function leaveSeat(src)
    local seat = seatOf[src]
    if not seat then return end
    seatOf[src] = nil
    seats[seat] = nil
    endRequest(seat, "The employee left the window")
    for c, at in pairs(customerAt) do
        if at == seat then sendCounter(c) end
    end
    -- standing up does NOT end the shift (uniform stays on, e.g. to escort a customer);
    -- only /duty ends it ("Log out" on the computer only logs out of the computer)
end

-- which branch a real position is in, and the same spot in branch 0
local function where(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return 0, x, y, z end
    local b, vz = QBCore.ToVirtual(x, y, z)
    return b, x, y, vz
end

-- does this player work at this branch?
local function worksAt(src, branch)
    local job, _, b = QBCore.GetJob(src)
    return job == Cfg.Job and (b or 0) == branch
end

Events.Subscribe("qb-core:server:bwSit", function(seatNo, rx, ry, rz)
    local src = Events.GetSource()
    local p = spawned(src)
    seatNo = toInt(seatNo)
    local cfg = seatNo and Cfg.Seats[seatNo]
    if not p or not cfg then return end
    local b, x, y, z = where(rx, ry, rz)
    local seat = b * 100 + seatNo
    if not roleOf(src) then return notify(src, "Only bank staff can use this computer") end
    if not worksAt(src, b) then return notify(src, "You don't work at this branch") end
    local roleCfg = QBCore.Config.Jobs.List[Cfg.Job].roles[roleOf(src)]
    if roleCfg and roleCfg.noDesk then return notify(src, roleCfg.label .. "s don't work at the computers") end
    if seatOf[src] then return notify(src, "You are already sitting") end
    if seats[seat] then return notify(src, "Someone is already sitting there") end
    if not near(cfg, x, y, z, Cfg.SeatRange) then return notify(src, "Get closer to the chair") end
    seats[seat] = { src = src, logged = false }
    seatOf[src] = seat
    Events.CallRemote("qb-core:client:bwSat", src, { seatNo })
    sendTerminal(seat)
end, true)

Events.Subscribe("qb-core:server:bwStand", function()
    local src = Events.GetSource()
    leaveSeat(src)
    Events.CallRemote("qb-core:client:bwStood", src, {})
end, true)

Events.Subscribe("qb-core:server:bwLogin", function()
    local src = Events.GetSource()
    local p = spawned(src)
    local seat = seatOf[src]
    if not p or not seat then return end
    local own = false
    for _, b in ipairs(QBCore.FindItems(src, "company_id")) do
        if type(b.info) == "table" and b.info.citizenid == p.character.citizenid and b.info.job == Cfg.Job
                and (tonumber(b.info.branch) or 0) == seatBranch(seat) then own = true end
    end
    if not own or not roleOf(src) or not worksAt(src, seatBranch(seat)) then
        return sendTerminal(seat, "Login failed: insert your own Company ID")
    end
    seats[seat].logged = true
    if QBCore.SetDuty then QBCore.SetDuty(src, true) end
    sendTerminal(seat, "Welcome, " .. fullName(p))
    for c, at in pairs(customerAt) do
        if at == seat then sendCounter(c) end
    end
end, true)

Events.Subscribe("qb-core:server:bwLogout", function()
    local src = Events.GetSource()
    local seat = seatOf[src]
    if not seat then return end
    seats[seat].logged = false
    endRequest(seat, "The employee logged out")
    -- logging out of the computer does NOT end the shift: you stay on duty in uniform (/duty ends it)
    sendTerminal(seat)
    for c, at in pairs(customerAt) do
        if at == seat then sendCounter(c) end
    end
end, true)

---------------------------------------------------------------------------
-- Counter (customer side)
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:bwCounterOpen", function(seatNo, rx, ry, rz)
    local src = Events.GetSource()
    seatNo = toInt(seatNo)
    local cfg = seatNo and Cfg.Seats[seatNo]
    if not spawned(src) or not cfg or not cfg.customer then return end
    local b, x, y, z = where(rx, ry, rz)
    if not near(cfg.customer, x, y, z, Cfg.CustomerRange) then return notify(src, "Stand at the window") end
    local seat = b * 100 + seatNo
    customerAt[src] = seat
    sendCounter(src)
end, true)

Events.Subscribe("qb-core:server:bwCounterClose", function()
    local src = Events.GetSource()
    local seat = customerAt[src]
    customerAt[src] = nil
    if seat and requests[seat] and requests[seat].customer == src then endRequest(seat) end
end, true)

Events.Subscribe("qb-core:server:bwCounterRequest", function(json)
    local src = Events.GetSource()
    local seat = customerAt[src]
    if not seat or not spawned(src) then return end
    local s = seats[seat]
    if not s or not s.logged then return sendCounter(src, "Nobody is serving at this window", false) end
    if requests[seat] and requests[seat].customer ~= src then return sendCounter(src, "Please wait, the employee is busy", false) end
    local d = decode(json)
    local services = servicesFor(roleOf(s.src), src)
    local allowed = false
    for _, k in ipairs(services) do if k == d.kind then allowed = true end end
    if not allowed then return sendCounter(src, "This employee can't do that", false) end

    local r = { customer = src, kind = d.kind, created = os.time(), messages = {} }
    if d.kind == "help" then
        local text = type(d.text) == "string" and d.text:sub(1, 300) or ""
        if text:gsub("%s", "") == "" then return sendCounter(src, "Describe your problem", false) end
        r.messages[1] = { from = "customer", text = text }
    elseif d.kind == "account" then
        -- nothing to fill in
    elseif d.kind == "card" then
        -- the PIN stays on the server: the employee never sees it
        r.pin = type(d.pin) == "string" and d.pin or ""
        if not r.pin:match("^%d%d%d%d$") then return sendCounter(src, "Choose a 4-digit PIN", false) end
    elseif d.kind == "invest" then
        r.product = (d.product == "fund" or d.product == "term") and d.product or "savings"
        r.days = toInt(d.days)
        r.amount = toInt(d.amount)
        if not r.amount or r.amount < 1 then return sendCounter(src, "Enter an amount", false) end
    elseif d.kind == "cashout" then
        r.investment = toInt(d.id)
        if not r.investment then return sendCounter(src, "Choose an investment", false) end
    elseif d.kind == "loan" then
        r.amount = toInt(d.amount)
        if not r.amount or r.amount < 100 then return sendCounter(src, "Enter the amount you want to borrow", false) end
        r.mode = d.mode == "duedate" and "duedate" or "installments"
        r.purpose = type(d.purpose) == "string" and d.purpose:sub(1, 100) or ""
    else
        r.amount = toInt(d.amount)
        if not r.amount or r.amount < 1 then return sendCounter(src, "Enter an amount", false) end
        if d.kind == "transfer" then
            r.to = type(d.to) == "string" and d.to:upper():gsub("%s", ""):sub(1, 16) or ""
            r.note = type(d.note) == "string" and d.note:sub(1, 60) or ""
            if r.to == "" then return sendCounter(src, "Enter the citizen ID to send to", false) end
        end
    end
    requests[seat] = r
    sendCounter(src, "Request sent - please wait", true)
    sendTerminal(seat)
    notify(s.src, "Customer at your window")
end, true)

-- customer accepts / declines the accountant's loan offer
Events.Subscribe("qb-core:server:bwLoanAnswer", function(accept)
    local src = Events.GetSource()
    local seat = customerAt[src]
    local r = seat and requests[seat]
    if not r or r.customer ~= src or r.kind ~= "loan" or not r.offer then return end
    local s = seats[seat]
    if accept ~= true then
        requests[seat] = nil
        sendCounter(src, "You declined the offer", false)
        if s then sendTerminal(seat, "The customer declined the offer") end
        return
    end
    local staffP = s and QBCore.Players[s.src]
    local ok, msg = QBCore.Loans.Create(src, r.offer, r.mode,
        staffP and staffP.character and fullName(staffP) or "Bank of Liberty", r.purpose)
    requests[seat] = nil
    sendCounter(src, msg, ok)
    if s then sendTerminal(seat, (ok and "Loan accepted: " or "Loan failed: ") .. tostring(msg)) end
end, true)

-- customer adds a line to a help ticket
Events.Subscribe("qb-core:server:bwCounterMessage", function(text)
    local src = Events.GetSource()
    local seat = customerAt[src]
    local r = seat and requests[seat]
    if not r or r.customer ~= src or r.kind ~= "help" or type(text) ~= "string" then return end
    text = text:sub(1, 300)
    if text:gsub("%s", "") == "" then return end
    table.insert(r.messages, { from = "customer", text = text })
    if #r.messages > 40 then table.remove(r.messages, 1) end
    sendCounter(src)
    sendTerminal(seat)
end, true)

---------------------------------------------------------------------------
-- Terminal (employee side)
---------------------------------------------------------------------------

local office = {}

office.transactions = function(d)
    local q = type(d.query) == "string" and d.query:gsub("^%s+", ""):gsub("%s+$", "") or ""
    local min = toInt(d.min) or 0
    return Database.Select([[
        SELECT t.citizenid, t.kind, t.amount, t.balance, t.description, t.created_at, c.firstname, c.lastname
        FROM bank_transactions t LEFT JOIN characters c ON c.citizenid = t.citizenid
        WHERE (? = '' OR t.citizenid = UPPER(?) OR (c.firstname || ' ' || c.lastname) LIKE ?)
          AND ABS(t.amount) >= ?
        ORDER BY t.id DESC LIMIT 100
    ]], { q, q, "%" .. q .. "%", min })
end

office.customers = function(d)
    local q = type(d.query) == "string" and d.query:gsub("^%s+", ""):gsub("%s+$", "") or ""
    if q == "" then return {} end
    local rows = Database.Select([[
        SELECT c.citizenid, c.firstname, c.lastname, c.nationality, c.bank, m.job, m.role
        FROM characters c LEFT JOIN job_members m ON m.citizenid = c.citizenid
        WHERE c.citizenid = UPPER(?) OR (c.firstname || ' ' || c.lastname) LIKE ?
        LIMIT 10
    ]], { q, "%" .. q .. "%" })
    for _, r in ipairs(rows) do
        local list = {}
        for _, b in ipairs(Database.Select("SELECT id FROM safe_boxes WHERE owner = ?", { r.citizenid })) do
            list[#list + 1] = "#" .. b.id
        end
        r.boxes = table.concat(list, ", ")
        r.history = Bank.history(r.citizenid, 8)
    end
    return rows
end

office.loans = function()
    return Database.Select([[
        SELECT l.id, l.citizenid, l.principal, l.interest, l.total, l.paid, l.mode, l.missed, l.status, l.box_id,
               l.employer, l.accountant, l.next_due, l.due_at, l.seized, c.firstname, c.lastname
        FROM loans l LEFT JOIN characters c ON c.citizenid = l.citizenid ORDER BY l.id DESC LIMIT 100
    ]], {})
end

office.investments = function()
    local rows = Database.Select([[
        SELECT i.id, i.citizenid, c.firstname, c.lastname FROM investments i
        LEFT JOIN characters c ON c.citizenid = i.citizenid WHERE i.status = 'open' ORDER BY i.id
    ]], {})
    -- current values come from the investment engine
    local names, byOwner = {}, {}
    for _, r in ipairs(rows) do
        names[r.citizenid] = (r.firstname or "?") .. " " .. (r.lastname or "")
        byOwner[r.citizenid] = true
    end
    local list = {}
    for citizenid in pairs(byOwner) do
        for _, inv in ipairs(QBCore.Invest.List(citizenid)) do
            inv.citizenid, inv.name = citizenid, names[citizenid]
            list[#list + 1] = inv
        end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return { price = QBCore.Invest.Price(), list = list, history = QBCore.Invest.History(24) }
end

office.boxes = function(_, branch)
    -- only the boxes kept in this branch
    return Database.Select([[
        SELECT b.id, b.owner, b.size, b.paid_until, c.firstname, c.lastname
        FROM safe_boxes b LEFT JOIN characters c ON c.citizenid = b.owner WHERE b.branch = ? ORDER BY b.id
    ]], { branch or 0 })
end

Events.Subscribe("qb-core:server:bwTerminal", function(action, json)
    local src = Events.GetSource()
    local seat = seatOf[src]
    local s = seat and seats[seat]
    if not s or not s.logged or not spawned(src) then return end
    local d = decode(json)
    local role = roleOf(src)
    if not role then return end

    -- back office searches (office seats, or the boss anywhere)
    if office[action] then
        if Cfg.Seats[seatIdx(seat)].kind ~= "office" and role ~= "boss" then return end
        local ok, rows = pcall(office[action], d, seatBranch(seat))
        Events.CallRemote("qb-core:client:bwOffice", src, { action, JSON.Encode(ok and rows or {}) })
        return
    end

    local r = requests[seat]
    if not r then return sendTerminal(seat, "No customer request") end

    if action == "decide" then
        if r.kind == "help" then return end
        if d.approve ~= true then
            endRequest(seat, "Your request was declined")
            return sendTerminal(seat, "Declined")
        end
        if not spawned(r.customer) or customerAt[r.customer] ~= seat then
            endRequest(seat)
            return sendTerminal(seat, "The customer left")
        end
        if r.kind == "loan" then return sendTerminal(seat, "Send the customer an offer (or decline)") end
        local ok, msg
        if r.kind == "deposit" then ok, msg = Bank.deposit(r.customer, r.amount)
        elseif r.kind == "withdraw" then ok, msg = Bank.withdraw(r.customer, r.amount)
        elseif r.kind == "transfer" then ok, msg = Bank.transfer(r.customer, r.to, r.amount, r.note)
        elseif r.kind == "account" then ok, msg = QBCore.OpenAccount(r.customer, QBCore.Players[src].username)
        elseif r.kind == "card" then ok, msg = QBCore.IssueCard(r.customer, r.pin, QBCore.Players[src].username)
        elseif r.kind == "repay" then ok, msg = QBCore.Loans.Repay(r.customer, r.amount)
        elseif r.kind == "invest" then ok, msg = QBCore.Invest.Buy(r.customer, r.product, r.amount, r.days)
        elseif r.kind == "cashout" then ok, msg = QBCore.Invest.Sell(r.customer, r.investment)
        end
        requests[seat] = nil
        sendCounter(r.customer, msg, ok)
        sendTerminal(seat, (ok and "Done: " or "Failed: ") .. tostring(msg))
        QBCore.Log(("Bank counter: %s served %s: %s %s -> %s"):format(QBCore.Players[src].username,
            r.customer, r.kind, tostring(r.amount), tostring(msg)))
    elseif action == "offer" then
        -- accountant (or boss) offers loan terms; the customer accepts or declines on their screen
        if r.kind ~= "loan" or (role ~= "accountant" and role ~= "boss") then return end
        local offer, err = QBCore.Loans.CheckOffer(r.customer, d)
        if not offer then return sendTerminal(seat, "Offer not valid: " .. err) end
        r.offer = offer
        r.created = os.time()
        sendCounter(r.customer, "You have a loan offer - read it and accept or decline", true)
        sendTerminal(seat, "Offer sent - waiting for the customer")
    elseif action == "reply" then
        if r.kind ~= "help" or type(d.text) ~= "string" then return end
        local text = d.text:sub(1, 300)
        if text:gsub("%s", "") == "" then return end
        table.insert(r.messages, { from = "staff", text = text })
        if #r.messages > 40 then table.remove(r.messages, 1) end
        sendCounter(r.customer)
        sendTerminal(seat)
    elseif action == "close" then
        endRequest(seat, r.kind == "help" and "The ticket was closed" or "Your request was closed")
    end
end, true)

-- old requests time out
Thread.Create(function()
    while true do
        Thread.Pause(10000)
        local now = os.time()
        for seat, r in pairs(requests) do
            local limit = r.kind == "loan" and 600 or (Cfg.RequestSeconds or 120) -- loans take longer to discuss
            if r.kind ~= "help" and now - r.created > limit then
                endRequest(seat, "Your request timed out")
            end
        end
    end
end)

Events.Subscribe("playerDisconnect", function(id)
    leaveSeat(id)
    local seat = customerAt[id]
    customerAt[id] = nil
    if seat and requests[seat] and requests[seat].customer == id then endRequest(seat) end
    wrongTries[id] = nil
end)

---------------------------------------------------------------------------
-- Safe deposit boxes
---------------------------------------------------------------------------

local function loadBox(id)
    if boxes[id] then return boxes[id] end
    local row = Database.Select("SELECT * FROM safe_boxes WHERE id = ?", { id })[1]
    if not row then return nil end
    local size = Box.Sizes[row.size] or Box.Sizes.small
    local ok, list = pcall(JSON.Decode, row.items or "[]")
    boxes[id] = {
        id = id, owner = row.owner, size = row.size, pass_hash = row.pass_hash, salt = row.salt,
        branch = tonumber(row.branch) or 0,
        paid_until = toInt(row.paid_until) or 0,
        items = QBCore.ItemsFromList(ok and list or {}, size.slots),
    }
    return boxes[id]
end

local function saveBox(b)
    Database.Execute("UPDATE safe_boxes SET items = ? WHERE id = ?", { JSON.Encode(QBCore.ItemsToList(b.items)), b.id })
end

-- for server/loans.lua (collateral)
QBCore.SafeBoxes = {
    load = function(id) return loadBox(id) end,
    save = function(b) saveBox(b) end,
    size = function(b) return Box.Sizes[b.size] or Box.Sizes.small end,
}

local function validPassword(pass)
    return type(pass) == "string" and #pass >= 4 and #pass <= 16
end

-- the keypad you stand at (and the branch it is in)
local function keypadNear(index, rx, ry, rz)
    local k = index and Keypads[index]
    if not k then return nil end
    local b, x, y, z = where(rx, ry, rz)
    if not near(k, x, y, z, Box.KeypadRange) then return nil end
    return k, b
end

local function money(n) return Bank.money(n) end

-- monthly rent: from the bank account (works when the owner is offline too)
local function chargeRent(b)
    local size = Box.Sizes[b.size] or Box.Sizes.small
    local desc = ("Safe deposit box #%d rent"):format(b.id)
    local ownerSrc
    for id, p in pairs(QBCore.Players) do
        if p.character and p.character.citizenid == b.owner and p.bank then ownerSrc = id end
    end
    local paid = false
    if ownerSrc then
        paid = QBCore.RemoveBank(ownerSrc, size.rent, desc)
    else
        local row = Database.Select("SELECT bank FROM characters WHERE citizenid = ?", { b.owner })[1]
        local bal = row and toInt(row.bank)
        if bal and bal >= size.rent then
            Database.Execute("UPDATE characters SET bank = bank - ? WHERE citizenid = ?", { size.rent, b.owner })
            Database.Insert([[
                INSERT INTO bank_transactions (citizenid, kind, amount, balance, description, created_at)
                VALUES (?, 'payment', ?, ?, ?, ?)
            ]], { b.owner, -size.rent, bal - size.rent, desc, os.time() })
            paid = true
        end
    end
    if paid then
        b.paid_until = math.max(b.paid_until, os.time()) + Box.RentDays * 86400
        Database.Execute("UPDATE safe_boxes SET paid_until = ? WHERE id = ?", { b.paid_until, b.id })
    elseif ownerSrc and not b.warned then
        b.warned = true
        notify(ownerSrc, ("Safe deposit box #%d is locked: rent %s unpaid"):format(b.id, money(size.rent)))
    end
    return paid
end

Thread.Create(function()
    while true do
        Thread.Pause(600000) -- every 10 minutes
        local now = os.time()
        for _, row in ipairs(Database.Select("SELECT id FROM safe_boxes WHERE paid_until <= ?", { now })) do
            local b = loadBox(toInt(row.id))
            if b then chargeRent(b) end
        end
    end
end)

Events.Subscribe("qb-core:server:bwBoxRent", function(index, size, pass, x, y, z)
    local src = Events.GetSource()
    local p = spawned(src)
    if not p then return end
    local k, branch = keypadNear(toInt(index), x, y, z)
    if not k then return notify(src, "Stand at the keypad") end
    if not QBCore.HasAccount(src) then return notify(src, QBCore.NoAccountText) end
    local s = Box.Sizes[size]
    if not s then return notify(src, "Choose a box size") end
    if not validPassword(pass) then return notify(src, "Password must be 4-16 characters") end
    local count = Database.Select("SELECT COUNT(*) AS n FROM safe_boxes WHERE owner = ?", { p.character.citizenid })[1]
    if count and (toInt(count.n) or 0) >= 3 then return notify(src, "You already rent 3 boxes") end
    if QBCore.GetBank(src) < s.rent then return notify(src, "You need " .. money(s.rent) .. " in the bank for the first month") end

    local salt = QBCore.GenerateSalt(16)
    local id = Database.Insert([[
        INSERT INTO safe_boxes (owner, size, pass_hash, salt, items, paid_until, created_at, branch)
        VALUES (?, ?, ?, ?, '[]', 0, ?, ?)
    ]], { p.character.citizenid, size, QBCore.HashPassword(pass, salt), salt, os.time(), branch or 0 })
    id = toInt(id)
    local b = id and loadBox(id)
    if not b or not chargeRent(b) then
        if id then Database.Execute("DELETE FROM safe_boxes WHERE id = ?", { id }) end
        boxes[id or -1] = nil
        return notify(src, "Could not rent the box")
    end
    Events.CallRemote("qb-core:client:bwBoxRented", src, { id, s.label })
    notify(src, ("You rented safe deposit box #%d (%s) at the %s. Remember your password!"):format(id, s.label,
        QBCore.Branch(branch or 0).name or "bank"))
    QBCore.Log(("Safe deposit: %s rented box #%d (%s)"):format(fullName(p), id, size))
end, true)

Events.Subscribe("qb-core:server:bwBoxOpen", function(index, number, pass, x, y, z)
    local src = Events.GetSource()
    local p = spawned(src)
    if not p then return end
    index = toInt(index)
    local k, branch = keypadNear(index, x, y, z)
    if not k then return notify(src, "Stand at the keypad") end
    local w = wrongTries[src]
    if w and w.untilTime and os.time() < w.untilTime then return notify(src, "Keypad locked - try again later") end

    local b = toInt(number) and loadBox(toInt(number))
    if not b or type(pass) ~= "string" or QBCore.HashPassword(pass, b.salt) ~= b.pass_hash then
        w = w or { count = 0 }
        w.count = w.count + 1
        if w.count >= (Box.MaxWrongTries or 5) then
            w.count, w.untilTime = 0, os.time() + 600
            notify(src, "Too many wrong tries - keypad locked for 10 minutes")
        else
            notify(src, "Wrong box number or password")
        end
        wrongTries[src] = w
        return
    end
    wrongTries[src] = nil
    if (b.branch or 0) ~= (branch or 0) then
        return notify(src, ("Box #%d is kept at the %s"):format(b.id, QBCore.Branch(b.branch or 0).name or "another branch"))
    end
    local lockedBy = QBCore.Loans and QBCore.Loans.BoxLock(b.id)
    if lockedBy then
        return notify(src, ("Box #%d is locked as collateral for loan #%d until it is repaid"):format(b.id, lockedBy))
    end
    if b.paid_until < os.time() and not chargeRent(b) then
        local size = Box.Sizes[b.size] or Box.Sizes.small
        return notify(src, ("Box #%d is locked: rent %s unpaid (owner's bank account)"):format(b.id, money(size.rent)))
    end
    local size = Box.Sizes[b.size] or Box.Sizes.small
    QBCore.OpenStash(src, {
        id = "safebox" .. b.id,
        label = ("Safe Deposit Box #%d"):format(b.id),
        items = b.items, slots = size.slots, maxWeight = size.maxWeight,
        x = k.x, y = k.y, z = k.z + (QBCore.Branch(branch or 0).dz or 0), range = 3.0,
        seconds = (Box.OpenMinutes or 5) * 60,
        onChange = function() saveBox(b) end,
    })
    QBCore.Log(("Safe deposit: %s opened box #%d"):format(fullName(p), b.id))
end, true)

---------------------------------------------------------------------------
-- Seat positions: admins move the seated body into place in game (/sitadjust, arrow keys, Enter);
-- saved per seat in server_settings and sent to everyone
---------------------------------------------------------------------------

local sitOffsets = {}  -- [seat] = { back, side, up, cback, cside, chead } (body, then chair relative to it)

for seat in ipairs(Cfg.Seats) do
    local row = Database.Select("SELECT value FROM server_settings WHERE key = ?", { "sit_offset_" .. seat })[1]
    if row then
        local n = {}
        for v in tostring(row.value):gmatch("[^,]+") do n[#n + 1] = tonumber(v) end
        if n[1] and n[2] and n[3] then
            sitOffsets[seat] = { back = n[1], side = n[2], up = n[3], cback = n[4], cside = n[5], chead = n[6] }
        end
    end
end

local function sitOffsetsJson()
    local list = {}
    for seat, o in pairs(sitOffsets) do list[tostring(seat)] = o end
    return JSON.Encode(list)
end

Events.Subscribe("qb-core:server:playerSpawned", function(src)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:bwSitOffsets", src, { sitOffsetsJson() }) end
end)

Events.Subscribe("qb-core:server:bwSitOffsetSave", function(seat, back, side, up, cback, cside, chead)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not QBCore.IsAdmin(src) then return end
    seat = toInt(seat)
    back, side, up = tonumber(back), tonumber(side), tonumber(up)
    cback, cside, chead = tonumber(cback) or 0, tonumber(cside) or 0, tonumber(chead) or 0
    if not seat or not Cfg.Seats[seat] or not back or not side or not up then return end
    -- keep it sane: within 1.5 m of the seat spot
    local function clamp(v) return math.max(-1.5, math.min(1.5, v)) end
    back, side, up, cback, cside = clamp(back), clamp(side), clamp(up), clamp(cback), clamp(cside)
    chead = chead % 360
    sitOffsets[seat] = { back = back, side = side, up = up, cback = cback, cside = cside, chead = chead }
    Database.Execute([[
        INSERT OR REPLACE INTO server_settings (key, value, updated_by, updated_at) VALUES (?, ?, ?, ?)
    ]], { "sit_offset_" .. seat, ("%.3f,%.3f,%.3f,%.3f,%.3f,%.1f"):format(back, side, up, cback, cside, chead),
          p.username, os.time() })
    local json = sitOffsetsJson()
    for id, pl in pairs(QBCore.Players) do
        if pl.spawned and Player.IsConnected(id) then Events.CallRemote("qb-core:client:bwSitOffsets", id, { json }) end
    end
    notify(src, ("Seat %d position saved"):format(seat))
    QBCore.Log(("BankWork: %s set seat %d: body %.2f/%.2f/%.2f chair %.2f/%.2f/%.0f"):format(
        p.username, seat, back, side, up, cback, cside, chead))
end, true)
