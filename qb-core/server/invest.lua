-- Investments (server side). Money comes from and goes back to the bank account.
--   savings: value = amount * (1 + daily%)^days, never loses
--   fund:    units = amount / price when bought; value = units * current price (price moves every hour)
--   term:    locked for N days at a fixed %, paid out automatically at the end; early = money back minus a penalty
-- Used by the phone Bank app (investInfo / investBuy / investSell) and the counter (server/bankwork.lua).

local Cfg = QBCore.Config.BankWork.Invest
local HOUR, DAY = 3600, 86400

local Invest = {}
QBCore.Invest = Invest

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

local function notify(src, text)
    if src and Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function onlineByCitizenId(citizenid)
    for id, p in pairs(QBCore.Players) do
        if p.character and p.character.citizenid == citizenid then return id, p end
    end
    return nil
end

local LABEL = { savings = "Savings", fund = Cfg.Fund.Name, term = "Term deposit" }

---------------------------------------------------------------------------
-- Market fund price
---------------------------------------------------------------------------

local price, priceAt = Cfg.Fund.StartPrice, os.time()
if QBCore.DB.Connected then
    local last = Database.Select("SELECT ts, price FROM fund_prices ORDER BY ts DESC LIMIT 1", {})[1]
    if last then
        price, priceAt = tonumber(last.price) or price, toInt(last.ts) or priceAt
    else
        Database.Execute("INSERT INTO fund_prices (ts, price) VALUES (?, ?)", { priceAt, price })
    end
end

local function stepPrice()
    -- random walk with a small upward drift; never below 1
    local swing = (math.random() * 2 - 1) * Cfg.Fund.HourlySwingPercent
    price = math.max(1.0, price * (1 + (Cfg.Fund.HourlyDriftPercent + swing) / 100))
    price = math.floor(price * 100 + 0.5) / 100
end

-- catch up on the hours that passed (also while the server was off, at most 2 days)
local function updatePrice()
    local now = os.time()
    local steps = math.min(48, math.floor((now - priceAt) / HOUR))
    if steps <= 0 then return end
    for _ = 1, steps do
        stepPrice()
        priceAt = priceAt + HOUR
        Database.Execute("INSERT OR REPLACE INTO fund_prices (ts, price) VALUES (?, ?)", { priceAt, price })
    end
    if now - priceAt > HOUR then priceAt = now end
    Database.Execute("DELETE FROM fund_prices WHERE ts < ?", { now - 7 * DAY })
end

function Invest.Price() updatePrice() return price end

function Invest.History(hours)
    local rows = Database.Select("SELECT ts, price FROM fund_prices ORDER BY ts DESC LIMIT ?", { hours or 24 })
    local list = {}
    for i = #rows, 1, -1 do list[#list + 1] = { ts = rows[i].ts, price = tonumber(rows[i].price) } end
    return list
end

---------------------------------------------------------------------------
-- Value of one investment
---------------------------------------------------------------------------

local function valueOf(inv, now)
    now = now or os.time()
    local principal = toInt(inv.principal) or 0
    if inv.product == "savings" then
        local days = (now - toInt(inv.created_at)) / DAY
        return math.floor(principal * (1 + (tonumber(inv.rate) or 0) / 100) ^ days)
    elseif inv.product == "fund" then
        return math.floor((tonumber(inv.units) or 0) * price)
    else
        if now >= toInt(inv.matures_at) then
            return math.floor(principal * (1 + (tonumber(inv.rate) or 0) / 100))
        end
        return principal
    end
end

-- what you get when cashing out now, and why it is less
local function cashoutOf(inv, now)
    now = now or os.time()
    local value = valueOf(inv, now)
    local principal = toInt(inv.principal) or 0
    if inv.product == "term" then
        if now < toInt(inv.matures_at) then
            local penalty = math.floor(principal * Cfg.TermPenaltyPercent / 100)
            return principal - penalty, ("early end penalty %s"):format(money(penalty))
        end
        return value, nil
    end
    if now - toInt(inv.created_at) < Cfg.EarlyHours * HOUR then
        local fee = math.floor(value * Cfg.EarlyFeePercent / 100)
        return value - fee, ("%d%% early fee %s"):format(Cfg.EarlyFeePercent, money(fee))
    end
    return value, nil
end

function Invest.List(citizenid)
    updatePrice()
    local now = os.time()
    local list = {}
    for _, inv in ipairs(Database.Select("SELECT * FROM investments WHERE citizenid = ? AND status = 'open' ORDER BY id", { citizenid })) do
        local value = valueOf(inv, now)
        local get, fee = cashoutOf(inv, now)
        list[#list + 1] = {
            id = inv.id, product = inv.product, label = LABEL[inv.product] or inv.product,
            principal = inv.principal, value = value, profit = value - (toInt(inv.principal) or 0),
            cashout = get, fee = fee, created_at = inv.created_at,
            matures_at = inv.product == "term" and inv.matures_at or nil, days = inv.days, rate = inv.rate,
        }
    end
    return list
end

function Invest.Products()
    local terms = {}
    for _, t in ipairs(Cfg.Terms) do terms[#terms + 1] = { days = t.days, percent = t.percent } end
    return {
        savings = Cfg.SavingsDailyPercent, fundName = Cfg.Fund.Name, price = Invest.Price(), terms = terms,
        min = Cfg.MinAmount, max = Cfg.MaxPerCustomer, earlyHours = Cfg.EarlyHours, earlyFee = Cfg.EarlyFeePercent,
        termPenalty = Cfg.TermPenaltyPercent,
    }
end

---------------------------------------------------------------------------
-- Buy / sell
---------------------------------------------------------------------------

-- product: savings | fund | term (days = one of Cfg.Terms)
function Invest.Buy(src, product, amount, days)
    local p = QBCore.Players[src]
    if not p or not p.character then return false, "Not ready" end
    if not QBCore.HasAccount(src) then return false, QBCore.NoAccountText end
    amount = toInt(amount)
    if not amount or amount < Cfg.MinAmount then return false, "Invest at least " .. money(Cfg.MinAmount) end
    if not LABEL[product] then return false, "Choose an investment" end
    local rate, term = 0, nil
    if product == "savings" then
        rate = Cfg.SavingsDailyPercent
    elseif product == "term" then
        for _, t in ipairs(Cfg.Terms) do if t.days == toInt(days) then term = t end end
        if not term then return false, "Choose a term length" end
        rate = term.percent
    end
    local open = Database.Select("SELECT COALESCE(SUM(principal), 0) AS total FROM investments WHERE citizenid = ? AND status = 'open'",
        { p.character.citizenid })[1]
    if (toInt(open and open.total) or 0) + amount > Cfg.MaxPerCustomer then
        return false, "You can have at most " .. money(Cfg.MaxPerCustomer) .. " invested"
    end
    if QBCore.GetBank(src) < amount then return false, "Not enough money in the bank" end

    updatePrice()
    local now = os.time()
    local id = toInt(Database.Insert([[
        INSERT INTO investments (citizenid, product, principal, units, rate, days, created_at, matures_at, status)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'open')
    ]], { p.character.citizenid, product, amount, product == "fund" and amount / price or 0, rate,
          term and term.days or 0, now, term and now + term.days * DAY or 0 }))
    if not id then return false, "Could not invest" end
    if not QBCore.RemoveBank(src, amount, ("Investment #%d: %s"):format(id, LABEL[product])) then
        Database.Execute("DELETE FROM investments WHERE id = ?", { id })
        return false, "Not enough money in the bank"
    end
    QBCore.Log(("Invest: %s put %s in %s (#%d)"):format(p.character.citizenid, money(amount), product, id))
    local what = product == "savings" and ("%s%% a day"):format(rate)
        or product == "fund" and ("%.2f units at $%.2f"):format(amount / price, price)
        or ("%d days at %s%%, ends %s"):format(term.days, rate, os.date("%d %b %H:%M", now + term.days * DAY))
    return true, ("Invested %s in %s (%s)"):format(money(amount), LABEL[product], what)
end

-- pays an investment into its owner's account (works offline too)
local function payOut(inv, amount, desc)
    local src = onlineByCitizenId(inv.citizenid)
    if src and QBCore.Players[src].bank and QBCore.AddBank(src, amount, desc) then return src end
    local row = Database.Select("SELECT bank FROM characters WHERE citizenid = ?", { inv.citizenid })[1]
    local bal = (row and toInt(row.bank) or 0) + amount
    Database.Execute("UPDATE characters SET bank = ? WHERE citizenid = ?", { bal, inv.citizenid })
    Database.Insert([[
        INSERT INTO bank_transactions (citizenid, kind, amount, balance, description, created_at)
        VALUES (?, 'deposit', ?, ?, ?, ?)
    ]], { inv.citizenid, amount, bal, desc, os.time() })
    return nil
end

local function close(inv, amount)
    Database.Execute("UPDATE investments SET status = 'closed', payout = ?, closed_at = ? WHERE id = ?",
        { amount, os.time(), inv.id })
end

function Invest.Sell(src, id)
    local p = QBCore.Players[src]
    if not p or not p.character then return false, "Not ready" end
    if not QBCore.HasAccount(src) then return false, QBCore.NoAccountText end
    updatePrice()
    local inv = Database.Select("SELECT * FROM investments WHERE id = ? AND status = 'open'", { toInt(id) })[1]
    if not inv or inv.citizenid ~= p.character.citizenid then return false, "Investment not found" end
    local amount, fee = cashoutOf(inv)
    close(inv, amount)
    payOut(inv, amount, ("Investment #%d cashed out (%s)"):format(inv.id, LABEL[inv.product] or inv.product))
    local profit = amount - (toInt(inv.principal) or 0)
    QBCore.Log(("Invest: %s cashed out #%d for %s"):format(inv.citizenid, inv.id, money(amount)))
    return true, ("Cashed out %s (%s%s)%s"):format(money(amount), profit >= 0 and "+" or "-", money(math.abs(profit)),
        fee and (", " .. fee) or "")
end

-- terms that ended: paid out automatically
Thread.Create(function()
    while true do
        Thread.Pause(300000) -- every 5 minutes
        updatePrice()
        local now = os.time()
        for _, inv in ipairs(Database.Select("SELECT * FROM investments WHERE status = 'open' AND product = 'term' AND matures_at <= ?", { now })) do
            local amount = valueOf(inv, now)
            close(inv, amount)
            local src = payOut(inv, amount, ("Term deposit #%d ended"):format(inv.id))
            notify(src, ("Term deposit #%d ended: %s paid into your account"):format(inv.id, money(amount)))
        end
    end
end)

---------------------------------------------------------------------------
-- Phone Bank app
---------------------------------------------------------------------------

local phone = QBCore.PhoneHandlers or {}

phone.investInfo = function(src, player)
    if not QBCore.HasAccount(src) then return nil, QBCore.NoAccountText end
    return {
        balance = player.bank,
        products = Invest.Products(),
        history = Invest.History(24),
        list = Invest.List(player.character.citizenid),
    }
end

phone.investBuy = function(src, player, data)
    local ok, msg = Invest.Buy(src, data.product, data.amount, data.days)
    if not ok then return nil, msg end
    return { message = msg }
end

phone.investSell = function(src, player, data)
    local ok, msg = Invest.Sell(src, data.id)
    if not ok then return nil, msg end
    return { message = msg }
end
