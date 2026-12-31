-- The core object. Every qb-core script (server and client) adds to this table.

QBCore = {}
QBCore.Config = QBConfig
QBCore.ResourceName = "qb-core"

-- Small logging helper used everywhere in the framework
function QBCore.Log(msg)
    Console.Log("[qb-core] " .. tostring(msg))
end

---------------------------------------------------------------------------
-- Bank branches (see QBConfig.Money.Branches): copies of the one bank interior, dz metres below it.
-- Scripts treat a position inside any branch as the same spot in branch 0 ("virtual" position),
-- so every coordinate in the config works in every branch.
---------------------------------------------------------------------------

local function branchList() return (QBConfig.Money and QBConfig.Money.Branches) or { { id = 0, dz = 0 } } end

function QBCore.Branch(id)
    id = tonumber(id) or 0
    for _, b in ipairs(branchList()) do if b.id == id then return b end end
    return branchList()[1]
end

-- which branch interior a (real) position is in, or nil when it's not inside any
function QBCore.BranchAt(x, y, z)
    local a = QBConfig.Money and QBConfig.Money.BranchArea
    if not a or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    local dx, dy = x - a.x, y - a.y
    if dx * dx + dy * dy > a.radius * a.radius then return nil end
    for _, b in ipairs(branchList()) do
        local vz = z - b.dz
        if vz >= a.minZ and vz <= a.maxZ then return b end
    end
    return nil
end

-- the branch whose bank door is near this street position (or nil)
function QBCore.BranchForDoor(x, y, z, range)
    range = range or 30.0
    for _, b in ipairs(branchList()) do
        local d = b.door
        if d and (d.x - x) ^ 2 + (d.y - y) ^ 2 + (d.z - z) ^ 2 <= range * range then return b end
    end
    return nil
end

-- real position -> (branch id, virtual z) ; anything outside the bank stays as it is in branch 0
function QBCore.ToVirtual(x, y, z)
    local b = QBCore.BranchAt(x, y, z)
    if not b then return 0, z end
    return b.id, z - b.dz
end

function QBCore.Debug(msg)
    if QBCore.Config.Debug then
        QBCore.Log("[debug] " .. tostring(msg))
    end
end
