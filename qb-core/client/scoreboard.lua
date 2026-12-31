-- Scoreboard (client side): hold Tab to see the online players (ID, username, ping, job, level).
-- The list comes from server/scoreboard.lua and updates every RefreshMs while Tab is held.

local Cfg = QBConfig.Scoreboard or {}
local KEY = Cfg.Key or 15 -- Tab
local REFRESH = Cfg.RefreshMs or 2000

local page = nil
local shown = false
local lastAsk = 0

local function canShow()
    if Chat.IsInputActive() then return false end
    local focus = WebUI.GetFocus()
    if focus ~= -1 and focus ~= page then return false end -- phone, bank, inventory... open
    return true
end

Events.Subscribe("qb-core:client:scoreboard", function(json)
    if page then WebUI.CallEvent(page, "list", { json }) end
end, true)

Events.Subscribe("qb-core:client:playerSpawned", function()
    if page then return end
    page = QBCore.CreateUI("resource://qb-core/html/scoreboard/index.html")
    WebUI.SetVisible(page, false)

    Thread.Create(function()
        while true do
            Thread.Pause(0)
            local down = Game.IsGameKeyboardKeyPressed(KEY) and canShow()
            if down and not shown then
                shown = true
                WebUI.SetVisible(page, true)
                lastAsk = 0
            elseif not down and shown then
                shown = false
                WebUI.SetVisible(page, false)
            end
            if shown and Game.GetGameTimer() - lastAsk >= REFRESH then
                lastAsk = Game.GetGameTimer()
                Events.CallRemote("qb-core:server:scoreboard", {})
            end
        end
    end)
end)
