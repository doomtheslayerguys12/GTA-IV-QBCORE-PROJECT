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

-- Jobs with branches (the bank): staff belong to one branch. Others always use branch 0.
local function hasBranches(job) return Cfg.List[job] and Cfg.List[job].branches == true end

-- "Bank of Liberty - Branch 2" for the bank, the plain job label otherwise
local function placeLabel(job, branch)
    if hasBranches(job) then return QBCore.Branch(branch).name or jobLabel(job) end
    return jobLabel(job)
end

---------------------------------------------------------------------------
-- Company ID badges: given when hired, taken back when fired / quitting.
-- Holding a badge whose owner still works there opens that workplace's staff-only doors
-- (so a stolen badge works too, until its owner is fired).
---------------------------------------------------------------------------

local employed = {} -- [citizenid] = { job, branch }
if QBCore.DB.Connected then
    for _, r in ipairs(Database.Select("SELECT citizenid, job, branch FROM job_members", {})) do
        employed[r.citizenid] = { job = r.job, branch = tonumber(r.branch) or 0 }
    end
end

local function giveBadge(src, p, job, role, branch)
    branch = branch or 0
    local ok = QBCore.AddItem(src, "company_id", 1, {
        job = job, company = placeLabel(job, branch), role = roleLabel(job, role), branch = branch,
        name = p.character.firstname .. " " .. p.character.lastname, citizenid = p.character.citizenid,
    })
    if not ok then notify(src, "Your pockets are full - get your Company ID later with /badge") end
end

local function removeOwnBadges(src, citizenid)
    QBCore.RemoveItemsWhere(src, "company_id", function(info) return info.citizenid == citizenid end)
end

-- [job] = branch number the badges you carry open (a badge only works at its own branch)
local function accessFor(src)
    local access = {}
    for _, b in ipairs(QBCore.FindItems(src, "company_id")) do
        local info = type(b.info) == "table" and b.info or {}
        local e = info.citizenid and employed[info.citizenid]
        local branch = tonumber(info.branch) or 0
        if info.job and e and e.job == info.job and e.branch == branch then access[info.job] = branch end
    end
    return access
end

-- Everyone gets the list of badge holders per workplace and branch ("bank@2"): a customer standing
-- next to one may walk through the staff-only doors with them (escort)
local lastAccess = {}
local accessOf = {} -- [src] = { bank = 2 }
local function broadcastStaff()
    local byJob = {}
    for id, access in pairs(accessOf) do
        for job, branch in pairs(access) do
            local key = job .. "@" .. tostring(branch)
            byJob[key] = byJob[key] or {}
            table.insert(byJob[key], id)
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

-- does the player carry a valid badge for this job (and branch, if given)?
function QBCore.HasStaffAccess(src, job, branch)
    local b = accessFor(src)[job]
    if b == nil then return false end
    return branch == nil or b == branch
end

-- inside the workplace? For a job with branches: inside the given branch's copy of the building
local function inArea(job, x, y, z, branch)
    local j = Cfg.List[job]
    if not j or not j.area then return true end
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return false end
    if hasBranches(job) then
        local b, vz = QBCore.ToVirtual(x, y, z)
        if b ~= (branch or 0) then return false end
        z = vz
    end
    local a = j.area
    return x >= a.min.x and x <= a.max.x and y >= a.min.y and y <= a.max.y and z >= a.min.z and z <= a.max.z
end

-- tell the player's client its job (for the duty ping)
local function sendJob(src)
    local p = QBCore.Players[src]
    if not p or not Player.IsConnected(src) then return end
    local data = p.job and { job = p.job.name, role = p.job.role, label = roleLabel(p.job.name, p.job.role),
                             company = placeLabel(p.job.name, p.job.branch), branch = p.job.branch or 0,
                             onDuty = p.onDuty == true } or {}
    Events.CallRemote("qb-core:client:job", src, { JSON.Encode(data) })
end

---------------------------------------------------------------------------
-- Load / save
---------------------------------------------------------------------------

local newWorkEmail -- (defined below, at "Work e-mail")

local function loadJob(src)
    local p = QBCore.Players[src]
    if not p or not p.character then return end
    local row = Database.Select("SELECT job, role, branch, work_email FROM job_members WHERE citizenid = ?", { p.character.citizenid })[1]
    if row and Cfg.List[row.job] and Cfg.List[row.job].roles[row.role] then
        p.job = { name = row.job, role = row.role, branch = tonumber(row.branch) or 0, email = row.work_email }
        if not p.job.email then -- hired before work e-mails existed
            p.job.email = newWorkEmail(p.character.citizenid, row.job, p.job.branch)
            Database.Execute("UPDATE job_members SET work_email = ? WHERE citizenid = ?", { p.job.email, p.character.citizenid })
        end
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

---------------------------------------------------------------------------
-- Work e-mail: every employee gets a personal one per job and branch, e.g.
-- john.smith@algonquin.bankofliberty.lc / john.smith@branch1.bankofliberty.lc
---------------------------------------------------------------------------

local function emailTaken(address)
    return #Database.Select("SELECT 1 FROM job_members WHERE work_email = ? COLLATE NOCASE", { address }) > 0
        or #Database.Select("SELECT 1 FROM characters WHERE email = ? COLLATE NOCASE", { address }) > 0
end

newWorkEmail = function(citizenid, job, branch)
    local c = Database.Select("SELECT firstname, lastname FROM characters WHERE citizenid = ?", { citizenid })[1]
    local base = c and (c.firstname .. "." .. c.lastname):lower():gsub("[^%w%.]", "") or citizenid:lower()
    local j = Cfg.List[job] or {}
    local domain = j.mailDomain or (job .. ".lc")
    if hasBranches(job) then domain = ((branch or 0) == 0 and "algonquin" or ("branch" .. branch)) .. "." .. domain end
    local candidate = base .. "@" .. domain
    local n = 1
    while emailTaken(candidate) do
        n = n + 1
        candidate = base .. n .. "@" .. domain
    end
    return candidate
end

-- job = nil removes it
local function setJob(citizenid, job, role, by, branch)
    branch = (job and hasBranches(job)) and (branch or 0) or 0
    if job then
        -- same job and branch (only the role changes): keep the address and the mails in it
        local old = Database.Select("SELECT job, branch, work_email FROM job_members WHERE citizenid = ?", { citizenid })[1]
        local email = (old and old.job == job and (tonumber(old.branch) or 0) == branch and old.work_email)
            or newWorkEmail(citizenid, job, branch)
        Database.Execute([[
            INSERT OR REPLACE INTO job_members (citizenid, job, role, hired_by, hired_at, branch, work_email)
            VALUES (?, ?, ?, ?, ?, ?, ?)
        ]], { citizenid, job, role, by or "", os.time(), branch, email })
    else
        Database.Execute("DELETE FROM job_members WHERE citizenid = ?", { citizenid })
    end
    employed[citizenid] = job and { job = job, branch = branch } or nil
    local src, p = onlineByCitizenId(citizenid)
    if p then
        -- was working: own clothes back (the uniform belonged to the old job)
        if p.onDuty and QBCore.SendUniform then QBCore.SendUniform(src, false) end
        p.job = job and { name = job, role = role, branch = branch,
            email = Database.Select("SELECT work_email FROM job_members WHERE citizenid = ?", { citizenid })[1].work_email } or nil
        p.onDuty = false
        p.dutyMinutes = 0
        -- swap the badge for one with the new role (or just take it back)
        removeOwnBadges(src, citizenid)
        if job then giveBadge(src, p, job, role, branch) end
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

-- name, role, branch (branch 0 for jobs without branches)
function QBCore.GetJob(src)
    local p = QBCore.Players[src]
    return p and p.job and p.job.name, p and p.job and p.job.role, p and p.job and (p.job.branch or 0)
end

QBCore.JobPlaceLabel = placeLabel
QBCore.JobRoleLabel = roleLabel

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
        local g = genderOf(p)
        local j = Cfg.List[p.job.name] or {}
        local function saved(key)
            local row = Database.Select("SELECT components FROM job_uniforms WHERE job = ? AND gender = ?", { key, g })[1]
            return row and row.components or nil
        end
        -- most specific first: a saved design for this role (/uniform security), the role's config default,
        -- then the job's saved design (/uniform), then the job's config default
        local roleDefault = j.roleUniforms and j.roleUniforms[p.job.role] and j.roleUniforms[p.job.role][g]
        local jobDefault = j.uniform and j.uniform[g]
        local components = saved(p.job.name .. ":" .. p.job.role)
            or (roleDefault and JSON.Encode(roleDefault))
            or saved(p.job.name)
            or (jobDefault and JSON.Encode(jobDefault))
        if components then
            Events.CallRemote("qb-core:client:uniform", src, { components })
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
        p.dutySince = os.time()   -- Work app: shift info
        p.shiftMinutes = 0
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
QBCore.JobCommands = commands -- server/portal.lua hires from the Work app with the same rules as /hire

-- /setbankboss id  (admin, standing inside the bank branch it's for)
commands.setboss = function(src, p, a, _, x, y, z)
    if not QBCore.IsAdmin(src) then return notify(src, "You are not allowed to do that") end
    local job = "bank"
    local target = toInt(a)
    local tp = target and spawned(target)
    if not tp then return notify(src, "Usage: /setbankboss server-id (the player must be online)") end
    local where = QBCore.BranchAt(x, y, z)
    if not where then return notify(src, "Stand inside the bank branch the boss is for, then use /setbankboss") end
    local branch = where.id
    -- only one boss per branch: the old one loses the job
    for _, row in ipairs(Database.Select("SELECT citizenid FROM job_members WHERE job = ? AND role = 'boss' AND branch = ?",
            { job, branch })) do
        if row.citizenid ~= tp.character.citizenid then
            local oldSrc = setJob(row.citizenid, nil)
            if oldSrc then notify(oldSrc, "You are no longer the " .. roleLabel(job, "boss")) end
        end
    end
    setJob(tp.character.citizenid, job, "boss", p.username, branch)
    notify(target, "You are now the " .. roleLabel(job, "boss") .. " of the " .. placeLabel(job, branch))
    if target ~= src then notify(src, fullName(tp) .. " is now the " .. roleLabel(job, "boss") .. " of the " .. placeLabel(job, branch)) end
    QBCore.Log(("Jobs: %s made %s (%s) the %s boss of branch %d"):format(p.username, fullName(tp), tp.character.citizenid, job, branch))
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
    local branch = p.job.branch or 0
    -- some roles have a limit per branch (e.g. 2 security guards)
    local max = roles[role].max
    if max and not (tp.job and tp.job.name == job and tp.job.role == role and (tp.job.branch or 0) == branch) then
        local n = Database.Select("SELECT COUNT(*) AS n FROM job_members WHERE job = ? AND role = ? AND branch = ?",
            { job, role, branch })[1]
        if n and (tonumber(n.n) or 0) >= max then
            return notify(src, ("This branch already has %d %s - fire one first"):format(max, roleLabel(job, role)))
        end
    end
    if tp.job then
        if tp.job.name == job and (tp.job.branch or 0) == branch then
            -- already staff here: change role directly
            setJob(tp.character.citizenid, job, role, p.username, branch)
            notify(target, "Your role is now " .. roleLabel(job, role))
            return notify(src, fullName(tp) .. " is now " .. roleLabel(job, role))
        end
        return notify(src, fullName(tp) .. " already works as " .. roleLabel(tp.job.name, tp.job.role) .. " at the "
            .. placeLabel(tp.job.name, tp.job.branch) .. " (they must /quitjob first)")
    end
    offers[target] = { job = job, role = role, branch = branch, by = src, byName = fullName(p),
                       expires = os.time() + (Cfg.OfferSeconds or 60) }
    notify(target, ("%s offers you a job: %s at the %s. Type /acceptjob"):format(fullName(p), roleLabel(job, role), placeLabel(job, branch)))
    notify(src, "Job offer sent to " .. fullName(tp))
end

-- /acceptjob
commands.accept = function(src, p)
    local o = offers[src]
    offers[src] = nil
    if not o or os.time() > o.expires then return notify(src, "You have no job offer") end
    if p.job then return notify(src, "You already have a job (/quitjob first)") end
    local boss = QBCore.Players[o.by]
    if not boss or not boss.job or boss.job.name ~= o.job or boss.job.role ~= "boss" or (boss.job.branch or 0) ~= (o.branch or 0) then
        return notify(src, "That offer is no longer valid")
    end
    -- the limit may have been reached while the offer was open
    local r = Cfg.List[o.job].roles[o.role]
    if r and r.max then
        local n = Database.Select("SELECT COUNT(*) AS n FROM job_members WHERE job = ? AND role = ? AND branch = ?",
            { o.job, o.role, o.branch or 0 })[1]
        if n and (tonumber(n.n) or 0) >= r.max then return notify(src, "That position has been filled") end
    end
    setJob(p.character.citizenid, o.job, o.role, boss.username, o.branch)
    if r and r.onHireDuty then
        -- straight to work: on duty, in uniform
        QBCore.SetDuty(src, true)
        notify(src, ("You are now %s at the %s - you're on duty and in uniform (/duty to go off duty)"):format(
            roleLabel(o.job, o.role), placeLabel(o.job, o.branch)))
    else
        notify(src, ("You are now %s at the %s. Type /duty at work to start"):format(roleLabel(o.job, o.role), placeLabel(o.job, o.branch)))
    end
    notify(o.by, fullName(p) .. " accepted the job")
    QBCore.Log(("Jobs: %s hired %s (%s) as %s %s at branch %d"):format(boss.username, fullName(p), p.character.citizenid,
        o.job, o.role, o.branch or 0))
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
    local row = Database.Select("SELECT role FROM job_members WHERE citizenid = ? AND job = ? AND branch = ?",
        { citizenid, job, p.job.branch or 0 })[1]
    if not row then return notify(src, "Nobody with that ID works at your branch") end
    local targetSrc = setJob(citizenid, nil)
    if targetSrc then notify(targetSrc, "You were fired from the " .. jobLabel(job)) end
    notify(src, citizenid .. " was fired")
    QBCore.Log(("Jobs: %s fired %s from %s"):format(p.username, citizenid, job))
end

-- /staff  (boss)
commands.staff = function(src, p)
    if not p.job or p.job.role ~= "boss" then return notify(src, "Only the boss can see the staff list") end
    local job = p.job.name
    local branch = p.job.branch or 0
    local rows = Database.Select([[
        SELECT m.citizenid, m.role, c.firstname, c.lastname FROM job_members m
        LEFT JOIN characters c ON c.citizenid = m.citizenid WHERE m.job = ? AND m.branch = ? ORDER BY m.role
    ]], { job, branch })
    local lines = { placeLabel(job, branch) .. " staff (" .. #rows .. "):" }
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
    local label = placeLabel(p.job.name, p.job.branch)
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
    giveBadge(src, p, p.job.name, p.job.role, p.job.branch)
    notify(src, "New Company ID issued (any lost one still works until you leave the job)")
end

-- /job
commands.info = function(src, p)
    if not p.job then return notify(src, "You don't have a job") end
    local r = Cfg.List[p.job.name].roles[p.job.role]
    notify(src, ("%s at the %s - $%d per %d min on duty - %s"):format(r.label, placeLabel(p.job.name, p.job.branch),
        r.pay, Cfg.PayMinutes, p.onDuty and "ON duty" or "off duty"))
end

-- /duty
commands.duty = function(src, p, _, _, x, y, z)
    if not p.job then return notify(src, "You don't have a job") end
    if p.onDuty then
        QBCore.SetDuty(src, false)
        notify(src, "You are now off duty")
    else
        if not inArea(p.job.name, x, y, z, p.job.branch) then
            return notify(src, "Go to the " .. placeLabel(p.job.name, p.job.branch) .. " to start work")
        end
        QBCore.SetDuty(src, true)
        notify(src, "You are now on duty as " .. roleLabel(p.job.name, p.job.role))
    end
end

-- /uniform: the boss (or an admin) designs the work uniform for their own gender
-- a uniform key: "bank" (everyone) or "bank:security" (one role only); nil if it's not valid
local function uniformKey(job, role)
    if not Cfg.List[job] then return nil end
    if not role or role == "" then return job end
    if not Cfg.List[job].roles[role] then return nil end
    return job .. ":" .. role
end

-- /uniform [role]: the boss (or an admin) designs the work uniform for their own gender;
-- with a role (e.g. /uniform security) only that role wears it
commands.uniform = function(src, p, a)
    local isBoss = p.job and p.job.role == "boss"
    if not isBoss and not QBCore.IsAdmin(src) then return notify(src, "Only the boss can design the uniform") end
    local job = p.job and p.job.name or "bank"
    local role = type(a) == "string" and a:lower() or ""
    local key = uniformKey(job, role)
    if not key then
        local names = {}
        for k in pairs(Cfg.List[job].roles) do names[#names + 1] = k end
        table.sort(names)
        return notify(src, "Usage: /uniform  or  /uniform role   (roles: " .. table.concat(names, ", ") .. ")")
    end
    local g = genderOf(p)
    local row = Database.Select("SELECT components FROM job_uniforms WHERE job = ? AND gender = ?", { key, g })[1]
    local j = Cfg.List[job]
    local default = (role ~= "" and j.roleUniforms and j.roleUniforms[role] and j.roleUniforms[role][g])
        or (j.uniform and j.uniform[g])
    -- a role without its own design yet starts from the normal staff uniform
    local base = role ~= "" and Database.Select("SELECT components FROM job_uniforms WHERE job = ? AND gender = ?", { job, g })[1]
    local start = (row and row.components) or (base and base.components) or (default and JSON.Encode(default)) or ""
    local label = jobLabel(job) .. (role ~= "" and (" - " .. roleLabel(job, role)) or "")
    Events.CallRemote("qb-core:client:wardrobeOpen", src, { key, label, g, start })
end

Events.Subscribe("qb-core:server:uniformSave", function(key, json)
    local src = Events.GetSource()
    local p = spawned(src)
    if not p or type(key) ~= "string" then return end
    local job, role = key:match("^([^:]+):?(.*)$")
    if not job or not uniformKey(job, role) then return end
    local isBoss = p.job and p.job.role == "boss" and p.job.name == job
    if not isBoss and not QBCore.IsAdmin(src) then return notify(src, "Only the boss can design the uniform") end

    -- keep only the clothing slots, as whole numbers
    local allowed = {}
    for _, s in ipairs(Cfg.UniformSlots or {}) do allowed[s.id] = true end
    local ok, list = pcall(JSON.Decode, json)
    if not ok or type(list) ~= "table" then list = {} end
    -- a ped uniform: { model = "...", components = { ... } } - the model must be one of Cfg.UniformPeds
    local model = nil
    if type(list.model) == "string" then
        for _, pd in ipairs(Cfg.UniformPeds or {}) do
            if pd.model:lower() == list.model:lower() then model = pd.model end
        end
        if not model then return notify(src, "That ped can't be used for a uniform") end
    end
    if type(list.components) == "table" then list = list.components end
    local clean = {}
    for _, c in ipairs(list) do
        local id, d, t = toInt(c.id), toInt(c.drawable), toInt(c.texture)
        if id and allowed[id] and d and d >= 0 and t and t >= 0 then
            clean[#clean + 1] = { id = id, drawable = d, texture = t }
        end
    end
    if #clean == 0 then return notify(src, "Nothing to save") end
    local gender = genderOf(p)
    local stored = model and { model = model, components = clean } or clean
    Database.Execute("INSERT OR REPLACE INTO job_uniforms (job, gender, components, updated_by, updated_at) VALUES (?, ?, ?, ?, ?)",
        { key, gender, JSON.Encode(stored), p.username, os.time() })
    local who = role ~= "" and roleLabel(job, role) or "staff"
    notify(src, ("%s uniform for %s (%s)%s saved - they wear it on duty"):format(jobLabel(job), who, gender,
        model and (" as " .. model) or ""))
    QBCore.Log(("Jobs: %s saved the %s uniform (%s)"):format(p.username, key, gender))

    -- people already on duty change right away
    for id, op in pairs(QBCore.Players) do
        if op.onDuty and op.job and op.job.name == job and genderOf(op) == gender
                and (role == "" or op.job.role == role) then
            sendUniform(id, true)
        end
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
    p.dutyInside = inArea(p.job.name, x, y, z, p.job.branch)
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
                    p.shiftMinutes = (p.shiftMinutes or 0) + 1 -- worked (inside) this shift
                    if p.dutyMinutes >= Cfg.PayMinutes then
                        p.dutyMinutes = 0
                        local r = Cfg.List[p.job.name].roles[p.job.role]
                        local pay = r and r.pay or 0
                        for _, hook in ipairs(QBCore.PaycheckHooks) do
                            local ok, keep = pcall(hook, src, pay, p.job.name, p.job.role)
                            if ok and type(keep) == "number" then pay = math.max(0, math.floor(keep)) end
                        end
                        if pay > 0 then
                            if QBCore.AddBank(src, pay, ("Salary - %s (%s)"):format(placeLabel(p.job.name, p.job.branch), r.label)) then
                                notify(src, ("Paycheck: $%d paid into your bank account"):format(pay))
                            elseif QBCore.AddCash(src, pay) then
                                notify(src, ("Paycheck: $%d in cash (open a bank account to get paid there)"):format(pay))
                            end
                        end
                    end
                elseif fresh and not p.dutyInside and not p.awayWarned then
                    p.awayWarned = true
                    notify(src, "You left work - you only get paid inside the " .. placeLabel(p.job.name, p.job.branch))
                end
                if p.dutyInside then p.awayWarned = false end
            end
        end
    end
end)
