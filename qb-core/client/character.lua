-- Character creator + loading (client side).
-- The creator changes your own ped live, a scripted camera shows it as a preview.

local Cfg = QBCore.Config.Characters

local COMPONENTS = { 0, 1, 2, 4, 5, 6, 7, 8, 10 } -- 9 (teeth) left out, 3 = the duffel bag (only via /bag)
local BAG_COMPONENT = 3 -- accessory slot: drawable 1 is the duffel bag (addons/mp-bag), 0 = nothing

local function noBag(p) Game.SetCharComponentVariation(p, BAG_COMPONENT, 0, 0) end
local PROPS = { 0, 1 }                                 -- 0 = hats, 1 = glasses (max 2 props at once)

-- Heights are measured from the ground the ped stands on (its feet)
local CAMERA_VIEWS = {
    body = { dist = 3.0, camZ = 1.1, lookZ = 0.9 },
    face = { dist = 0.9, camZ = 1.6, lookZ = 1.58 },
    legs = { dist = 1.6, camZ = 0.6, lookZ = 0.45 },
}

local creatorUI = nil
local cam = nil
local busy = false
local origin = nil -- { x, y, z, groundZ, heading } where the ped stands during the creator
local current = { gender = "male", modelIndex = 1 }

QBCore.PlayerData = nil

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function toInt(v)
    return math.floor(tonumber(v) or 0)
end

local function playerId() return Game.GetPlayerId() end
local function ped() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function waitFor(check, timeoutMs)
    local waited = 0
    while not check() and waited < timeoutMs do
        Thread.Pause(10)
        waited = waited + 10
    end
    return check()
end

-- Must run inside a Thread. Returns true if the model was applied.
local function setPlayerModel(modelName)
    local hash = Game.GetHashKey(modelName)
    Game.RequestModel(hash)
    local loaded = waitFor(function()
        Game.RequestModel(hash)
        return Game.HasModelLoaded(hash)
    end, 5000)
    if not loaded then
        QBCore.Log("Could not load ped model " .. modelName)
        return false
    end
    Game.ChangePlayerModel(playerId(), hash)
    Game.MarkModelAsNoLongerNeeded(hash)
    Game.SetCharDefaultComponentVariation(ped()) -- the ped handle changes with the model
    noBag(ped())
    return true
end

local function applyAppearance(appearance)
    local p = ped()
    for _, c in ipairs(appearance.components or {}) do
        if toInt(c.id) ~= BAG_COMPONENT then -- old saves may still have the bag in here
            Game.SetCharComponentVariation(p, toInt(c.id), toInt(c.drawable), toInt(c.texture))
        end
    end
    Game.ClearAllCharProps(p)
    for _, pr in ipairs(appearance.props or {}) do
        if toInt(pr.prop) >= 0 then
            Game.SetCharPropIndexTexture(p, toInt(pr.id), toInt(pr.prop), toInt(pr.texture))
        end
    end
end

-- What the ped is wearing right now (this is what gets saved)
local function readAppearance()
    local p = ped()
    local out = { components = {}, props = {} }
    for _, id in ipairs(COMPONENTS) do
        out.components[#out.components + 1] = {
            id = id,
            drawable = Game.GetCharDrawableVariation(p, id),
            texture = Game.GetCharTextureVariation(p, id),
        }
    end
    for _, id in ipairs(PROPS) do
        local prop = Game.GetCharPropIndex(p, id)
        out.props[#out.props + 1] = {
            id = id,
            prop = prop,
            texture = prop >= 0 and Game.GetCharPropTextureIndex(p, id) or 0,
        }
    end
    return out
end

-- Full state for the creator page (current choice + how many options exist)
local function buildState()
    local p = ped()
    local state = {
        gender = current.gender,
        modelIndex = current.modelIndex,
        modelCount = #Cfg.Models[current.gender],
        components = {},
        props = {},
    }
    for _, id in ipairs(COMPONENTS) do
        local d = Game.GetCharDrawableVariation(p, id)
        state.components[#state.components + 1] = {
            id = id,
            drawable = d,
            texture = Game.GetCharTextureVariation(p, id),
            drawables = Game.GetNumberOfCharDrawableVariations(p, id),
            textures = Game.GetNumberOfCharTextureVariations(p, id, d),
        }
    end
    for _, id in ipairs(PROPS) do
        local prop = Game.GetCharPropIndex(p, id)
        state.props[#state.props + 1] = {
            id = id,
            prop = prop,
            texture = prop >= 0 and Game.GetCharPropTextureIndex(p, id) or 0,
            props = Game.GetNumberOfCharPropVariations(p, id),
            textures = prop >= 0 and Game.GetNumberOfCharPropTextureVariations(p, id, prop) or 0,
        }
    end
    return state
end

local function sendState()
    if creatorUI then
        -- sent as JSON text so the lists always arrive as real JS arrays
        WebUI.CallEvent(creatorUI, "setState", { JSON.Encode(buildState()) })
    end
end

-- Put the ped on the creator spot. It is not frozen (freezing kept it floating in the air);
-- player control is off, so it just stands there on the ground.
local function holdPed()
    local p = ped()
    Game.FreezeCharPosition(p, false)
    Game.SetCharCoordinates(p, origin.x, origin.y, origin.z)
    Game.SetCharHeading(p, origin.heading)
    Game.SetCharInvincible(p, true)
end

-- Load map + collision around the creator spot and find the ground height there.
-- Must run inside a Thread.
local function prepareCreatorSpot()
    local loc = Cfg.CreatorLocation
    origin = { x = loc.x, y = loc.y, z = loc.z, heading = loc.heading or 0.0 }

    -- keep the ped still while the area streams in, so it can't fall through the map
    local p = ped()
    Game.SetCharCoordinates(p, origin.x, origin.y, origin.z)
    Game.FreezeCharPosition(p, true)

    Game.RequestCollisionAtPosn(origin.x, origin.y, origin.z)
    Game.LoadScene(origin.x, origin.y, origin.z)

    local groundZ = nil
    waitFor(function()
        Game.RequestCollisionAtPosn(origin.x, origin.y, origin.z)
        local found, z = Game.GetGroundZFor3dCoord(origin.x, origin.y, origin.z + 2.0)
        if found then groundZ = z end
        return groundZ ~= nil
    end, 5000)

    if not groundZ then
        QBCore.Log("Could not find the ground at the creator location, check CreatorLocation in config.lua")
        groundZ = origin.z - 1.0
    end
    origin.groundZ = groundZ
end

local function setCameraView(name)
    local v = CAMERA_VIEWS[name] or CAMERA_VIEWS.body
    local rad = math.rad(origin.heading)
    local fx, fy = -math.sin(rad), math.cos(rad) -- direction the ped is facing
    local gz = origin.groundZ
    Game.SetCamPos(cam, origin.x + fx * v.dist, origin.y + fy * v.dist, gz + v.camZ)
    Game.PointCamAtCoord(cam, origin.x, origin.y, gz + v.lookZ)
end

local function setGameUIVisible(visible)
    Game.DisplayHud(visible)
    Game.DisplayRadar(visible)
    Game.SetPlayerControl(playerId(), visible)
end

---------------------------------------------------------------------------
-- Creator open / close
---------------------------------------------------------------------------

local function openCreator()
    Thread.Create(function()
        busy = true
        Game.DoScreenFadeOut(300)
        waitFor(function() return Game.IsScreenFadedOut() end, 1000)

        setGameUIVisible(false)
        prepareCreatorSpot()

        current = { gender = "male", modelIndex = 1 }
        setPlayerModel(Cfg.Models.male[1])
        holdPed()
        Thread.Pause(300) -- let the ped settle on the ground before the fade-in

        cam = Game.CreateCam(14)
        setCameraView("body")
        Game.SetCamActive(cam, true)
        Game.SetCamPropagate(cam, true)
        Game.ActivateScriptedCams(true, true)

        creatorUI = QBCore.CreateUI("resource://qb-core/html/creator/index.html")
        WebUI.SetFocus(creatorUI)
        WebUI.CallEvent(creatorUI, "countries", { JSON.Encode(Cfg.Nationalities or {}) })
        sendState()

        Game.DoScreenFadeIn(500)
        busy = false
    end)
end

local function closeCreator()
    if creatorUI then
        QBCore.DestroyUI(creatorUI)
        creatorUI = nil
    end
    if cam then
        Game.SetCamActive(cam, false)
        Game.SetCamPropagate(cam, false)
        Game.ActivateScriptedCams(false, false)
        Game.DestroyCam(cam)
        cam = nil
    end
    -- the player stays frozen / without HUD: the spawn selector comes next
end

---------------------------------------------------------------------------
-- Events from the creator page (only accepted from our own WebUI)
---------------------------------------------------------------------------

local function fromCreator()
    return creatorUI ~= nil and WebUI.GetEventSource() == creatorUI and not busy
end

-- Change gender or model (needs a thread: models load over several frames)
Events.Subscribe("qb-core:creator:setModel", function(gender, index)
    if not fromCreator() then return end
    local list = Cfg.Models[gender]
    if not list then return end
    index = toInt(index)
    if index < 1 then index = #list elseif index > #list then index = 1 end

    busy = true
    Thread.Create(function()
        if setPlayerModel(list[index]) then
            current = { gender = gender, modelIndex = index }
        end
        holdPed()
        sendState()
        busy = false
    end)
end)

Events.Subscribe("qb-core:creator:setComponent", function(id, drawable, texture)
    if not fromCreator() then return end
    local p = ped()
    id, drawable, texture = toInt(id), toInt(drawable), toInt(texture)

    local drawables = Game.GetNumberOfCharDrawableVariations(p, id)
    if drawables <= 0 then return end
    drawable = drawable % drawables -- wrap around

    local textures = Game.GetNumberOfCharTextureVariations(p, id, drawable)
    texture = textures > 0 and (texture % textures) or 0

    Game.SetCharComponentVariation(p, id, drawable, texture)
    sendState()
end)

Events.Subscribe("qb-core:creator:setProp", function(id, prop, texture)
    if not fromCreator() then return end
    local p = ped()
    id, prop, texture = toInt(id), toInt(prop), toInt(texture)

    local count = Game.GetNumberOfCharPropVariations(p, id)
    -- options are -1 (none) .. count-1, wrap around
    prop = ((prop + 1) % (count + 1)) - 1

    if prop < 0 then
        Game.ClearCharProp(p, id)
    else
        local textures = Game.GetNumberOfCharPropTextureVariations(p, id, prop)
        texture = textures > 0 and (texture % textures) or 0
        Game.SetCharPropIndexTexture(p, id, prop, texture)
    end
    sendState()
end)

Events.Subscribe("qb-core:creator:randomize", function()
    if not fromCreator() then return end
    Game.SetCharRandomComponentVariation(ped())
    noBag(ped())
    sendState()
end)

Events.Subscribe("qb-core:creator:camera", function(view)
    if not fromCreator() or not cam then return end
    setCameraView(view)
end)

Events.Subscribe("qb-core:creator:rotate", function(degrees)
    if not fromCreator() then return end
    Game.SetCharHeading(ped(), origin.heading + (tonumber(degrees) or 0))
end)

Events.Subscribe("qb-core:creator:save", function(firstname, lastname, birthdate, nationality)
    if not fromCreator() then return end
    Events.CallRemote("qb-core:server:createCharacter", {
        {
            firstname = firstname,
            lastname = lastname,
            birthdate = birthdate,
            nationality = nationality,
            gender = current.gender,
            model = Cfg.Models[current.gender][current.modelIndex],
        },
        readAppearance(),
    })
end)

---------------------------------------------------------------------------
-- Events from the server
---------------------------------------------------------------------------

Events.Subscribe("qb-core:client:openCreator", function()
    if not creatorUI then openCreator() end
end, true)

Events.Subscribe("qb-core:client:creatorError", function(message)
    if creatorUI then
        WebUI.CallEvent(creatorUI, "error", { message })
    end
end, true)

-- Called for an existing character after login, and after creating a new one
Events.Subscribe("qb-core:client:loadCharacter", function(character)
    QBCore.PlayerData = character
    local fromCreatorScreen = creatorUI ~= nil

    Thread.Create(function()
        Game.DoScreenFadeOut(300)
        waitFor(function() return Game.IsScreenFadedOut() end, 1000)

        if fromCreatorScreen then
            closeCreator() -- ped already wears the chosen clothes
        else
            setGameUIVisible(false)
            setPlayerModel(character.model)
            applyAppearance(character.appearance)
        end

        -- keep the ped safe and still until a spawn point is chosen
        local p = ped()
        Game.FreezeCharPosition(p, true)
        Game.SetCharInvincible(p, true)

        QBCore.Log("Playing as " .. character.firstname .. " " .. character.lastname .. " (" .. character.citizenid .. ")")
        Events.Call("qb-core:client:characterLoaded", { character })
        QBCore.OpenSpawnSelector() -- client/spawn.lua (fades the screen back in)
    end)
end, true)

-- Shared with client/spawn.lua
QBCore.WaitFor = waitFor
QBCore.SetPlayerModel = setPlayerModel
QBCore.ApplyAppearance = applyAppearance
QBCore.SetGameUIVisible = setGameUIVisible
