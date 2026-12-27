-- Jobs (server side). One job per character, saved in job_members.
--   Admin:  /setbankboss id        makes a player the bank's boss (the old boss loses the job)
--   Boss:   /hire id role          offers a job (the player types /acceptjob)
--           /fire id-or-citizenid  removes someone from the job (works when they're offline too)
--           /staff                 lists the staff
--   Staff:  /duty                  on / off duty (only inside the workplace)
--           /job                   shows your job,  /quitjob  leaves it
-- Paid into the bank every PayMinutes while on duty AND inside the workplace.
-- Other scripts: QBCore.GetJob(src), QBCore.IsOnDuty(src, job, role), QBCore.PaycheckHooks (e.g. loan repayments).

local Cfg = QBCore.Config.Jobs

local offers = {}               -- [target src] = { job, role, by = src, byName, expires }
QBCore.PaycheckHooks = QBCore.PaycheckHooks or {} -- function(src, amount, job, role) -> amount to keep

local function notify(src, text)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:inventoryNotify", src, { text }) end
end

local function chat(src, lines)
    if Player.IsConnected(src) then Events.CallRemote("qb-core:client:jobChat", src, { JSON.Encode(lines) }) end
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

local function roleLabel(job, role)
    local j = Cfg.List[job]
    local r = j and j.roles[role]
    return r and r.label or tostring(role)
end

local function jobLabel(job)
    local j = Cfg.List[job]
    return j and j.label or tostring(job)
end

---------------------------------------------------------------------------
-- Company ID badges: given when hired, taken back when fired / quitting.
-- Holding a badge whose owner still works there opens that workplace's staff-only doors
-- (so a stolen badge works too, until its owner is fired).
---------------------------------------------------------------------------

local employed = {} -- [citizenid] = job
if QBCore.DB.Connected then
    for _, r in ipairs(Database.Select("SELECT citizenid, job FROM job_members", {})) do employed[r.citizenid] = r.job end
end

local function giveBadge(src, p, job, role)
    local ok = QBCore.AddItem(src, "company_id", 1, {
        job = job, company = jobLabel(job), role = roleLabel(job, role),
        name = p.character.firstname .. " " .. p.character.lastname, citizenid = p.character.citizenid,
    })
    if not ok then notify(src, "Your pockets are full - get your Company ID later with /badge") end
end

local function removeOwnBadges(src, citizenid)
    QBCore.RemoveItemsWhere(src, "company_id", function(info) return info.citizenid == citizenid end)
end

local function accessFor(src)
    local access = {}
    for _, b in ipairs(QBCore.FindItems(src, "company_id")) do
        local info = type(b.info) == "table" and b.info or {}
        if info.job and info.citizenid and employed[info.citizenid] == info.job then access[info.job] = true end
    end
    return access
end

-- Everyone gets the list of badge holders per workplace: a customer standing next to one
-- may walk through the staff-only doors with them (escort)
local lastAccess = {}
local accessOf = {} -- [src] = { bank = true }
local function broadcastStaff()
    local byJob = {}
    for id, access in pairs(accessOf) do
        for job in pairs(access) do
            byJob[job] = byJob[job] or {}
            table.insert(byJob[job], id)
        end
    end
    local json = JSON.Encode(byJob)
    for id, p in pairs(QBCore.Players) do
        if p.spawned and Player.IsConnected(id) then Events.CallRemote("qb-core:client:staffList", id, { json }) end
    end
end

local function sendAccess(src)
    if not Player.IsConnected(src) then return end
    local access = accessFor(src)
    local json = JSON.Encode(access)
    if lastAccess[src] == json then return end
    lastAccess[src] = json
    accessOf[src] = next(access) and access or nil
    Events.CallRemote("qb-core:client:access", src, { json })
    broadcastStaff()
end

local function sendAccessAll()
    for id, p in pairs(QBCore.Players) do
        if p.spawned then sendAccess(id) end
    end
end

-- re-check whenever an inventory changes (badges can be given, dropped, stolen)
local previousHook = QBCore.OnInventoryChanged
QBCore.OnInventoryChanged = function(src)
    if previousHook then previousHook(src) end
    sendAccess(src)
end

function QBCore.HasStaffAccess(src, job) return accessFor(src)[job] == true end

local function inArea(job, x, y, z)
    local j = Cfg.List[job]
    if not j or not j.area then return true end
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return false end
    local a = j.area
    return x >= a.min.x and x <= a.max.x and y >= a.min.y and y <= a.max.y and z >= a.min.z and z <= a.max.z
end

-- tell the player's client its job (for the duty ping)
local function sendJob(src)
    local p = QBCore.Players[src]
    if not p or not Player.IsConnected(src) then return end
    local data = p.job and { job = p.job.name, role = p.job.role, label = roleLabel(p.job.name, p.job.role),
                             company = jobLabel(p.job.name), onDuty = p.onDuty == true } or {}
    Events.CallRemote("qb-core:client:job", src, { JSON.Encode(data) })
end

---------------------------------------------------------------------------
-- Load / save
---------------------------------------------------------------------------

local function loadJob(src)
    local p = QBCore.Players[src]
    if not p or not p.character then return end
    local row = Database.Select("SELECT job, role FROM job_members WHERE citizenid = ?", { p.character.citizenid })[1]
    if row and Cfg.List[row.job] and Cfg.List[row.job].roles[row.role] then
        p.job = { name = row.job, role = row.role }
    else
        p.job = nil
    end
    p.onDuty = false
    p.dutyMinutes = 0
end

local function onlineByCitizenId(citizenid)
    for id, p in pairs(QBCore.Players) do
        if p.character and p.character.citizenid == citizenid then return id, p end
    end
    return nil
end

-- job = nil removes it
local function setJob(citizenid, job, role, by)
    if job then
        Database.Execute([[
            INSERT OR REPLACE INTO job_members (citizenid, job, role, hired_by, hired_at) VALUES (?, ?, ?, ?, ?)
        ]], { citizenid, job, role, by or "", os.time() })
    else
        Database.Execute("DELETE FROM job_members WHERE citizenid = ?", { citizenid })
    end
    employed[citizenid] = job
    local src, p = onlineByCitizenId(citizenid)
    if p then
        -- was working: own clothes back (the uniform belonged to the old job)
        if p.onDuty and QBCore.SendUniform then QBCore.SendUniform(src, false) end
        p.job = job and { name = job, role = role } or nil
        p.onDuty = false
        p.dutyMinutes = 0
        -- swap the badge for one with the new role (or just take it back)
        removeOwnBadges(src, citizenid)
        if job then giveBadge(src, p, job, role) end
        sendJob(src)
    end
    sendAccessAll() -- badges of this person held by others change too
    return src
end

Events.Subscribe("qb-core:server:playerSpawned", function(src)
    loadJob(src)
    sendJob(src)
    lastAccess[src] = nil
    sendAccess(src)
    broadcastStaff() -- the newcomer needs the list too
end)

Events.Subscribe("playerDisconnect", function(id)
    offers[id] = nil
    lastAccess[id] = nil
    if accessOf[id] then
        accessOf[id] = nil
        broadcastStaff()
    end
end)

---------------------------------------------------------------------------
-- API
---------------------------------------------------------------------------

function QBCore.GetJob(src)
    local p = QBCore.Players[src]
    return p and p.job and p.job.name, p and p.job and p.job.role
end

---------------------------------------------------------------------------
-- Uniforms: worn on duty, own clothes back off duty
---------------------------------------------------------------------------

local function genderOf(p)
    return p.character and p.character.gender == "female" and "female" or "male"
end

-- on = put the uniform on (if the job has one for this gender), off = own clothes back
local function sendUniform(src, on)
    local p = QBCore.Players[src]
    if not p or not p.character or not Player.IsConnected(src) then return end
    if on and p.job then
        local row = Database.Select("SELECT components FROM job_uniforms WHERE job = ? AND gender = ?",
            { p.job.name, genderOf(p) })[1]
        -- a saved (/uniform) design first, otherwise the default from the config
        local default = Cfg.List[p.job.name] and Cfg.List[p.job.name].uniform
            and Cfg.List[p.job.name].uniform[genderOf(p)]
        if row then
            Events.CallRemote("qb-core:client:uniform", src, { row.components })
        elseif default then
            Events.CallRemote("qb-core:client:uniform", src, { JSON.Encode(default) })
        else
            notify(src, ("No %s uniform yet - the boss must design it first with /uniform"):format(genderOf(p)))
        end
    else
        Events.CallRemote("qb-core:client:uniform", src, { "" })
    end
end

QBCore.SendUniform = sendUniform

-- Logging in at a work computer puts you on duty (server/bankwork.lua)
function QBCore.SetDuty(src, on)
    local p = QBCore.Players[src]
    if not p or not p.job then return end
    local was = p.onDuty == true
    if on and not p.onDuty then
        p.dutyMinutes = 0
        p.dutyInside = true
        p.dutyPingAt = os.time()
    end
    p.onDuty = on == true
    if p.onDuty ~= was then sendUniform(src, p.onDuty) end
    sendJob(src)
end

function QBCore.IsOnDuty(src, job, role)
    local p = QBCore.Players[src]
    if not p or not p.job or not p.onDuty then return false end
    if job and p.job.name ~= job then return false end
    if role and p.job.role ~= role then return false end
    return true
end

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

local commands = {}

-- /setbankboss id  (admin)
commands.setboss = function(src, p, a)
    if not QBCore.IsAdmin(src) then return notify(src, "You are not allowed to do that") end
    local job = "bank"
    local target = toInt(a)
    local tp = target and spawned(target)
    if not tp then return notify(src, "Usage: /setbankboss server-id (the player must be online)") end
    -- only one boss: the old one loses the job
    for _, row in ipairs(Database.Select("SELECT citizenid FROM job_members WHERE job = ? AND role = 'boss'", { job })) do
        if row.citizenid ~= tp.character.citizenid then
            local oldSrc = setJob(row.citizenid, nil)
            if oldSrc then notify(oldSrc, "You are no longer the " .. roleLabel(job, "boss")) end
        end
    end
    setJob(tp.character.citizenid, job, "boss", p.username)
    notify(target, "You are now the " .. roleLabel(job, "boss") .. " of the " .. jobLabel(job))
    if target ~= src then notify(src, fullName(tp) .. " is now the " .. roleLabel(job, "boss")) end
    QBCore.Log(("Jobs: %s made %s (%s) the %s boss"):format(p.username, fullName(tp), tp.character.citizenid, job))
end

-- /hire id role  (boss)
commands.hire = function(src, p, a, b)
    if not p.job or p.job.role ~= "boss" then return notify(src, "Only the boss can hire") end
    local job = p.job.name
    local roles = Cfg.List[job].roles
    local role = type(b) == "string" and b:lower() or ""
    if role == "boss" or not roles[role] then
        local names = {}
        for k in pairs(roles) do if k ~= "boss" then names[#names + 1] = k end end
        table.sort(names)
        return notify(src, "Usage: /hire server-id role   (roles: " .. table.concat(names, ", ") .. ")")
    end
    local target = toInt(a)
    local tp = target and spawned(target)
    if not tp then return notify(src, "That player is not online") end
    if target == src then return notify(src, "You can't hire yourself") end
    if tp.job then
        if tp.job.name == job then
            -- already staff here: change role directly
            setJob(tp.character.citizenid, job, role, p.username)
            notify(target, "Your role is now " .. roleLabel(job, role))
            return notify(src, fullName(tp) .. " is now " .. roleLabel(job, role))
        end
        return notify(src, fullName(tp) .. " already works as " .. roleLabel(tp.job.name, tp.job.role) .. " (they must /quitjob first)")
    end
    offers[target] = { job = job, role = role, by = src, byName = fullName(p), expires = os.time() + (Cfg.OfferSeconds or 60) }
    notify(target, ("%s offers you a job: %s at the %s. Type /acceptjob"):format(fullName(p), roleLabel(job, role), jobLabel(job)))
    notify(src, "Job offer sent to " .. fullName(tp))
end

-- /acceptjob
commands.accept = function(src, p)
    local o = offers[src]
    offers[src] = nil
    if not o or os.time() > o.expires then return notify(src, "You have no job offer") end
    if p.job then return notify(src, "You already have a job (/quitjob first)") end
    local boss = QBCore.Players[o.by]
    if not boss or not boss.job or boss.job.name ~= o.job or boss.job.role ~= "boss" then
        return notify(src, "That offer is no longer valid")
    end
    setJob(p.character.citizenid, o.job, o.role, boss.username)
    notify(src, ("You are now %s at the %s. Type /duty at work to start"):format(roleLabel(o.job, o.role), jobLabel(o.job)))
    notify(o.by, fullName(p) .. " accepted the job")
    QBCore.Log(("Jobs: %s hired %s (%s) as %s %s"):format(boss.username, fullName(p), p.character.citizenid, o.job, o.role))
end

-- /fire id-or-citizenid  (boss)
commands.fire = function(src, p, a)
    if not p.job or p.job.role ~= "boss" then return notify(src, "Only the boss can fire") end
    local job = p.job.name
    local citizenid
    local id = toInt(a)
    if id and spawned(id) then
        citizenid = QBCore.Players[id].character.citizenid
    elseif type(a) == "string" and a ~= "" then
        citizenid = a:upper()
    else
        return notify(src, "Usage: /fire server-id  or  /fire CITIZENID")
    end
    if citizenid == p.character.citizenid then return notify(src, "Use /quitjob to leave yourself") end
    local row = Database.Select("SELECT role FROM job_members WHERE citizenid = ? AND job = ?", { citizenid, job })[1]
    if not row then return notify(src, "Nobody with that ID works here") end
    local targetSrc = setJob(citizenid, nil)
    if targetSrc then notify(targetSrc, "You were fired from the " .. jobLabel(job)) end
    notify(src, citizenid .. " was fired")
    QBCore.Log(("Jobs: %s fired %s from %s"):format(p.username, citizenid, job))
end

-- /staff  (boss)
commands.staff = function(src, p)
    if not p.job or p.job.role ~= "boss" then return notify(src, "Only the boss can see the staff list") end
    local job = p.job.name
    local rows = Database.Select([[
        SELECT m.citizenid, m.role, c.firstname, c.lastname FROM job_members m
        LEFT JOIN characters c ON c.citizenid = m.citizenid WHERE m.job = ? ORDER BY m.role
    ]], { job })
    local lines = { jobLabel(job) .. " staff (" .. #rows .. "):" }
    for _, r in ipairs(rows) do
        local id, op = onlineByCitizenId(r.citizenid)
        local status = op and (op.onDuty and ("on duty, id " .. id) or ("online, id " .. id)) or "offline"
        lines[#lines + 1] = ("  %s %s - %s - %s - %s"):format(r.firstname or "?", r.lastname or "?",
            roleLabel(job, r.role), r.citizenid, status)
    end
    chat(src, lines)
end

-- /quitjob
commands.quit = function(src, p)
    if not p.job then return notify(src, "You don't have a job") end
    local label = jobLabel(p.job.name)
    setJob(p.character.citizenid, nil)
    notify(src, "You quit your job at the " .. label)
end

-- /badge: a new Company ID if you lost yours (only when you don't carry your own)
commands.badge = function(src, p)
    if not p.job then return notify(src, "You don't have a job") end
    for _, b in ipairs(QBCore.FindItems(src, "company_id")) do
        if type(b.info) == "table" and b.info.citizenid == p.character.citizenid then
            return notify(src, "You already have your Company ID")
        end
    end
    giveBadge(src, p, p.job.name, p.job.role)
    notify(src, "New Company ID issued (any lost one still works until you leave the job)")
end

-- /job
commands.info = function(src, p)
    if not p.job then return notify(src, "You don't have a job") end
    local r = Cfg.List[p.job.name].roles[p.job.role]
    notify(src, ("%s at the %s - $%d per %d min on duty - %s"):format(r.label, jobLabel(p.job.name),
        r.pay, Cfg.PayMinutes, p.onDuty and "ON duty" or "off duty"))
end

-- /duty
commands.duty = function(src, p, _, _, x, y, z)
    if not p.job then return notify(src, "You don't have a job") end
    if p.onDuty then
        QBCore.SetDuty(src, false)
        notify(src, "You are now off duty")
    else
        if not inArea(p.job.name, x, y, z) then return notify(src, "Go to the " .. jobLabel(p.job.name) .. " to start work") end
        QBCore.SetDuty(src, true)
        notify(src, "You are now on duty as " .. roleLabel(p.job.name, p.job.role))
    end
end

-- /uniform: the boss (or an admin) designs the work uniform for their own gender
commands.uniform = function(src, p)
    local isBoss = p.job and p.job.role == "boss"
    if not isBoss and not QBCore.IsAdmin(src) then return notify(src, "Only the boss can design the uniform") end
    local job = p.job and p.job.name or "bank"
    local row = Database.Select("SELECT components FROM job_uniforms WHERE job = ? AND gender = ?", { job, genderOf(p) })[1]
    local default = Cfg.List[job].uniform and Cfg.List[job].uniform[genderOf(p)]
    local start = row and row.components or (default and JSON.Encode(default)) or ""
    Events.CallRemote("qb-core:client:wardrobeOpen", src, { job, jobLabel(job), genderOf(p), start })
end

Events.Subscribe("qb-core:server:uniformSave", function(job, json)
    local src = Events.GetSource()
    local p = spawned(src)
    if not p or type(job) ~= "string" or not Cfg.List[job] then return end
    local isBoss = p.job and p.job.role == "boss" and p.job.name == job
    if not isBoss and not QBCore.IsAdmin(src) then return notify(src, "Only the boss can design the uniform") end

    -- keep only the clothing slots, as whole numbers
    local allowed = {}
    for _, s in ipairs(Cfg.UniformSlots or {}) do allowed[s.id] = true end
    local ok, list = pcall(JSON.Decode, json)
    local clean = {}
    for _, c in ipairs(ok and type(list) == "table" and list or {}) do
        local id, d, t = toInt(c.id), toInt(c.drawable), toInt(c.texture)
        if id and allowed[id] and d and d >= 0 and t and t >= 0 then
            clean[#clean + 1] = { id = id, drawable = d, texture = t }
        end
    end
    if #clean == 0 then return notify(src, "Nothing to save") end
    local gender = genderOf(p)
    Database.Execute("INSERT OR REPLACE INTO job_uniforms (job, gender, components, updated_by, updated_at) VALUES (?, ?, ?, ?, ?)",
        { job, gender, JSON.Encode(clean), p.username, os.time() })
    notify(src, ("%s uniform (%s) saved - staff wear it on duty"):format(jobLabel(job), gender))
    QBCore.Log(("Jobs: %s saved the %s %s uniform"):format(p.username, job, gender))

    -- staff already on duty change right away
    for id, op in pairs(QBCore.Players) do
        if op.onDuty and op.job and op.job.name == job and genderOf(op) == gender then sendUniform(id, true) end
    end
end, true)

Events.Subscribe("qb-core:server:jobCommand", function(cmd, a, b, x, y, z)
    local src = Events.GetSource()
    local p = spawned(src)
    if not p or not commands[cmd] then return end
    commands[cmd](src, p, a, b, x, y, z)
end, true)

-- on-duty clients report where they are every 30 s
Events.Subscribe("qb-core:server:jobPing", function(x, y, z)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not p.job or not p.onDuty then return end
    p.dutyInside = inArea(p.job.name, x, y, z)
    p.dutyPingAt = os.time()
end, true)

---------------------------------------------------------------------------
-- Paychecks
---------------------------------------------------------------------------

Thread.Create(function()
    while true do
        Thread.Pause(60000)
        for src, p in pairs(QBCore.Players) do
            if p.onDuty and p.job and p.spawned and Player.IsConnected(src) then
                local fresh = p.dutyPingAt and os.time() - p.dutyPingAt <= 90
                if fresh and p.dutyInside then
                    p.dutyMinutes = (p.dutyMinutes or 0) + 1
                    if p.dutyMinutes >= Cfg.PayMinutes then
                        p.dutyMinutes = 0
                        local r = Cfg.List[p.job.name].roles[p.job.role]
                        local pay = r and r.pay or 0
                        for _, hook in ipairs(QBCore.PaycheckHooks) do
                            local ok, keep = pcall(hook, src, pay, p.job.name, p.job.role)
                            if ok and type(keep) == "number" then pay = math.max(0, math.floor(keep)) end
                        end
                        if pay > 0 then
                            if QBCore.AddBank(src, pay, ("Salary - %s (%s)"):format(jobLabel(p.job.name), r.label)) then
                                notify(src, ("Paycheck: $%d paid into your bank account"):format(pay))
                            elseif QBCore.AddCash(src, pay) then
                                notify(src, ("Paycheck: $%d in cash (open a bank account to get paid there)"):format(pay))
                            end
                        end
                    end
                elseif fresh and not p.dutyInside and not p.awayWarned then
                    p.awayWarned = true
                    notify(src, "You left work - you only get paid inside the " .. jobLabel(p.job.name))
                end
                if p.dutyInside then p.awayWarned = false end
            end
        end
    end
end)
