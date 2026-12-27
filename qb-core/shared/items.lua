-- Every item that can exist in the inventory (shared: the server checks with it, the page shows it).
--
--   label        name shown in the inventory
--   icon         emoji shown in the slot
--   weight       grams per 1 item
--   description  text in the tooltip
--   unique       true = never stacks, one per slot (weapons get a serial number)
--   use          what using it does (the item is used up): health = +HP, fullHealth = true, armour = +armour
--   weapon       GTA IV weapon type given to the ped when equipped ("use" = equip / holster)
--   ammo         item name of the ammo this weapon fires (one item = one bullet)
--   throwable    true = the stack itself is the ammo (grenades, molotovs)
--
-- GTA IV weapon types: 1 Bat, 2 Pool cue, 3 Knife, 4 Grenade, 5 Molotov, 7 Pistol, 9 Combat pistol (Deagle),
-- 10 Pump shotgun, 11 Combat shotgun, 12 Micro SMG, 13 SMG (MP5), 14 Assault rifle (AK-47),
-- 15 Carbine rifle (M4), 16 Combat sniper, 17 Sniper rifle, 18 Rocket launcher

QBConfig.Items = {
    -- Documents (card = true: "use" shows it to you and the players next to you)
    id_card  = { label = "Citizen ID Card", icon = "🪪", weight = 50, unique = true, card = true, description = "Your official ID. Use it to show it to people around you." },
    debit_card = { label = "Debit Card", icon = "💳", weight = 10, unique = true, description = "Bank of Liberty debit card. Needed at ATMs (with your PIN)." },
    loan_document = { label = "Loan Document", icon = "📄", weight = 10, unique = true, description = "Bank of Liberty loan agreement. Show it to your boss so your salary pays the loan." },
    company_id = { label = "Company ID", icon = "📛", weight = 20, unique = true, description = "Staff badge. Opens the staff-only doors at your workplace." },

    -- Money (1 item = $1; weightless so carrying cash never fills your pockets)
    cash     = { label = "Cash", icon = "💵", weight = 0, description = "Dollar bills. Deposit it at a bank or ATM." },

    -- Food / drink / medical
    water    = { label = "Water Bottle", icon = "💧", weight = 500,  description = "Fresh water. Restores a little health.", use = { health = 5 } },
    sandwich = { label = "Sandwich",     icon = "🥪", weight = 300,  description = "A simple sandwich. Restores some health.", use = { health = 10 } },
    burger   = { label = "Burger",       icon = "🍔", weight = 400,  description = "Burger Shot classic. Restores health.",    use = { health = 15 } },
    bandage  = { label = "Bandage",      icon = "🩹", weight = 100,  description = "Stops the bleeding. +25 health.",           use = { health = 25 } },
    medkit   = { label = "Medical Kit",  icon = "🧰", weight = 1000, description = "Restores full health.",                     use = { fullHealth = true } },
    armour   = { label = "Body Armour",  icon = "🦺", weight = 3000, description = "Kevlar vest. +50 armour.",                  use = { armour = 50 } },

    -- Ammo (1 item = 1 round)
    pistol_ammo  = { label = "Pistol Ammo",  icon = "🟡", weight = 10, description = "For pistols." },
    smg_ammo     = { label = "SMG Ammo",     icon = "🟠", weight = 10, description = "For SMGs." },
    shotgun_ammo = { label = "Shotgun Shells", icon = "🔴", weight = 30, description = "For shotguns." },
    rifle_ammo   = { label = "Rifle Ammo",   icon = "🟤", weight = 15, description = "For assault rifles." },
    sniper_ammo  = { label = "Sniper Ammo",  icon = "⚫", weight = 30, description = "For sniper rifles." },

    -- Melee
    weapon_bat     = { label = "Baseball Bat", icon = "🏏", weight = 1000, unique = true, weapon = 1, description = "Melee weapon." },
    weapon_poolcue = { label = "Pool Cue",     icon = "🎱", weight = 600,  unique = true, weapon = 2, description = "Melee weapon." },
    weapon_knife   = { label = "Knife",        icon = "🔪", weight = 300,  unique = true, weapon = 3, description = "Melee weapon." },

    -- Throwables (the stack is the ammo)
    weapon_grenade = { label = "Grenade",  icon = "💣", weight = 400, weapon = 4, throwable = true, description = "Pull the pin, throw." },
    weapon_molotov = { label = "Molotov",  icon = "🍾", weight = 600, weapon = 5, throwable = true, description = "Burns everything." },

    -- Guns
    weapon_pistol        = { label = "Pistol",         icon = "🔫", weight = 1000, unique = true, weapon = 7,  ammo = "pistol_ammo",  description = "Semi-automatic pistol." },
    weapon_deagle        = { label = "Combat Pistol",  icon = "🔫", weight = 1500, unique = true, weapon = 9,  ammo = "pistol_ammo",  description = "Heavy .50 pistol." },
    weapon_shotgun       = { label = "Pump Shotgun",   icon = "🔫", weight = 3500, unique = true, weapon = 10, ammo = "shotgun_ammo", description = "Pump-action shotgun." },
    weapon_combatshotgun = { label = "Combat Shotgun", icon = "🔫", weight = 4000, unique = true, weapon = 11, ammo = "shotgun_ammo", description = "Semi-automatic shotgun." },
    weapon_uzi           = { label = "Micro SMG",      icon = "🔫", weight = 2000, unique = true, weapon = 12, ammo = "smg_ammo",     description = "Compact SMG." },
    weapon_mp5           = { label = "SMG",            icon = "🔫", weight = 2500, unique = true, weapon = 13, ammo = "smg_ammo",     description = "Submachine gun." },
    weapon_ak47          = { label = "Assault Rifle",  icon = "🔫", weight = 4000, unique = true, weapon = 14, ammo = "rifle_ammo",   description = "AK-47." },
    weapon_m4            = { label = "Carbine Rifle",  icon = "🔫", weight = 3500, unique = true, weapon = 15, ammo = "rifle_ammo",   description = "M4 carbine." },
    weapon_combatsniper  = { label = "Combat Sniper",  icon = "🔫", weight = 6000, unique = true, weapon = 16, ammo = "sniper_ammo",  description = "Semi-automatic sniper." },
    weapon_sniper        = { label = "Sniper Rifle",   icon = "🔫", weight = 6000, unique = true, weapon = 17, ammo = "sniper_ammo",  description = "Bolt-action sniper." },

    -- Heist tools (used up at the bank's locked points, not from the inventory)
    lockpick    = { label = "Lockpick",        icon = "🪛", weight = 100,  description = "Opens simple locks. Might break." },
    hack_laptop = { label = "Hacking Laptop",  icon = "💻", weight = 2000, description = "Cracks electronic vault locks." },
    c4          = { label = "C4 Explosive",    icon = "💣", weight = 1000, description = "Plastic explosive with a timer. Blows open heavy steel doors." },

    -- Heist loot
    gold_bar    = { label = "Gold Bar",   icon = "🥇", weight = 2000, description = "A heavy bar of gold. Worth a lot to the right buyer." },
    silver_bar  = { label = "Silver Bar", icon = "🥈", weight = 1000, description = "A bar of silver. Worth something to the right buyer." },
    diamond     = { label = "Diamond",    icon = "💎", weight = 5,    description = "A cut diamond. Small, very valuable." },
}
