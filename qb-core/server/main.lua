-- qb-core server entry point

Events.Subscribe("resourceStart", function(resourceName)
    if resourceName ~= QBCore.ResourceName then return end
    QBCore.Log(QBCore.Config.ServerName .. " core started (server)")
end)

Events.Subscribe("playerDisconnect", function(id, name, reason)
    QBCore.Debug(name .. " (id " .. id .. ") left, reason " .. reason)
end)
