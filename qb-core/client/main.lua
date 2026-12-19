-- qb-core client entry point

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
