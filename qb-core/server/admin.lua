-- Admin tools (server side). The server checks the Admins list, then tells the client it may go ahead.
--   /tp x y z   teleport (you can paste the /pos output: /tp { x = 1.0, y = 2.0, z = 3.0 })
--   /noclip     fly through walls (toggle)

local allowed = { tp = true, noclip = true, bankdoor = true, findmodel = true, vaultdoor = true, hidemodel = true, sitadjust = true, chairdebug = true }

Events.Subscribe("qb-core:server:adminRequest", function(cmd, args)
    local src = Events.GetSource()
    local p = QBCore.Players[src]
    if not p or not allowed[cmd] then return end
    if not QBCore.IsAdmin(src) then
        Events.CallRemote("qb-core:client:inventoryNotify", src, { "You are not allowed to use /" .. cmd })
        return
    end
    if type(args) ~= "string" then args = "" end
    QBCore.Log(p.username .. " used /" .. cmd .. (args ~= "" and (" " .. args) or ""))
    Events.CallRemote("qb-core:client:adminAllowed", src, { cmd, args:sub(1, 200) })
end, true)
