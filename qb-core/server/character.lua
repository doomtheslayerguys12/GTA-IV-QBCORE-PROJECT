-- Characters (server side): load after login, validate + save from the creator.

local Cfg = QBCore.Config.Characters

local function toInt(v)
    v = tonumber(v)
    if not v then return nil end
    return math.floor(v)
end

local function inRange(v, min, max)
    return v ~= nil and v >= min and v <= max
end

local function isAllowedModel(gender, model)
    for _, m in ipairs(Cfg.Models[gender] or {}) do
        if m == model then return true end
    end
    return false
end

-- Unique id like "QBX12345" (QBCore-style citizen id)
local function generateCitizenId()
    local letters = "ABCDEFGHJKLMNPQRSTUVWXYZ"
    while true do
        local id = ""
        for _ = 1, 3 do
            local i = math.random(1, #letters)
            id = id .. letters:sub(i, i)
        end
        id = id .. string.format("%05d", math.random(0, 99999))
        if #Database.Select("SELECT id FROM characters WHERE citizenid = ?", { id }) == 0 then
            return id
        end
    end
end

-- Only keep numbers we expect; never trust tables sent by a client
local function sanitizeAppearance(a)
    if type(a) ~= "table" then return nil end
    local out = { components = {}, props = {} }
    local seen = {}

    for _, c in ipairs(type(a.components) == "table" and a.components or {}) do
        if type(c) == "table" then
            local id, d, t = toInt(c.id), toInt(c.drawable), toInt(c.texture)
            if inRange(id, 0, 10) and not seen[id] and inRange(d, 0, 63) and inRange(t, 0, 31) then
                seen[id] = true
                out.components[#out.components + 1] = { id = id, drawable = d, texture = t }
            end
        end
    end

    seen = {}
    for _, p in ipairs(type(a.props) == "table" and a.props or {}) do
        if type(p) == "table" then
            local id, prop, t = toInt(p.id), toInt(p.prop), toInt(p.texture)
            if inRange(id, 0, 10) and not seen[id] and inRange(prop, -1, 7) and inRange(t, 0, 31) then
                seen[id] = true
                out.props[#out.props + 1] = { id = id, prop = prop, texture = t }
            end
        end
    end

    return out
end

-- Must be exactly one of Config.Characters.Nationalities
local function validNationality(n)
    if type(n) ~= "string" then return false end
    for _, c in ipairs(Cfg.Nationalities or {}) do
        if c == n then return true end
    end
    return false
end
QBCore.ValidNationality = validNationality

local function validName(n)
    return type(n) == "string"
        and #n >= Cfg.NameMin and #n <= Cfg.NameMax
        and n:match("^[A-Za-z][A-Za-z'%-]*$") ~= nil
end

local function capitalize(n)
    return n:sub(1, 1):upper() .. n:sub(2)
end

local function validBirthdate(s)
    if type(s) ~= "string" then return false end
    local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    return inRange(y, Cfg.BirthYearMin, Cfg.BirthYearMax) and inRange(m, 1, 12) and inRange(d, 1, 31)
end

-- DB row -> table sent to the client
local function rowToCharacter(row)
    return {
        id = row.id,
        citizenid = row.citizenid,
        firstname = row.firstname,
        lastname = row.lastname,
        birthdate = row.birthdate,
        gender = row.gender,
        nationality = row.nationality,
        model = row.model,
        appearance = JSON.Decode(row.appearance) or { components = {}, props = {} },
        phone_number = row.phone_number,
        email = row.email,
        lastLocation = row.last_x and {
            x = row.last_x, y = row.last_y, z = row.last_z, heading = row.last_heading or 0.0,
        } or nil,
    }
end

local function loadCharacter(src, character)
    QBCore.Players[src].character = character
    QBCore.Log(QBCore.Players[src].username .. " is playing as " .. character.firstname .. " " .. character.lastname
        .. " (" .. character.citizenid .. ")")
    Events.CallRemote("qb-core:client:loadCharacter", src, { character })
    Events.Call("qb-core:server:characterLoaded", { src, character })
end

-- Right after login: load the character, or open the creator if there is none
Events.Subscribe("qb-core:server:playerLoggedIn", function(src, userId)
    Thread.Create(function()
        -- make sure the player is alone in their private session before showing anything
        QBCore.MovePlayerToSession(src, QBCore.PrivateSession(src))
        if not Player.IsConnected(src) or not QBCore.Players[src] then return end

        local rows = Database.Select("SELECT * FROM characters WHERE user_id = ? ORDER BY id LIMIT 1", { userId })
        if rows[1] then
            loadCharacter(src, rowToCharacter(rows[1]))
        else
            Events.CallRemote("qb-core:client:openCreator", src, {})
        end
    end)
end)

local function creatorError(src, message)
    Events.CallRemote("qb-core:client:creatorError", src, { message })
end

Events.Subscribe("qb-core:server:createCharacter", function(info, appearance)
    local src = Events.GetSource()
    local player = QBCore.Players[src]
    if not player or player.character then return end -- must be logged in, without a loaded character

    if type(info) ~= "table" then return end
    local firstname, lastname = info.firstname, info.lastname
    local gender, model = info.gender, info.model

    if not validName(firstname) or not validName(lastname) then
        return creatorError(src, ("Names must be %d-%d letters"):format(Cfg.NameMin, Cfg.NameMax))
    end
    if not validBirthdate(info.birthdate) then
        return creatorError(src, ("Birth year must be between %d and %d"):format(Cfg.BirthYearMin, Cfg.BirthYearMax))
    end
    if (gender ~= "male" and gender ~= "female") or not isAllowedModel(gender, model) then
        return creatorError(src, "Invalid gender or model")
    end
    if not validNationality(info.nationality) then
        return creatorError(src, "Please choose a nationality")
    end

    local cleanAppearance = sanitizeAppearance(appearance)
    if not cleanAppearance then
        return creatorError(src, "Invalid appearance data")
    end

    local count = Database.Select("SELECT COUNT(*) AS n FROM characters WHERE user_id = ?", { player.userId })
    if (count[1] and count[1].n or 0) >= Cfg.MaxPerUser then
        return creatorError(src, "You already have the maximum number of characters")
    end

    local character = {
        citizenid = generateCitizenId(),
        firstname = capitalize(firstname),
        lastname = capitalize(lastname),
        birthdate = info.birthdate,
        gender = gender,
        nationality = info.nationality,
        model = model,
        appearance = cleanAppearance,
    }

    character.id = Database.Insert([[
        INSERT INTO characters (citizenid, user_id, firstname, lastname, birthdate, gender, nationality, model, appearance, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ]], {
        character.citizenid, player.userId, character.firstname, character.lastname,
        character.birthdate, character.gender, character.nationality, character.model,
        JSON.Encode(cleanAppearance), os.time(),
    })

    QBCore.Log("Character created: " .. character.firstname .. " " .. character.lastname
        .. " (" .. character.citizenid .. ") for account #" .. player.userId)
    loadCharacter(src, character)
end, true)
