-- Employee portal (server side): the phone's "Work" app and JobLine applications.
--   JobLine (Internet app): apply to a job at one branch -> stored + mailed to that branch's manager
--   Work app (staff only):
--     Shift      your role, branch, pay, duty status, minutes worked this shift
--     Inbox      your personal work e-mail (e.g. john.smith@branch1.bankofliberty.lc)
--     Staff      who works at your branch, their role, online / on duty
--     Applications (manager): invite to an interview, hire (sends the job offer), reject
-- Work e-mail addresses are made in server/jobs.lua (given when hired, freed when fired / quitting).

local handlers = QBCore.PhoneHandlers
local JobsCfg = QBCore.Config.Jobs
local APPLY_COOLDOWN = 300 -- seconds between two applications of one character
local lastApplied = {}     -- [citizenid] = os.time()

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function validText(s, min, max)
    if type(s) ~= "string" then return nil end
    s = trim(s)
    if #s < min or #s > max then return nil end
    return s
end
local function toInt(v) return math.floor(tonumber(v) or 0) end

local function hasBranches(job) return JobsCfg.List[job] and JobsCfg.List[job].branches == true end
local function branchName(job, branch)
    if hasBranches(job) then return QBCore.Branch(branch).name end
    return JobsCfg.List[job] and JobsCfg.List[job].label or job
end
local function roleLabel(job, role)
    local j = JobsCfg.List[job]
    return j and j.roles[role] and j.roles[role].label or tostring(role)
end

-- work e-mails of the managers (role "boss") of one job + branch
local function managerEmails(job, branch)
    local list = {}
    for _, row in ipairs(Database.Select(
        "SELECT work_email FROM job_members WHERE job = ? AND role = 'boss' AND branch = ? AND work_email IS NOT NULL",
        { job, branch })) do
        list[#list + 1] = row.work_email
    end
    return list
end

local function onlineByCitizenId(citizenid)
    for id, p in pairs(QBCore.Players) do
        if p.spawned and p.character and p.character.citizenid == citizenid then return id, p end
    end
    return nil
end

local function addressExists(address)
    return #Database.Select("SELECT 1 FROM characters WHERE email = ? COLLATE NOCASE", { address }) > 0
        or #Database.Select("SELECT 1 FROM job_members WHERE work_email = ? COLLATE NOCASE", { address }) > 0
end

---------------------------------------------------------------------------
-- JobLine: apply
---------------------------------------------------------------------------

-- what the form shows: branches (with / without a manager), positions, your own e-mail
handlers.jobInfo = function(src, player, data)
    local job = type(data.job) == "string" and JobsCfg.List[data.job]
    if not job then return nil, "Unknown job" end
    local roles = {}
    for key, r in pairs(job.roles) do
        if key ~= "boss" then roles[#roles + 1] = { key = key, label = r.label, pay = r.pay } end
    end
    table.sort(roles, function(a, b) return (a.pay or 0) > (b.pay or 0) end)
    local branches = {}
    if hasBranches(data.job) then
        for _, b in ipairs(QBConfig.Money.Branches or {}) do
            branches[#branches + 1] = { id = b.id, name = b.name, hasManager = #managerEmails(data.job, b.id) > 0 }
        end
    else
        branches[1] = { id = 0, name = job.label, hasManager = #managerEmails(data.job, 0) > 0 }
    end
    return {
        label = job.label,
        roles = roles,
        branches = branches,
        email = player.character.email,
        myJob = player.job and player.job.name or nil,
    }
end

handlers.jobApply = function(src, player, data)
    local jobKey = type(data.job) == "string" and data.job or ""
    local job = JobsCfg.List[jobKey]
    if not job then return nil, "Unknown job" end
    local role = type(data.role) == "string" and job.roles[data.role] and data.role ~= "boss" and data.role
    if not role then return nil, "Choose a position" end
    local branch = hasBranches(jobKey) and toInt(data.branch) or 0
    if hasBranches(jobKey) and QBCore.Branch(branch).id ~= branch then return nil, "Choose a branch" end
    local email = validText(data.email, 3, 80)
    if not email or not email:match("^[%w%._%-]+@[%w%.%-]+$") then return nil, "Enter a valid e-mail address" end
    local reason = validText(data.reason, 10, 1000)
    if not reason then return nil, "Tell them why you want the job (10-1000 characters)" end
    if player.job then return nil, "You already have a job (/quitjob first)" end

    local c = player.character
    local cid = c.citizenid
    if lastApplied[cid] and os.time() - lastApplied[cid] < APPLY_COOLDOWN then
        return nil, "You just applied - wait a few minutes before applying again"
    end
    local managers = managerEmails(jobKey, branch)
    if #managers == 0 then return nil, branchName(jobKey, branch) .. " has no manager right now - try another branch" end

    local name = c.firstname .. " " .. c.lastname
    local id = Database.Insert([[
        INSERT INTO job_applications (job, branch, citizenid, name, role, email, phone, username, reason, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)]],
        { jobKey, branch, cid, name, role, email, tostring(c.phone_number or ""), tostring(player.username or ""),
          reason, os.time() })

    local subject = ("Job application: %s (%s)"):format(name, job.roles[role].label)
    local body = table.concat({
        "A new job application from JobLine for " .. branchName(jobKey, branch) .. ".",
        "",
        "Name: " .. name,
        "Position: " .. job.roles[role].label,
        "Contact e-mail: " .. email,
        "Phone: " .. tostring(c.phone_number or "-"),
        "",
        "Why I want this job:",
        reason,
        "",
        "Open the Work app -> Applications to invite, hire or reject.",
    }, "\n")
    local sender = "jobline@" .. (QBCore.Config.Phone.EmailDomain or "lcmail.net")
    for _, to in ipairs(managers) do QBCore.SendMail(sender, to, subject, body) end
    lastApplied[cid] = os.time()
    QBCore.Log(("JobLine: %s applied as %s %s at branch %d (application %d)"):format(name, jobKey, role, branch, id))
    return { id = id }
end

---------------------------------------------------------------------------
-- Work app
---------------------------------------------------------------------------

local function staffOnly(player)
    if not player.job or not player.job.email then return nil, "Only for employees - find a job on JobLine" end
    return true
end

handlers.workInfo = function(src, player)
    if not player.job then return { hasJob = false } end
    local j = player.job
    local r = JobsCfg.List[j.name] and JobsCfg.List[j.name].roles[j.role] or {}
    local unread = j.email and Database.Select(
        "SELECT COUNT(*) AS n FROM phone_mails WHERE receiver = ? AND is_read = 0", { j.email:lower() })[1] or nil
    local newApps = 0
    if j.role == "boss" then
        local row = Database.Select("SELECT COUNT(*) AS n FROM job_applications WHERE job = ? AND branch = ? AND status = 'new'",
            { j.name, j.branch or 0 })[1]
        newApps = row and tonumber(row.n) or 0
    end
    return {
        hasJob = true,
        company = JobsCfg.List[j.name] and JobsCfg.List[j.name].label or j.name,
        branch = branchName(j.name, j.branch or 0),
        role = roleLabel(j.name, j.role),
        isBoss = j.role == "boss",
        pay = r.pay or 0,
        payMinutes = JobsCfg.PayMinutes,
        onDuty = player.onDuty == true,
        dutySince = player.onDuty and player.dutySince or nil,
        shiftMinutes = player.onDuty and (player.shiftMinutes or 0) or 0,
        email = j.email,
        unread = unread and tonumber(unread.n) or 0,
        newApps = newApps,
        now = os.time(),
    }
end

handlers.workMails = function(src, player)
    local ok, err = staffOnly(player)
    if not ok then return nil, err end
    return { email = player.job.email, list = Database.Select(
        "SELECT id, sender, subject, is_read, created_at FROM phone_mails WHERE receiver = ? ORDER BY id DESC LIMIT 100",
        { player.job.email:lower() }) }
end

handlers.workRead = function(src, player, data)
    local ok, err = staffOnly(player)
    if not ok then return nil, err end
    local id = toInt(data.id)
    local rows = Database.Select("SELECT * FROM phone_mails WHERE id = ? AND receiver = ?", { id, player.job.email:lower() })
    if not rows[1] then return nil, "Mail not found" end
    Database.Execute("UPDATE phone_mails SET is_read = 1 WHERE id = ?", { id })
    return rows[1]
end

handlers.workDelete = function(src, player, data)
    local ok, err = staffOnly(player)
    if not ok then return nil, err end
    Database.Execute("DELETE FROM phone_mails WHERE id = ? AND receiver = ?", { toInt(data.id), player.job.email:lower() })
    return {}
end

handlers.workSend = function(src, player, data)
    local ok, err = staffOnly(player)
    if not ok then return nil, err end
    local to = validText(data.to, 3, 80)
    if not to or not to:match("^[%w%._%-]+@[%w%.%-]+$") then return nil, "Invalid e-mail address" end
    local subject = validText(data.subject, 1, 80)
    if not subject then return nil, "Subject must be 1-80 characters" end
    local body = validText(data.body or "", 1, 2000)
    if not body then return nil, "Write something (at most 2000 characters)" end
    if not addressExists(to) then return nil, "This e-mail address does not exist" end
    return { id = QBCore.SendMail(player.job.email, to, subject, body) }
end

handlers.workStaff = function(src, player)
    local ok, err = staffOnly(player)
    if not ok then return nil, err end
    local j = player.job
    local list = {}
    for _, row in ipairs(Database.Select([[
        SELECT m.citizenid, m.role, m.work_email, c.firstname, c.lastname
        FROM job_members m JOIN characters c ON c.citizenid = m.citizenid
        WHERE m.job = ? AND m.branch = ?]], { j.name, j.branch or 0 })) do
        local id, op = onlineByCitizenId(row.citizenid)
        list[#list + 1] = {
            name = row.firstname .. " " .. row.lastname,
            role = roleLabel(j.name, row.role),
            isBoss = row.role == "boss",
            email = row.work_email,
            online = id ~= nil,
            onDuty = op and op.onDuty == true or false,
            id = id,
        }
    end
    table.sort(list, function(a, b)
        if a.isBoss ~= b.isBoss then return a.isBoss end
        if a.onDuty ~= b.onDuty then return a.onDuty end
        return a.name < b.name
    end)
    return { branch = branchName(j.name, j.branch or 0), list = list }
end

local function bossOnly(player)
    if not player.job or player.job.role ~= "boss" then return nil, "Only the manager can see applications" end
    return true
end

handlers.workApps = function(src, player)
    local ok, err = bossOnly(player)
    if not ok then return nil, err end
    local list = Database.Select([[
        SELECT id, name, role, status, created_at FROM job_applications
        WHERE job = ? AND branch = ? ORDER BY (status = 'new') DESC, id DESC LIMIT 50]],
        { player.job.name, player.job.branch or 0 })
    for _, a in ipairs(list) do a.roleLabel = roleLabel(player.job.name, a.role) end
    return { list = list }
end

local function loadApp(player, id)
    local a = Database.Select("SELECT * FROM job_applications WHERE id = ? AND job = ? AND branch = ?",
        { toInt(id), player.job.name, player.job.branch or 0 })[1]
    return a
end

handlers.workApp = function(src, player, data)
    local ok, err = bossOnly(player)
    if not ok then return nil, err end
    local a = loadApp(player, data.id)
    if not a then return nil, "Application not found" end
    a.roleLabel = roleLabel(player.job.name, a.role)
    a.online = onlineByCitizenId(a.citizenid) ~= nil
    return a
end

-- invite / hire / reject. note = optional text from the manager, added to the mail
handlers.workAppAction = function(src, player, data)
    local ok, err = bossOnly(player)
    if not ok then return nil, err end
    local a = loadApp(player, data.id)
    if not a then return nil, "Application not found" end
    local note = validText(data.note or "", 0, 500) or ""
    local j = player.job
    local place = branchName(j.name, j.branch or 0)
    local from = j.email
    local action = data.action

    if action == "invite" then
        QBCore.SendMail(from, a.email, "Interview invitation - " .. place, table.concat({
            "Hello " .. a.name .. ",",
            "",
            "thank you for applying as " .. roleLabel(j.name, a.role) .. ".",
            "We would like to meet you for an interview at the " .. place .. ".",
            "Come to the bank and ask for the manager - you will be taken to the interview room.",
            note ~= "" and ("\n" .. note) or "",
            "",
            "Reply to this mail to arrange a time.",
        }, "\n"))
        Database.Execute("UPDATE job_applications SET status = 'invited' WHERE id = ?", { a.id })
        return { status = "invited", message = "Interview invitation sent" }

    elseif action == "hire" then
        local target = onlineByCitizenId(a.citizenid)
        if not target then return nil, a.name .. " is not online - they must be in the city to accept the offer" end
        local hire = QBCore.JobCommands and QBCore.JobCommands.hire
        if not hire then return nil, "Hiring is not available" end
        hire(src, player, tostring(target), a.role) -- same rules as /hire (limits, already employed...)
        Database.Execute("UPDATE job_applications SET status = 'offered' WHERE id = ?", { a.id })
        return { status = "offered", message = "Job offer sent - " .. a.name .. " must type /acceptjob within a minute" }

    elseif action == "reject" then
        QBCore.SendMail(from, a.email, "Your application - " .. place, table.concat({
            "Hello " .. a.name .. ",",
            "",
            "thank you for applying as " .. roleLabel(j.name, a.role) .. ". Unfortunately we can't offer you the job right now.",
            note ~= "" and ("\n" .. note) or "",
        }, "\n"))
        Database.Execute("UPDATE job_applications SET status = 'rejected' WHERE id = ?", { a.id })
        return { status = "rejected", message = "Application rejected - " .. a.name .. " got a mail" }
    end
    return nil, "Unknown action"
end
