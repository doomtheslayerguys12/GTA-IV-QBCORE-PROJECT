-- SQLite connection + table setup for qb-core

QBCore.DB = { Connected = false }

local ok, err = pcall(Database.Connect, 1, QBCore.Config.DatabaseFile)
if ok then
    QBCore.DB.Connected = true
    QBCore.Log("Connected to SQLite database '" .. QBCore.Config.DatabaseFile .. "'")
else
    QBCore.Log("ERROR: could not open SQLite database: " .. tostring(err))
end

if QBCore.DB.Connected then
    -- Accounts (one per real person). Characters will get their own table later.
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS users (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            username      TEXT    NOT NULL UNIQUE COLLATE NOCASE,
            password_hash TEXT    NOT NULL,
            salt          TEXT    NOT NULL,
            created_at    INTEGER NOT NULL,
            last_login    INTEGER
        )
    ]], {})

    Database.Execute("PRAGMA foreign_keys = ON", {})

    -- Characters (each belongs to one user account)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS characters (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            citizenid   TEXT    NOT NULL UNIQUE,
            user_id     INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            firstname   TEXT    NOT NULL,
            lastname    TEXT    NOT NULL,
            birthdate   TEXT    NOT NULL,
            gender      TEXT    NOT NULL,
            model       TEXT    NOT NULL,
            appearance  TEXT    NOT NULL,
            created_at  INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_characters_user ON characters(user_id)", {})

    -- Add columns that newer versions need to tables that already exist
    local function addColumnIfMissing(tbl, column, definition)
        for _, col in ipairs(Database.Select("PRAGMA table_info(" .. tbl .. ")", {})) do
            if col.name == column then return end
        end
        Database.Execute("ALTER TABLE " .. tbl .. " ADD COLUMN " .. column .. " " .. definition, {})
        QBCore.Log("Database: added column " .. tbl .. "." .. column)
    end

    -- Last position (for "Last Location" spawn)
    addColumnIfMissing("characters", "last_x", "REAL")
    addColumnIfMissing("characters", "last_y", "REAL")
    addColumnIfMissing("characters", "last_z", "REAL")
    addColumnIfMissing("characters", "last_heading", "REAL")

    -- Phone: every character gets a phone number and an e-mail address
    addColumnIfMissing("characters", "phone_number", "TEXT")
    addColumnIfMissing("characters", "email", "TEXT")

    Database.Execute([[
        CREATE TABLE IF NOT EXISTS phone_contacts (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            citizenid  TEXT    NOT NULL,
            name       TEXT    NOT NULL,
            number     TEXT    NOT NULL,
            created_at INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_contacts_owner ON phone_contacts(citizenid)", {})

    Database.Execute([[
        CREATE TABLE IF NOT EXISTS phone_messages (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            sender     TEXT    NOT NULL,
            receiver   TEXT    NOT NULL,
            body       TEXT    NOT NULL,
            is_read    INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_messages_sender ON phone_messages(sender)", {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_messages_receiver ON phone_messages(receiver)", {})

    Database.Execute([[
        CREATE TABLE IF NOT EXISTS phone_mails (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            sender     TEXT    NOT NULL,
            receiver   TEXT    NOT NULL,
            subject    TEXT    NOT NULL,
            body       TEXT    NOT NULL,
            is_read    INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_mails_receiver ON phone_mails(receiver)", {})

    Database.Execute([[
        CREATE TABLE IF NOT EXISTS phone_calls (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            caller     TEXT    NOT NULL,
            callee     TEXT    NOT NULL,
            status     TEXT    NOT NULL,
            created_at INTEGER NOT NULL
        )
    ]], {})

    -- Photos are stored as JPEG data URLs ("data:image/jpeg;base64,...")
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS phone_photos (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            citizenid  TEXT    NOT NULL,
            data       TEXT    NOT NULL,
            created_at INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_photos_owner ON phone_photos(citizenid)", {})

    -- Pictures sent in messages / mails (a copy, so deleting from your gallery doesn't break them)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS phone_attachments (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            data       TEXT    NOT NULL,
            created_at INTEGER NOT NULL
        )
    ]], {})
    addColumnIfMissing("phone_messages", "attachment_id", "INTEGER")
    addColumnIfMissing("phone_mails", "attachment_id", "INTEGER")

    -- Inventory: JSON list of { slot, name, amount, info } (NULL = new character, gets starter items)
    addColumnIfMissing("characters", "inventory", "TEXT")

    -- Nationality (chosen in the creator; shown on the ID card)
    addColumnIfMissing("characters", "nationality", "TEXT")

    -- Bank balance (NULL = not set up yet: gets the start money on the next spawn)
    addColumnIfMissing("characters", "bank", "INTEGER")

    -- Bank history. amount is + (money in) or - (money out); balance is the balance after it.
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS bank_transactions (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            citizenid   TEXT    NOT NULL,
            kind        TEXT    NOT NULL,
            amount      INTEGER NOT NULL,
            balance     INTEGER NOT NULL,
            description TEXT    NOT NULL,
            created_at  INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_bank_owner ON bank_transactions(citizenid)", {})

    -- Bank doors + ATMs, placed in game by admins with /addbank and /addatm
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS money_spots (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            kind       TEXT    NOT NULL,
            label      TEXT    NOT NULL,
            x          REAL    NOT NULL,
            y          REAL    NOT NULL,
            z          REAL    NOT NULL,
            created_by TEXT    NOT NULL,
            created_at INTEGER NOT NULL
        )
    ]], {})
end

Events.Subscribe("resourceStop", function(resourceName)
    if resourceName == QBCore.ResourceName and QBCore.DB.Connected then
        Database.Close()
        QBCore.DB.Connected = false
    end
end)
