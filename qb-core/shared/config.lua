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
    UseKey = 18,             -- E: use a bank / ATM when standing at it
    UseRange = 1.5,          -- metres from the spot

    -- Map icons (GTA IV blip sprite / colour numbers; sprite nil = default icon)
    BankBlip = { sprite = nil, colour = 2, scale = 0.9 },
    ATMBlip  = { sprite = nil, colour = 2, scale = 0.6 },

    -- Bank and ATM locations are kept in the database (table money_spots), placed in game by admins:
    --   /addbank <name>  bank door: deposit, withdraw, transfer, history
    --   /addatm <name>   ATM: withdraw and deposit only
    --   /delatm          remove the nearest bank or ATM (within 5 m)
    --   /atms            how many are placed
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
