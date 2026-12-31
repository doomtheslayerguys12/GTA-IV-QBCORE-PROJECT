-- Bags (client side): a bag from the game files in your hand, seen by every player,
-- with the game's "walking with a shopping bag" arm animation.
--   /bag          next bag (holdall, grocery bag, carrier bags, paper bag)
--   /bag off      remove it (hand bag and the duffel bag on your back)
--   /bagedit      move / turn the bag in game with the keyboard, ENTER saves it (admins)
-- Positions saved with /bagedit (table bag_positions) are used for everyone.

local BAGS = {
    -- anim: the game's ambient bag animations (amb@bag_a_* = carrier / paper bags, amb@bag_b_* = grocery bag)
    { model = "CJ_HOLDALL2",      label = "Holdall (duffel bag)", anim = "a" },
    { model = "AMB_GROCERYBAG",   label = "Grocery bag",          anim = "a" }, -- the bag_b pose did not look good
    { model = "AMB_CARRIERBAG01", label = "Carrier bag 1",        anim = "a" },
    { model = "AMB_CARRIERBAG02", label = "Carrier bag 2",        anim = "a" },
    { model = "AMB_PAPERBAG01",   label = "Paper bag",            anim = "a" },
    -- worn on the back: clothing item (Accessory = component 3, item 1) added to the multiplayer peds
    -- by addons/mp-bag (item 0 = nothing). Only offered when the ped has that item.
    { worn = true, label = "Duffel bag (on your back)" },
}
local BY_MODEL = {}
for _, b in ipairs(BAGS) do if b.model then BY_MODEL[b.model] = b end end

local WORN = { component = 3, drawable = 1 } -- the duffel bag item in the Accessory slot

-- positions saved in game (copied from the database) - used until the server sends the saved ones
local DEFAULTS = {
    CJ_HOLDALL2      = { bone = 1232, x = 0.25, y = -0.01, z = -0.01, rx = 0, ry = 270, rz = 0 },
    AMB_GROCERYBAG   = { bone = 1232, x = 0.51, y = -0.03, z = 0.20,  rx = -42, ry = 39, rz = 72 },
    AMB_CARRIERBAG01 = { bone = 1232, x = 0.02, y = 0.01,  z = -0.01, rx = 0, ry = 0, rz = 0 },
    AMB_CARRIERBAG02 = { bone = 1232, x = 0.05, y = 0.01,  z = 0.0,   rx = 0, ry = 0, rz = 0 },
    AMB_PAPERBAG01   = { bone = 1232, x = 0.05, y = 0.0,   z = 0.0,   rx = 0, ry = -6, rz = 0 },
}
local DEFAULT = { bone = 1232, x = 0.05, y = 0.0, z = -0.10, rx = 0.0, ry = 0.0, rz = 0.0 }

-- Holding animation: "walk_create" from amb@bag_a_create.wad / amb@bag_b_create.wad (chosen in OpenIV),
-- held as a pose while you carry the bag.
-- If a name does not play, the next one in the list is tried.
local ANIM = {
    a = { dict = "amb@bag_a_create", names = { "walk_create" } },
    b = { dict = "amb@bag_b_create", names = { "walk_create" } },
}

local BONES = { { id = 1232, name = "right hand" }, { id = 1216, name = "left hand" },
                { id = 1202, name = "spine (back)" } }

local KEY = { LEFT = 203, RIGHT = 205, UP = 200, DOWN = 208, PGUP = 201, PGDN = 209,
              R = 19, B = 48, LSHIFT = 42, ENTER = 28, BACKSPACE = 14,
              ONE = 2, TWO = 3, THREE = 4, ZERO = 11 }

local saved = {}  -- [model] = position (from the server)
local index = 0
local bag, bagModel, bagLabel = nil, nil, nil
local editing = false

local function myPed() return Game.GetPlayerChar(Game.GetPlayerId()) end
local function say(text, ms) Game.PrintStringWithLiteralStringNow("STRING", text, ms or 4000, 1) end

local function copy(t) local c = {} for k, v in pairs(t) do c[k] = v end return c end
local function posFor(model) return copy(saved[model] or DEFAULTS[model] or DEFAULT) end
local pos = copy(DEFAULT) -- position of the bag on the character

-- a bag object (only on this game; every player makes their own copy) attached to a ped
local function createBagObject(model, ped)
    local hash = Game.GetHashKey(model)
    Game.RequestModel(hash)
    for _ = 1, 150 do
        if Game.HasModelLoaded(hash) then break end
        Thread.Pause(20)
        Game.RequestModel(hash)
    end
    if not Game.HasModelLoaded(hash) then return nil end
    local x, y, z = Game.GetCharCoordinates(ped)
    local ok, obj = pcall(Game.CreateObjectNoOffset, hash, x, y, z, false)
    Game.MarkModelAsNoLongerNeeded(hash)
    if not ok or not obj then return nil end
    pcall(Game.SetObjectCollision, obj, false)
    -- inside a building the bag must be in the same room as the ped, or it isn't drawn
    local okKey, key = pcall(Game.GetKeyForCharInRoom, ped)
    if okKey and key and key ~= 0 then pcall(Game.AddObjectToInteriorRoomByKey, obj, key) end
    return obj
end

local function attachTo(obj, ped, p)
    pcall(Game.DetachObject, obj, false)
    pcall(Game.AttachObjectToPed, obj, ped, p.bone, p.x, p.y, p.z,
        math.rad(p.rx), math.rad(p.ry), math.rad(p.rz), false)
end

local function deleteObject(obj)
    pcall(Game.DetachObject, obj, false)
    pcall(Game.DeleteObject, obj)
end

---------------------------------------------------------------------------
-- Holding animation (upper body only, so you can walk / run with it)
---------------------------------------------------------------------------

local animFound = {} -- [key] = anim name that plays, or false = none of the names works
local animPlaying = nil -- { dict, name } on our ped

local function loadAnims(dict)
    pcall(Game.RequestAnims, dict)
    for _ = 1, 100 do
        local ok, loaded = pcall(Game.HaveAnimsLoaded, dict)
        if ok and loaded then return true end
        Thread.Pause(20)
    end
    return false
end

local function isPlaying(ped, dict, name)
    local ok, playing = pcall(Game.IsCharPlayingAnim, ped, dict, name)
    return ok and playing
end

local function playLoop(ped, dict, name)
    local ok = pcall(Game.TaskPlayAnimSecondaryUpperBody, ped, name, dict, 4.0, true, false, false, true, -1)
    if not ok then pcall(Game.TaskPlayAnim, ped, name, dict, 4.0, true, false, false, true, -1) end
end

local function stopHoldAnim()
    if animPlaying then
        if isPlaying(myPed(), animPlaying[1], animPlaying[2]) then pcall(Game.ClearCharSecondaryTask, myPed()) end
        animPlaying = nil
    end
end

local function startHoldAnim(def)
    local a = def and ANIM[def.anim]
    if not a or animFound[def.anim] == false then return end
    if not loadAnims(a.dict) then
        animFound[def.anim] = false
        return QBCore.Log("bag anim: dictionary " .. a.dict .. " did not load")
    end
    local ped = myPed()
    local name = animFound[def.anim]
    if name then
        playLoop(ped, a.dict, name)
    else
        -- first time: find which name exists in this dictionary
        for _, n in ipairs(a.names) do
            playLoop(ped, a.dict, n)
            Thread.Pause(150)
            if isPlaying(ped, a.dict, n) then name = n; break end
        end
        animFound[def.anim] = name or false
        QBCore.Log("bag anim " .. a.dict .. ": " .. tostring(name or "no name in the list plays"))
        if not name then return end
    end
    animPlaying = { a.dict, name }
end

---------------------------------------------------------------------------
-- Our own bag
---------------------------------------------------------------------------

local function removeBag()
    if bag then
        deleteObject(bag)
        bag = nil
        stopHoldAnim()
        Events.CallRemote("qb-core:server:bagSet", { "" }) -- the others remove it too
    end
end

local function attach()
    if bag then attachTo(bag, myPed(), pos) end
end

-- the duffel bag worn on the back (a clothing item, so everyone sees it like any other clothes)
local wearing = false

local function hasWornBag(ped)
    local ok, n = pcall(Game.GetNumberOfCharDrawableVariations, ped, WORN.component)
    return ok and type(n) == "number" and n > WORN.drawable
end

local function takeOffWorn()
    if not wearing then return end
    wearing = false
    pcall(Game.SetCharComponentVariation, myPed(), WORN.component, 0, 0) -- item 0 = no accessory
end

local function putOnWorn(def)
    local ped = myPed()
    if not hasWornBag(ped) then return false end
    pcall(Game.SetCharComponentVariation, ped, WORN.component, WORN.drawable, 0)
    wearing = true
    say(def.label .. "  -  /bag = next   /bag off")
    return true
end

local function spawnBag(def)
    removeBag()
    takeOffWorn()
    if def.worn then
        if not putOnWorn(def) then say("This character can't wear the duffel bag") end
        return
    end
    local obj = createBagObject(def.model, myPed())
    if not obj then return say("Could not create " .. def.model) end
    bag, bagModel, bagLabel = obj, def.model, def.label
    pos = posFor(def.model)
    attach()
    Events.CallRemote("qb-core:server:bagSet", { def.model }) -- everyone sees it
    say(def.label .. "  -  /bag = next   /bag off   /bagedit = move it")
    startHoldAnim(def)
end

local function boneName(id)
    for _, b in ipairs(BONES) do if b.id == id then return b.name end end
    return "bone " .. id
end

-- keyboard editor: arrows / PgUp / PgDn move, hold R to turn, SHIFT = fine, B = bone, ENTER = save
local function editor()
    if editing then return end
    if not bag then return say("No bag - use /bag first") end
    editing = true
    QBCore.BagEditing = true -- the phone ignores its key (arrow up) while editing
    local before = copy(pos)
    local pid = Game.GetPlayerId()
    Game.SetPlayerControl(pid, false)
    local hintTick = 0
    while editing do
        Thread.Pause(0)
        if not bag or Game.IsCharDead(myPed()) then break end
        if not (Chat.IsInputActive() or WebUI.GetFocus() ~= -1) then
            local fine = Game.IsGameKeyboardKeyPressed(KEY.LSHIFT)
            local turn = Game.IsGameKeyboardKeyPressed(KEY.R)
            local step = turn and (fine and 0.5 or 3.0) or (fine and 0.002 or 0.01)
            local a, b, c = 0, 0, 0
            if Game.IsGameKeyboardKeyPressed(KEY.LEFT) then a = a - 1 end
            if Game.IsGameKeyboardKeyPressed(KEY.RIGHT) then a = a + 1 end
            if Game.IsGameKeyboardKeyPressed(KEY.UP) then b = b + 1 end
            if Game.IsGameKeyboardKeyPressed(KEY.DOWN) then b = b - 1 end
            if Game.IsGameKeyboardKeyPressed(KEY.PGUP) then c = c + 1 end
            if Game.IsGameKeyboardKeyPressed(KEY.PGDN) then c = c - 1 end
            if a ~= 0 or b ~= 0 or c ~= 0 then
                if turn then
                    pos.rx, pos.ry, pos.rz = pos.rx + b * step, pos.ry + a * step, pos.rz + c * step
                else
                    pos.x, pos.y, pos.z = pos.x + a * step, pos.y + b * step, pos.z + c * step
                end
                attach()
            end
            -- quick quarter turns: 1 / 2 / 3 = turn 90 degrees around each axis, 0 = no turn at all
            local function wrap(v) v = (v + 180) % 360 - 180 return v end
            if Game.IsGameKeyboardKeyJustPressed(KEY.ONE) then pos.rx = wrap(pos.rx + 90); attach() end
            if Game.IsGameKeyboardKeyJustPressed(KEY.TWO) then pos.ry = wrap(pos.ry + 90); attach() end
            if Game.IsGameKeyboardKeyJustPressed(KEY.THREE) then pos.rz = wrap(pos.rz + 90); attach() end
            if Game.IsGameKeyboardKeyJustPressed(KEY.ZERO) then pos.rx, pos.ry, pos.rz = 0, 0, 0; attach() end
            if Game.IsGameKeyboardKeyJustPressed(KEY.B) then
                local i = 1
                for n, bn in ipairs(BONES) do if bn.id == pos.bone then i = n end end
                pos.bone = BONES[i % #BONES + 1].id
                attach()
            end
            if Game.IsGameKeyboardKeyJustPressed(KEY.ENTER) then
                Events.CallRemote("qb-core:server:bagSave", { bagModel, JSON.Encode(pos) })
                break
            end
            if Game.IsGameKeyboardKeyJustPressed(KEY.BACKSPACE) then
                pos = before
                attach()
                say("Bag edit cancelled", 2000)
                break
            end
        end
        hintTick = hintTick + 1
        if hintTick % 10 == 1 then
            say(string.format("%s on %s   pos %.3f %.3f %.3f   turn %.0f %.0f %.0f~n~" ..
                "ARROWS / PGUP PGDN = move   hold R = turn   1 2 3 = quarter turn   0 = reset turn~n~SHIFT = fine   B = bone   ENTER = save   BACKSPACE = cancel",
                bagLabel, boneName(pos.bone), pos.x, pos.y, pos.z, pos.rx, pos.ry, pos.rz), 600)
        end
    end
    editing = false
    QBCore.BagEditing = false
    Game.SetPlayerControl(pid, true)
end

---------------------------------------------------------------------------
-- Other players' bags: each game draws its own copy on their character
---------------------------------------------------------------------------

local others = {} -- [serverID] = { model, obj, ped }
local mySid = nil

local function dropOther(sid)
    local o = others[sid]
    if o and o.obj then deleteObject(o.obj) end
    others[sid] = nil
end

Events.Subscribe("qb-core:client:bagPositions", function(json)
    local d = JSON.Decode(json)
    if type(d) ~= "table" then return end
    saved = d
    if bag and not editing and saved[bagModel] then
        pos = copy(saved[bagModel])
        attach()
    end
    for _, o in pairs(others) do
        if o.obj and o.ped then attachTo(o.obj, o.ped, posFor(o.model)) end
    end
end, true)

Events.Subscribe("qb-core:client:bagHolders", function(json)
    local list = JSON.Decode(json)
    if type(list) ~= "table" then return end
    if not mySid then
        local ok, sid = pcall(Player.GetServerID, Game.GetPlayerId())
        if ok then mySid = sid end
    end
    local seen = {}
    for _, e in ipairs(list) do
        local sid, model = e[1], e[2]
        if sid ~= mySid and type(model) == "string" and BY_MODEL[model] then
            seen[sid] = true
            if others[sid] and others[sid].model ~= model then dropOther(sid) end
            if not others[sid] then others[sid] = { model = model } end
        end
    end
    for sid in pairs(others) do
        if not seen[sid] then dropOther(sid) end
    end
end, true)

-- the other player's character comes and goes (streaming): make / remove the bag object with it
local function otherPed(sid)
    local ok, id = pcall(Player.GetIDFromServerID, sid)
    if not ok or not id or id < 0 or not Game.IsNetworkPlayerActive(id) then return nil end
    local ped = Game.GetPlayerChar(id)
    if ped and Game.DoesCharExist(ped) then return ped end
    return nil
end

Thread.Create(function()
    while true do
        Thread.Pause(500)
        for sid, o in pairs(others) do
            local ped = otherPed(sid)
            local dead = ped and Game.IsCharDead(ped)
            if not ped or dead then
                if o.obj then deleteObject(o.obj); o.obj = nil end
                o.ped = nil
            elseif not o.obj or o.ped ~= ped then
                if o.obj then deleteObject(o.obj) end
                o.obj = createBagObject(o.model, ped)
                o.ped = ped
                if o.obj then attachTo(o.obj, ped, posFor(o.model)) end
            end
        end
    end
end)

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

Events.Subscribe("chatCommand", function(message)
    local cmd, rest = message:match("^(/%S+)%s*(.*)$")
    if not cmd then return end
    cmd = cmd:lower()
    if cmd == "/bagoff" then cmd, rest = "/bag", "off" end
    if cmd == "/bag" then
        if rest == "off" then
            editing = false
            removeBag()
            -- also the duffel bag on the back, even if it was picked in the creator / wardrobe
            wearing = true
            local ok, d = pcall(Game.GetCharDrawableVariation, myPed(), WORN.component)
            if ok and d == WORN.drawable then takeOffWorn() else wearing = false end
            return say("Bag removed")
        end
        if editing then return end
        index = index % #BAGS + 1
        local def = BAGS[index]
        Thread.Create(function() spawnBag(def) end)
    elseif cmd == "/bagedit" then
        Thread.Create(editor)
    end
end)

-- our bag: gone after dying; the holding animation comes back after the phone is put away
Thread.Create(function()
    while true do
        Thread.Pause(500)
        local ped = myPed()
        if bag and not editing and Game.IsCharDead(ped) then
            removeBag()
        elseif bag and animPlaying then
            local phone = QBCore.PhoneHandState
            local okCar, inCar = pcall(Game.IsCharInAnyCar, ped)
            if (phone == nil or phone == "away") and not (okCar and inCar)
                and not isPlaying(ped, animPlaying[1], animPlaying[2]) then
                playLoop(ped, animPlaying[1], animPlaying[2])
            end
        end
    end
end)
