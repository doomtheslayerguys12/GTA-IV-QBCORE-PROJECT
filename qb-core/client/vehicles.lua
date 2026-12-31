-- Vehicles (client side): no jacking other players.
-- Pressing F at a car / bike / helicopter that another PLAYER is driving no longer drags them out:
-- you are sent to a free passenger seat instead (front passenger, back seats, bike back seat,
-- helicopter seats - the seat count comes from the game for each vehicle).
-- No seat free -> you don't get in. NPC drivers can still be jacked as normal.

local Cfg = QBConfig.Vehicles or {}

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function hint(text) Game.PrintStringWithLiteralStringNow("STRING", text, 2500, 1) end

local function valid(h) return type(h) == "number" and h ~= 0 and h ~= -1 end

-- is this ped another player's character?
local function isOtherPlayer(ped)
    if not valid(ped) then return false end
    local me = Game.GetPlayerId()
    for i = 0, 31 do
        if i ~= me then
            local ok, active = pcall(Game.IsNetworkPlayerActive, i)
            if ok and active and Game.GetPlayerChar(i) == ped then return true end
        end
    end
    return false
end

-- the vehicle we are trying to get into
local function targetVehicle(ped)
    local ok, car = pcall(Game.GetCarCharIsUsing, ped)
    if ok and valid(car) then return car end
    ok, car = pcall(Game.GetVehiclePlayerWouldEnter, Game.GetPlayerId())
    if ok and valid(car) then return car end
    return nil
end

-- the free passenger seat nearest to where we stand (0 = front passenger / bike back seat,
-- 1+ = back seats). In a 4-door car you get in at the door you walked up to: standing at the
-- driver's door (driver taken) -> back left, at a back door -> that back seat.
-- Rough door spots in the car's own space (x = right, y = forward), in metres.
local SEAT_SPOT = {
    [0] = { x = 1.0, y = 0.2 },   -- front passenger (right front door)
    [1] = { x = -1.0, y = -0.9 }, -- back left
    [2] = { x = 1.0, y = -0.9 },  -- back right
}

local function freeSeat(car, ped)
    local ok, max = pcall(Game.GetMaximumNumberOfPassengers, car)
    if not ok or type(max) ~= "number" then return nil end
    local free = {}
    for seat = 0, max - 1 do
        local okf, isFree = pcall(Game.IsCarPassengerSeatFree, car, seat)
        if okf and isFree then free[#free + 1] = seat end
    end
    if #free == 0 then return nil end

    -- where are we, seen from the car?
    local px, py, pz = Game.GetCharCoordinates(ped)
    local okO, ox, oy = pcall(Game.GetOffsetFromCarGivenWorldCoords, car, px, py, pz)
    if not okO or type(ox) ~= "number" or type(oy) ~= "number" then return free[1] end

    local best, bestDist = free[1], math.huge
    for _, seat in ipairs(free) do
        local s = SEAT_SPOT[seat]
        if s then
            local d = (ox - s.x) ^ 2 + (oy - s.y) ^ 2
            if d < bestDist then best, bestDist = seat, d end
        end
    end
    return best
end

local lastProtect = 0
local autoExitWarned = false

local function clock() return Game.GetGameTimer() / 1000 end -- game time in seconds

-- After we send the player to a passenger seat, the game sometimes takes them straight out
-- again. For a few seconds after sitting down, leaving the seat without pressing F yourself
-- puts you back into it.
local dbg -- set further down (test commands)
local KEY_F = 33         -- the enter / exit vehicle key
local GUARD_SECONDS = 6 -- the logs showed climbing out takes ~2.5 s
local guard = nil        -- { car, seat, sat = time we sat down, giveUp = time to stop waiting }

local function watchSeat(ped)
    if not guard then return end
    local now = clock()
    local okIn, inCar = pcall(Game.IsCharSittingInCar, ped, guard.car)
    inCar = okIn and inCar

    if not guard.sat then
        if inCar then guard.sat = now
        elseif now > guard.giveUp then guard = nil end -- never got in (walked away, seat taken...)
        return
    end

    if Game.IsGameKeyboardKeyJustPressed(KEY_F) or Game.IsCharDead(ped) then
        guard = nil -- the player wants out (or died): let them
        return
    end
    if now - guard.sat > GUARD_SECONDS then guard = nil return end

    if not inCar then
        -- still climbing out: the seat is not free yet, wait until we are fully out
        local okAny, inAny = pcall(Game.IsCharInAnyCar, ped)
        if okAny and inAny then return end
        local okd, driver = pcall(Game.GetDriverOfCar, guard.car)
        local okf, free = pcall(Game.IsCarPassengerSeatFree, guard.car, guard.seat)
        if okd and isOtherPlayer(driver) and okf and free then
            pcall(Game.ClearCharTasksImmediately, ped)
            pcall(Game.WarpCharIntoCarAsPassenger, ped, guard.car, guard.seat)
            dbg("ACTION: taken out within " .. GUARD_SECONDS .. "s, put back into seat " .. guard.seat)
        end
        if not (okd and isOtherPlayer(driver) and okf and free) then
            dbg("put-back skipped: driver=" .. tostring(okd and isOtherPlayer(driver)) .. " seatFree=" .. tostring(okf and free))
        end
        guard = nil -- only once, so we never fight the player
    end
end

---------------------------------------------------------------------------
-- Test commands
--   /vehdebug : print every change of your car state (and what this script does) to chat
--   /nojack   : turn the "free seat instead of jacking" code off / on (to compare)
---------------------------------------------------------------------------
local debugOn = false
local enabled = true
local lastState = nil
local startMs = 0

dbg = function(text)
    if debugOn then
        Chat.AddMessage(string.format("[veh %.2fs] %s", Game.GetGameTimer() / 1000 - startMs, text))
    end
end

local function b(v) return v and "Y" or "n" end

-- "bike 1 seats" etc., for the debug log
local function vehInfo(car)
    if not car then return "-" end
    local okm, model = pcall(Game.GetCarModel, car)
    local kind = "vehicle"
    if okm then
        for _, k in ipairs({ { "Bike", "bike" }, { "Heli", "heli" }, { "Boat", "boat" }, { "Plane", "plane" }, { "Car", "car" } }) do
            local ok, yes = pcall(Game["IsThisModelA" .. k[1]], model)
            if ok and yes then kind = k[2] break end
        end
    end
    local okp, max = pcall(Game.GetMaximumNumberOfPassengers, car)
    return kind .. " " .. tostring(okp and max or "?") .. " passenger seats"
end

local function logState(ped)
    if not debugOn then return end
    local _, entering = pcall(Game.IsCharGettingInToACar, ped)
    local _, inAny = pcall(Game.IsCharInAnyCar, ped)
    local _, sitting = pcall(Game.IsCharSittingInAnyCar, ped)
    local car = targetVehicle(ped)
    local driverText = "-"
    if car then
        local okd, driver = pcall(Game.GetDriverOfCar, car)
        if okd and valid(driver) then
            driverText = driver == ped and "me" or (isOtherPlayer(driver) and "player" or "npc")
        else
            driverText = "none"
        end
    end
    local s = string.format("entering=%s inCar=%s sitting=%s car=%s driver=%s guard=%s",
        b(entering), b(inAny), b(sitting), tostring(car), driverText,
        guard and (guard.sat and "sat" or "going") or "-")
    if s ~= lastState then
        lastState = s
        dbg(s)
    end
end

Events.Subscribe("chatCommand", function(message)
    if message == "/vehdebug" then
        debugOn = not debugOn
        startMs = Game.GetGameTimer() / 1000
        lastState = nil
        Chat.AddMessage("Vehicle debug " .. (debugOn and "ON" or "OFF"))
    elseif message == "/nojack" then
        enabled = not enabled
        guard = nil
        Chat.AddMessage("Free-seat code " .. (enabled and "ON" or "OFF (game default)"))
    end
end)

Thread.Create(function()
    while true do
        Thread.Pause(10)
        local ped = myPed()
        logState(ped)

        -- other players can't pull me out of my seat either (checked on my own game)
        if Cfg.ProtectDriver ~= false and clock() - lastProtect > 1 then
            lastProtect = clock()
            pcall(Game.SetCharCantBeDraggedOut, ped, true)
        end

        -- Test: the logs showed the game ordering us out ~0.05 s after sitting down in a car
        -- another player drives. Stop the game from making the player get out by itself.
        if enabled then
            local okA, errA = pcall(Game.DisablePlayerAutoVehicleExit, ped, true)
            if not okA and not autoExitWarned then
                autoExitWarned = true
                dbg("DisablePlayerAutoVehicleExit failed: " .. tostring(errA))
            end
        end

        if enabled then watchSeat(ped) end

        local ok, entering = pcall(Game.IsCharGettingInToACar, ped)
        if enabled and ok and entering then
            local car = targetVehicle(ped)
            -- already sent to a seat in this car: leave our order alone. (While walking to the
            -- door the game does not count it as "getting in", so this used to re-send the
            -- order at the door again and again, which looked like a looping animation.)
            local ours = guard and guard.car == car
            if car and not ours then
                local okd, driver = pcall(Game.GetDriverOfCar, car)
                if okd and driver ~= ped and isOtherPlayer(driver) then
                    pcall(Game.ClearCharTasksImmediately, ped) -- stop the jack before it starts
                    local seat = freeSeat(car, ped)
                    if seat then
                        pcall(Game.TaskEnterCarAsPassenger, ped, car, 10000, seat)
                        guard = { car = car, seat = seat, giveUp = clock() + 10 }
                        dbg("ACTION: stopped jack, sent to passenger seat " .. seat .. " (" .. vehInfo(car) .. ")")
                    else
                        dbg("ACTION: stopped jack, no free seat (" .. vehInfo(car) .. ")")
                        hint("No free seat in this vehicle")
                    end
                end
            end
        end
    end
end)
