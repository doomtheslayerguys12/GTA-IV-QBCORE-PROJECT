-- qb-core client entry point

-- ---------- Screens (WebUI) that fit any game resolution ----------
-- Every page is designed at 1920x1080. HappinessMP draws a page at its own size from the
-- top-left corner, so in a smaller window (e.g. a second copy from "newinstance") the
-- bottom and right were cut off. Here each page keeps its 1920x1080 layout and is drawn
-- scaled to the real screen size, so it always fits and looks the same, just smaller.
local uiPages = {}
local lastW, lastH = 0, 0

local function screenSize()
    local w, h = Game.GetScreenResolution()
    if not w or w <= 0 or not h or h <= 0 then
        w, h = Game.GetPhysicalScreenResolution()
    end
    if not w or w <= 0 or not h or h <= 0 then
        w, h = 1920, 1080
    end
    return w, h
end

function QBCore.CreateUI(url)
    local id = WebUI.Create(url, 1920, 1080, true)
    uiPages[#uiPages + 1] = id
    if lastW == 0 then lastW, lastH = screenSize() end
    WebUI.SetRect(id, 0, 0, lastW, lastH)
    return id
end

function QBCore.DestroyUI(id)
    for i, v in ipairs(uiPages) do
        if v == id then table.remove(uiPages, i) break end
    end
    WebUI.Destroy(id)
end

-- Must run inside a Thread. Waits (up to maxMs) until a page has loaded, so events sent
-- to it right after creating it are not lost.
function QBCore.WaitUIReady(id, maxMs)
    local waited = 0
    while not WebUI.IsReady(id) and waited < (maxMs or 3000) do
        Thread.Pause(50)
        waited = waited + 50
    end
end

-- Every second: fit every page to the screen again (also catches a window resize, and a
-- page that reset its drawing area while loading)
Thread.Create(function()
    while true do
        Thread.Pause(1000)
        lastW, lastH = screenSize()
        for _, id in ipairs(uiPages) do WebUI.SetRect(id, 0, 0, lastW, lastH) end
    end
end)

-- /uidebug : list the open screens (to find out why one is not showing)
Events.Subscribe("chatCommand", function(message)
    if message ~= "/uidebug" then return end
    local w, h = screenSize()
    Chat.AddMessage(string.format("screen %dx%d, %d pages, focus %s", w, h, #uiPages, tostring(WebUI.GetFocus())))
    for _, id in ipairs(uiPages) do
        local pw, ph = WebUI.GetSize(id)
        Chat.AddMessage(string.format("page %s: visible=%s ready=%s size=%sx%s z=%s", tostring(id),
            tostring(WebUI.IsVisible(id)), tostring(WebUI.IsReady(id)), tostring(pw), tostring(ph),
            tostring(WebUI.GetZIndex(id))))
    end
end)

-- Fires after the player has connected and all scripts are loaded
Events.Subscribe("scriptInit", function()
    QBCore.Log(QBCore.Config.ServerName .. " core loaded (client)")
end)

-- /pos : print your position + heading (to paste into config.lua, e.g. CreatorLocation)
Events.Subscribe("chatCommand", function(message)
    if message ~= "/pos" then return end
    local p = Game.GetPlayerChar(Game.GetPlayerId())
    local x, y, z = Game.GetCharCoordinates(p)
    local h = Game.GetCharHeading(p)
    local text = string.format("{ x = %.2f, y = %.2f, z = %.2f, heading = %.1f }", x, y, z, h)
    Chat.AddMessage(text)
    QBCore.Log("/pos " .. text)
end)
