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

local function show(newMode)
    mode = newMode
    WebUI.SetVisible(page, true)
    WebUI.SetFocus(page)
    WebUI.CallEvent(page, "mode", { newMode })
end

local function hide()
    mode = nil
    keypadAt = nil
    WebUI.SetFocus(-1)
    WebUI.SetVisible(page, false)
    WebUI.CallEvent(page, "mode", { "" })
end

local function fromPage() return page ~= nil and WebUI.GetEventSource() == page end

local function isStaff()
    local j = QBCore.GetMyJob and QBCore.GetMyJob() or {}
    return j.job == Cfg.Job
end

---------------------------------------------------------------------------
-- Sitting
---------------------------------------------------------------------------

local function sitDown(seat)
    local s = Cfg.Seats[seat]
    local ped = myPed()
    seated = seat
    Game.SetCharCoordinatesNoOffset(ped, s.x, s.y, s.z)
    Game.SetCharHeading(ped, s.heading)
    Game.FreezeCharPosition(ped, true)
    -- sitting animation (not confirmed in HappinessMP; if it fails you simply stay frozen at the desk)
    pcall(Game.TaskSitDownOnSeat, ped, 0, 0, s.x, s.y, s.z, s.heading, -1)
    show("terminal")
end

local function standUp()
    if not seated then return end
    seated = nil
    local ped = myPed()
    pcall(Game.ClearCharTasks, ped)
    Game.FreezeCharPosition(ped, false)
    if mode == "terminal" then hide() end
end

Events.Subscribe("qb-core:client:bwSat", function(seat) sitDown(seat) end, true)
Events.Subscribe("qb-core:client:bwStood", function() standUp() end, true)

---------------------------------------------------------------------------
-- From the server -> page
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:bwTerminal", function(json)
    if page then WebUI.CallEvent(page, "terminal", { json }) end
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
        Events.CallRemote("qb-core:server:bwStand", {})
        standUp()
    elseif mode == "counter" then
        Events.CallRemote("qb-core:server:bwCounterClose", {})
        hide()
    else
        hide()
    end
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
end)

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
    Game.DrawColouredCylinder(x, y, gz, 0.4, 0.15, r, g, b, 140)
end

local function dist2(a, x, y, z)
    local dx, dy, dz = a.x - x, a.y - y, a.z - z
    return dx * dx + dy * dy + dz * dz
end

Events.Subscribe("qb-core:client:playerSpawned", function()
    if page then return end
    page = WebUI.Create("resource://qb-core/html/bankwork/index.html", 1920, 1080, true)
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
            local lx, ly = x - Lobby.x, y - Lobby.y
            if lx * lx + ly * ly < 60 * 60 and not seated and mode == nil then
                local action = nil
                local staff = isStaff()

                for i, s in ipairs(Cfg.Seats) do
                    if staff then
                        drawSpot(s.x, s.y, s.z, 52, 152, 219)
                        if dist2(s, x, y, z) <= Cfg.SeatRange * Cfg.SeatRange then
                            action = { kind = "seat", index = i, text = "Press E to sit at the computer" }
                        end
                    end
                    if s.customer then
                        drawSpot(s.customer.x, s.customer.y, s.customer.z, 46, 204, 113)
                        if dist2(s.customer, x, y, z) <= Cfg.CustomerRange * Cfg.CustomerRange then
                            action = { kind = "counter", index = i, text = "Press E to use the bank counter" }
                        end
                    end
                end

                -- safe deposit keypads (not while the heist offers the same spot for looting)
                if not QBCore.HeistActionHere then
                    local r = Cfg.SafeDeposit.KeypadRange
                    for i, k in ipairs(Keypads) do
                        if dist2(k, x, y, z) <= r * r then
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

            -- dying or getting moved away ends sitting
            if seated and Game.IsCharDead(ped) then
                Events.CallRemote("qb-core:server:bwStand", {})
                standUp()
            end
            Thread.Pause(0)
        end
    end)
end)
