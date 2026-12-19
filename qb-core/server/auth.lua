-- Account signup / login (server side). The client never decides if a login is valid.

QBCore.Players = {} -- [serverID] = { userId = n, username = "..." } for logged-in players

local failedAttempts = {} -- [serverID] = number of wrong passwords
local Auth = QBCore.Config.Auth

-- action: "login" (logged in), "signedUp" (account created, go to Login tab) or "error"
local function reply(src, action, message)
    Events.CallRemote("qb-core:client:authResult", src, { action, message })
end

local function validUsername(u)
    return type(u) == "string"
        and #u >= Auth.UsernameMin and #u <= Auth.UsernameMax
        and u:match("^[%w_]+$") ~= nil
end

local function validPassword(p)
    return type(p) == "string" and #p >= Auth.PasswordMin and #p <= Auth.PasswordMax
end

local function isAccountOnline(userId)
    for _, data in pairs(QBCore.Players) do
        if data.userId == userId then return true end
    end
    return false
end

local function finishLogin(src, userId, username)
    QBCore.Players[src] = { userId = userId, username = username }
    failedAttempts[src] = nil
    Database.Execute("UPDATE users SET last_login = ? WHERE id = ?", { os.time(), userId })
    QBCore.Log(username .. " logged in (server id " .. src .. ", account #" .. userId .. ")")
    reply(src, "login", "Welcome, " .. username .. "!")
    -- Other scripts/steps can hook into this
    Events.Call("qb-core:server:playerLoggedIn", { src, userId, username })
end

-- Common checks for both requests; returns false if the request must be ignored
local function precheck(src, username, password)
    if QBCore.Players[src] then return false end -- already logged in
    if not QBCore.DB.Connected then
        reply(src, "error", "Database is offline, try again later.")
        return false
    end
    if not validUsername(username) then
        reply(src, "error", ("Username must be %d-%d letters, numbers or _"):format(Auth.UsernameMin, Auth.UsernameMax))
        return false
    end
    if not validPassword(password) then
        reply(src, "error", ("Password must be %d-%d characters"):format(Auth.PasswordMin, Auth.PasswordMax))
        return false
    end
    return true
end

Events.Subscribe("qb-core:server:signup", function(username, password)
    local src = Events.GetSource()
    if not precheck(src, username, password) then return end

    local existing = Database.Select("SELECT id FROM users WHERE username = ?", { username })
    if #existing > 0 then
        reply(src, "error", "That username is already taken.")
        return
    end

    local salt = QBCore.GenerateSalt(16)
    local hash = QBCore.HashPassword(password, salt)
    local userId = Database.Insert(
        "INSERT INTO users (username, password_hash, salt, created_at) VALUES (?, ?, ?, ?)",
        { username, hash, salt, os.time() }
    )

    QBCore.Log("New account created: " .. username .. " (#" .. tostring(userId) .. ")")
    reply(src, "signedUp", "Account created! You can now log in.")
end, true)

Events.Subscribe("qb-core:server:login", function(username, password)
    local src = Events.GetSource()
    if not precheck(src, username, password) then return end

    local rows = Database.Select("SELECT id, username, password_hash, salt FROM users WHERE username = ?", { username })
    local user = rows[1]

    if not user or QBCore.HashPassword(password, user.salt) ~= user.password_hash then
        failedAttempts[src] = (failedAttempts[src] or 0) + 1
        QBCore.Debug("Failed login for '" .. username .. "' from server id " .. src .. " (" .. failedAttempts[src] .. ")")
        if failedAttempts[src] >= Auth.MaxFailedAttempts then
            Player.Kick(src, "Too many failed login attempts")
            return
        end
        reply(src, "error", "Wrong username or password.")
        return
    end

    if isAccountOnline(user.id) then
        reply(src, "error", "This account is already logged in.")
        return
    end

    finishLogin(src, user.id, user.username)
end, true)

Events.Subscribe("playerDisconnect", function(id, name, reason)
    QBCore.Players[id] = nil
    failedAttempts[id] = nil
end)
