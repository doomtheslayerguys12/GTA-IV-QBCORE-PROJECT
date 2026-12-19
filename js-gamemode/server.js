Events.Subscribe("playerJoin", () => {
    const source = Events.GetSource();

    Chat.BroadcastMessage(" ** " + Player.GetName(source) + "(" + source + ") connected to server.");
}, true);

Events.Subscribe("playerDisconnect", (id, name, reason) => {
    Chat.BroadcastMessage(" ** " + name + "(" + id + ") disconnected from server (Reason: " + (reason === 1 ? "Quit" : "Timed Out") + ").");
});

Events.Subscribe("cmdSession", (id) => {
    const source = Events.GetSource();

    Player.SetSession(source, id);
    Chat.SendMessage(source, "Switching session to " + id);
}, true);

Events.Subscribe("cmdWhisper", (id, message) => {
    const source = Events.GetSource();

    Chat.SendMessage(source, " << " + Player.GetName(id) + "(" + id + "): " + message);
    Chat.SendMessage(id, " >> " + Player.GetName(source) + "(" + source + "): " + message);
}, true);
