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

    -- Scoreboard level: minutes played with this character (server/scoreboard.lua)
    addColumnIfMissing("characters", "playtime", "INTEGER NOT NULL DEFAULT 0")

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
    -- 1 = has a bank account (opened by an accountant). Characters that already had money keep their account.
    addColumnIfMissing("characters", "account_open", "INTEGER")
    Database.Execute("UPDATE characters SET account_open = 1 WHERE account_open IS NULL AND bank IS NOT NULL", {})

    -- Loans. status: offered | active | repaid | defaulted | declined
    --   mode: installments (paid every day automatically) | duedate (pay everything before due_at)
    --   box_id: safe deposit box locked as collateral; employer: job that deducts salary for it
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS loans (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            citizenid    TEXT    NOT NULL,
            principal    INTEGER NOT NULL,
            interest     INTEGER NOT NULL,
            total        INTEGER NOT NULL,
            paid         INTEGER NOT NULL DEFAULT 0,
            mode         TEXT    NOT NULL,
            days         INTEGER NOT NULL,
            installment  INTEGER NOT NULL DEFAULT 0,
            next_due     INTEGER NOT NULL DEFAULT 0,
            due_at       INTEGER NOT NULL DEFAULT 0,
            missed       INTEGER NOT NULL DEFAULT 0,
            status       TEXT    NOT NULL,
            box_id       INTEGER,
            employer     TEXT,
            accountant   TEXT    NOT NULL,
            purpose      TEXT    NOT NULL DEFAULT '',
            seized       TEXT,
            created_at   INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_loans_owner ON loans(citizenid)", {})

    -- Debit cards for ATMs. status: active | blocked (wrong PIN) | replaced (a new card was issued)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS bank_cards (
            number     TEXT    PRIMARY KEY,
            citizenid  TEXT    NOT NULL,
            pin_hash   TEXT    NOT NULL,
            salt       TEXT    NOT NULL,
            status     TEXT    NOT NULL DEFAULT 'active',
            tries      INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_cards_owner ON bank_cards(citizenid)", {})

    -- Investments. product: savings | fund | term. status: open | closed
    --   units: fund units bought (amount / price), rate: % (savings per day, term for the whole term)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS investments (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            citizenid   TEXT    NOT NULL,
            product     TEXT    NOT NULL,
            principal   INTEGER NOT NULL,
            units       REAL    NOT NULL DEFAULT 0,
            rate        REAL    NOT NULL DEFAULT 0,
            days        INTEGER NOT NULL DEFAULT 0,
            created_at  INTEGER NOT NULL,
            matures_at  INTEGER NOT NULL DEFAULT 0,
            status      TEXT    NOT NULL DEFAULT 'open',
            payout      INTEGER,
            closed_at   INTEGER
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_invest_owner ON investments(citizenid)", {})
    -- Market fund price history (one row per hour)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS fund_prices (
            ts    INTEGER PRIMARY KEY,
            price REAL    NOT NULL
        )
    ]], {})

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

    -- Jobs: one row per employed character
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS job_members (
            citizenid  TEXT    PRIMARY KEY,
            job        TEXT    NOT NULL,
            role       TEXT    NOT NULL,
            hired_by   TEXT    NOT NULL,
            hired_at   INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_job_members_job ON job_members(job)", {})

    -- Safe deposit boxes (id = the box number the customer types)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS safe_boxes (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            owner      TEXT    NOT NULL,
            size       TEXT    NOT NULL,
            pass_hash  TEXT    NOT NULL,
            salt       TEXT    NOT NULL,
            items      TEXT    NOT NULL DEFAULT '[]',
            paid_until INTEGER NOT NULL,
            created_at INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_safe_boxes_owner ON safe_boxes(owner)", {})

    -- Bank branches (QBConfig.Money.Branches): staff work at one branch, a safe deposit box is in one branch.
    -- Everything that existed before belongs to branch 0 (the Algonquin bank).
    addColumnIfMissing("job_members", "branch", "INTEGER NOT NULL DEFAULT 0")
    -- Personal work e-mail (e.g. john.smith@branch1.bankofliberty.lc), freed when fired / quitting
    addColumnIfMissing("job_members", "work_email", "TEXT")

    -- Job applications from JobLine (server/portal.lua): the branch manager handles them in the Work app
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS job_applications (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            job        TEXT    NOT NULL,
            branch     INTEGER NOT NULL DEFAULT 0,
            citizenid  TEXT    NOT NULL,
            name       TEXT    NOT NULL,
            role       TEXT    NOT NULL,
            email      TEXT    NOT NULL,
            phone      TEXT,
            username   TEXT,
            reason     TEXT    NOT NULL,
            status     TEXT    NOT NULL DEFAULT 'new',
            created_at INTEGER NOT NULL
        )
    ]], {})
    Database.Execute("CREATE INDEX IF NOT EXISTS idx_job_applications ON job_applications(job, branch)", {})

    -- Things admins place in game (e.g. the interview room via /roomedit): one JSON value per key
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS world_settings (
            key        TEXT PRIMARY KEY,
            data       TEXT NOT NULL,
            updated_by TEXT,
            updated_at INTEGER
        )
    ]], {})
    addColumnIfMissing("safe_boxes", "branch", "INTEGER NOT NULL DEFAULT 0")

    -- Work uniforms per job and gender (designed in game by the boss with /uniform)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS job_uniforms (
            job        TEXT    NOT NULL,
            gender     TEXT    NOT NULL,
            components TEXT    NOT NULL,
            updated_by TEXT    NOT NULL,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY (job, gender)
        )
    ]], {})

    -- Small server settings (e.g. the bank vault passcode, stored hashed)
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS server_settings (
            key        TEXT PRIMARY KEY,
            value      TEXT NOT NULL,
            updated_by TEXT,
            updated_at INTEGER
        )
    ]], {})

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

    -- Bag positions on the character (set in game with /bagedit), one row per bag model
    Database.Execute([[
        CREATE TABLE IF NOT EXISTS bag_positions (
            model      TEXT    PRIMARY KEY,
            data       TEXT    NOT NULL,
            updated_by TEXT    NOT NULL,
            updated_at INTEGER NOT NULL
        )
    ]], {})
end

Events.Subscribe("resourceStop", function(resourceName)
    if resourceName == QBCore.ResourceName and QBCore.DB.Connected then
        Database.Close()
        QBCore.DB.Connected = false
    end
end)
