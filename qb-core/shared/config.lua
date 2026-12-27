-- qb-core configuration (shared between server and client)

QBConfig = {}

QBConfig.ServerName = "QBCore IV"
QBConfig.Debug = true -- print extra [qb-core] logs to the console

-- SQLite database file (created automatically if it doesn't exist)
QBConfig.DatabaseFile = "qbcore.db"

-- Account (login / signup) rules
QBConfig.Auth = {
    UsernameMin = 3,
    UsernameMax = 16,
    PasswordMin = 6,
    PasswordMax = 64,
    MaxFailedAttempts = 5, -- kick after this many wrong passwords
    HashRounds = 1000,     -- SHA-256 rounds per password (higher = slower to crack)
}

-- Sessions: players in different sessions can't see or hurt each other.
-- Until they spawn, every player is alone in session (PrivateBase + their server id).
QBConfig.Sessions = {
    Main = 0,           -- the shared world everyone plays in
    PrivateBase = 1000, -- login / creator / spawn selection happen here
}

-- Spawn points shown after login / character creation.
-- Only use spots on land: stand there in game, type /pos and paste the numbers.
-- Spawning is refused if there is no ground or there is water at the spot.
QBConfig.SpawnLocations = {
    {
        label = "City Street",
        description = "The street where characters are created.",
        x = -341.36, y = 1144.80, z = 14.79, heading = 0.0,
    },
    {
        label = "Spawn Point 2",
        description = "Rename me in config.lua",
        x = -478.88, y = 672.85, z = 9.53, heading = 99.1,
    },
    {
        label = "Spawn Point 3",
        description = "Rename me in config.lua",
        x = -221.39, y = 429.79, z = 14.32, heading = 234.6,
    },
    {
        label = "Spawn Point 4",
        description = "Rename me in config.lua",
        x = 1120.28, y = -652.83, z = 13.27, heading = 279.2,
    },
    -- { label = "My spot", description = "Short text", x = 0.0, y = 0.0, z = 0.0, heading = 0.0 },
}

-- Proximity voice chat (WebRTC inside the WebUI; audio goes player-to-player,
-- the game server only relays the small connection messages).
-- Every player must enable: HappinessMP launcher -> Options -> WebUI -> "Allow Microphone".
QBConfig.Voice = {
    Enabled = true,
    ShowHud = true, -- mic indicator + who is talking, bottom-right of the screen

    -- How far your voice carries. Change with /voice whisper|normal|shout
    Ranges = {
        { name = "Whisper", distance = 3.0 },
        { name = "Normal",  distance = 10.0 },
        { name = "Shout",   distance = 25.0 },
    },
    DefaultRange = 2, -- index in Ranges

    -- Keys (IDs from https://happinessmp.net/docs/game/keys)
    Keys = {
        CycleRange = 87, -- F11: Whisper -> Normal -> Shout
        ToggleMute = 50, -- M:   mute / unmute your mic
        PushToTalk = 49, -- N:   hold to talk (only when PushToTalk = true below)
    },
    PushToTalk = true, -- false = open mic (voice activated), true = only while holding the key

    -- STUN server used to connect players across the internet (not needed on LAN).
    -- Players behind very strict NAT may also need a TURN server here.
    IceServers = {
        { urls = "stun:stun.l.google.com:19302" },
    },
}

-- Smartphone
QBConfig.Phone = {
    OpenKey = 200,       -- Up arrow (key IDs: https://happinessmp.net/docs/game/keys)
    NumberPrefix = "555",
    EmailDomain = "lcmail.net",
    MaxContacts = 200,
    MaxPhotos = 50,      -- photos per character (each ~30-80 KB in the database)
    RingTimeout = 30,    -- seconds before an unanswered call stops ringing
    PrivateCalls = true,       -- during a call your voice goes ONLY to the other caller (nearby players hear nothing)
    OpenMicDuringCalls = true, -- during a call you don't need to hold push-to-talk
    -- Camera mode keys
    CameraShootKey = 28, -- Enter
    CameraExitKey = 14,  -- Backspace
}

-- Inventory (items are listed in shared/items.lua)
QBConfig.Inventory = {
    OpenKey = 23,          -- I
    Slots = 40,            -- pocket slots
    MaxWeight = 120000,    -- grams (120 kg)
    GroundSlots = 30,      -- slots in one pile of items on the ground
    DropRange = 2.0,       -- metres: how close you must stand to a pile to see it in your inventory
    DropLifetime = 900,    -- seconds before a pile on the ground disappears (0 = never)
    GiveRange = 3.0,       -- metres: "Give" goes to the closest player within this distance
    UseCooldown = 1,       -- seconds between using items
    MaxHealth = 200,       -- full health of a GTA IV player (check yours with /hp)

    -- Account usernames (the login name) allowed to use /giveitem <item> <amount> [server id]
    Admins = {
         "chinesegod",
    },

    -- What a brand-new character starts with
    StarterItems = {
        { name = "water",    amount = 2 },
        { name = "sandwich", amount = 2 },
        { name = "bandage",  amount = 1 },
    },
}

-- Money: cash is the "cash" inventory item, the bank balance is saved on the character
QBConfig.Money = {
    StartCash = 500,         -- given once to every character (new ones, and old ones on their next spawn)
    StartBank = 5000,
    MaxTransaction = 1000000, -- biggest single deposit / withdraw / transfer
    SelfServiceLimit = 5000,  -- most per transaction at bank doors, ATMs and the phone; more needs a cashier
    -- Debit cards: issued by a cashier / accountant at the counter (the customer picks a 4-digit PIN).
    -- ATMs need a card + PIN. A new card blocks the old one (lost / stolen). Wrong PIN MaxPinTries times = blocked.
    Card = { Fee = 0, MaxPinTries = 3 },
    UseKey = 18,             -- E: use a bank / ATM when standing at it
    UseRange = 1.5,          -- metres from the spot

    -- The game has one bank interior (the Bank of Liberty, Algonquin). Every other bank door leads into it:
    -- E at the door -> inside the Bank of Liberty; walking out its front door -> back at the door you used.
    -- Bank spots closer than KeepScreenWithin metres to the interior keep the old bank screen.
    BankInterior = {
        enabled = true,
        entry = { x = -21.50, y = -466.00, z = 15.41, heading = 270.0 },  -- just inside, facing the counters
        -- walking out the front doors: past this line (x smaller than exitX) between minY and maxY
        exit = { exitX = -29.2, minY = -472.0, maxY = -461.0, minZ = 12.0, maxZ = 19.0 },
        KeepScreenWithin = 80.0,
    },

    -- Map icons (GTA IV blip sprite / colour numbers; sprite nil = default icon)
    BankBlip = { sprite = nil, colour = 2, scale = 0.9 },
    ATMBlip  = { sprite = nil, colour = 2, scale = 0.6 },

    -- Bank and ATM locations are kept in the database (table money_spots), placed in game by admins:
    --   /addbank <name>  bank door: deposit, withdraw, transfer, history
    --   /addatm <name>   ATM: withdraw and deposit only
    --   /delatm          remove the nearest bank or ATM (within 5 m)
    --   /atms            how many are placed
    --
    -- DefaultSpots: written into the database only when it has no spots at all
    -- (a fresh / deleted qbcore.db), so these locations are never lost.
    -- After that, the database is used and /addatm /delatm changes it.
    DefaultSpots = {
        { kind = "atm",  label = "ATM - Liberty City",             x = 937.55,   y = -554.71, z = 14.13 },
        { kind = "bank", label = "Bank of Liberty - Liberty City", x = 947.58,   y = -550.50, z = 14.59 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 927.39,   y = -289.44, z = 18.40 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 896.40,   y = -308.65, z = 18.09 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1158.82,  y = -233.19, z = 23.04 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1318.91,  y = -26.55,  z = 28.26 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1177.85,  y = 146.33,  z = 32.67 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1221.79,  y = 172.40,  z = 32.56 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1633.19,  y = 437.74,  z = 29.16 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1789.89,  y = 842.66,  z = 16.58 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 2297.63,  y = 453.47,  z = 6.08 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1197.98,  y = 635.97,  z = 38.68 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 1194.99,  y = 1708.81, z = 17.75 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 573.52,   y = 1399.90, z = 10.99 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -249.91,  y = 1362.46, z = 25.13 },
        { kind = "bank", label = "Bank of Liberty - Liberty City", x = -249.60,  y = 1369.57, z = 25.02 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -249.91,  y = 1372.65, z = 25.02 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -406.37,  y = 1190.25, z = 14.76 },
        { kind = "bank", label = "Bank of Liberty - Liberty City", x = -400.81,  y = 1195.94, z = 14.76 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -393.45,  y = 1203.18, z = 14.76 },
        { kind = "bank", label = "Bank of Liberty - Liberty City", x = 50.31,    y = 1119.00, z = 14.71 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 50.24,    y = 1112.47, z = 14.67 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 50.24,    y = 1109.67, z = 14.67 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 52.48,    y = 514.01,  z = 14.66 },
        { kind = "bank", label = "Bank of Liberty - Liberty City", x = 54.72,    y = 519.29,  z = 14.66 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 52.76,    y = 522.42,  z = 15.05 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -220.34,  y = 217.89,  z = 14.78 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -330.98,  y = 244.44,  z = 14.82 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 11.31,    y = -619.75, z = 14.76 },
        { kind = "atm",  label = "ATM - Liberty City",             x = 11.01,    y = -622.82, z = 14.77 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -1150.26, y = 1281.39, z = 24.55 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -1221.34, y = 1346.99, z = 22.05 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -1242.86, y = 1125.49, z = 19.58 },
        { kind = "atm",  label = "ATM - Liberty City",             x = -1476.73, y = 655.79,  z = 20.06 },
    },
}

-- Bank heist: Bank of Liberty. Route: lobby -> door 1 ("Bank" doorway) -> vault door 1 -> stairs -> vault door 2 -> 6 lockers
QBConfig.Heist = {
    Name = "Bank of Liberty",
    Lobby = { x = -21.81, y = -466.04, z = 15.41 }, -- alarm blip + where people are sent if stuck
    MinPlayers = 2,         -- players online needed to start (set 1 to test alone)
    ResetMinutes = 60,      -- after the alarm, the bank locks up and refills this long after
    UseKey = 18,            -- E
    UseRange = 1.5,
    -- C4 on vault door 2: planted -> countdown -> explosion (hurts anyone close) -> the door is blown open
    C4 = {
        Seconds = 15,               -- fuse
        Prop = "EC_BOMB",           -- the game's bomb prop, placed at the foot of the door while it ticks
        ExplosionType = 0,          -- 0 = grenade-sized blast
        ExplosionSize = 1.0,
    },
    -- Passcode doors (vault doors 1 and 2): the bank boss sets the codes with /vaultcode <digits> (door 1)
    -- and /vaultcode2 <digits> (door 2); employees type them on the keypad at the door.
    Keypad = {
        MinLength = 4, MaxLength = 8,
        OpenSeconds = 60,      -- the door closes by itself after this (an employee can close it sooner with E)
        ExitSeconds = 15,      -- someone inside presses E to get out: open this long
        MaxTries = 3,          -- wrong codes in a row before a lockout
        LockoutSeconds = 60,
        SetterRoles = { boss = true }, -- bank roles allowed to change the code
    },

    -- No NPCs inside the bank (box around the lobby, back office, stairs and vault; players are not affected)
    NoNpcArea = {
        min = { x = -30.0, y = -486.0, z = 5.0 },
        max = { x = 8.0,   y = -458.0, z = 21.0 },
        centre = { x = -11.0, y = -472.0, z = 12.0 }, radius = 17.0,
    },
    LootSeconds = 8,        -- time to empty one locker

    -- The front doors are locked in free roam. The client unlocks them near the bank.
    -- Game models from the GTAMods wiki. Positions: stand at the front door and type /bankdoor (admin).
    FrontDoor = {
        Models = { "cj_bank_door_L", "cj_bank_door_R" },
        Positions = { -- found with /bankdoor (door model found at each)
            { x = -28.23, y = -464.22, z = 15.41 }, -- entrance 1
            { x = -28.12, y = -469.13, z = 15.41 }, -- entrance 2
            { x = -23.77, y = -466.70, z = 15.41 }, -- inner doors
        },
    },

    -- Locked points, in order. x/y/z/heading = where you stood facing through the door.
    --   use      metres along the heading where you stand to use the tool (negative = before the spot)
    --   barrier  metres along the heading where the invisible wall is while locked
    --   width    how wide that wall is
    --   tool     item needed (used up); game = minigame ("lockpick", "hack") or "c4" (planted, fuse, blast)
    Doors = {
        { label = "Back office door", x = -6.69, y = -474.00, z = 15.41, heading = 283.3,
          use = 0.0, barrier = 1.5, width = 3.0, tool = "lockpick", game = "lockpick",
          staffJob = "bank",
          -- Employees with a Company ID press E: the door opens for badgeSeconds (customers can follow).
          badge = true, badgeSeconds = 8,
          -- The doorway is empty in the map, so the game's office door is placed in it.
          -- fixedFrame = middle of the doorway (where you stood), frameHeading = facing into the office;
          -- line it up in game with /vaultdoor adjust (admin), Enter saves.
          swing = { model = "BM_lawyerDoor", fixedFrame = { x = -6.59, y = -473.84, z = 15.41 },
                    -- hinge/turn placed in game with /vaultdoor adjust (2026-12-27); a newer save on the server wins
                    frameHeading = 305.8, hinge = { x = -0.58, y = 0.55, z = 0.25 }, turn = 323.2,
                    openAngle = 90.0, seconds = 1.2 } },
        { label = "Vault door 1",     x = 1.75,  y = -464.66, z = 15.41, heading = 287.7,
          use = -0.5, barrier = 0.5, width = 3.0, tool = "hack_laptop", game = "hack",
          staffJob = "bank", -- staff (and customers they escort) walk through to the safe deposit boxes
          passcode = "vault_passcode", -- employees open it with the vault passcode (/vaultcode, see Keypad)
          -- A steel vault door is placed in the (doorless) vault frame and swings: shut while locked,
          -- opens after the hack or the employee passcode, shuts again after Keypad.OpenSeconds / on reset.
          -- Numbers come from the game's own bank layout (interiors/generic/public_2.ide):
          --   frameGuess   rough spot of the frame; the script finds the exact spot in game
          --   frameHeading which way the frame faces
          --   hinge        where the door's hinge sits, in the frame's own axes (x along, y through, z up)
          --   openAngle    how far it swings open (negative = out into the lobby)
          swing = { model = "CJ_VAULT_DOOR", frame = "CJ_VAULT_SURROUND",
                    frameGuess = { x = 1.73, y = -464.63, z = 15.96 }, frameHeading = 270.0,
                    hinge = { x = -0.85, y = -0.16, z = -0.25 }, turn = 0.0,
                    openAngle = -90.0, seconds = 4.0,
                    hideFrame = false,       -- true = hide the map's vault frame (the old open door was removed
                                             -- from lev4_bank_elec with OpenIV instead, so the frame stays)
                    frameCollision = true }, -- keep its solid walls so nobody slips past the edges of our door
        },
        { label = "Vault door 2",     x = -15.37, y = -473.82, z = 8.91, heading = 102.6,
          use = -1.0, barrier = 0.3, width = 3.0, tool = "c4", game = "c4",
          staffJob = "bank",
          passcode = "vault2_passcode", -- its own code (/vaultcode2)
          -- Same steel door as vault door 1. The map has the game's blown-open door here: it's hidden,
          -- and after the C4 goes off our door is swapped for that damaged model, which swings open.
          swing = { model = "CJ_VAULT_DOOR", frame = "CJ_VAULT_SURROUND",
                    frameGuess = { x = -15.33, y = -473.89, z = 9.46 }, frameHeading = 90.0,
                    hinge = { x = -0.85, y = -0.16, z = -0.25 }, turn = 0.0,
                    openAngle = -90.0, seconds = 4.0,
                    hideFrame = false, frameCollision = true,
                    mapDoor = "CJ_VAULT_DOOR_DAM",   -- the map's blown door here: kept hidden
                    blownModel = "CJ_VAULT_DOOR_DAM", blownAngle = -110.0, blownSeconds = 1.2 } },
    },

    -- The 6 lockers in the basement vault (heading = facing the locker)
    Lockers = {
        { x = -17.40, y = -476.02, z = 8.91, heading = 271.0 },
        { x = -17.40, y = -477.11, z = 8.91, heading = 277.2 },
        { x = -18.92, y = -477.48, z = 8.91, heading = 168.4 },
        { x = -21.35, y = -475.57, z = 8.91, heading = 91.7 },
        { x = -21.35, y = -472.44, z = 8.91, heading = 93.8 },
        { x = -17.03, y = -471.80, z = 8.91, heading = 274.2 },
    },

    -- What one locker gives (random amount between min and max)
    Loot = {
        { item = "cash",       min = 1500, max = 3500 },
        { item = "gold_bar",   min = 0,    max = 2 },
        { item = "silver_bar", min = 1,    max = 3 },
        { item = "diamond",    min = 0,    max = 3 },
    },
}

-- Jobs. One job per character. The boss (appointed by an admin) hires and fires the staff.
--   area      box players must be inside to go on duty and get paid
--   pay       paid into the bank every PayMinutes on duty
QBConfig.Jobs = {
    PayMinutes = 10,
    OfferSeconds = 60,  -- how long a job offer stays open (/acceptjob)

    -- Work uniforms: the boss designs them with /uniform (once per gender). Staff wear them on duty
    -- and get their own clothes back off duty. Only these clothing slots change (face / hair stay):
    UniformSlots = {
        { id = 1, label = "Shirt / top" },
        { id = 6, label = "Jacket" },
        { id = 2, label = "Trousers / skirt" },
        { id = 5, label = "Shoes" },
        { id = 4, label = "Hands / gloves" },
        { id = 3, label = "Accessory" },
        { id = 8, label = "Accessory 2" },
    },
    List = {
        bank = {
            label = "Bank of Liberty",
            area = { min = { x = -30.0, y = -486.0, z = 5.0 }, max = { x = 8.0, y = -458.0, z = 21.0 } },
            -- Default uniform (used until the boss saves another one with /uniform).
            -- id = clothing slot, drawable = style, texture = colour (both counted from 0:
            -- the wardrobe screen shows them +1, so "6 / 6" there = drawable 5 here)
            uniform = {
                male = {
                    { id = 1, drawable = 5, texture = 2 }, -- shirt / top: suit shirt + tie
                    { id = 6, drawable = 0, texture = 0 }, -- jacket
                    { id = 2, drawable = 4, texture = 2 }, -- trousers: suit trousers
                    { id = 5, drawable = 0, texture = 0 }, -- shoes
                    { id = 4, drawable = 0, texture = 0 }, -- hands
                    { id = 3, drawable = 0, texture = 0 }, -- accessory
                    { id = 8, drawable = 0, texture = 0 }, -- accessory 2
                },
                female = nil, -- not designed yet: a female boss / admin can save it with /uniform
            },
            roles = {
                boss       = { label = "Bank Manager",    pay = 250 },
                cashier    = { label = "Cashier",         pay = 150 },
                accountant = { label = "Accountant",      pay = 200 },
                helper     = { label = "Customer Helper", pay = 100 },
            },
        },
    },
}

-- Bank workstations: staff sit at a computer (E), log in with their Company ID and work by role.
--   counter seats: a customer stands at the window opposite (customer = where they stand) and asks for service
--   office seats:  back office, no customers (transactions, customer lookup, safe deposit boxes)
QBConfig.BankWork = {
    Job = "bank",
    UseKey = 18,          -- E
    SeatRange = 1.2,
    -- Where the seated body goes, from the seat spot: back = metres behind (onto the chair), up = height.
    -- This is the default; each seat can be placed in game with /sitadjust (admin, arrow keys, Enter saves).
    SitOffset = { back = 0.55, up = 0.0 },
    -- Hide the game's chair at each workstation (and its collision). Always done while Chair (below) is on,
    -- so there are never two chairs; this switch only matters with Chair off (empty desks).
    HideChairs = { enabled = false, models = { "GB_OFFICEch01" } },
    -- Our own chair, placed under the seated body so chair and sitting animation line up.
    -- back/side = metres from the body, heading = turn compared to the seat. Per seat in game: /sitadjust, Tab.
    Chair = { enabled = true, model = "GB_OFFICEch01", back = 0.05, side = 0.0, heading = 0.0 },
    -- Game animations used at the desks (seen in OpenIV under anim/)
    SitAnims = {
        transitionDict = "amb_sit_chair_f",     -- sit_down_front when sitting, get_up_front when standing
        idleDict = "amb@cafe_empty_idl",        -- the seated loop
        idleAnim = "sit_a",                     -- or "sit_b"
        sitDown = true,                         -- false = skip the sit-down move, go straight to the loop
    },
    CustomerRange = 1.3,
    RequestSeconds = 120, -- a customer's request waits this long for the employee
    OpenMicAtCounter = true, -- mic is open (no need to hold N) while using the counter / work computer
    Seats = {
        -- sit = body + chair placement, set in game with /sitadjust (2026-12-27). A newer one saved in game
        -- (server_settings) wins over these.
        { kind = "counter", x = -5.90,  y = -469.56, z = 15.91, heading = 118.3, customer = { x = -7.56,  y = -470.41, z = 15.41 },
          sit = { back = -0.46, side = 0.00, up = -0.36, cback = -0.07, cside = 0.00, chead = 181 } },
        { kind = "counter", x = -7.51,  y = -467.40, z = 15.91, heading = 143.0, customer = { x = -9.07,  y = -468.13, z = 15.41 },
          sit = { back = -0.23, side = 0.11, up = -0.40, cback = -0.04, cside = -0.01, chead = 163 } },
        { kind = "counter", x = -8.92,  y = -465.22, z = 15.91, heading = 138.5, customer = { x = -10.45, y = -466.05, z = 15.41 },
          sit = { back = -0.31, side = 0.00, up = -0.41, cback = -0.02, cside = 0.00, chead = 168 } },
        { kind = "counter", x = -10.40, y = -463.22, z = 15.91, heading = 130.6, customer = { x = -11.77, y = -464.05, z = 15.41 },
          sit = { back = -0.04, side = 0.00, up = -0.34, cback = -0.02, cside = 0.02, chead = 194 } },
        { kind = "counter", x = -11.66, y = -460.88, z = 15.91, heading = 126.7, customer = { x = -13.41, y = -461.57, z = 15.41 },
          sit = { back = -0.19, side = 0.00, up = -0.36, cback = -0.04, cside = 0.00, chead = 186 } },
        { kind = "office",  x = -3.84,  y = -466.29, z = 15.91, heading = 76.4,
          sit = { back = 0.27, side = 0.00, up = -0.40, cback = -0.02, cside = 0.00, chead = 185 } },
        { kind = "office",  x = -5.71,  y = -463.84, z = 15.91, heading = 238.0,
          sit = { back = -0.25, side = 0.00, up = -0.73, cback = 0.02, cside = 0.00, chead = 181 } },
        { kind = "office",  x = -8.85,  y = -459.55, z = 15.91, heading = 253.8,
          sit = { back = -0.46, side = -0.01, up = -0.42, cback = 0.05, cside = 0.04, chead = 173 } },
        { kind = "office",  x = -6.79,  y = -462.24, z = 15.91, heading = 53.3,
          sit = { back = 0.01, side = 0.14, up = -0.36, cback = -0.07, cside = 0.00, chead = 176 } },
    },

    -- Loans: the accountant offers terms within these limits, the customer accepts and picks how to repay:
    --   installments  equal payments taken from the bank every day; MissedToDefault misses = default
    --   duedate       pay it all back before the due date (/repayloan or at the counter); unpaid = default
    -- Default: the safe deposit box locked as collateral is emptied by the bank.
    Loans = {
        MaxAmount = 100000,
        MinInterest = 5, MaxInterest = 30,   -- percent, for the whole loan
        MinDays = 3, MaxDays = 30,
        MaxActive = 1,                       -- loans one customer can have at a time
        MissedToDefault = 3,
        SalaryPercent = 50,                  -- part of each paycheck the employer pays towards a registered loan
    },

    -- Investments (phone Bank app or an accountant at the counter). The customer picks one or more:
    --   savings  grows a fixed % every day, never loses
    --   fund     Liberty Market Fund: its price moves every hour (on average up, but it can drop)
    --   term     money locked for N days at a fixed rate, paid out automatically when it ends
    -- Taking money out of savings / fund within EarlyHours costs EarlyFeePercent.
    -- Ending a term early: you get your money back minus TermPenaltyPercent, no interest.
    Invest = {
        MinAmount = 100,
        MaxPerCustomer = 500000,  -- money one customer can have invested at once
        EarlyHours = 24,
        EarlyFeePercent = 2,
        SavingsDailyPercent = 1,
        Fund = { Name = "Liberty Market Fund", StartPrice = 100.0, HourlyDriftPercent = 0.08, HourlySwingPercent = 2.5 },
        Terms = {
            { days = 3,  percent = 5 },
            { days = 7,  percent = 12 },
            { days = 14, percent = 28 },
        },
        TermPenaltyPercent = 5,
    },

    -- Safe deposit boxes: keypads at the vault lockers (QBConfig.Heist.Lockers). Never touched by heists.
    SafeDeposit = {
        RentDays = 30,        -- rent is taken from the bank account every 30 days
        OpenMinutes = 5,      -- the box screen closes after this long
        KeypadRange = 1.3,
        MaxWrongTries = 5,    -- wrong passwords before a 10 minute lockout
        Sizes = {
            small  = { label = "Small",  slots = 5,  maxWeight = 10000, rent = 1000 },
            medium = { label = "Medium", slots = 10, maxWeight = 25000, rent = 2000 },
            large  = { label = "Large",  slots = 20, maxWeight = 60000, rent = 4000 },
        },
    },
}

-- Characters
QBConfig.Characters = {
    MaxPerUser = 1, -- characters each account can have

    NameMin = 2,
    NameMax = 16,
    BirthYearMin = 1930,
    BirthYearMax = 2008,

    -- Where the ped stands while creating a character (ground level, outdoors).
    -- Stand where you like in game, type /pos in chat and paste the numbers here.
    CreatorLocation = { x = -341.36, y = 1144.80, z = 14.79, heading = 0.0 },

    -- Ped models the player can pick, per gender. The first one is the default.
    -- More names: https://happinessmp.net/docs/game/models/peds
    -- (M_Y_MULTIPLAYER / F_Y_MULTIPLAYER have by far the most clothing options)
    Models = {
        male   = { "M_Y_MULTIPLAYER" },
        female = { "F_Y_MULTIPLAYER" },
    },

    -- Countries the player can pick as nationality (shown on the ID card). Add / remove freely.
    Nationalities = {
        "United States", "Canada", "Mexico", "Brazil", "Argentina", "Colombia", "Jamaica", "Puerto Rico",
        "Dominican Republic", "Cuba", "United Kingdom", "Ireland", "France", "Germany", "Italy", "Spain",
        "Portugal", "Netherlands", "Belgium", "Sweden", "Norway", "Denmark", "Finland", "Poland", "Russia",
        "Ukraine", "Serbia", "Croatia", "Bosnia and Herzegovina", "Albania", "Greece", "Turkey", "Romania",
        "Bulgaria", "Czech Republic", "Hungary", "Austria", "Switzerland", "China", "Japan", "South Korea",
        "Vietnam", "Philippines", "Thailand", "India", "Pakistan", "Bangladesh", "Nepal", "Sri Lanka",
        "Australia", "New Zealand", "Nigeria", "Ghana", "Kenya", "South Africa", "Egypt", "Morocco",
        "Israel", "Iran", "Iraq", "Saudi Arabia", "United Arab Emirates", "Lebanon",
    },
}
