-- Jobs (client side): chat commands, and a position report every 30 s while on duty
-- (the server only pays you while you are inside your workplace).

local myJob = {}

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

function QBCore.GetMyJob() return myJob end

-- Staff-only doors I may pass: { bank = 2 } = my badges open bank branch 2 (the server checks the
-- Company ID badges I carry)
QBCore.StaffAccess = {}
Events.Subscribe("qb-core:client:access", function(json)
    local data = JSON.Decode(json)
    QBCore.StaffAccess = type(data) == "table" and data or {}
end, true)

-- the bank branch I'm standing in (0 = the Algonquin bank, or anywhere outside a bank)
function QBCore.MyBranch()
    local x, y, z = Game.GetCharCoordinates(myPed())
    local b = QBCore.BranchAt(x, y, z)
    return b and b.id or 0
end

-- do my badges open this workplace's doors here (in the branch I'm standing in)?
function QBCore.HasStaffAccessHere(job)
    local b = QBCore.StaffAccess[job]
    return b ~= nil and tonumber(b) == QBCore.MyBranch()
end

-- Badge holders per workplace and branch (server ids): { ["bank@0"] = { 3, 7 } }
QBCore.StaffList = {}
Events.Subscribe("qb-core:client:staffList", function(json)
    local data = JSON.Decode(json)
    QBCore.StaffList = type(data) == "table" and data or {}
end, true)

-- Is a badge holder of this workplace (and of the branch I'm in) within `range` metres of me?
-- (they can escort me through staff doors)
local MAX_PLAYERS = 32
function QBCore.IsEscorted(job, range)
    local ids = QBCore.StaffList[job .. "@" .. tostring(QBCore.MyBranch())]
    if type(ids) ~= "table" or #ids == 0 then return false end
    local want = {}
    for _, id in ipairs(ids) do want[tonumber(id)] = true end
    local me = Game.GetPlayerId()
    local mx, my, mz = Game.GetCharCoordinates(Game.GetPlayerChar(me))
    for i = 0, MAX_PLAYERS - 1 do
        if i ~= me and Game.IsNetworkPlayerActive(i) and want[Player.GetServerID(i)] then
            local ped = Game.GetPlayerChar(i)
            if ped and Game.DoesCharExist(ped) then
                local x, y, z = Game.GetCharCoordinates(ped)
                local dx, dy, dz = x - mx, y - my, z - mz
                if dx * dx + dy * dy + dz * dz <= range * range then return true end
            end
        end
    end
    return false
end

Events.Subscribe("qb-core:client:job", function(json)
    local data = JSON.Decode(json)
    myJob = type(data) == "table" and data or {}
end, true)

-- longer answers (like /staff) go to the chat
Events.Subscribe("qb-core:client:jobChat", function(json)
    local lines = JSON.Decode(json)
    if type(lines) ~= "table" then return end
    for _, line in ipairs(lines) do Chat.AddMessage(tostring(line)) end
end, true)

Thread.Create(function()
    while true do
        Thread.Pause(30000)
        if myJob.onDuty then
            local x, y, z = Game.GetCharCoordinates(myPed())
            Events.CallRemote("qb-core:server:jobPing", { x, y, z })
        end
    end
end)

-- chat command -> server command name
local map = {
    setbankboss = "setboss",
    hire = "hire",
    fire = "fire",
    staff = "staff",
    acceptjob = "accept",
    quitjob = "quit",
    job = "info",
    duty = "duty",
    badge = "badge",
    uniform = "uniform",
}

Events.Subscribe("chatCommand", function(message)
    local cmd, a, b = message:match("^/(%S+)%s*(%S*)%s*(%S*)")
    if not cmd then return end
    local server = map[cmd:lower()]
    if not server then return end
    local x, y, z = Game.GetCharCoordinates(myPed())
    Events.CallRemote("qb-core:server:jobCommand", { server, a or "", b or "", x, y, z })
end)
