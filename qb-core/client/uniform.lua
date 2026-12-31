-- Work uniforms (client side).
--   On duty the server sends the uniform: we remember our own clothes and put the uniform on.
--   A uniform can also turn you into another ped (QBConfig.Jobs.UniformPeds, e.g. the security guard).
--   Off duty (empty uniform) we put our own character and clothes back.
--   /uniform (boss): a wardrobe screen to design the uniform on yourself.
--
-- Uniform JSON: either a list of { id, drawable, texture } (clothes only) or
-- { model = "M_M_securityman", components = { ... } } (a ped model with its clothes).

local Slots = QBCore.Config.Jobs.UniformSlots or {}
local Peds = QBCore.Config.Jobs.UniformPeds or {}

local ownOutfit = nil   -- our clothes while the uniform is on
local wornModel = nil   -- the uniform's ped model we're wearing (nil = our own character)
local page = nil
local wardrobeJob = nil
local before = nil      -- clothes before the wardrobe opened (put back after save / cancel)
local beforeModel = nil -- ped model before the wardrobe opened (nil = own character)
local pedIndex = 0      -- wardrobe: 0 = own character, else an index into Peds

local function ped() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function toInt(v) return math.floor(tonumber(v) or 0) end

-- model changes take a moment (loading the model): run them one after the other
local busy = false
local function queue(fn)
    Thread.Create(function()
        while busy do Thread.Pause(50) end
        busy = true
        local ok, err = pcall(fn)
        if not ok then QBCore.Log("uniform: " .. tostring(err)) end
        busy = false
    end)
end

-- current clothes in the uniform slots
local function readSlots()
    local p = ped()
    local list = {}
    for _, s in ipairs(Slots) do
        list[#list + 1] = { id = s.id, drawable = Game.GetCharDrawableVariation(p, s.id), texture = Game.GetCharTextureVariation(p, s.id) }
    end
    return list
end

local function applySlots(list)
    local p = ped()
    for _, c in ipairs(list or {}) do
        local id, d, t = toInt(c.id), toInt(c.drawable), toInt(c.texture)
        -- slot 3 = the duffel bag (only via /bag); old saved uniforms may still have it
        if id ~= 3 and d < Game.GetNumberOfCharDrawableVariations(p, id) then
            local textures = Game.GetNumberOfCharTextureVariations(p, id, d)
            Game.SetCharComponentVariation(p, id, d, textures > 0 and (t % textures) or 0)
        end
    end
end

-- JSON -> model (or nil), clothes list
local function parseUniform(json)
    if not json or json == "" then return nil, nil end
    local ok, data = pcall(JSON.Decode, json)
    if not ok or type(data) ~= "table" then return nil, nil end
    if type(data.components) == "table" or type(data.model) == "string" then
        local model = type(data.model) == "string" and data.model ~= "" and data.model or nil
        return model, data.components or {}
    end
    return nil, data
end

local function pedSlot(model)
    if not model then return 0 end
    for i, pd in ipairs(Peds) do
        if pd.model:lower() == model:lower() then return i end
    end
    return 0
end

-- back to our own character (model + face/hair/clothes from the character creator); inside a Thread
local function ownCharacter()
    local me = QBCore.PlayerData
    if not me or not me.model then return end
    QBCore.SetPlayerModel(me.model)
    if me.appearance then QBCore.ApplyAppearance(me.appearance) end
end

-- inside a Thread: become `model` (nil = own character) if we aren't already
local function wearModel(model)
    if model then
        if not wornModel or wornModel:lower() ~= model:lower() then
            if QBCore.SetPlayerModel(model) then wornModel = model end
        end
    elseif wornModel then
        ownCharacter()
        wornModel = nil
    end
end

Events.Subscribe("qb-core:client:uniform", function(json)
    local model, list = parseUniform(json)
    queue(function()
        if list then
            if not ownOutfit and not wornModel then ownOutfit = readSlots() end
            local hadModel = wornModel
            wearModel(model)
            -- swapped from a ped uniform back to our own body: own clothes first, then the uniform on top
            if hadModel and not model and ownOutfit then applySlots(ownOutfit) end
            applySlots(list)
        else
            wearModel(nil)
            if ownOutfit then applySlots(ownOutfit) end
            ownOutfit = nil
        end
    end)
end, true)

---------------------------------------------------------------------------
-- Wardrobe (/uniform)
---------------------------------------------------------------------------

local function pedLabel()
    if pedIndex == 0 then return "Own character" end
    return Peds[pedIndex].label or Peds[pedIndex].model
end

local function sendState()
    if not page then return end
    local p = ped()
    local rows = {}
    for _, s in ipairs(Slots) do
        local d = Game.GetCharDrawableVariation(p, s.id)
        rows[#rows + 1] = {
            id = s.id, label = s.label,
            drawable = d, drawables = Game.GetNumberOfCharDrawableVariations(p, s.id),
            texture = Game.GetCharTextureVariation(p, s.id), textures = Game.GetNumberOfCharTextureVariations(p, s.id, d),
        }
    end
    WebUI.CallEvent(page, "state", { JSON.Encode(rows), pedLabel(), pedIndex, #Peds + 1 })
end

local function closeWardrobe(restore)
    if not page then return end
    local slots, model = before, beforeModel
    before, beforeModel = nil, nil
    WebUI.SetFocus(-1)
    QBCore.DestroyUI(page)
    page = nil
    if restore then
        queue(function()
            wearModel(model)
            if slots then applySlots(slots) end
        end)
    end
end

Events.Subscribe("qb-core:client:wardrobeOpen", function(job, label, gender, json)
    if page then return end
    wardrobeJob = job
    before = readSlots()
    beforeModel = wornModel
    local model, list = parseUniform(json)
    pedIndex = pedSlot(model)
    if pedIndex == 0 then model = nil end -- a ped no longer in the config list: start from your own body
    queue(function() -- start from the saved uniform
        wearModel(model)
        if list then applySlots(list) end
        sendState()
    end)
    page = QBCore.CreateUI("resource://qb-core/html/wardrobe/index.html")
    WebUI.SetFocus(page)
    Thread.Create(function()
        Thread.Pause(300) -- let the page load
        if not page then return end
        WebUI.CallEvent(page, "open", { label, gender })
        sendState()
    end)
end, true)

local function fromPage() return page ~= nil and WebUI.GetEventSource() == page end

Events.Subscribe("qb-core:wardrobe:set", function(id, drawable, texture)
    if not fromPage() then return end
    local p = ped()
    id, drawable, texture = toInt(id), toInt(drawable), toInt(texture)
    if id == 3 then return end -- the duffel bag slot is not part of uniforms
    local drawables = Game.GetNumberOfCharDrawableVariations(p, id)
    if drawables <= 0 then return end
    drawable = drawable % drawables
    local textures = Game.GetNumberOfCharTextureVariations(p, id, drawable)
    texture = textures > 0 and (texture % textures) or 0
    Game.SetCharComponentVariation(p, id, drawable, texture)
    sendState()
end)

-- the Ped row: own character or one of the uniform peds
Events.Subscribe("qb-core:wardrobe:ped", function(step)
    if not fromPage() then return end
    local count = #Peds + 1
    pedIndex = (pedIndex + (toInt(step) >= 0 and 1 or -1) + count) % count
    local model = pedIndex > 0 and Peds[pedIndex].model or nil
    queue(function()
        wearModel(model)
        if not model and before and not beforeModel then applySlots(before) end -- own body: your clothes
        sendState()
    end)
end)

Events.Subscribe("qb-core:wardrobe:save", function()
    if not fromPage() then return end
    local data = readSlots()
    if pedIndex > 0 then data = { model = Peds[pedIndex].model, components = data } end
    Events.CallRemote("qb-core:server:uniformSave", { wardrobeJob, JSON.Encode(data) })
    -- back as you were; if you're on duty the server puts the new uniform on right away
    closeWardrobe(true)
end)

Events.Subscribe("qb-core:wardrobe:cancel", function()
    if fromPage() then closeWardrobe(true) end
end)
