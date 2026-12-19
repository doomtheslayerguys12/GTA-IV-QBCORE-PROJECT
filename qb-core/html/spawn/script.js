// Spawn selector page. Clicking a location moves the preview camera, "Spawn here" spawns.

const inGame = typeof Events !== "undefined";

let locations = [];
let selected = null; // Lua index: 0 = Last Location, 1..n = config spawn points, null = none
let spawning = false;

const $ = (id) => document.getElementById(id);

function send(name, args) {
    if (inGame) Events.Call(name, args || []);
}

function showMessage(text) {
    $("message").textContent = text || "";
}

function select(index) {
    if (spawning) return;
    selected = index;
    document.querySelectorAll(".location").forEach((el) =>
        el.classList.toggle("active", Number(el.dataset.index) === index));
    $("spawnBtn").disabled = false;
    showMessage("");
    send("qb-core:spawn:preview", [index]);
}

function render() {
    const list = $("list");
    list.innerHTML = "";
    locations.forEach((loc, i) => {
        // index 0 = Last Location, 1..n = spawn points from config.lua
        const index = typeof loc.index === "number" ? loc.index : i + 1;
        const el = document.createElement("div");
        el.className = "location" + (index === 0 ? " last" : "");
        el.dataset.index = index;

        const name = document.createElement("div");
        name.className = "name";
        name.textContent = loc.label;

        const desc = document.createElement("div");
        desc.className = "desc";
        desc.textContent = loc.description;

        el.append(name, desc);
        el.onclick = () => select(index);
        list.appendChild(el);
    });
    if (locations.length > 0) {
        const first = locations[0];
        select(typeof first.index === "number" ? first.index : 1);
    }
}

$("spawnBtn").onclick = () => {
    if (spawning || selected === null) return; // (0 is a valid choice: Last Location)
    spawning = true;
    $("spawnBtn").disabled = true;
    $("spawnBtn").textContent = "Spawning...";
    send("qb-core:spawn:choose", [selected]);
};

if (inGame) {
    Events.Subscribe("setLocations", (json, charName) => {
        try { locations = JSON.parse(json); } catch (e) { locations = []; }
        if (!Array.isArray(locations)) locations = Object.values(locations || {});
        $("charName").textContent = charName ? `Playing as ${charName}` : "";
        render();
    });

    Events.Subscribe("error", (text) => {
        spawning = false;
        $("spawnBtn").disabled = false;
        $("spawnBtn").textContent = "Spawn here";
        showMessage(text);
    });
} else {
    // Opened in a normal browser: fake data to check the layout
    locations = [
        { label: "City Street", description: "The street where characters are created." },
        { label: "Another spot", description: "Example location" },
    ];
    $("charName").textContent = "Playing as John Doe";
    render();
}
