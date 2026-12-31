-- Spawn selector (client side). Shows the spawn points from config.lua with a camera preview,
-- checks the chosen spot is on land, then asks the server to put us into the main session.

local Locations = QBCore.Config.SpawnLocations

local spawnUI = nil
local cam = nil
local busy = false
local chosen = nil -- index of the location we are spawning at

local SAVE_INTERVAL_MS = 15000 -- how often our position is sent to the server

local function ped() return Game.GetPlayerChar(Game.GetPlayerId()) end

-- index 0 = last location (from the database), 1..n = spawn points from config.lua
local function getLocation(index)
    if index == 0 then
        local last = QBCore.PlayerData and QBCore.PlayerData.lastLocation
        if last then
            return { label = "Last Location", x = last.x, y = last.y, z = last.z, heading = last.heading }
        end
        return nil
    end
    return Locations[index]
end

local function previewLocation(index)
    local loc = getLocation(index)
    if not loc or not cam then return end
    Game.RequestCollisionAtPosn(loc.x, loc.y, loc.z)
    Game.LoadScene(loc.x, loc.y, loc.z)
    -- high camera looking down at the spot
    Game.SetCamPos(cam, loc.x + 25.0, loc.y - 25.0, loc.z + 30.0)
    Game.PointCamAtCoord(cam, loc.x, loc.y, loc.z)
end

local function destroyCamera()
    if cam then
        Game.SetCamActive(cam, false)
        Game.SetCamPropagate(cam, false)
        Game.ActivateScriptedCams(false, false)
        Game.DestroyCam(cam)
        cam = nil
    end
end

local function closeSpawnUI()
    if spawnUI then
        QBCore.DestroyUI(spawnUI)
        spawnUI = nil
    end
end

local function uiError(message)
    if spawnUI then WebUI.CallEvent(spawnUI, "error", { message }) end
end

-- Must run inside a Thread. Moves the ped to the location if it's safe land.
-- Returns true on success, or false + reason.
local function placePedAt(loc)
    local p = ped()
    Game.FreezeCharPosition(p, true)
    Game.SetCharCoordinates(p, loc.x, loc.y, loc.z)
    Game.RequestCollisionAtPosn(loc.x, loc.y, loc.z)
    Game.LoadScene(loc.x, loc.y, loc.z)

    local groundZ = nil
    QBCore.WaitFor(function()
        Game.RequestCollisionAtPosn(loc.x, loc.y, loc.z)
        local found, z = Game.GetGroundZFor3dCoord(loc.x, loc.y, loc.z + 2.0)
        if found then groundZ = z end
        return groundZ ~= nil
    end, 5000)

    if not groundZ then
        return false, "No ground found at this spawn point."
    end

    local hasWater, waterZ = Game.GetWaterHeightNoWaves(loc.x, loc.y, loc.z + 2.0)
    if hasWater and waterZ > groundZ + 0.3 then
        return false, "This spawn point is in the water."
    end

    Game.SetCharCoordinates(p, loc.x, loc.y, loc.z)
    Game.SetCharHeading(p, loc.heading or 0.0)
    return true
end

function QBCore.OpenSpawnSelector()
    if spawnUI then return end
    -- called from inside a Thread (client/character.lua), screen is faded out
    Game.SetCharVisible(ped(), false)

    cam = Game.CreateCam(14)
    Game.SetCamActive(cam, true)
    Game.SetCamPropagate(cam, true)
    Game.ActivateScriptedCams(true, true)
    local character = QBCore.PlayerData or {}

    local list = {}
    if character.lastLocation then
        list[#list + 1] = { index = 0, label = "Last Location", description = "Where you were when you left." }
    end
    for i, loc in ipairs(Locations) do
        list[#list + 1] = { index = i, label = loc.label, description = loc.description or "" }
    end
    previewLocation(list[1] and list[1].index or 1)

    Thread.Pause(100) -- let a page closed just before (login / creator) finish closing
    spawnUI = QBCore.CreateUI("resource://qb-core/html/spawn/index.html")
    WebUI.SetFocus(spawnUI)
    QBCore.WaitUIReady(spawnUI) -- the list was sometimes sent before the page had loaded
    WebUI.CallEvent(spawnUI, "setLocations", {
        JSON.Encode(list),
        (character.firstname or "") .. " " .. (character.lastname or ""),
    })

    Thread.Pause(500) -- give the preview area a moment to stream in
    Game.DoScreenFadeIn(500)
end

---------------------------------------------------------------------------
-- Events from the spawn page
---------------------------------------------------------------------------

local function fromSpawnUI()
    return spawnUI ~= nil and WebUI.GetEventSource() == spawnUI and not busy
end

Events.Subscribe("qb-core:spawn:preview", function(index)
    if not fromSpawnUI() then return end
    previewLocation(math.floor(tonumber(index) or 1))
end)

Events.Subscribe("qb-core:spawn:choose", function(index)
    if not fromSpawnUI() then return end
    index = math.floor(tonumber(index) or -1)
    local loc = getLocation(index)
    if not loc then return end

    busy = true
    Thread.Create(function()
        Game.DoScreenFadeOut(300)
        QBCore.WaitFor(function() return Game.IsScreenFadedOut() end, 1000)

        local ok, reason = placePedAt(loc)
        if not ok then
            QBCore.Log("Spawn '" .. loc.label .. "' refused: " .. reason)
            previewLocation(index)
            Game.DoScreenFadeIn(300)
            uiError(reason .. " Pick another one.")
            busy = false
            return
        end

        chosen = index
        Events.CallRemote("qb-core:server:spawn", { index })
        -- continues in qb-core:client:spawnComplete once we're in the main session
    end)
end)

---------------------------------------------------------------------------
-- From the server: we are now in the main session
---------------------------------------------------------------------------

-- Send our position to the server regularly (saved as "Last Location")
local function startPositionSaving()
    Timer.SetInterval(SAVE_INTERVAL_MS, function()
        if not QBCore.Spawned then return end
        local p = ped()
        if Game.IsCharDead(p) or Game.IsCharInWater(p) then return end -- don't save bad spots
        local x, y, z = Game.GetCharCoordinates(p)
        local heading = Game.GetCharHeading(p)
        Events.CallRemote("qb-core:server:savePosition", { x, y, z, heading })
    end, 0)
end

Events.Subscribe("qb-core:client:spawnComplete", function(index)
    local loc = getLocation(chosen or index)
    Thread.Create(function()
        closeSpawnUI()
        destroyCamera()

        local p = ped()
        local character = QBCore.PlayerData

        -- in case the session switch reset our ped, put model/clothes/position back
        if character and not Game.IsCharModel(p, Game.GetHashKey(character.model)) then
            QBCore.SetPlayerModel(character.model)
            QBCore.ApplyAppearance(character.appearance)
            p = ped()
        end
        if loc then
            local x, y = Game.GetCharCoordinates(p)
            if math.abs(x - loc.x) > 5.0 or math.abs(y - loc.y) > 5.0 then
                Game.SetCharCoordinates(p, loc.x, loc.y, loc.z)
                Game.SetCharHeading(p, loc.heading or 0.0)
            end
        end

        Game.SetCharVisible(p, true)
        Game.FreezeCharPosition(p, false)
        Game.SetCharInvincible(p, false)
        QBCore.SetGameUIVisible(true)

        Game.DoScreenFadeIn(800)
        busy = false
        QBCore.Spawned = true
        startPositionSaving()
        Events.Call("qb-core:client:playerSpawned", { chosen or index })
    end)
end, true)
