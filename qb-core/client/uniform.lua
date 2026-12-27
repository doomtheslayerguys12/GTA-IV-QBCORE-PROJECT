-- Work uniforms (client side).
--   On duty the server sends the uniform: we remember our own clothes and put the uniform on.
--   Off duty (empty uniform) we put our own clothes back.
--   /uniform (boss): a wardrobe screen to design the uniform on your own character.

local Slots = QBCore.Config.Jobs.UniformSlots or {}

local ownOutfit = nil   -- our clothes while the uniform is on
local page = nil
local wardrobeJob = nil
local before = nil      -- clothes before the wardrobe opened (put back after save / cancel)

local function ped() return Game.GetPlayerChar(Game.GetPlayerId()) end

local function toInt(v) return math.floor(tonumber(v) or 0) end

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
        if d < Game.GetNumberOfCharDrawableVariations(p, id) then
            local textures = Game.GetNumberOfCharTextureVariations(p, id, d)
            Game.SetCharComponentVariation(p, id, d, textures > 0 and (t % textures) or 0)
        end
    end
end

Events.Subscribe("qb-core:client:uniform", function(json)
    if json and json ~= "" then
        local ok, list = pcall(JSON.Decode, json)
        if not ok or type(list) ~= "table" then return end
        if not ownOutfit then ownOutfit = readSlots() end
        applySlots(list)
    elseif ownOutfit then
        applySlots(ownOutfit)
        ownOutfit = nil
    end
end, true)

---------------------------------------------------------------------------
-- Wardrobe (/uniform)
---------------------------------------------------------------------------

local function sendState()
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
    WebUI.CallEvent(page, "state", { JSON.Encode(rows) })
end

local function closeWardrobe(restore)
    if not page then return end
    if restore and before then applySlots(before) end
    before = nil
    WebUI.SetFocus(-1)
    WebUI.Destroy(page)
    page = nil
end

Events.Subscribe("qb-core:client:wardrobeOpen", function(job, label, gender, json)
    if page then return end
    wardrobeJob = job
    before = readSlots()
    if json and json ~= "" then
        local ok, list = pcall(JSON.Decode, json)
        if ok and type(list) == "table" then applySlots(list) end -- start from the saved uniform
    end
    page = WebUI.Create("resource://qb-core/html/wardrobe/index.html", 1920, 1080, true)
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
    local drawables = Game.GetNumberOfCharDrawableVariations(p, id)
    if drawables <= 0 then return end
    drawable = drawable % drawables
    local textures = Game.GetNumberOfCharTextureVariations(p, id, drawable)
    texture = textures > 0 and (texture % textures) or 0
    Game.SetCharComponentVariation(p, id, drawable, texture)
    sendState()
end)

Events.Subscribe("qb-core:wardrobe:save", function()
    if not fromPage() then return end
    Events.CallRemote("qb-core:server:uniformSave", { wardrobeJob, JSON.Encode(readSlots()) })
    -- own clothes back; if you're on duty the server puts the new uniform on right away
    closeWardrobe(true)
end)

Events.Subscribe("qb-core:wardrobe:cancel", function()
    if fromPage() then closeWardrobe(true) end
end)
