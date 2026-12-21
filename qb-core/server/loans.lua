-- Loans (server side). The accountant offers terms at the counter (server/bankwork.lua); the customer accepts.
--   installments: equal payments from the bank every day; after MissedToDefault misses the loan defaults
--   duedate:      everything must be repaid before the due date (/repayloan, the counter, or the employer)
--   collateral:   a safe deposit box, locked until repaid; emptied by the bank on default
--   employer:     a boss registers the employee's loan document (/registerloan id): part of every paycheck repays it
-- Commands: /loan (status), /repayloan amount (from your bank account)

local Cfg = QBCore.Config.BankWork.Loans
local Items = QBCore.Config.Items
local DAY = 86400

local Loans = {}
QBCore.Loans = Loans

local function notify(src, text)
    if src and Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function toInt(v)
    v = tonumber(v)
    if not v or v ~= v then return nil end
    return math.floor(v)
end

local function money(n)
    local s = tostring(math.floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return "$" .. out:gsub("^,", "")
end

local function dateText(ts) return os.date("%d %b %Y %H:%M", ts) end

local function onlineByCitizenId(citizenid)
    for id, p in pairs(QBCore.Players) do
        if p.character and p.character.citizenid == citizenid then return id, p end
    end
    return nil
end

local function getLoan(id)
    return Database.Select("SELECT * FROM loans WHERE id = ?", { id })[1]
end

function Loans.Active(citizenid)
    return Database.Select("SELECT * FROM loans WHERE citizenid = ? AND status = 'active' ORDER BY id", { citizenid })
end

-- loan id that locks this box, or nil
function Loans.BoxLock(boxId)
    local row = Database.Select("SELECT id FROM loans WHERE box_id = ? AND status = 'active'", { boxId })[1]
    return row and toInt(row.id) or nil
end

local function termsText(l)
    if l.mode == "installments" then
        return ("%s per day for %d days (daily installments)"):format(money(l.installment), l.days)
    end
    return "Repay everything before " .. dateText(l.due_at)
end

---------------------------------------------------------------------------
-- What a customer owns (for the accountant)
---------------------------------------------------------------------------

local VALUABLES = { "cash", "gold_bar", "silver_bar", "diamond" }

function Loans.Assets(src)
    local p = QBCore.Players[src]
    if not p or not p.character then return {} end
    local pockets = {}
    for _, name in ipairs(VALUABLES) do
        local n = QBCore.GetItemCount(src, name)
        if n > 0 then pockets[#pockets + 1] = { label = Items[name].label, amount = n } end
    end
    local boxes = {}
    for _, row in ipairs(Database.Select("SELECT id FROM safe_boxes WHERE owner = ? ORDER BY id", { p.character.citizenid })) do
        local b = QBCore.SafeBoxes and QBCore.SafeBoxes.load(toInt(row.id))
        if b then
            local list = {}
            for _, it in pairs(b.items) do
                local def = Items[it.name]
                list[#list + 1] = { label = def and def.label or it.name, amount = it.amount }
            end
            boxes[#boxes + 1] = { id = b.id, size = b.size, items = list, lockedBy = Loans.BoxLock(b.id) }
        end
    end
    local loans = {}
    for _, l in ipairs(Database.Select("SELECT id, principal, total, paid, status, mode FROM loans WHERE citizenid = ? ORDER BY id DESC LIMIT 5",
        { p.character.citizenid })) do
        loans[#loans + 1] = l
    end
    return { pockets = pockets, boxes = boxes, loans = loans }
end

-- checks an offer from the accountant; returns the cleaned offer or nil, error
function Loans.CheckOffer(src, d)
    local p = QBCore.Players[src]
    if not p or not p.character then return nil, "Customer not ready" end
    local amount, interest, days = toInt(d.amount), toInt(d.interest), toInt(d.days)
    if not amount or amount < 100 or amount > Cfg.MaxAmount then return nil, "Amount must be $100 - " .. money(Cfg.MaxAmount) end
    if not interest or interest < Cfg.MinInterest or interest > Cfg.MaxInterest then
        return nil, ("Interest must be %d-%d%%"):format(Cfg.MinInterest, Cfg.MaxInterest)
    end
    if not days or days < Cfg.MinDays or days > Cfg.MaxDays then
        return nil, ("Length must be %d-%d days"):format(Cfg.MinDays, Cfg.MaxDays)
    end
    if #Loans.Active(p.character.citizenid) >= Cfg.MaxActive then return nil, "The customer already has an active loan" end
    local box = toInt(d.box)
    if box and box > 0 then
        local row = Database.Select("SELECT owner FROM safe_boxes WHERE id = ?", { box })[1]
        if not row or row.owner ~= p.character.citizenid then return nil, "That box doesn't belong to the customer" end
        if Loans.BoxLock(box) then return nil, "That box is already collateral for another loan" end
    else
        box = nil
    end
    return { amount = amount, interest = interest, days = days, box = box,
             total = amount + math.floor(amount * interest / 100) }
end

---------------------------------------------------------------------------
-- Creating + paying
---------------------------------------------------------------------------

local function removeDocuments(src, loanId)
    if src then QBCore.RemoveItemsWhere(src, "loan_document", function(info) return toInt(info.loan) == loanId end) end
end

-- offer accepted by the customer
function Loans.Create(src, offer, mode, accountantName, purpose)
    local p = QBCore.Players[src]
    if not p or not p.character or not QBCore.HasAccount(src) then return false, "Customer has no bank account" end
    local check, err = Loans.CheckOffer(src, offer) -- terms may have changed since the offer
    if not check then return false, err end
    mode = mode == "duedate" and "duedate" or "installments"
    local now = os.time()
    local installment = mode == "installments" and math.ceil(check.total / check.days) or 0
    local id = toInt(Database.Insert([[
        INSERT INTO loans (citizenid, principal, interest, total, paid, mode, days, installment, next_due, due_at,
                           missed, status, box_id, accountant, purpose, created_at)
        VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?, ?, 0, 'active', ?, ?, ?, ?)
    ]], { p.character.citizenid, check.amount, check.interest, check.total, mode, check.days, installment,
          mode == "installments" and now + DAY or 0, now + check.days * DAY, check.box, accountantName,
          type(purpose) == "string" and purpose:sub(1, 100) or "", now }))
    if not id then return false, "Could not create the loan" end
    QBCore.AddBank(src, check.amount, ("Loan #%d paid out"):format(id))

    local l = getLoan(id)
    QBCore.AddItem(src, "loan_document", 1, {
        loan = id, name = p.character.firstname .. " " .. p.character.lastname, citizenid = p.character.citizenid,
        amount = check.amount, total = check.total, terms = termsText(l), accountant = accountantName,
    })
    QBCore.Log(("Loans: #%d %s for %s (%s), total %s, %s, box %s, by %s"):format(id, money(check.amount),
        p.character.citizenid, mode, money(check.total), termsText(l), tostring(check.box), accountantName))
    return true, ("Loan #%d approved: %s paid into your account. %s"):format(id, money(check.amount), termsText(l)), id
end

-- money towards a loan. fromBank = take it from the borrower's account (online or offline)
local function pay(l, amount, desc, fromBank)
    local remaining = l.total - l.paid
    amount = math.min(amount, remaining)
    if amount <= 0 then return 0 end
    if fromBank then
        local src = onlineByCitizenId(l.citizenid)
        if src and QBCore.Players[src].bank then
            if not QBCore.RemoveBank(src, amount, desc) then return 0 end
        else
            local row = Database.Select("SELECT bank FROM characters WHERE citizenid = ?", { l.citizenid })[1]
            local bal = row and toInt(row.bank) or 0
            if bal < amount then return 0 end
            Database.Execute("UPDATE characters SET bank = bank - ? WHERE citizenid = ?", { amount, l.citizenid })
            Database.Insert([[
                INSERT INTO bank_transactions (citizenid, kind, amount, balance, description, created_at)
                VALUES (?, 'payment', ?, ?, ?, ?)
            ]], { l.citizenid, -amount, bal - amount, desc, os.time() })
        end
    end
    l.paid = l.paid + amount
    Database.Execute("UPDATE loans SET paid = ? WHERE id = ?", { l.paid, l.id })
    if l.paid >= l.total then
        Database.Execute("UPDATE loans SET status = 'repaid' WHERE id = ?", { l.id })
        local src = onlineByCitizenId(l.citizenid)
        removeDocuments(src, toInt(l.id))
        notify(src, ("Loan #%d is fully repaid!%s"):format(l.id, l.box_id and (" Box #" .. l.box_id .. " is unlocked.") or ""))
        QBCore.Log(("Loans: #%d repaid"):format(l.id))
    end
    return amount
end

-- the borrower pays from their account (/repayloan or the counter)
function Loans.Repay(src, amount)
    local p = QBCore.Players[src]
    if not p or not p.character then return false, "Not ready" end
    amount = toInt(amount)
    if not amount or amount < 1 then return false, "Enter an amount" end
    local l = Loans.Active(p.character.citizenid)[1]
    if not l then return false, "You have no active loan" end
    l.id, l.paid, l.total = toInt(l.id), toInt(l.paid), toInt(l.total)
    if QBCore.GetBank(src) < math.min(amount, l.total - l.paid) then return false, "Not enough money in the bank" end
    local paid = pay(l, amount, ("Loan #%d repayment"):format(l.id), true)
    if paid <= 0 then return false, "Payment failed" end
    local left = l.total - l.paid
    return true, left > 0 and ("Paid %s - %s left on loan #%d"):format(money(paid), money(left), l.id)
        or ("Paid %s - loan #%d is fully repaid!"):format(money(paid), l.id)
end

local function default(l)
    Database.Execute("UPDATE loans SET status = 'defaulted' WHERE id = ?", { l.id })
    local seized = {}
    if l.box_id and QBCore.SafeBoxes then
        local b = QBCore.SafeBoxes.load(toInt(l.box_id))
        if b then
            for slot, it in pairs(b.items) do
                seized[#seized + 1] = (Items[it.name] and Items[it.name].label or it.name) .. " x" .. it.amount
                b.items[slot] = nil
            end
            QBCore.SafeBoxes.save(b)
        end
        Database.Execute("UPDATE loans SET seized = ? WHERE id = ?", { table.concat(seized, ", "), l.id })
    end
    local src = onlineByCitizenId(l.citizenid)
    removeDocuments(src, toInt(l.id))
    notify(src, ("Loan #%d DEFAULTED.%s"):format(l.id,
        #seized > 0 and (" The bank seized box #" .. l.box_id .. ": " .. table.concat(seized, ", ")) or ""))
    QBCore.Log(("Loans: #%d defaulted (%s owed %s), seized: %s"):format(l.id, l.citizenid,
        money(l.total - l.paid), #seized > 0 and table.concat(seized, ", ") or "nothing"))
end

-- every 5 minutes: daily installments + due dates
Thread.Create(function()
    while true do
        Thread.Pause(300000)
        local now = os.time()
        for _, l in ipairs(Database.Select("SELECT * FROM loans WHERE status = 'active'", {})) do
            l.id, l.paid, l.total = toInt(l.id), toInt(l.paid), toInt(l.total)
            if l.mode == "installments" and toInt(l.next_due) <= now then
                local src = onlineByCitizenId(l.citizenid)
                local due = math.min(toInt(l.installment), l.total - l.paid)
                local paid = pay(l, due, ("Loan #%d installment"):format(l.id), true)
                if l.paid < l.total then
                    local missed = toInt(l.missed) or 0
                    if paid < due then
                        missed = missed + 1
                        notify(src, ("Loan #%d: installment of %s MISSED (%d/%d) - put money in your bank"):format(
                            l.id, money(due), missed, Cfg.MissedToDefault))
                    else
                        notify(src, ("Loan #%d: installment %s paid, %s left"):format(l.id, money(paid), money(l.total - l.paid)))
                    end
                    Database.Execute("UPDATE loans SET next_due = ?, missed = ? WHERE id = ?", { toInt(l.next_due) + DAY, missed, l.id })
                    if missed >= Cfg.MissedToDefault then default(l) end
                end
            elseif l.mode == "duedate" and toInt(l.due_at) <= now then
                -- last chance: take what's left from the account
                pay(l, l.total - l.paid, ("Loan #%d final payment"):format(l.id), true)
                if l.paid < l.total then default(l) end
            end
        end
    end
end)

---------------------------------------------------------------------------
-- Salary: the employer pays part of each paycheck towards a registered loan
---------------------------------------------------------------------------

table.insert(QBCore.PaycheckHooks, function(src, amount, job)
    local p = QBCore.Players[src]
    if not p or not p.character then return amount end
    local l = Database.Select("SELECT * FROM loans WHERE citizenid = ? AND status = 'active' AND employer = ? ORDER BY id",
        { p.character.citizenid, job })[1]
    if not l then return amount end
    l.id, l.paid, l.total = toInt(l.id), toInt(l.paid), toInt(l.total)
    local part = math.floor(amount * Cfg.SalaryPercent / 100)
    local paid = pay(l, part, "", false)
    if paid > 0 then
        notify(src, ("%s of your salary went to loan #%d (%s left)"):format(money(paid), l.id, money(l.total - l.paid)))
    end
    return amount - paid
end)

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:loanCommand", function(cmd, a)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.spawned or not p.character then return end

    if cmd == "loan" then
        local list = Loans.Active(p.character.citizenid)
        if #list == 0 then return notify(src, "You have no active loan") end
        for _, l in ipairs(list) do
            local next = l.mode == "installments" and (" Next payment " .. dateText(l.next_due) .. ".")
                or (" Due " .. dateText(l.due_at) .. ".")
            notify(src, ("Loan #%d: %s of %s left.%s%s%s"):format(l.id, money(l.total - l.paid), money(l.total), next,
                l.box_id and (" Box #" .. l.box_id .. " locked.") or "", l.employer and " Paid from salary." or ""))
        end
    elseif cmd == "repay" then
        local ok, msg = Loans.Repay(src, a)
        notify(src, msg)
    elseif cmd == "register" then
        -- boss of any company: the employee shows their loan document
        if not p.job or p.job.role ~= "boss" then return notify(src, "Only a boss can register an employee's loan") end
        local target = toInt(a)
        local tp = target and QBCore.Players[target]
        if not tp or not tp.spawned or not tp.character then return notify(src, "Usage: /registerloan server-id") end
        if not tp.job or tp.job.name ~= p.job.name then return notify(src, "That player doesn't work for you") end
        local doc = nil
        for _, it in ipairs(QBCore.FindItems(target, "loan_document")) do
            if type(it.info) == "table" and it.info.citizenid == tp.character.citizenid then doc = toInt(it.info.loan) end
        end
        if not doc then return notify(src, "They must carry their own Loan Document") end
        local l = getLoan(doc)
        if not l or l.status ~= "active" then return notify(src, "That loan is not active") end
        Database.Execute("UPDATE loans SET employer = ? WHERE id = ?", { p.job.name, doc })
        notify(src, ("Loan #%d registered: %d%% of %s %s's salary repays it"):format(doc, Cfg.SalaryPercent,
            tp.character.firstname, tp.character.lastname))
        notify(target, ("Your boss registered loan #%d: %d%% of your salary now repays it"):format(doc, Cfg.SalaryPercent))
    end
end, true)
