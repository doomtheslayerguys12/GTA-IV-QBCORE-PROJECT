-- The core object. Every qb-core script (server and client) adds to this table.

QBCore = {}
QBCore.Config = QBConfig
QBCore.ResourceName = "qb-core"

-- Small logging helper used everywhere in the framework
function QBCore.Log(msg)
    Console.Log("[qb-core] " .. tostring(msg))
end

function QBCore.Debug(msg)
    if QBCore.Config.Debug then
        QBCore.Log("[debug] " .. tostring(msg))
    end
end
