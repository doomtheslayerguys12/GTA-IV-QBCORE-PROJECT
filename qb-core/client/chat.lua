-- Our own chat box (client side): html/chat, messages from server/chat.lua.
--   T        open the chat box (Enter sends, Esc closes)
--   button   left of the input: Global, or Bank for bank staff (click to switch)
--   /cmd     typed commands run like before (/me, /l, /hire, /bag ...); /rphelp lists the RP ones
-- Messages our scripts add with Chat.AddMessage also show up here.

local Cfg = QBConfig.Chat or {}
local KEY = Cfg.OpenKey or 20 -- T

local page = nil
local open = false
local frozen = false

local ALIASES = {
    me = "me", ["do"] = "do",
    l = "l", ["local"] = "l",
    s = "s", shout = "s",
    w = "w", whisper = "w",
    b = "b",
    ooc = "ooc", o = "ooc",
    pm = "pm",
}

local HELP = {
    "Roleplay chat:",
    "/me action - an action (* John Smith opens the door)",
    "/do text - describe something (* The door is locked)",
    "/l text - talk to people near you      /s text - shout (further)",
    "/w text - whisper (very close)          /b text - local out of character",
    "/ooc text - out of character to everyone",
    "/pm id text - private message (ids: hold Tab)",
}

local function toPage(msg)
    if page then WebUI.CallEvent(page, "msg", { JSON.Encode(msg) }) end
end

-- Everything our scripts print with Chat.AddMessage also goes into our box (as a system line)
local originalAdd = Chat.AddMessage
pcall(function() -- (if HappinessMP's Chat table can't be changed, they only show in its own chat)
    Chat.AddMessage = function(message)
        originalAdd(message)
        toPage({ tag = "system", text = tostring(message) })
    end
end)

-- RP commands: wherever they were typed (our box or HappinessMP's chat)
Events.Subscribe("chatCommand", function(message)
    local cmd, rest = message:match("^/(%S+)%s*(.*)$")
    if not cmd then return end
    cmd = cmd:lower()
    if cmd == "rphelp" then
        for _, line in ipairs(HELP) do Chat.AddMessage(line) end
        return
    end
    local kind = ALIASES[cmd]
    if not kind then return end
    local x, y, z = Game.GetCharCoordinates(Game.GetPlayerChar(Game.GetPlayerId()))
    Events.CallRemote("qb-core:server:rpChat", { kind, rest or "", x, y, z })
end)

Events.Subscribe("qb-core:client:chatMsg", function(json)
    if page then WebUI.CallEvent(page, "msg", { json }) end
end, true)

Events.Subscribe("qb-core:client:chatChannels", function(json)
    if page then WebUI.CallEvent(page, "channels", { json }) end
end, true)

-- open / close (while open the box has the keyboard: stand still, the game must not get W)
local function setOpen(on)
    if not page or on == open then return end
    open = on
    if on then
        WebUI.SetFocus(page)
        if not frozen then frozen = true; Game.SetPlayerControl(Game.GetPlayerId(), false) end
    else
        if WebUI.GetFocus() == page then WebUI.SetFocus(-1) end
        if frozen then frozen = false; Game.SetPlayerControl(Game.GetPlayerId(), true) end
    end
    WebUI.CallEvent(page, on and "open" or "close", {})
end

local function fromPage() return page ~= nil and WebUI.GetEventSource() == page end

Events.Subscribe("qb-core:chat:close", function()
    if fromPage() then setOpen(false) end
end)

-- the page sends what was typed: a /command runs here, text goes to the server
Events.Subscribe("qb-core:chat:send", function(channel, text)
    if not fromPage() then return end
    text = tostring(text or "")
    setOpen(false)
    if text:sub(1, 1) == "/" then
        Events.Call("chatCommand", { text }) -- every script's command handler (same as HappinessMP's chat)
    elseif text ~= "" then
        Events.CallRemote("qb-core:server:chatSend", { channel, text })
    end
end)

Events.Subscribe("qb-core:client:playerSpawned", function()
    if page then return end
    page = QBCore.CreateUI("resource://qb-core/html/chat/index.html")
    Thread.Create(function()
        QBCore.WaitUIReady(page)
        Events.CallRemote("qb-core:server:chatChannels", {})
        while true do
            Thread.Pause(0)
            if not open and Game.IsGameKeyboardKeyJustPressed(KEY)
                    and not Chat.IsInputActive() and WebUI.GetFocus() == -1 then
                setOpen(true)
            end
        end
    end)
end)
