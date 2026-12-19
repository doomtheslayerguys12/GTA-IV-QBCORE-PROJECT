// Blip handle per player index.
/** @type {Record<number, number>} */
const playerBlips = {};

function updatePlayerBlips() {
    const playerID = Game.GetPlayerId();

    for (let i = 0; i < 32; i++) {
        if (i === playerID) {
            continue;
        }

        if (Game.IsNetworkPlayerActive(i)) {
            if (playerBlips[i] === undefined || !Game.DoesBlipExist(playerBlips[i])) {
                playerBlips[i] = Game.AddBlipForChar(Game.GetPlayerChar(i));
                Game.ChangeBlipSprite(playerBlips[i], 0);
                Game.ChangeBlipPriority(playerBlips[i], 3);
                Game.ChangeBlipColour(playerBlips[i], Game.GetPlayerColour(i));
                Game.ChangeBlipNameFromAscii(playerBlips[i], Game.GetPlayerName(i));
                Game.ChangeBlipScale(playerBlips[i], 0.9);
            }
        } else if (playerBlips[i] !== undefined) {
            if (Game.DoesBlipExist(playerBlips[i])) {
                Game.RemoveBlip(playerBlips[i]);
            }

            delete playerBlips[i];
        }
    }
}

Events.Subscribe("scriptInit", () => {
    Thread.Create(async () => {
        while (true) {
            updatePlayerBlips();

            await Thread.Pause(1000);
        }
    });
});
