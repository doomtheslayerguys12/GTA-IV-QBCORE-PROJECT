-- Login / signup screen (client side). Only shows the UI and forwards input to the server.

local loginUI = nil
QBCore.LoggedIn = false

local function closeLoginUI()
    if loginUI then
        WebUI.Destroy(loginUI) -- also releases keyboard/mouse focus
        loginUI = nil
    end
end

Events.Subscribe("scriptInit", function()
    loginUI = WebUI.Create("resource://qb-core/html/login/index.html", 1920, 1080, true)
    WebUI.SetFocus(loginUI)
    -- ask the server to move us into a private session (nobody can see/hurt us until we spawn)
    Events.CallRemote("qb-core:server:playerJoined", {})
end)

-- From the WebUI page -> forward to server
Events.Subscribe("qb-core:ui:login", function(username, password)
    if WebUI.GetEventSource() ~= loginUI then return end
    Events.CallRemote("qb-core:server:login", { username, password })
end)

Events.Subscribe("qb-core:ui:signup", function(username, password)
    if WebUI.GetEventSource() ~= loginUI then return end
    Events.CallRemote("qb-core:server:signup", { username, password })
end)

-- From the server -> result of login/signup
-- action: "login" = logged in, "signedUp" = account created, "error" = show message
Events.Subscribe("qb-core:client:authResult", function(action, message)
    if action == "login" then
        QBCore.LoggedIn = true
        QBCore.Log(message)
        closeLoginUI()
        Events.Call("qb-core:client:loggedIn", {})
    elseif loginUI then
        WebUI.CallEvent(loginUI, "authResult", { action, message })
    end
end, true)
