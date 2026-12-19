-- Bank + money (client side): map icons and markers for banks / ATMs, E to open the bank screen,
-- and the cash display (top right).

local Cfg = QBCore.Config.Money

local bankUI = nil
local hud = nil
local isOpen = false
local spots = {}  -- { kind = "bank"|"atm", id, label, x, y, z, gz, blip } (sent by the server)

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function canUseKeys()
    if Chat.IsInputActive() then return false end
    if WebUI.GetFocus() ~= -1 then return false end
    return true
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
    if hud then return end

    hud = WebUI.Create("resource://qb-core/html/hud/index.html", 1920, 1080, true)
    if lastMoney then WebUI.CallEvent(hud, "money", lastMoney) end
    bankUI = WebUI.Create("resource://qb-core/html/bank/index.html", 1920, 1080, true)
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
                    Game.DrawColouredCylinder(s.x, s.y, s.gz, 0.6, 0.25, 46, 204, 113, 150)
                    if d2 + dz * dz <= Cfg.UseRange * Cfg.UseRange then here = s end
                end
            end

            if here and not isOpen then
                hintTick = hintTick - 1
                if hintTick <= 0 then
                    hintTick = 60
                    Game.PrintStringWithLiteralStringNow("STRING",
                        "Press E to use the " .. (here.kind == "atm" and "ATM" or "bank"), 1100, 1)
                end
                if canUseKeys() and Game.IsGameKeyboardKeyJustPressed(Cfg.UseKey) then
                    openBank(here)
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
    end
end)
