-- Bank workstations (client side): sit at a computer (staff), the counter window (customers),
-- and the safe deposit keypads in the vault. One page (html/bankwork) shows the right screen.

local Cfg = QBCore.Config.BankWork
local Keypads = QBCore.Config.Heist.Lockers
local Lobby = QBCore.Config.Heist.Lobby

local page = nil
local mode = nil        -- "terminal" | "counter" | "keypad" | nil (page hidden)
local seated = nil      -- seat index while sitting
local keypadAt = nil    -- keypad index while its screen is open

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function canUseKeys()
    if Chat.IsInputActive() then return false end
    if WebUI.GetFocus() ~= -1 then return false end
    return true
end

local function hint(text) Game.PrintStringWithLiteralStringNow("STRING", text, 1100, 1) end

-- while serving / being served the mic is open, so employee and customer can just talk
local function setTalking(on)
    if Cfg.OpenMicAtCounter ~= false and QBCore.SetOpenMic then QBCore.SetOpenMic("bankwork", on) end
    if not on and QBCore.SetPushToTalkHeld then QBCore.SetPushToTalkHeld(false) end
end

local function show(newMode)
    mode = newMode
    WebUI.SetVisible(page, true)
    WebUI.SetFocus(page)
    WebUI.CallEvent(page, "mode", { newMode })
    setTalking(newMode == "counter" or newMode == "terminal")
end

local function hide()
    mode = nil
    keypadAt = nil
    WebUI.SetFocus(-1)
    WebUI.SetVisible(page, false)
    WebUI.CallEvent(page, "mode", { "" })
    setTalking(false)
end

-- N pressed inside the screen (the game can't see keys while a menu has the keyboard)
Events.Subscribe("qb-core:bw:ptt", function(held)
    if page and WebUI.GetEventSource() == page and QBCore.SetPushToTalkHeld then
        QBCore.SetPushToTalkHeld(held == true)
    end
end)

local function fromPage() return page ~= nil and WebUI.GetEventSource() == page end

-- Bank branches are copies of this interior lower down: everything here is worked out as if in
-- branch 0 and then moved down by the branch's dz (the height offset of the branch I'm standing in).
local function currentDz()
    local x, y, z = Game.GetCharCoordinates(myPed())
    local b = QBCore.BranchAt(x, y, z)
    return b and b.dz or 0
end

-- staff of THIS branch (the bank job, and hired at the branch I'm standing in)
local function isStaff()
    local j = QBCore.GetMyJob and QBCore.GetMyJob() or {}
    return j.job == Cfg.Job and (tonumber(j.branch) or 0) == (QBCore.MyBranch and QBCore.MyBranch() or 0)
end

---------------------------------------------------------------------------
-- Sitting
---------------------------------------------------------------------------

-- Animations from the game (see config BankWork.SitAnims):
--   sit down / get up: amb_sit_chair_f (sit_down_front, get_up_front)
--   sitting still (looped): amb@cafe_empty_idl / sit_a
local SA = Cfg.SitAnims or {}
local SIT_DICT = SA.transitionDict or "amb_sit_chair_f"      -- sit down + get up
local IDLE_DICT = SA.idleDict or "amb@cafe_empty_idl"        -- seated loop
local IDLE_ANIM = SA.idleAnim or "sit_a"
local sitAnimToken = 0   -- bumps on every sit / stand so an old animation thread stops

local function loadAnims(dict)
    if Game.HaveAnimsLoaded(dict) then return true end
    Game.RequestAnims(dict)
    for _ = 1, 100 do -- up to ~2 seconds
        Thread.Pause(20)
        if Game.HaveAnimsLoaded(dict) then return true end
    end
    return false
end

local function playAnim(ped, name, loop, holdLast, dict)
    -- speed, loop, (extract velocity x2), hold the last frame, play time (-1 = full)
    pcall(Game.TaskPlayAnim, ped, name, dict or SIT_DICT, 8.0, loop, false, false, holdLast, -1)
end

-- The seated body sits a bit behind the seat spot, and our own chair goes under it. Each seat can
-- have its own body + chair position, placed by an admin in game (/sitadjust) and sent by the server;
-- otherwise the config defaults.
local CH = Cfg.Chair or {}
local DEFAULT_OFFSET = {
    back = (Cfg.SitOffset or {}).back or 0.55, side = 0.0, up = (Cfg.SitOffset or {}).up or 0.0,
    cback = CH.back or 0.05, cside = CH.side or 0.0, chead = CH.heading or 0.0,
}
local sitOffsets = {}      -- [seat] = { back, side, up, cback, cside, chead } saved on the server
local adjusting = nil      -- copy of the above + seat + target ("body" / "chair") while adjusting

local function offsetFor(seat)
    if adjusting and adjusting.seat == seat then return adjusting end
    if sitOffsets[seat] then return sitOffsets[seat] end
    local c = Cfg.Seats[seat] and Cfg.Seats[seat].sit
    if c then
        return { back = c.back or DEFAULT_OFFSET.back, side = c.side or 0, up = c.up or 0,
                 cback = c.cback or DEFAULT_OFFSET.cback, cside = c.cside or 0, chead = c.chead or DEFAULT_OFFSET.chead }
    end
    return DEFAULT_OFFSET
end

-- forward for a GTA heading is (-sin, cos), right is (cos, sin)
local function axes(heading)
    local r = math.rad(heading)
    local fx, fy = -math.sin(r), math.cos(r)
    return fx, fy, fy, -fx
end

local function sitPosition(s, seat)
    local o = offsetFor(seat)
    local fx, fy, rx, ry = axes(s.heading)
    return s.x - fx * o.back + rx * o.side, s.y - fy * o.back + ry * o.side, s.z + o.up + currentDz()
end

Events.Subscribe("qb-core:client:bwSitOffsets", function(json)
    local data = JSON.Decode(json)
    sitOffsets = {}
    if type(data) ~= "table" then return end
    for k, o in pairs(data) do
        local seat = tonumber(k)
        if seat and type(o) == "table" then
            sitOffsets[seat] = {
                back = tonumber(o.back) or DEFAULT_OFFSET.back, side = tonumber(o.side) or 0, up = tonumber(o.up) or 0,
                cback = tonumber(o.cback) or DEFAULT_OFFSET.cback, cside = tonumber(o.cside) or DEFAULT_OFFSET.cside,
                chead = tonumber(o.chead) or DEFAULT_OFFSET.chead,
            }
        end
    end
end, true)

local function sitDown(seat)
    local s = Cfg.Seats[seat]
    local ped = myPed()
    seated = seat
    local sx, sy, sz = sitPosition(s, seat)
    Game.SetCharCoordinatesNoOffset(ped, sx, sy, sz)
    Game.SetCharHeading(ped, s.heading)
    Game.FreezeCharPosition(ped, true)
    -- just sitting: the computer opens with E when needed (F stands up)
    Game.PrintStringWithLiteralStringNow("STRING", "E: use the computer   F: stand up", 4000, 1)

    sitAnimToken = sitAnimToken + 1
    local token = sitAnimToken
    Thread.Create(function()
        local haveIdle = loadAnims(IDLE_DICT)
        local haveSit = loadAnims(SIT_DICT)
        if token ~= sitAnimToken then return end
        if not haveIdle then return end -- no animation: you just stay put at the desk
        if haveSit and SA.sitDown ~= false then
            playAnim(ped, "sit_down_front", false, true, SIT_DICT)
            Thread.Pause(1500)
        end
        -- then sit still; if something interrupts the loop, start it again
        while token == sitAnimToken and seated do
            local okP, playing = pcall(Game.IsCharPlayingAnim, ped, IDLE_DICT, IDLE_ANIM)
            if not (okP and playing) then playAnim(ped, IDLE_ANIM, true, false, IDLE_DICT) end
            Thread.Pause(500)
        end
    end)
end

local function standUp()
    if not seated then return end
    seated = nil
    sitAnimToken = sitAnimToken + 1
    local token = sitAnimToken
    local ped = myPed()
    if mode == "terminal" then hide() end
    setTalking(false)
    Thread.Create(function()
        if Game.HaveAnimsLoaded(SIT_DICT) then
            playAnim(ped, "get_up_front", false, false, SIT_DICT)
            Thread.Pause(1200)
        end
        if token ~= sitAnimToken then return end -- sat down again meanwhile
        pcall(Game.ClearCharTasks, ped)
        Game.FreezeCharPosition(ped, false)
    end)
end

---------------------------------------------------------------------------
-- Desk chairs: the game's chair at each workstation is hidden and our own chair (same model) is
-- placed under the seated body, so chair and sitting animation always line up.
---------------------------------------------------------------------------

local HC = Cfg.HideChairs or {}
local chairHash = Game.GetHashKey(CH.model or "GB_OFFICEch01")
local hideHashes = {}
for _, m in ipairs(HC.models or { CH.model or "GB_OFFICEch01" }) do hideHashes[#hideHashes + 1] = Game.GetHashKey(m) end
-- our own chair replaces the game's one, so the game's chair is always hidden while ours is on (no doubles)
local hideGameChairs = HC.enabled or CH.enabled
local chairs = {}       -- [seat] = { obj, room }
local mapChairs = {}    -- [seat] = { x, y, z } exact spot of the game's chair (found once), or false
local floorZ = {}       -- [seat] = floor height under the seat
local locatingChairs = false

local function objHere(hash, x, y, z, r)
    local ok, yes = pcall(Game.DoesObjectOfTypeExistAtCoords, x, y, z, r, hash)
    return ok and yes == true
end

-- exact spot of an object: grid of tests around a guess, middle of the hits, finer each round
local function locateObject(hash, gx, gy, gz, startRadius)
    if not objHere(hash, gx, gy, gz, startRadius * 2) then return nil end
    local cx, cy, cz = gx, gy, gz
    local r = startRadius
    while r >= 0.008 do
        local step = r * 0.5
        local sx, sy, sz, n = 0, 0, 0, 0
        for i = -3, 3 do
            for j = -3, 3 do
                for k = -3, 3 do
                    local x, y, z = cx + i * step, cy + j * step, cz + k * step
                    if objHere(hash, x, y, z, r) then sx, sy, sz, n = sx + x, sy + y, sz + z, n + 1 end
                end
            end
        end
        if n > 0 then cx, cy, cz = sx / n, sy / n, sz / n end
        r = r * 0.5
        Thread.Pause(0)
    end
    return { x = cx, y = cy, z = cz }
end

-- floor under a seat in the branch I'm in (kept as the branch 0 height, the same in every branch)
local function seatFloor(seat)
    local dz = currentDz()
    if floorZ[seat] then return floorZ[seat] + dz end
    local s = Cfg.Seats[seat]
    local sz = s.z + dz
    local okG, found, ground = pcall(Game.GetGroundZFor3dCoord, s.x, s.y, sz + 0.5)
    local good = okG and found and ground and ground < sz + 0.5 and ground > sz - 3
    if not good then return sz - 1.0 end -- not loaded yet: guess, and ask again next time
    floorZ[seat] = ground - dz
    return ground
end

local function chairPosition(seat)
    local s = Cfg.Seats[seat]
    local o = offsetFor(seat)
    local bx, by = sitPosition(s, seat)
    local fx, fy, rx, ry = axes(s.heading)
    local x = bx - fx * o.cback + rx * o.cside
    local y = by - fy * o.cback + ry * o.cside
    local m = mapChairs[seat]
    -- 4 cm below the hidden game chair: ours can stand right where that one stood without being
    -- mistaken for it by the hide (which only reaches 2 cm)
    local z = m and (m.z + currentDz() - 0.04) or seatFloor(seat)
    return x, y, z, (s.heading + o.chead) % 360
end

local function chairRoom(c)
    local okK, key = pcall(Game.GetKeyForCharInRoom, myPed())
    if okK and key and key ~= 0 and key ~= c.room then
        pcall(Game.AddObjectToInteriorRoomByKey, c.obj, key)
        c.room = key
    end
end

-- where the game's own chairs are (once, in the background)
-- A search that finds nothing is tried again: right after joining, the bank may not be loaded yet.
local CHAIR_TRIES, CHAIR_RETRY_MS, CHAIR_SEARCH_RANGE = 5, 3000, 30.0
local chairTries = {}   -- [seat] = failed searches so far
local chairNextTry = {} -- [seat] = game timer of the next search

-- seats whose game chair still has to be looked for, and may be looked for now
local function chairSearchDue(seat)
    if mapChairs[seat] ~= nil then return false end
    if Game.GetGameTimer() < (chairNextTry[seat] or 0) then return false end
    local s = Cfg.Seats[seat]
    local px, py, pz = Game.GetCharCoordinates(myPed())
    pz = pz - currentDz()
    return (px - s.x) ^ 2 + (py - s.y) ^ 2 + (pz - s.z) ^ 2 <= CHAIR_SEARCH_RANGE ^ 2
end

local function locateMapChairs()
    if locatingChairs then return end
    locatingChairs = true
    Thread.Create(function()
        for seat, s in ipairs(Cfg.Seats) do
            if chairSearchDue(seat) then
                local found = false
                for _, h in ipairs(hideHashes) do
                    -- start behind the seat spot (where the chair stands) so a neighbour's chair isn't picked up
                    local gx, gy = sitPosition(s, seat)
                    local pos = locateObject(h, gx, gy, seatFloor(seat), 0.5)
                    if pos then mapChairs[seat] = { x = pos.x, y = pos.y, z = pos.z - currentDz(), hash = h }; found = true; break end
                end
                if not found then
                    chairTries[seat] = (chairTries[seat] or 0) + 1
                    if chairTries[seat] >= CHAIR_TRIES then
                        mapChairs[seat] = false -- really no game chair here
                    else
                        chairNextTry[seat] = Game.GetGameTimer() + CHAIR_RETRY_MS
                    end
                end
            end
        end
        locatingChairs = false
    end)
end

local function removeChairs()
    for seat, c in pairs(chairs) do
        pcall(Game.DeleteObject, c.obj)
        chairs[seat] = nil
    end
end

-- move a chair to where it should be now (used while adjusting)
local function moveChair(seat)
    local c = chairs[seat]
    if not c then return end
    local x, y, z, h = chairPosition(seat)
    pcall(Game.SetObjectCoordinates, c.obj, x, y, z)
    Game.SetObjectHeading(c.obj, h)
end

-- /chairdebug (admin): what the chair system is doing
local chairDebug = { spawnFails = 0, lastError = nil }
Events.Subscribe("qb-core:client:adminAllowed", function(cmd)
    if cmd ~= "chairdebug" then return end
    for seat in ipairs(Cfg.Seats) do
        local m = mapChairs[seat]
        local c = chairs[seat]
        local x, y, z = chairPosition(seat)
        local exists = c and Game.DoesObjectExist(c.obj)
        Chat.AddMessage(("Seat %d: game chair %s | ours %s at %.2f, %.2f, %.2f"):format(seat,
            m == nil and "not looked for" or (m and ("found %.2f, %.2f, %.2f"):format(m.x, m.y, m.z) or "not found"),
            c and (exists and "exists" or "GONE") or "not created", x, y, z))
    end
    -- summary last, so it's on screen
    Chat.AddMessage(("Chairs: enabled=%s hideGame=%s locating=%s modelLoaded=%s near=%s loops=%s spawnFails=%d"):format(
        tostring(CH.enabled), tostring(hideGameChairs), tostring(locatingChairs),
        tostring(Game.HasModelLoaded(chairHash)), tostring(chairDebug.near), tostring(chairDebug.loops),
        chairDebug.spawnFails))
    Chat.AddMessage("Last spawn error: " .. tostring(chairDebug.lastError) .. "  |  Loop error: " .. tostring(chairDebug.loopError))
end, true)

local hideAt = 0
-- one pass of the chair work; returns how long to wait before the next one
local chairsDz = nil
local function chairTick()
    local px, py = Game.GetCharCoordinates(myPed())
    local s1 = Cfg.Seats[1]
    local near = s1 and (px - s1.x) ^ 2 + (py - s1.y) ^ 2 < 80 * 80
    chairDebug.near = near
    if not near then
        removeChairs()
        return 1000
    end
    -- moved to another branch: our chairs are placed again at its height
    local dz = currentDz()
    if dz ~= chairsDz then
        removeChairs()
        chairsDz = dz
        hideAt = 0
    end
    if hideGameChairs then
        -- only search while a seat's game chair hasn't been looked for yet (starting a search marks
        -- "locating", which holds back creating our chairs)
        local pending = false
        for seat in ipairs(Cfg.Seats) do
            if chairSearchDue(seat) then pending = true; break end
        end
        if pending then locateMapChairs() end
        -- keep the game's chairs hidden: tiny radius at their exact spot, never our own chair
        if Game.GetGameTimer() >= hideAt then
            hideAt = Game.GetGameTimer() + 2000
            for _, m in pairs(mapChairs) do
                if m then
                    pcall(Game.SetVisibilityOfClosestObjectOfType, m.x, m.y, m.z + dz, 0.02, m.hash, false)
                    pcall(Game.SetUsesCollisionOfClosestObjectOfType, m.x, m.y, m.z + dz, 0.02, m.hash, false)
                end
            end
        end
    end
    if CH.enabled and not locatingChairs then
        if not Game.HasModelLoaded(chairHash) then
            Game.RequestModel(chairHash)
        else
            for seat in ipairs(Cfg.Seats) do
                local c = chairs[seat]
                if c and not Game.DoesObjectExist(c.obj) then chairs[seat] = nil; c = nil end
                -- wait until this seat's game chair is found (and hidden) or known to be missing: no doubles
                local ready = not hideGameChairs or mapChairs[seat] ~= nil
                if not c and ready then
                    local x, y, z, h = chairPosition(seat)
                    local ok, obj = pcall(Game.CreateObjectNoOffset, chairHash, x, y, z, false)
                    if ok and obj then
                        Game.SetObjectHeading(obj, h)
                        Game.FreezeObjectPosition(obj, true)
                        c = { obj = obj }
                        chairs[seat] = c
                    else
                        chairDebug.spawnFails = chairDebug.spawnFails + 1
                        chairDebug.lastError = tostring(obj)
                    end
                end
                if c then
                    chairRoom(c)
                    -- in case a hide ever lands on ours: keep it shown and solid
                    pcall(Game.SetObjectVisible, c.obj, true)
                    pcall(Game.SetObjectCollision, c.obj, true)
                end
            end
        end
    end
    return adjusting and 0 or 250
end

Thread.Create(function()
    while true do
        chairDebug.loops = (chairDebug.loops or 0) + 1
        local ok, wait = pcall(chairTick)
        if not ok then
            chairDebug.loopError = tostring(wait) -- shown by /chairdebug; keep going
            wait = 1000
        end
        Thread.Pause(wait)
    end
end)

Events.Subscribe("qb-core:client:bwSat", function(seat) sitDown(seat) end, true)
Events.Subscribe("qb-core:client:bwStood", function() standUp() end, true)

---------------------------------------------------------------------------
-- From the server -> page
---------------------------------------------------------------------------

local hadRequest = false
Events.Subscribe("qb-core:client:bwTerminal", function(json)
    if page then WebUI.CallEvent(page, "terminal", { json }) end
    -- a customer came to the window while the computer is closed: tell the employee
    local ok, t = pcall(JSON.Decode, json)
    local has = ok and type(t) == "table" and t.request ~= nil
    if has and not hadRequest and seated and mode == nil then
        Game.PrintStringWithLiteralStringNow("STRING", "Customer at your window - press E to open the computer", 5000, 1)
    end
    hadRequest = has
end, true)

Events.Subscribe("qb-core:client:bwOffice", function(action, json)
    if page then WebUI.CallEvent(page, "office", { action, json }) end
end, true)

Events.Subscribe("qb-core:client:bwCounter", function(json)
    if page then WebUI.CallEvent(page, "counter", { json }) end
end, true)

Events.Subscribe("qb-core:client:bwBoxRented", function(id, label)
    if page then WebUI.CallEvent(page, "rented", { id, label }) end
end, true)

-- the box opened in the inventory: hide the keypad (the inventory has the focus now)
Events.Subscribe("qb-core:client:inventoryOpenStash", function()
    if page and mode == "keypad" then
        mode = nil
        keypadAt = nil
        WebUI.SetVisible(page, false)
        WebUI.CallEvent(page, "mode", { "" })
    end
end, true)

---------------------------------------------------------------------------
-- Page -> server
---------------------------------------------------------------------------

local function pos() return Game.GetCharCoordinates(myPed()) end

Events.Subscribe("qb-core:bw:close", function()
    if not fromPage() then return end
    if mode == "terminal" then
        hide() -- close the computer, stay seated (F stands up)
    elseif mode == "counter" then
        Events.CallRemote("qb-core:server:bwCounterClose", {})
        hide()
    else
        hide()
    end
end)

-- "Stand up" button on the computer
Events.Subscribe("qb-core:bw:stand", function()
    if not fromPage() then return end
    Events.CallRemote("qb-core:server:bwStand", {})
    standUp()
end)

Events.Subscribe("qb-core:bw:login", function()
    if fromPage() then Events.CallRemote("qb-core:server:bwLogin", {}) end
end)

Events.Subscribe("qb-core:bw:logout", function()
    if fromPage() then Events.CallRemote("qb-core:server:bwLogout", {}) end
end)

Events.Subscribe("qb-core:bw:term", function(action, json)
    if fromPage() then Events.CallRemote("qb-core:server:bwTerminal", { action, json or "{}" }) end
end)

Events.Subscribe("qb-core:bw:request", function(json)
    if fromPage() then Events.CallRemote("qb-core:server:bwCounterRequest", { json }) end
end)

Events.Subscribe("qb-core:bw:message", function(text)
    if fromPage() then Events.CallRemote("qb-core:server:bwCounterMessage", { text }) end
end)

Events.Subscribe("qb-core:bw:loanAnswer", function(accept)
    if fromPage() then Events.CallRemote("qb-core:server:bwLoanAnswer", { accept == true }) end
end)

-- /loan, /repayloan amount, /registerloan id (boss)
Events.Subscribe("chatCommand", function(message)
    local cmd, a = message:match("^/(%S+)%s*(%S*)")
    if not cmd then return end
    cmd = cmd:lower()
    local map = { loan = "loan", repayloan = "repay", registerloan = "register" }
    if map[cmd] then Events.CallRemote("qb-core:server:loanCommand", { map[cmd], a or "" }) end
    if cmd == "sitadjust" or cmd == "chairdebug" then
        Events.CallRemote("qb-core:server:adminRequest", { cmd, message:match("^/%S+%s+(.+)$") or "" })
    end
end)

-- /sitadjust (admin, while sitting): place your seated body and the chair, Enter saves it for this seat.
--   Tab               switch: move the body / move the chair
--   Arrow Up / Down   forward / back        Arrow Left / Right   left / right
--   Page Up / Down    body up / down        Home / End           turn the chair
--   Shift             faster                Enter save, Backspace cancel
local KEY = { up = 200, down = 208, left = 203, right = 205, pgup = 201, pgdn = 209, home = 199, ["end"] = 207,
              tab = 15, enter = 28, back = 14, shift = 42 }

local function placeSeated()
    if not seated then return end
    local s = Cfg.Seats[seated]
    local sx, sy, sz = sitPosition(s, seated)
    Game.SetCharCoordinatesNoOffset(myPed(), sx, sy, sz)
    Game.SetCharHeading(myPed(), s.heading)
end

local function adjustLoop()
    Thread.Create(function()
        local last = Game.GetGameTimer()
        local hintAt = 0
        while adjusting and seated == adjusting.seat do
            local a = adjusting
            local t = Game.GetGameTimer()
            local dt = math.min(0.1, (t - last) / 1000)
            last = t
            local fast = Game.IsGameKeyboardKeyPressed(KEY.shift)
            local speed = (fast and 0.6 or 0.15) * dt -- metres this frame
            local turn = (fast and 120 or 40) * dt     -- degrees this frame
            local function key(k) return Game.IsGameKeyboardKeyPressed(k) end
            if Game.IsGameKeyboardKeyJustPressed(KEY.tab) then
                a.target = a.target == "chair" and "body" or "chair"
                hintAt = 0
            end
            local moved = false
            if a.target == "chair" then
                if key(KEY.up) then a.cback = a.cback - speed; moved = true end
                if key(KEY.down) then a.cback = a.cback + speed; moved = true end
                if key(KEY.right) then a.cside = a.cside + speed; moved = true end
                if key(KEY.left) then a.cside = a.cside - speed; moved = true end
            else
                -- the chair moves along with the body (its offset is measured from the body)
                if key(KEY.up) then a.back = a.back - speed; moved = true end
                if key(KEY.down) then a.back = a.back + speed; moved = true end
                if key(KEY.right) then a.side = a.side + speed; moved = true end
                if key(KEY.left) then a.side = a.side - speed; moved = true end
                if key(KEY.pgup) then a.up = a.up + speed; moved = true end
                if key(KEY.pgdn) then a.up = a.up - speed; moved = true end
            end
            if key(KEY.home) then a.chead = (a.chead + turn) % 360; moved = true end
            if key(KEY["end"]) then a.chead = (a.chead - turn) % 360; moved = true end
            if moved then
                placeSeated()
                moveChair(a.seat)
            end
            if t >= hintAt then
                hintAt = t + 500
                Game.PrintStringWithLiteralStringNow("STRING",
                    ("Moving: ~y~%s~w~  (Tab: switch)  Home/End: turn chair  Enter: save~n~body %.2f %.2f %.2f  chair %.2f %.2f %.0f")
                        :format(a.target == "chair" and "CHAIR" or "BODY", a.back, a.side, a.up, a.cback, a.cside, a.chead), 600, 1)
            end
            if Game.IsGameKeyboardKeyJustPressed(KEY.enter) then
                Events.CallRemote("qb-core:server:bwSitOffsetSave",
                    { a.seat, a.back, a.side, a.up, a.cback, a.cside, a.chead })
                sitOffsets[a.seat] = { back = a.back, side = a.side, up = a.up, cback = a.cback, cside = a.cside, chead = a.chead }
                adjusting = nil
                Game.PrintStringWithLiteralStringNow("STRING", "Seat position saved", 2000, 1)
            elseif Game.IsGameKeyboardKeyJustPressed(KEY.back) then
                local seat = a.seat
                adjusting = nil
                placeSeated()
                moveChair(seat)
                Game.PrintStringWithLiteralStringNow("STRING", "Cancelled", 2000, 1)
            end
            Thread.Pause(0)
        end
        adjusting = nil
    end)
end

Events.Subscribe("qb-core:client:adminAllowed", function(cmd)
    if cmd ~= "sitadjust" then return end
    if not seated then
        Chat.AddMessage("Sit down at a workstation first, then type /sitadjust")
        return
    end
    if adjusting then return end
    local o = offsetFor(seated)
    adjusting = { seat = seated, target = "body", back = o.back, side = o.side, up = o.up,
                  cback = o.cback, cside = o.cside, chead = o.chead }
    adjustLoop()
end, true)

Events.Subscribe("qb-core:bw:rent", function(size, pass)
    if not fromPage() or not keypadAt then return end
    local x, y, z = pos()
    Events.CallRemote("qb-core:server:bwBoxRent", { keypadAt, size, pass, x, y, z })
end)

Events.Subscribe("qb-core:bw:open", function(number, pass)
    if not fromPage() or not keypadAt then return end
    local x, y, z = pos()
    Events.CallRemote("qb-core:server:bwBoxOpen", { keypadAt, number, pass, x, y, z })
end)

---------------------------------------------------------------------------
-- Every frame near the bank: markers + E
---------------------------------------------------------------------------

local groundCache = {}
local function drawSpot(x, y, z, r, g, b)
    local key = ("%.1f,%.1f,%.1f"):format(x, y, z)
    local gz = groundCache[key]
    if not gz then
        local found, ground = Game.GetGroundZFor3dCoord(x, y, z + 0.5)
        gz = (found and ground and ground < z + 0.5 and ground > z - 3) and ground or (z - 1.0)
        groundCache[key] = gz
    end
    if QBCore.CctvActive then return end -- (hidden on the CCTV view)
    Game.DrawColouredCylinder(x, y, gz, 0.4, 0.15, r, g, b, 140)
end

local function dist2(a, x, y, z)
    local dx, dy, dz = a.x - x, a.y - y, a.z - z
    return dx * dx + dy * dy + dz * dz
end

Events.Subscribe("qb-core:client:playerSpawned", function()
    if page then return end
    page = QBCore.CreateUI("resource://qb-core/html/bankwork/index.html")
    WebUI.SetVisible(page, false)
    local sizes = {}
    for key, s in pairs(Cfg.SafeDeposit.Sizes) do
        sizes[#sizes + 1] = { key = key, label = s.label, slots = s.slots, kg = s.maxWeight / 1000, rent = s.rent }
    end
    table.sort(sizes, function(a, b) return a.rent < b.rent end)
    WebUI.CallEvent(page, "init", { JSON.Encode({ sizes = sizes, rentDays = Cfg.SafeDeposit.RentDays }) })

    Thread.Create(function()
        local hintTick = 0
        while true do
            local ped = myPed()
            local x, y, z = Game.GetCharCoordinates(ped)
            -- in a branch: compare as if in branch 0 (vz), draw at the branch's height (+dz)
            local dz = currentDz()
            local vz = z - dz
            local lx, ly = x - Lobby.x, y - Lobby.y
            if lx * lx + ly * ly < 60 * 60 and not seated and mode == nil then
                local action = nil
                -- staff of this branch see the desks (not roles that don't use them, like security)
                local staff = isStaff()
                if staff then
                    local j = QBCore.GetMyJob()
                    local r = QBCore.Config.Jobs.List[Cfg.Job].roles[j.role]
                    if r and r.noDesk then staff = false end
                end

                for i, s in ipairs(Cfg.Seats) do
                    if staff then
                        drawSpot(s.x, s.y, s.z + dz, 52, 152, 219)
                        if dist2(s, x, y, vz) <= Cfg.SeatRange * Cfg.SeatRange then
                            action = { kind = "seat", index = i, text = "Press E to sit at the computer" }
                        end
                    end
                    if s.customer then
                        drawSpot(s.customer.x, s.customer.y, s.customer.z + dz, 46, 204, 113)
                        if dist2(s.customer, x, y, vz) <= Cfg.CustomerRange * Cfg.CustomerRange then
                            action = { kind = "counter", index = i, text = "Press E to use the bank counter" }
                        end
                    end
                end

                -- safe deposit keypads (not while the heist offers the same spot for looting)
                if not QBCore.HeistActionHere then
                    local r = Cfg.SafeDeposit.KeypadRange
                    for i, k in ipairs(Keypads) do
                        if dist2(k, x, y, vz) <= r * r then
                            action = { kind = "keypad", index = i, text = "Press E to use the safe deposit keypad" }
                        end
                    end
                end

                if action then
                    hintTick = hintTick - 1
                    if hintTick <= 0 then
                        hintTick = 60
                        hint(action.text)
                    end
                    if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(Cfg.UseKey) then
                        if action.kind == "seat" then
                            Events.CallRemote("qb-core:server:bwSit", { action.index, x, y, z })
                        elseif action.kind == "counter" then
                            show("counter")
                            Events.CallRemote("qb-core:server:bwCounterOpen", { action.index, x, y, z })
                        else
                            keypadAt = action.index
                            show("keypad")
                        end
                    end
                else
                    hintTick = 0
                end
            end

            -- sitting with the computer closed: E opens it, F stands up
            if seated and mode == nil and not adjusting and canUseKeys() then
                if Game.IsGameKeyboardKeyJustPressed(Cfg.UseKey) then
                    show("terminal")
                elseif Game.IsGameKeyboardKeyJustPressed(33) then -- F
                    Events.CallRemote("qb-core:server:bwStand", {})
                    standUp()
                end
            end

            -- dying ends sitting
            if seated and Game.IsCharDead(ped) then
                Events.CallRemote("qb-core:server:bwStand", {})
                standUp()
            end
            Thread.Pause(0)
        end
    end)
end)
