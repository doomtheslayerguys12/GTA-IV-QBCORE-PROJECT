-- Smartphone (server side): phone numbers, contacts, messages, mail, calls, photos.
--
-- Transport: the phone page sends requests through client/phone.lua as
--   qb-core:server:phoneRequest(reqId, action, partIndex, partTotal, jsonPart)
-- Large payloads (photos) are split into parts. Replies come back the same way via
--   qb-core:client:phoneReply(reqId, ok, partIndex, partTotal, jsonPart)
-- Live updates (new message, incoming call...) are sent with qb-core:client:phonePush(kind, json).

local Cfg = QBCore.Config.Phone
local CHUNK = 8000          -- characters per network message
local MAX_PARTS = 80        -- 80 * 8000 = 640 KB max request
local MAX_PHOTO_SIZE = 600000

local handlers = {}
QBCore.PhoneHandlers = handlers -- other scripts (e.g. server/bank.lua) add phone actions here
QBCore.PhonePush = nil          -- set below
local incoming = {}         -- [src] = { [reqId] = { total = n, parts = {}, count = n } }
local calls = {}            -- [src] = { partner = id, state = "calling"|"ringing"|"active", logId = n }

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local SEND_BATCH = 6 -- parts sent per server frame for big replies (photos)

local function sendPart(eventName, src, head, json, i, total)
    local args = {}
    for _, v in ipairs(head) do args[#args + 1] = v end
    args[#args + 1] = i
    args[#args + 1] = total
    args[#args + 1] = json:sub((i - 1) * CHUNK + 1, i * CHUNK)
    Events.CallRemote(eventName, src, args)
end

-- Small replies go out at once. Big ones (a photo is ~70 parts) are sent from a thread, a few
-- parts per frame: sending them all in one go took longer than the 5 s a server function may
-- run ("Script exceeded its execution time budget").
local function sendJson(eventName, src, head, json)
    local total = math.max(1, math.ceil(#json / CHUNK))
    if total <= SEND_BATCH then
        for i = 1, total do sendPart(eventName, src, head, json, i, total) end
        return
    end
    Thread.Create(function()
        for i = 1, total do
            if not Player.IsConnected(src) then return end
            sendPart(eventName, src, head, json, i, total)
            if i % SEND_BATCH == 0 then Thread.Pause(0) end
        end
    end)
end

local function reply(src, reqId, ok, data)
    sendJson("qb-core:client:phoneReply", src, { reqId, ok }, JSON.Encode(data or {}))
end

local function push(src, kind, data)
    if Player.IsConnected(src) then
        Events.CallRemote("qb-core:client:phonePush", src, { kind, JSON.Encode(data or {}) })
    end
end

QBCore.PhonePush = push

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function validNumber(n)
    return type(n) == "string" and n:match("^%d%d%d%-%d%d%d%d$") ~= nil
end

local function validText(s, min, max)
    if type(s) ~= "string" then return nil end
    s = trim(s)
    if #s < min or #s > max then return nil end
    return s
end

-- Copy one of the player's own gallery photos into an attachment. Returns attachment id,
-- nil if no photo was given, or false if the photo isn't theirs.
local function attachPhoto(player, photoId)
    photoId = tonumber(photoId)
    if not photoId then return nil end
    local rows = Database.Select("SELECT data FROM phone_photos WHERE id = ? AND citizenid = ?",
        { math.floor(photoId), player.character.citizenid })
    if not rows[1] then return false end
    return Database.Insert("INSERT INTO phone_attachments (data, created_at) VALUES (?, ?)", { rows[1].data, os.time() })
end

-- Online + spawned player who owns this phone number
local function findOnlineByNumber(number)
    for id, p in pairs(QBCore.Players) do
        if p.spawned and p.character and p.character.phone_number == number then return id end
    end
    return nil
end

local function findOnlineByEmail(email)
    email = email:lower()
    for id, p in pairs(QBCore.Players) do
        if p.spawned and p.character and p.character.email and p.character.email:lower() == email then return id end
    end
    return nil
end

---------------------------------------------------------------------------
-- Phone number + e-mail for every character
---------------------------------------------------------------------------

local function generateNumber()
    while true do
        local number = ("%s-%04d"):format(Cfg.NumberPrefix, math.random(0, 9999))
        if #Database.Select("SELECT id FROM characters WHERE phone_number = ?", { number }) == 0 then
            return number
        end
    end
end

local function generateEmail(character)
    local base = (character.firstname .. "." .. character.lastname):lower():gsub("[^%w%.]", "")
    local candidate = base .. "@" .. Cfg.EmailDomain
    local n = 1
    while #Database.Select("SELECT id FROM characters WHERE email = ? COLLATE NOCASE", { candidate }) > 0 do
        n = n + 1
        candidate = base .. n .. "@" .. Cfg.EmailDomain
    end
    return candidate
end

Events.Subscribe("qb-core:server:characterLoaded", function(src, character)
    local changed = false
    if not character.phone_number then
        character.phone_number = generateNumber()
        changed = true
    end
    if not character.email then
        character.email = generateEmail(character)
        changed = true
    end
    if changed then
        Database.Execute("UPDATE characters SET phone_number = ?, email = ? WHERE id = ?",
            { character.phone_number, character.email, character.id })
        QBCore.Log(character.firstname .. " " .. character.lastname .. " got phone " .. character.phone_number
            .. " / " .. character.email)
    end
    -- the server-side copy is the one in QBCore.Players (same table if loaded from there)
    local p = QBCore.Players[src]
    if p and p.character then
        p.character.phone_number = character.phone_number
        p.character.email = character.email
    end
end)

---------------------------------------------------------------------------
-- Request transport
---------------------------------------------------------------------------

Events.Subscribe("qb-core:server:phoneRequest", function(reqId, action, index, total, part)
    local src = Events.GetSource()
    local player = QBCore.Players[src]
    if not player or not player.spawned or not player.character then return end
    if type(reqId) ~= "number" or type(action) ~= "string" or type(part) ~= "string" then return end
    index, total = math.floor(tonumber(index) or 0), math.floor(tonumber(total) or 0)
    if total < 1 or total > MAX_PARTS or index < 1 or index > total or #part > CHUNK then return end

    incoming[src] = incoming[src] or {}
    local req = incoming[src][reqId]
    if not req then
        req = { total = total, parts = {}, count = 0 }
        incoming[src][reqId] = req
    end
    if req.parts[index] == nil then
        req.parts[index] = part
        req.count = req.count + 1
    end
    if req.count < req.total then return end
    incoming[src][reqId] = nil

    local data = JSON.Decode(table.concat(req.parts)) or {}
    if type(data) ~= "table" then data = {} end

    local handler = handlers[action]
    if not handler then
        reply(src, reqId, false, { error = "Unknown action" })
        return
    end

    local okCall, result, err = pcall(handler, src, player, data)
    if not okCall then
        QBCore.Log("Phone error in '" .. action .. "': " .. tostring(result))
        reply(src, reqId, false, { error = "Server error" })
    elseif result == nil then
        reply(src, reqId, false, { error = err or "Failed" })
    else
        reply(src, reqId, true, result)
    end
end, true)

---------------------------------------------------------------------------
-- Basic info + contacts
---------------------------------------------------------------------------

handlers.init = function(src, player)
    local c = player.character
    return { number = c.phone_number, email = c.email, name = c.firstname .. " " .. c.lastname }
end

handlers.getContacts = function(src, player)
    return { list = Database.Select(
        "SELECT id, name, number FROM phone_contacts WHERE citizenid = ? ORDER BY name COLLATE NOCASE",
        { player.character.citizenid }) }
end

handlers.addContact = function(src, player, data)
    local name = validText(data.name, 1, 24)
    if not name then return nil, "Name must be 1-24 characters" end
    if not validNumber(data.number) then return nil, "Number must look like 555-1234" end
    local count = Database.Select("SELECT COUNT(*) AS n FROM phone_contacts WHERE citizenid = ?",
        { player.character.citizenid })
    if (count[1] and count[1].n or 0) >= Cfg.MaxContacts then return nil, "Contact list is full" end
    local id = Database.Insert(
        "INSERT INTO phone_contacts (citizenid, name, number, created_at) VALUES (?, ?, ?, ?)",
        { player.character.citizenid, name, data.number, os.time() })
    return { id = id }
end

handlers.deleteContact = function(src, player, data)
    Database.Execute("DELETE FROM phone_contacts WHERE id = ? AND citizenid = ?",
        { math.floor(tonumber(data.id) or 0), player.character.citizenid })
    return {}
end

---------------------------------------------------------------------------
-- Messages (SMS)
---------------------------------------------------------------------------

handlers.getConversations = function(src, player)
    local me = player.character.phone_number
    local rows = Database.Select(
        "SELECT sender, receiver, body, attachment_id, is_read, created_at FROM phone_messages WHERE sender = ? OR receiver = ? ORDER BY id DESC LIMIT 1000",
        { me, me })
    local byNumber, list = {}, {}
    for _, r in ipairs(rows) do
        local other = (r.sender == me) and r.receiver or r.sender
        local conv = byNumber[other]
        if not conv then
            local last = r.body
            if r.attachment_id and last == "" then last = "📷 Photo" end
            conv = { number = other, last = last, time = r.created_at, unread = 0 }
            byNumber[other] = conv
            list[#list + 1] = conv
        end
        if r.receiver == me and r.is_read == 0 then conv.unread = conv.unread + 1 end
    end
    return { list = list }
end

handlers.getMessages = function(src, player, data)
    if not validNumber(data.number) then return nil, "Invalid number" end
    local me = player.character.phone_number
    Database.Execute("UPDATE phone_messages SET is_read = 1 WHERE sender = ? AND receiver = ?", { data.number, me })
    local rows = Database.Select([[
        SELECT id, sender, receiver, body, attachment_id, created_at FROM phone_messages
        WHERE (sender = ? AND receiver = ?) OR (sender = ? AND receiver = ?)
        ORDER BY id DESC LIMIT 200
    ]], { me, data.number, data.number, me })
    local list = {}
    for i = #rows, 1, -1 do list[#list + 1] = rows[i] end -- oldest first
    return { list = list }
end

handlers.sendMessage = function(src, player, data)
    local me = player.character.phone_number
    if not validNumber(data.number) then return nil, "Invalid number" end
    if data.number == me then return nil, "You can't text yourself" end
    local body = validText(data.body or "", 0, 500)
    if not body then return nil, "Message can be at most 500 characters" end
    if body == "" and not data.photoId then return nil, "Write a message or attach a photo" end
    if #Database.Select("SELECT id FROM characters WHERE phone_number = ?", { data.number }) == 0 then
        return nil, "This number does not exist"
    end
    local attachmentId = attachPhoto(player, data.photoId)
    if attachmentId == false then return nil, "Photo not found" end

    local msg = { sender = me, receiver = data.number, body = body, attachment_id = attachmentId, created_at = os.time() }
    msg.id = Database.Insert(
        "INSERT INTO phone_messages (sender, receiver, body, attachment_id, created_at) VALUES (?, ?, ?, ?, ?)",
        { msg.sender, msg.receiver, msg.body, attachmentId, msg.created_at })

    local target = findOnlineByNumber(data.number)
    if target then push(target, "message", msg) end
    return msg
end

---------------------------------------------------------------------------
-- Mail
---------------------------------------------------------------------------

handlers.getMails = function(src, player)
    return { list = Database.Select(
        "SELECT id, sender, subject, attachment_id, is_read, created_at FROM phone_mails WHERE receiver = ? ORDER BY id DESC LIMIT 100",
        { player.character.email }) }
end

handlers.readMail = function(src, player, data)
    local id = math.floor(tonumber(data.id) or 0)
    local rows = Database.Select("SELECT * FROM phone_mails WHERE id = ? AND receiver = ?", { id, player.character.email })
    if not rows[1] then return nil, "Mail not found" end
    Database.Execute("UPDATE phone_mails SET is_read = 1 WHERE id = ?", { id })
    return rows[1]
end

-- a mail to a work address (job_members.work_email): tell its owner if online (Work app badge)
local function notifyWorkMail(to, id, sender, subject)
    to = tostring(to):lower()
    for pid, p in pairs(QBCore.Players) do
        if p.spawned and p.job and p.job.email and p.job.email:lower() == to then
            push(pid, "workMail", { id = id, sender = sender, subject = subject })
            return
        end
    end
end

handlers.sendMail = function(src, player, data)
    local to = validText(data.to, 3, 80)
    if not to or not to:match("^[%w%._%-]+@[%w%.%-]+$") then return nil, "Invalid e-mail address" end
    local subject = validText(data.subject, 1, 80)
    if not subject then return nil, "Subject must be 1-80 characters" end
    local body = validText(data.body or "", 0, 2000)
    if not body then return nil, "Mail can be at most 2000 characters" end
    if body == "" and not data.photoId then return nil, "Write something or attach a photo" end
    if #Database.Select("SELECT id FROM characters WHERE email = ? COLLATE NOCASE", { to }) == 0
            and #Database.Select("SELECT 1 FROM job_members WHERE work_email = ? COLLATE NOCASE", { to }) == 0 then
        return nil, "This e-mail address does not exist"
    end
    local attachmentId = attachPhoto(player, data.photoId)
    if attachmentId == false then return nil, "Photo not found" end

    local mail = { sender = player.character.email, receiver = to:lower(), subject = subject, body = body, created_at = os.time() }
    mail.id = Database.Insert(
        "INSERT INTO phone_mails (sender, receiver, subject, body, attachment_id, created_at) VALUES (?, ?, ?, ?, ?, ?)",
        { mail.sender, mail.receiver, mail.subject, mail.body, attachmentId, mail.created_at })

    local target = findOnlineByEmail(to)
    if target then push(target, "mail", { id = mail.id, sender = mail.sender, subject = mail.subject })
    else notifyWorkMail(to, mail.id, mail.sender, mail.subject) end
    return { id = mail.id }
end

handlers.deleteMail = function(src, player, data)
    Database.Execute("DELETE FROM phone_mails WHERE id = ? AND receiver = ?",
        { math.floor(tonumber(data.id) or 0), player.character.email })
    return {}
end

-- Other scripts (jobs, banks...) can send mail to a character: QBCore.SendMail("bank@lcmail.net", to, subject, body)
function QBCore.SendMail(sender, to, subject, body)
    local id = Database.Insert(
        "INSERT INTO phone_mails (sender, receiver, subject, body, created_at) VALUES (?, ?, ?, ?, ?)",
        { sender, to:lower(), subject, body, os.time() })
    local target = findOnlineByEmail(to)
    if target then push(target, "mail", { id = id, sender = sender, subject = subject })
    else notifyWorkMail(to, id, sender, subject) end
    return id
end

---------------------------------------------------------------------------
-- Calls (the audio itself goes through the voice system, see client/voice.lua)
---------------------------------------------------------------------------

local function endCall(src, reason)
    local c = calls[src]
    if not c then return end
    calls[src] = nil
    local partner = c.partner
    if calls[partner] and calls[partner].partner == src then
        calls[partner] = nil
        push(partner, "callEnded", { reason = reason })
    end
    push(src, "callEnded", { reason = reason })
end

handlers.getCalls = function(src, player)
    local me = player.character.phone_number
    return { me = me, list = Database.Select(
        "SELECT id, caller, callee, status, created_at FROM phone_calls WHERE caller = ? OR callee = ? ORDER BY id DESC LIMIT 50",
        { me, me }) }
end

handlers.startCall = function(src, player, data)
    local me = player.character.phone_number
    if calls[src] then return nil, "You are already in a call" end
    if not validNumber(data.number) then return nil, "Invalid number" end
    if data.number == me then return nil, "You can't call yourself" end

    local target = findOnlineByNumber(data.number)
    local logId = Database.Insert("INSERT INTO phone_calls (caller, callee, status, created_at) VALUES (?, ?, ?, ?)",
        { me, data.number, target and "missed" or "unavailable", os.time() })

    if not target then return { status = "unavailable" } end
    if calls[target] then return { status = "busy" } end

    calls[src] = { partner = target, state = "calling", logId = logId }
    calls[target] = { partner = src, state = "ringing", logId = logId }
    -- caller ID: number + the caller's name (shown when the number isn't saved in the contacts)
    push(target, "incomingCall", { number = me,
        name = player.character.firstname .. " " .. player.character.lastname })
    -- the number exists: the caller puts the phone to their ear while it rings
    push(src, "callDialing", { number = data.number })

    -- stop ringing after RingTimeout seconds
    Thread.Create(function()
        Thread.Pause(Cfg.RingTimeout * 1000)
        if calls[src] and calls[src].state == "calling" and calls[src].partner == target then
            endCall(src, "No answer")
        end
    end)
    return { status = "calling" }
end

handlers.answerCall = function(src, player)
    local c = calls[src]
    if not c or c.state ~= "ringing" then return nil, "No incoming call" end
    local partner = c.partner
    if not calls[partner] or calls[partner].partner ~= src then
        calls[src] = nil
        return nil, "The caller hung up"
    end
    c.state = "active"
    calls[partner].state = "active"
    Database.Execute("UPDATE phone_calls SET status = 'answered' WHERE id = ?", { c.logId })

    push(src, "callStarted", { partnerId = partner, number = QBCore.Players[partner].character.phone_number })
    push(partner, "callStarted", { partnerId = src, number = player.character.phone_number })
    return {}
end

handlers.endCall = function(src)
    local c = calls[src]
    endCall(src, c and c.state == "ringing" and "Declined" or "Call ended")
    return {}
end

---------------------------------------------------------------------------
-- Photos
---------------------------------------------------------------------------

handlers.savePhoto = function(src, player, data)
    local img = data.data
    if type(img) ~= "string" or #img > MAX_PHOTO_SIZE or not img:match("^data:image/jpeg;base64,[%w%+/=]+$") then
        return nil, "Invalid photo"
    end
    local count = Database.Select("SELECT COUNT(*) AS n FROM phone_photos WHERE citizenid = ?", { player.character.citizenid })
    if (count[1] and count[1].n or 0) >= Cfg.MaxPhotos then
        return nil, "Gallery is full (" .. Cfg.MaxPhotos .. " photos). Delete some first."
    end
    local now = os.time()
    local id = Database.Insert("INSERT INTO phone_photos (citizenid, data, created_at) VALUES (?, ?, ?)",
        { player.character.citizenid, img, now })
    return { id = id, created_at = now }
end

handlers.getPhotos = function(src, player)
    return { list = Database.Select("SELECT id, created_at FROM phone_photos WHERE citizenid = ? ORDER BY id DESC",
        { player.character.citizenid }) }
end

handlers.getPhoto = function(src, player, data)
    local rows = Database.Select("SELECT id, data, created_at FROM phone_photos WHERE id = ? AND citizenid = ?",
        { math.floor(tonumber(data.id) or 0), player.character.citizenid })
    if not rows[1] then return nil, "Photo not found" end
    return rows[1]
end

-- A picture from a message/mail: only the sender or receiver may see it
local function canSeeAttachment(player, id)
    local c = player.character
    if #Database.Select("SELECT id FROM phone_messages WHERE attachment_id = ? AND (sender = ? OR receiver = ?) LIMIT 1",
        { id, c.phone_number, c.phone_number }) > 0 then return true end
    return #Database.Select("SELECT id FROM phone_mails WHERE attachment_id = ? AND (sender = ? OR receiver = ?) LIMIT 1",
        { id, c.email, c.email }) > 0
end

handlers.getAttachment = function(src, player, data)
    local id = math.floor(tonumber(data.id) or 0)
    if not canSeeAttachment(player, id) then return nil, "Picture not found" end
    local rows = Database.Select("SELECT id, data FROM phone_attachments WHERE id = ?", { id })
    if not rows[1] then return nil, "Picture not found" end
    return rows[1]
end

-- Save a received picture into your own gallery
handlers.saveAttachment = function(src, player, data)
    local id = math.floor(tonumber(data.id) or 0)
    if not canSeeAttachment(player, id) then return nil, "Picture not found" end
    local rows = Database.Select("SELECT data FROM phone_attachments WHERE id = ?", { id })
    if not rows[1] then return nil, "Picture not found" end
    return handlers.savePhoto(src, player, { data = rows[1].data })
end

handlers.deletePhoto = function(src, player, data)
    Database.Execute("DELETE FROM phone_photos WHERE id = ? AND citizenid = ?",
        { math.floor(tonumber(data.id) or 0), player.character.citizenid })
    return {}
end

---------------------------------------------------------------------------

Events.Subscribe("playerDisconnect", function(id)
    endCall(id, "Disconnected")
    incoming[id] = nil
end)

---------------------------------------------------------------------------
-- Phone in the hand, seen by everyone: each player tells us "away", "text" or "talk",
-- we pass the list on, and every game plays the phone animation on that character.
---------------------------------------------------------------------------

local HAND_STATES = { text = true, talk = true }
local handStates = {} -- [src] = "text" / "talk" (nothing = phone away)

local function broadcastHands()
    local list = {}
    for src, state in pairs(handStates) do list[#list + 1] = { src, state } end
    local json = JSON.Encode(list)
    for id, pl in pairs(QBCore.Players) do
        if pl.spawned and Player.IsConnected(id) then
            Events.CallRemote("qb-core:client:phoneHands", id, { json })
        end
    end
end

Events.Subscribe("qb-core:server:phoneHand", function(state)
    local src = Events.GetSource()
    if not QBCore.Players[src] then return end
    if not HAND_STATES[state] then state = nil end
    if handStates[src] == state then return end
    handStates[src] = state
    broadcastHands()
end, true)

Events.Subscribe("qb-core:server:playerSpawned", function(src)
    handStates[src] = nil
    broadcastHands() -- also gives the new player the current list
end)

Events.Subscribe("playerDisconnect", function(id)
    if handStates[id] then
        handStates[id] = nil
        broadcastHands()
    end
end)
