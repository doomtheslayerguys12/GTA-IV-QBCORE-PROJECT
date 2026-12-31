-- Bank + money (client side): map icons and markers for banks / ATMs, E to open the bank screen,
-- and the cash display (top right).

local Cfg = QBCore.Config.Money

local bankUI = nil
local hud = nil
local isOpen = false
local testIcon = nil -- /blipicon test number
local spots = {}  -- { kind = "bank"|"atm", id, label, x, y, z, gz, blip } (sent by the server)

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function canUseKeys()
    if Chat.IsInputActive() then return false end
    if WebUI.GetFocus() ~= -1 then return false end
    return true
end

---------------------------------------------------------------------------
-- Bank doors lead into the one bank interior (the Bank of Liberty); leaving puts you back outside
-- the bank you came from.
---------------------------------------------------------------------------

local BI = Cfg.BankInterior or {}
local cameFrom = nil      -- { x, y, z, label } the bank door used to come in
local teleporting = false

local function teleport(x, y, z, heading)
    if teleporting then return end
    teleporting = true
    Thread.Create(function()
        local ped = myPed()
        pcall(Game.DoScreenFadeOut, 400)
        Thread.Pause(450)
        Game.FreezeCharPosition(ped, true)
        pcall(Game.RequestCollisionAtPosn, x, y, z)
        pcall(Game.LoadScene, x, y, z)
        Game.SetCharCoordinates(ped, x, y, z - 1.0)
        if heading then Game.SetCharHeading(ped, heading) end
        Thread.Pause(700) -- let the building load around you
        Game.FreezeCharPosition(ped, false)
        pcall(Game.DoScreenFadeIn, 400)
        teleporting = false
    end)
end

-- does this bank door lead inside? (doors at the interior itself keep the bank screen)
local function leadsInside(spot)
    if not BI.enabled or spot.kind ~= "bank" or not BI.entry then return false end
    local e = BI.entry
    local dx, dy = spot.x - e.x, spot.y - e.y
    return dx * dx + dy * dy > (BI.KeepScreenWithin or 80) ^ 2
end

-- each bank door leads into its own branch (a copy of the interior, dz metres below the original)
local function enterBank(spot)
    local branch = QBCore.BranchForDoor(spot.x, spot.y, spot.z) or QBCore.Branch(0)
    cameFrom = { x = spot.x, y = spot.y, z = spot.z, label = branch.name or spot.label }
    local e = BI.entry
    teleport(e.x, e.y, e.z + branch.dz, e.heading)
    Game.PrintStringWithLiteralStringNow("STRING", "Welcome to the " .. tostring(branch.name or spot.label), 3000, 1)
end

-- walked out of the interior's front doors: back to the bank door you came in by.
-- The copies have no floor in the entrance (it belongs to the street outside), so in a copy the exit
-- is already at the inner doors.
local function checkLeaveBank(x, y, z)
    if teleporting then return end
    local ex = BI.exit
    if not ex then return end
    local branch = QBCore.BranchAt(x, y, z)
    if not branch then return end
    local vz = z - branch.dz
    local line = branch.dz == 0 and ex.exitX or (ex.copyExitX or -24.3)
    if x < line and y > ex.minY and y < ex.maxY and vz > ex.minZ and vz < ex.maxZ then
        if branch.dz == 0 and not cameFrom then return end -- walked in from the Algonquin street: just leave
        -- back to where you came from; without that (e.g. after reconnecting) to this branch's own door
        local back = cameFrom or (branch.door and { x = branch.door.x, y = branch.door.y, z = branch.door.z, label = branch.name })
        cameFrom = nil
        if not back then return end
        teleport(back.x, back.y, back.z, nil)
        Game.PrintStringWithLiteralStringNow("STRING", "You left the " .. tostring(back.label), 3000, 1)
    end
end

---------------------------------------------------------------------------
-- Cash display
---------------------------------------------------------------------------

function QBCore.SetMoneyHudVisible(visible)
    if hud then WebUI.SetVisible(hud, visible) end
end

local lastMoney = nil -- kept in case it arrives before the display exists

Events.Subscribe("qb-core:client:money", function(cash, bank)
    lastMoney = { math.floor(cash), math.floor(bank) }
    if hud then WebUI.CallEvent(hud, "money", lastMoney) end
end, true)

---------------------------------------------------------------------------
-- Bank screen
---------------------------------------------------------------------------

local function openBank(spot)
    if not bankUI or isOpen then return end
    isOpen = true
    WebUI.SetVisible(bankUI, true)
    WebUI.SetFocus(bankUI)
    WebUI.CallEvent(bankUI, "open", { spot.kind, spot.label })
    local x, y, z = Game.GetCharCoordinates(myPed())
    Events.CallRemote("qb-core:server:bankOpen", { spot.kind, spot.id, x, y, z })
end

local function closeBank()
    if not bankUI or not isOpen then return end
    isOpen = false
    WebUI.SetFocus(-1)
    WebUI.SetVisible(bankUI, false)
    WebUI.CallEvent(bankUI, "closed", {})
    Events.CallRemote("qb-core:server:bankClose", {})
end

local function fromUI()
    return bankUI ~= nil and WebUI.GetEventSource() == bankUI
end

Events.Subscribe("qb-core:bank:close", function()
    if fromUI() then closeBank() end
end)

Events.Subscribe("qb-core:bank:action", function(action, amount, to, note)
    if not fromUI() then return end
    local x, y, z = Game.GetCharCoordinates(myPed())
    Events.CallRemote("qb-core:server:bankAction", { action, amount, to or "", note or "", x, y, z })
end)

Events.Subscribe("qb-core:bank:pin", function(card, pin)
    if not fromUI() then return end
    local x, y, z = Game.GetCharCoordinates(myPed())
    Events.CallRemote("qb-core:server:bankPin", { tostring(card), tostring(pin), x, y, z })
end)

Events.Subscribe("qb-core:client:bankClose", function()
    closeBank()
end, true)

Events.Subscribe("qb-core:client:bankState", function(json)
    if bankUI then WebUI.CallEvent(bankUI, "state", { json }) end
end, true)

---------------------------------------------------------------------------
-- Start (after spawning)
---------------------------------------------------------------------------

local function addBlip(spot, style)
    local blip = Game.AddBlipForCoord(spot.x, spot.y, spot.z)
    if not blip then return end
    if style.sprite then Game.ChangeBlipSprite(blip, style.sprite) end
    if style.colour then Game.ChangeBlipColour(blip, style.colour) end
    if style.scale then Game.ChangeBlipScale(blip, style.scale) end
    Game.ChangeBlipNameFromAscii(blip, spot.label)
    Game.SetBlipAsShortRange(blip, true)
    return blip
end

-- The full list of banks / ATMs, sent on spawn and again whenever an admin adds / removes one
Events.Subscribe("qb-core:client:moneySpots", function(json)
    local list = JSON.Decode(json)
    if type(list) ~= "table" then list = {} end
    for _, s in ipairs(spots) do
        if s.blip then Game.RemoveBlip(s.blip) end
    end
    local fresh = {}
    for _, s in ipairs(list) do
        if type(s) == "table" and tonumber(s.x) and tonumber(s.y) and tonumber(s.z) then
            local spot = { kind = s.kind == "atm" and "atm" or "bank", id = s.id, label = tostring(s.label),
                           x = tonumber(s.x), y = tonumber(s.y), z = tonumber(s.z) }
            spot.blip = addBlip(spot, (spot.kind == "atm" and Cfg.ATMBlip or Cfg.BankBlip) or {})
            fresh[#fresh + 1] = spot
        end
    end
    spots = fresh
end, true)

Events.Subscribe("qb-core:client:playerSpawned", function()
    -- backup: if the bank / ATM list (and so the map icons) didn't arrive, ask the server again
    Thread.Create(function()
        for _ = 1, 3 do
            Thread.Pause(5000)
            if #spots > 0 then break end
            Events.CallRemote("qb-core:server:moneySpotsRequest", {})
        end
    end)
    if hud then return end

    hud = QBCore.CreateUI("resource://qb-core/html/hud/index.html")
    if lastMoney then WebUI.CallEvent(hud, "money", lastMoney) end
    bankUI = QBCore.CreateUI("resource://qb-core/html/bank/index.html")
    WebUI.SetVisible(bankUI, false)

    -- every frame: markers + "press E" when standing at a bank / ATM
    Thread.Create(function()
        local hintTick = 0
        while true do
            local x, y, z = Game.GetCharCoordinates(myPed())
            local here = nil
            for _, s in ipairs(spots) do
                local dx, dy, dz = s.x - x, s.y - y, s.z - z
                local d2 = dx * dx + dy * dy
                if d2 < 1600 then -- 40 m
                    if not s.gz then
                        local found, gz = Game.GetGroundZFor3dCoord(s.x, s.y, s.z + 1.0)
                        s.gz = found and gz or (s.z - 1.0)
                    end
                    if not QBCore.CctvActive then Game.DrawColouredCylinder(s.x, s.y, s.gz, 0.6, 0.25, 46, 204, 113, 150) end -- (hidden on the CCTV view)
                    if d2 + dz * dz <= Cfg.UseRange * Cfg.UseRange then here = s end
                end
            end

            checkLeaveBank(x, y, z)

            if here and not isOpen and not teleporting then
                local inside = leadsInside(here)
                hintTick = hintTick - 1
                if hintTick <= 0 then
                    hintTick = 60
                    Game.PrintStringWithLiteralStringNow("STRING", inside and "Press E to enter the bank"
                        or ("Press E to use the " .. (here.kind == "atm" and "ATM" or "bank")), 1100, 1)
                end
                if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(Cfg.UseKey) then
                    if inside then enterBank(here) else openBank(here) end
                end
            else
                hintTick = 0
            end
            Thread.Pause(0)
        end
    end)
end)

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

Events.Subscribe("chatCommand", function(message)
    local cmd, rest = message:match("^(/%S+)%s*(.*)$")
    if not cmd then return end
    cmd = cmd:lower()
    if cmd == "/cash" or cmd == "/bank" then
        Events.CallRemote("qb-core:server:moneyInfo", {})
    elseif cmd == "/addatm" or cmd == "/addbank" then
        local x, y, z = Game.GetCharCoordinates(myPed())
        Events.CallRemote("qb-core:server:moneySpotAdd",
            { cmd == "/addatm" and "atm" or "bank", rest or "", x, y, z })
    elseif cmd == "/delatm" or cmd == "/delbank" then
        local x, y, z = Game.GetCharCoordinates(myPed())
        Events.CallRemote("qb-core:server:moneySpotDelete", { x, y, z })
    elseif cmd == "/atms" then
        Events.CallRemote("qb-core:server:moneySpotCount", {})
    elseif cmd == "/blipicon" then
        -- test: show bank + ATM blips with icon number N (only on your own map) to find the right one.
        -- /blipicon 5  = icon 5     /blipicon (nothing) = next icon     put the number you like in
        -- config.lua (Money.BankBlip / ATMBlip sprite)
        local n = tonumber(rest)
        if n then testIcon = math.floor(n) else testIcon = (testIcon or -1) + 1 end
        for _, s in ipairs(spots) do
            if s.blip then pcall(Game.ChangeBlipSprite, s.blip, testIcon) end
        end
        Game.PrintStringWithLiteralStringNow("STRING", "Bank / ATM blip icon: " .. testIcon .. "  (open the map to look)", 4000, 1)
    end
end)
