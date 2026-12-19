const weapons = {
    baseballbat: 1,
    poolcue: 2,
    knife: 3,
    grenade: 4,
    molotov: 5,
    pistol: 7,
    deagle: 9,
    deserteagle: 9,
    shotgun: 10,
    baretta: 11,
    microuzi: 12,
    uzi: 12,
    mp5: 13,
    ak47: 14,
    m4: 15,
    sniper: 16,
    m40a1: 17,
    rpg: 18,
    rocketlauncher: 18,
};

const weatherNames = [
    "Extra sunny",
    "Sunny",
    "Sunny and windy",
    "Cloudy",
    "Raining",
    "Drizzle",
    "Foggy",
    "Thunderstorm",
    "Extra sunny 2",
    "Sunny and windy 2",
];

// Returns a weather name by weather id.
function getWeatherName(id) {
    return weatherNames[id] ?? "Unknown";
}

// Check if string is a number.
function isNumber(str) {
    return str !== undefined && str !== "" && !Number.isNaN(Number(str));
}

// Creates a vehicle by model name.
function createVehicle(modelname) {
    const model = Game.GetHashKey(String(modelname));

    // Check if model exist in cd image.
    if (!Game.IsModelInCdimage(model)) {
        Chat.AddMessage("Error: Unknown model");
        return;
    }

    // If player is currently the driver of a car, delete it.
    if (Game.IsCharInAnyCar(Game.GetPlayerChar(Game.GetPlayerId()))) {
        const currentCar = Game.GetCarCharIsUsing(Game.GetPlayerChar(Game.GetPlayerId()));

        if (Game.GetDriverOfCar(currentCar) === Game.GetPlayerChar(Game.GetPlayerId())) {
            Game.DeleteCar(currentCar);
        }
    }

    Thread.Create(async () => {
        const [x, y, z] = Game.GetCharCoordinates(Game.GetPlayerChar(Game.GetPlayerId()));
        const heading = Game.GetCharHeading(Game.GetPlayerChar(Game.GetPlayerId()));

        Game.RequestModel(model);

        while (!Game.HasModelLoaded(model)) {
            await Thread.Pause(0);
        }

        const car = Game.CreateCar(model, x, y, z, true);
        Game.SetCarHeading(car, heading);
        Game.SetCarOnGroundProperly(car);

        Game.SetVehicleDirtLevel(car, 0.0);
        Game.WashVehicleTextures(car, 255);

        const colour = Math.floor(Math.random() * 133);
        Game.ChangeCarColour(car, colour, colour);

        Game.WarpCharIntoCar(Game.GetPlayerChar(Game.GetPlayerId()), car);

        Game.MarkModelAsNoLongerNeeded(model);
        Game.MarkCarAsNoLongerNeeded(car);

        Chat.AddMessage("Spawned " + Game.GetDisplayNameFromVehicleModel(model));
    });
}

function giveWeapon(weapon, ammo) {
    Thread.Create(async () => {
        const model = Game.GetWeapontypeModel(weapon);
        Game.RequestModel(model);

        while (!Game.HasModelLoaded(model)) {
            await Thread.Pause(0);
        }

        Game.GiveWeaponToChar(Game.GetPlayerChar(Game.GetPlayerId()), weapon, ammo, true);
        Game.MarkModelAsNoLongerNeeded(model);
    });
}

function setWantedLevel(level) {
    const playerId = Game.GetPlayerId();

    Game.ClearWantedLevel(playerId);
    Game.AlterWantedLevel(playerId, level);
    Game.ApplyWantedLevelChangeNow(playerId);

    Chat.AddMessage("Wanted level changed to " + level);
}

function repairVehicle() {
    const playerId = Game.GetPlayerId();
    const playerChar = Game.GetPlayerChar(playerId);

    if (Game.IsCharInAnyCar(playerChar)) {
        const playerCar = Game.GetCarCharIsUsing(playerChar);

        // Repair vehicle.
        Game.FixCar(playerCar);

        Chat.AddMessage("Vehicle repaired");
    }
}

function flipVehicle() {
    const playerId = Game.GetPlayerId();
    const playerChar = Game.GetPlayerChar(playerId);

    if (Game.IsCharInAnyCar(playerChar)) {
        const playerCar = Game.GetCarCharIsUsing(playerChar);

        // Get vehicle coordinates.
        const [x, y, z] = Game.GetCarCoordinates(playerCar);
        const h = Game.GetCarHeading(playerCar);

        // Flip vehicle.
        Game.SetCarCoordinates(playerCar, x, y, z);
        Game.SetCarHeading(playerCar, h);

        Chat.AddMessage("Vehicle flipped");
    }
}

function healPlayer() {
    const playerId = Game.GetPlayerId();
    const playerChar = Game.GetPlayerChar(playerId);

    // Set char health and armour to full.
    Game.SetCharHealth(playerChar, 200);
    Game.AddArmourToChar(playerChar, 200);

    Chat.AddMessage("Healed");
}

// Returns the player id of an active player by name, or undefined.
function findPlayerByName(name) {
    for (let i = 0; i < 32; i++) {
        if (Game.IsNetworkPlayerActive(i) && Game.GetPlayerName(i).toLowerCase() === String(name).toLowerCase()) {
            return i;
        }
    }

    return undefined;
}

function teleportToPlayer(player) {
    // Get player id from serverid or name. GetIDFromServerID returns nothing for an unknown id.
    const targetId = isNumber(player) ? Player.GetIDFromServerID(Number(player)) : findPlayerByName(player);

    // Check if target player found.
    if (targetId == null) {
        return Chat.AddMessage("Error: Player doesn't exist.");
    }

    // Check if target is in a car.
    if (Game.IsCharInAnyCar(Game.GetPlayerChar(targetId))) {
        const targetCar = Game.GetCarCharIsUsing(Game.GetPlayerChar(targetId));

        // Check if player and target are in same car.
        if (Game.IsCharInAnyCar(Game.GetPlayerChar(Game.GetPlayerId())) && targetCar === Game.GetCarCharIsUsing(Game.GetPlayerChar(Game.GetPlayerId()))) {
            return Chat.AddMessage("Error: You are already in the same car.");
        }

        // Check if there is a seat free in the target car.
        if (Game.GetMaximumNumberOfPassengers(targetCar) === Game.GetNumberOfPassengers(targetCar)) {
            return Chat.AddMessage("Error: There's no more free seats in " + Game.GetPlayerName(targetId) + "'s vehicle.");
        }

        // Teleport in target player's car.
        Game.WarpCharIntoCarAsPassenger(Game.GetPlayerChar(Game.GetPlayerId()), Game.GetCarCharIsUsing(Game.GetPlayerChar(targetId)), -1);

        // Send confirmation message.
        return Chat.AddMessage("Teleported into " + Game.GetPlayerName(targetId) + "'s vehicle.");
    }

    // Get coords from the target player.
    const [x, y, z] = Game.GetCharCoordinates(Game.GetPlayerChar(targetId));
    const heading = Game.GetCharHeading(Game.GetPlayerChar(targetId));

    // Teleport to target player.
    if (Game.IsCharInAnyCar(Game.GetPlayerChar(Game.GetPlayerId()))) {
        Game.WarpCharFromCarToCoord(Game.GetPlayerChar(Game.GetPlayerId()), x, y, z);
    } else {
        Game.SetCharCoordinatesNoOffset(Game.GetPlayerChar(Game.GetPlayerId()), x, y, z);
        Game.SetCharHeading(Game.GetPlayerChar(Game.GetPlayerId()), heading);
    }

    // Send confirmation message.
    Chat.AddMessage("Teleported to " + Game.GetPlayerName(targetId));
}

function whisperToPlayer(player, message) {
    let targetId;

    // Get serverID if name.
    if (isNumber(player)) {
        targetId = Number(player);
    } else {
        const playerId = findPlayerByName(player);

        if (playerId !== undefined) {
            targetId = Player.GetServerID(playerId);
        }
    }

    // Check if target player found.
    if (targetId == null) {
        return Chat.AddMessage("Error: Player doesn't exist.");
    }

    Events.CallRemote("cmdWhisper", [targetId, message]);
}

Events.Subscribe("chatCommand", (fullcommand) => {
    const command = fullcommand.split(" ").filter((part) => part.length > 0);

    switch (command[0]) {
        case "/weather":
            if (!isNumber(command[1])) {
                Chat.AddMessage("Usage: /weather [id]");
            } else if (Number(command[1]) < 0 || Number(command[1]) > 9) {
                Chat.AddMessage("Weather IDs: 0-9");
            } else {
                Game.ForceWeatherNow(Number(command[1]));
                Chat.AddMessage("Changed weather to " + getWeatherName(Number(command[1])));
            }
            break;

        case "/veh":
            if (command[1] === undefined) {
                Chat.AddMessage("Usage: /veh [model]");
            } else {
                createVehicle(command[1]);
            }
            break;

        case "/wep":
            if (command[1] === undefined) {
                Chat.AddMessage("Usage: /wep [weapon]");
            } else if (weapons[command[1]] === undefined) {
                Chat.AddMessage("Error: Invalid weapon");
            } else {
                giveWeapon(weapons[command[1]], 10000);
            }
            break;

        case "/wanted":
            if (!isNumber(command[1])) {
                Chat.AddMessage("Usage: /wanted [level]");
            } else {
                setWantedLevel(Number(command[1]));
            }
            break;

        case "/repair":
            repairVehicle();
            break;

        case "/flip":
            flipVehicle();
            break;

        case "/heal":
            healPlayer();
            break;

        case "/kill":
            Game.SetCharHealth(Game.GetPlayerChar(Game.GetPlayerId()), 99);
            break;

        case "/session":
            if (!isNumber(command[1])) {
                Chat.AddMessage("Usage: /session [id]");
            } else {
                Events.CallRemote("cmdSession", [Number(command[1])]);
            }
            break;

        case "/tp":
        case "/goto":
            if (command[1] === undefined) {
                Chat.AddMessage("Usage: /tp [player]");
            } else {
                teleportToPlayer(command[1]);
            }
            break;

        case "/pm":
        case "/whisper":
            if (command[1] === undefined || command[2] === undefined) {
                Chat.AddMessage("Usage: /pm [player] [message]");
            } else {
                whisperToPlayer(command[1], fullcommand.substring(command[0].length + command[1].length + 2));
            }
            break;

        case "/mypos": {
            const [x, y, z] = Game.GetCharCoordinates(Game.GetPlayerChar(Game.GetPlayerId()));
            Chat.AddMessage("Your coordinates in world: " + x + ", " + y + ", " + z);
            break;
        }

        case "/help":
            Chat.AddMessage(" ** /weather, /wep, /wanted, /kill, /heal");
            Chat.AddMessage(" ** /veh, /repair, /flip, /tp, /pm, /session, /mypos");
            break;

        default:
            Chat.AddMessage("Error: Unknown command");
    }
});
